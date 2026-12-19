import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'checkout_dialogs.dart';
import '../core/cash.dart';
import '../core/money.dart';
import '../domain/payment_plan.dart';
import '../domain/sale.dart';
import '../hardware/hardware.dart';
import 'card_payment_dialog.dart';

/// Saves the fully paid sale. Returns the saved sale and the printed receipt.
/// Saves the paid sale. Returns it, its receipt, and whether the receipt
/// was printed (false when printing was not asked for or the printer failed).
typedef CompletePayment = Future<(CompletedSale, ReceiptDocument, bool)> Function(PaymentPlan plan);

/// Take payment: cash by denomination, card on the card machine, bank
/// transfer, or an Uber Eats / DoorDash order. Payments can be split, for
/// example $20 cash and the rest on card. Ends with the receipt and
/// "Next customer".
class PaymentScreen extends StatefulWidget {
  const PaymentScreen({
    super.key,
    required this.totalCents,
    required this.onComplete,
    required this.terminal,
    required this.newId,
    this.quick,
    this.printed = true,
    this.onPrint,
    this.autoNext = const Duration(seconds: 4),
  });
  final int totalCents;
  final CompletePayment onComplete;
  final PaymentTerminal terminal;
  final String Function() newId;

  /// One-tap pay from the basket: cash takes exact cash at once, card goes
  /// straight to the card machine. Null opens the screen to choose.
  final Tender? quick;

  /// Whether the receipt was already printed. If not, the done screen offers
  /// a Print receipt button that calls [onPrint].
  final bool printed;
  /// Prints the receipt; true when the printer took it.
  final Future<bool> Function(ReceiptDocument receipt)? onPrint;

  /// The done screen moves on to the next customer by itself after this
  /// long. Null waits for a tap.
  final Duration? autoNext;

  @override
  State<PaymentScreen> createState() => _PaymentScreenState();
}

class _PaymentScreenState extends State<PaymentScreen> {
  late final PaymentPlan _plan = PaymentPlan(widget.totalCents);
  var _method = Tender.cash;
  final List<int> _taps = [];
  bool _busy = false;
  CompletedSale? _sale;
  ReceiptDocument? _receipt;
  String? _error;

  final _amount = TextEditingController();
  final _reference = TextEditingController();
  bool _moto = false;

  int get _tendered => _taps.fold(0, (s, c) => s + c);

  Timer? _next;
  int _nextIn = 0;
  bool _printedNow = false;

  /// The printer did not take the receipt (off, no paper, not connected).
  bool _printFailed = false;

  @override
  void initState() {
    super.initState();
    _resetFields();
    final quick = widget.quick;
    if (quick == Tender.cash) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _cash(_plan.cashDue.dueCents));
    } else if (quick == Tender.card) {
      _method = Tender.card;
      WidgetsBinding.instance.addPostFrameCallback((_) => _card());
    }
  }

  /// Counts down on the done screen, then goes to the next customer.
  void _startAutoNext() {
    final d = widget.autoNext;
    if (d == null) return;
    _nextIn = d.inSeconds;
    _next = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      if (--_nextIn <= 0) {
        t.cancel();
        Navigator.of(context).pop(_sale);
      } else {
        setState(() {});
      }
    });
  }

  void _stayHere() {
    _next?.cancel();
    setState(() => _next = null);
  }

  @override
  void dispose() {
    _next?.cancel();
    _amount.dispose();
    _reference.dispose();
    super.dispose();
  }

  void _resetFields() {
    _amount.text = (_plan.remainingCents / 100).toStringAsFixed(2);
    _reference.clear();
    _moto = false;
  }

  /// Amount typed for a card or transfer, capped by what is left.
  int? get _typedAmount {
    final c = parseDollars(_amount.text);
    if (c == null || c <= 0 || c > _plan.remainingCents) return null;
    return c;
  }

  Future<void> _afterPayment() async {
    _taps.clear();
    _resetFields();
    if (!_plan.isPaid) {
      setState(() {});
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final (sale, receipt, printedOk) = await widget.onComplete(_plan);
      if (mounted) {
        setState(() {
          _sale = sale;
          _receipt = receipt;
          _printedNow = printedOk;
          _printFailed = widget.printed && !printedOk;
        });
        _startAutoNext();
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = 'The payment is taken, but the bill could not be saved on this till ($e). '
            'Do not take the money again. Tap Save again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cash(int tendered) async {
    if (_busy) return;
    if (tendered == 0 && _plan.cashDue.dueCents == 0) {
      _plan.settleRounding();
    } else {
      _plan.addCash(widget.newId(), tendered);
    }
    await _afterPayment();
  }

  Future<void> _card() async {
    final amount = _typedAmount;
    if (amount == null || _busy) return;
    final outcome = await showDialog<CardOutcome>(
      context: context,
      barrierDismissible: false,
      builder: (_) => CardPaymentDialog(
        terminal: widget.terminal,
        amountCents: amount,
        newReference: widget.newId,
        moto: _moto,
      ),
    );
    if (outcome == null || !mounted) return;
    _plan.add(SalePayment(
      id: widget.newId(),
      tender: Tender.card,
      amountCents: amount,
      reference: outcome.result.authCode,
      cardLabel: outcome.result.cardLabel,
      moto: _moto,
      confirmedManually: outcome.confirmedManually,
    ));
    await _afterPayment();
  }

  Future<void> _other(Tender tender) async {
    final amount = tender == Tender.transfer ? _typedAmount : _plan.remainingCents;
    if (amount == null || amount <= 0 || _busy) return;
    final ref = _reference.text.trim();
    _plan.add(SalePayment(id: widget.newId(), tender: tender, amountCents: amount, reference: ref.isEmpty ? null : ref));
    await _afterPayment();
  }

  @override
  Widget build(BuildContext context) {
    final done = _sale != null;
    final started = _plan.payments.isNotEmpty;
    return PopScope(
      // Once money is taken the sale must be finished (refunds come later).
      canPop: !started && !_busy,
      child: Scaffold(
        appBar: AppBar(
          title: Text(done ? 'Sale complete' : 'Payment'),
          automaticallyImplyLeading: !started,
        ),
        body: done ? _doneView(context) : _payView(context),
      ),
    );
  }

  Widget _payView(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final header = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _figure(context, 'Total', formatCents(widget.totalCents)),
      for (final p in _plan.payments)
        _figure(
          context,
          '${p.tender.label}${p.confirmedManually ? ' (confirmed)' : ''}',
          formatCents(-p.amountCents),
          key: Key('paid-${p.tender.name}'),
          style: t.titleMedium,
        ),
      if (_plan.payments.isNotEmpty)
        _figure(context, 'Left to pay', formatCents(_plan.remainingCents),
            style: t.headlineSmall?.copyWith(color: scheme.primary), key: const Key('remaining')),
      const SizedBox(height: 8),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          for (final m in Tender.values)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                key: Key('method-${m.name}'),
                label: Text(m.label),
                selected: _method == m,
                onSelected: _busy
                    ? null
                    : (_) => setState(() {
                          _method = m;
                          _resetFields();
                        }),
              ),
            ),
        ]),
      ),
      if (_error != null) ...[
        const SizedBox(height: 8),
        Text(_error!, key: const Key('payment-error'), style: TextStyle(color: scheme.error)),
        if (_plan.isPaid && _sale == null) ...[
          const SizedBox(height: 8),
          FilledButton.icon(
            key: const Key('retry-save'),
            onPressed: _busy ? null : _afterPayment,
            icon: const Icon(Icons.save_outlined),
            label: const Text('Save again'),
          ),
        ],
      ],
      const SizedBox(height: 12),
    ]);

    return LayoutBuilder(builder: (context, c) {
      final wide = c.maxWidth >= 800;
      final Widget body = switch (_method) {
        Tender.cash => _cashView(context, wide),
        Tender.card => _cardView(context),
        Tender.transfer => _transferView(context),
        Tender.ubereats || Tender.doordash => _deliveryView(context, _method),
      };
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          header,
          Expanded(child: body),
        ]),
      );
    });
  }

  /// Cash: tap what the customer hands over, smallest first ($1 up to
  /// $100, then the cents). Change shows as it adds up, with the notes and
  /// coins to give back.
  Widget _cashView(BuildContext context, bool wide) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final due = _plan.cashDue;
    final change = due.changeFor(_tendered);
    final enough = change != null && _tendered > 0;
    final partial = _tendered > 0 && change == null;
    const green = Color(0xFF1F5A2E);

    final summary = Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (due.roundingCents != 0 || _plan.manualRoundOffCents != 0)
          _figure(context, _plan.manualRoundOffCents != 0 ? 'Rounded off' : 'Cash rounding',
              formatCents(due.roundingCents - _plan.manualRoundOffCents), style: t.titleMedium, key: const Key('rounding')),
        _figure(context, 'To pay in cash', formatCents(due.dueCents),
            style: t.headlineMedium?.copyWith(fontWeight: FontWeight.w700), key: const Key('cash-due')),
        const Divider(),
        _figure(context, 'Tendered', formatCents(_tendered),
            style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w700), key: const Key('tendered')),
        if (partial)
          _figure(context, 'Still to pay', formatCents(due.dueCents - _tendered),
              style: t.headlineSmall?.copyWith(color: const Color(0xFF8A3F00), fontWeight: FontWeight.w700),
              key: const Key('still-to-pay')),
        if (enough) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFFE9F5EC),
              border: Border.all(color: const Color(0xFF9BC9A6)),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Change to give', style: t.titleSmall?.copyWith(color: green)),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(formatCents(change),
                    key: const Key('change'),
                    style: t.displaySmall?.copyWith(color: green, fontWeight: FontWeight.w800)),
              ),
              Text(change == 0 ? 'Exact, no change' : 'Give: ${changeBreakdown(change)}',
                  key: const Key('change-hint'), style: t.bodySmall?.copyWith(color: green)),
            ]),
          ),
        ],
        const SizedBox(height: 12),
        FilledButton(
          key: const Key('complete-sale'),
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 60),
            backgroundColor: enough ? const Color(0xFF1F7A3A) : null,
          ),
          onPressed: _tendered == 0 || _busy ? null : () => _cash(_tendered),
          child: FittedBox(
            child: Text(_busy
                ? 'Saving…'
                : partial
                    ? 'Take ${formatCents(_tendered)} cash'
                    : 'Complete sale and open drawer',
                style: const TextStyle(fontSize: 18)),
          ),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const Key('split-card'),
          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
          onPressed: _busy || enough ? null : _payRestByCard,
          icon: const Icon(Icons.call_split),
          label: Text(partial ? 'Take ${formatCents(_tendered)} cash, rest by card' : 'Split: part cash, rest by card'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const Key('round-off'),
          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
          onPressed: _busy || due.dueCents < 100 ? null : _roundOff,
          icon: const Icon(Icons.price_change_outlined),
          label: const Text('No small change? Round off'),
        ),
      ]),
    );

    Widget section(String label) => Padding(
          padding: const EdgeInsets.only(bottom: 6, top: 4),
          child: Text(label, style: t.labelLarge?.copyWith(letterSpacing: 1.2, color: scheme.onSurfaceVariant)),
        );
    final keypad = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      section('DOLLARS'),
      Expanded(flex: 2, child: _denominationGrid(dollarKeys, cols: wide ? 4 : 4, round: false)),
      const SizedBox(height: 8),
      section('CENTS'),
      Expanded(child: _denominationGrid(centKeys, cols: 4, round: true)),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(
          flex: 2,
          child: FilledButton(
            key: const Key('exact-cash'),
            style: FilledButton.styleFrom(minimumSize: const Size(0, 52)),
            onPressed: _busy ? null : () => _cash(due.dueCents),
            child: FittedBox(child: Text('Exact cash ${formatCents(due.dueCents)}')),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: OutlinedButton(
            key: const Key('undo-tender'),
            onPressed: _taps.isEmpty || _busy ? null : () => setState(_taps.removeLast),
            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
            child: const Text('Undo'),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: OutlinedButton(
            key: const Key('clear-tender'),
            onPressed: _taps.isEmpty || _busy ? null : () => setState(_taps.clear),
            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
            child: const Text('Clear'),
          ),
        ),
      ]),
      if (wide) ...[
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final q in quickTenders(due.dueCents).take(3))
            ActionChip(
              key: Key('quick-$q'),
              label: Text('Customer gives ${formatCents(q)}'),
              onPressed: _busy ? null : () => _cash(q),
            ),
        ]),
      ],
    ]);

    return wide
        ? Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(child: keypad),
            const SizedBox(width: 20),
            SizedBox(width: 380, child: SingleChildScrollView(child: summary)),
          ])
        : SingleChildScrollView(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SizedBox(height: 330, child: keypad),
              const SizedBox(height: 12),
              summary,
            ]),
          );
  }

  /// Split payment: any cash tapped so far is taken, the rest goes to card.
  Future<void> _payRestByCard() async {
    if (_busy) return;
    final tendered = _tendered;
    if (tendered > 0 && tendered < _plan.cashDue.dueCents) {
      _plan.addCash(widget.newId(), tendered);
      _taps.clear();
    }
    setState(() {
      _method = Tender.card;
      _resetFields();
    });
  }

  /// No 5c or 10c coins for change: round the cash due down by hand.
  Future<void> _roundOff() async {
    final due = _plan.cashDue.dueCents;
    final step = await showDialog<int>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('Round off the cash due'),
        children: [
          for (final step in const [10, 50, 100])
            if (due % step != 0 && due - due % step > 0)
              SimpleDialogOption(
                key: Key('round-$step'),
                onPressed: () => Navigator.pop(c, step),
                child: Text('${formatCents(due - due % step)}  (down to the nearest ${step == 100 ? r'$1' : '${step}c'}, '
                    '${formatCents(due % step)} off)'),
              ),
          if ([10, 50, 100].every((step) => due % step == 0))
            const Padding(padding: EdgeInsets.all(16), child: Text('Already a round amount.')),
        ],
      ),
    );
    if (step == null || !mounted) return;
    setState(() {
      _plan.roundOff(step);
      _taps.clear();
    });
  }

  Widget _amountField() => TextField(
        key: const Key('pay-amount'),
        controller: _amount,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(
          labelText: 'Amount',
          prefixText: '\$ ',
          helperText: _plan.remainingCents == widget.totalCents ? null : 'Up to ${formatCents(_plan.remainingCents)}',
        ),
        onChanged: (_) => setState(() {}),
      );

  Widget _form(List<Widget> children) => Align(
        alignment: Alignment.topLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: ListView(shrinkWrap: true, children: children),
        ),
      );

  Widget _cardView(BuildContext context) {
    final amount = _typedAmount;
    return _form([
      _amountField(),
      SwitchListTile(
        key: const Key('moto'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Phone order'),
        subtitle: const Text('Key the card number on the card machine (card not present)'),
        value: _moto,
        onChanged: (v) => setState(() => _moto = v),
      ),
      const SizedBox(height: 8),
      FilledButton.icon(
        key: const Key('card-charge'),
        onPressed: amount == null || _busy ? null : _card,
        icon: const Icon(Icons.credit_card),
        label: Text(amount == null ? 'Enter an amount' : 'Charge ${formatCents(amount)} on card machine'),
      ),
      const SizedBox(height: 8),
      Text(widget.terminal.name, style: Theme.of(context).textTheme.bodySmall),
    ]);
  }

  Widget _transferView(BuildContext context) {
    final amount = _typedAmount;
    return _form([
      _amountField(),
      const SizedBox(height: 12),
      TextField(
        key: const Key('pay-reference'),
        controller: _reference,
        decoration: const InputDecoration(labelText: 'Bank reference or payer name (optional)'),
      ),
      const SizedBox(height: 8),
      const Text('Check the money has arrived in the shop\'s bank app before confirming.'),
      const SizedBox(height: 12),
      FilledButton(
        key: const Key('transfer-confirm'),
        onPressed: amount == null || _busy ? null : () => _other(Tender.transfer),
        child: Text(amount == null ? 'Enter an amount' : 'Received ${formatCents(amount)}'),
      ),
    ]);
  }

  Widget _deliveryView(BuildContext context, Tender platform) => _form([
        TextField(
          key: const Key('pay-reference'),
          controller: _reference,
          decoration: InputDecoration(labelText: '${platform.label} order number (optional)'),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 8),
        Text('${platform.label} pays the shop directly. This order is kept apart from the till and settled separately.'),
        const SizedBox(height: 12),
        FilledButton(
          key: const Key('delivery-confirm'),
          onPressed: _busy ? null : () => _other(platform),
          child: Text('Confirm ${platform.label} order ${formatCents(_plan.remainingCents)}'),
        ),
      ]);

  Widget _denominationGrid(List<int> values, {required int cols, required bool round}) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (context, c) {
      final rows = (values.length / cols).ceil();
      final w = (c.maxWidth - 10 * (cols - 1)) / cols;
      final h = ((c.maxHeight - 10 * (rows - 1)) / rows).clamp(36.0, 96.0);
      return Wrap(spacing: 10, runSpacing: 10, children: [
        for (final v in values)
          SizedBox(
            width: w,
            height: h,
            child: OutlinedButton(
              key: Key('tender-$v'),
              onPressed: _busy ? null : () => setState(() => _taps.add(v)),
              style: OutlinedButton.styleFrom(
                backgroundColor: scheme.surface,
                foregroundColor: scheme.onSurface,
                side: BorderSide(color: scheme.outline.withValues(alpha: 0.6)),
                padding: EdgeInsets.zero,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(round ? 50 : 12)),
              ),
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                FittedBox(child: Text(denominationLabel(v), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700))),
                if (_taps.contains(v))
                  Text('× ${_taps.where((t) => t == v).length}',
                      key: Key('tender-count-$v'), style: TextStyle(fontSize: 12, color: scheme.primary)),
              ]),
            ),
          ),
      ]);
    });
  }

  /// Sale complete: a big tick, the change to hand back and how, the bill
  /// number, then Next customer. The receipt sits beside it.
  Widget _doneView(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final sale = _sale!;
    const green = Color(0xFF1F7A3A);
    final receipt = Card.outlined(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: SingleChildScrollView(
          child: ReceiptView(_receipt!, textKey: const Key('receipt-text')),
        ),
      ),
    );
    final hasCash = sale.payments.any((p) => p.tender == Tender.cash);
    final left = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Container(
            width: 84,
            height: 84,
            decoration: const BoxDecoration(color: Color(0xFFE9F5EC), shape: BoxShape.circle),
            child: const Icon(Icons.check_rounded, size: 56, color: green),
          ),
        ),
        const SizedBox(height: 12),
        Text('Bill ${sale.number.toString().padLeft(6, '0')} paid', key: const Key('done-title'), textAlign: TextAlign.center,
            style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 16),
        if (hasCash) ...[
          Text('Change to give', textAlign: TextAlign.center, style: t.titleMedium),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(formatCents(sale.changeCents),
                key: const Key('change-final'),
                textAlign: TextAlign.center,
                style: t.displayLarge?.copyWith(color: green, fontWeight: FontWeight.w800)),
          ),
          if (sale.changeCents > 0)
            Text('Give: ${changeBreakdown(sale.changeCents)}', textAlign: TextAlign.center, style: t.bodyLarge),
        ] else
          Text('Paid ${formatCents(sale.paidCents)}',
              key: const Key('paid-final'), textAlign: TextAlign.center,
              style: t.displaySmall?.copyWith(color: green, fontWeight: FontWeight.w800)),
        const SizedBox(height: 16),
        Wrap(alignment: WrapAlignment.center, spacing: 8, runSpacing: 8, children: [
          for (final p in sale.payments)
            Chip(
              avatar: Icon(switch (p.tender) {
                Tender.cash => Icons.payments_outlined,
                Tender.card => Icons.credit_card,
                Tender.transfer => Icons.account_balance_outlined,
                _ => Icons.delivery_dining_outlined,
              }, size: 18),
              label: Text('${p.tender.label} ${formatCents(p.amountCents)}'),
            ),
        ]),
        const SizedBox(height: 8),
        if (_printedNow)
          Text('Receipt printed.', textAlign: TextAlign.center, style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant))
        else if (widget.onPrint != null) ...[
          if (_printFailed)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text('The printer did not respond. Check it is on, has paper and is connected. The bill is saved.',
                  key: const Key('print-failed'), textAlign: TextAlign.center, style: TextStyle(color: scheme.error)),
            ),
          Center(
            child: OutlinedButton.icon(
              key: const Key('print-receipt'),
              onPressed: () async {
                _stayHere();
                final ok = await widget.onPrint!(_receipt!);
                if (mounted) {
                  setState(() {
                    _printedNow = ok;
                    _printFailed = !ok;
                  });
                }
              },
              icon: const Icon(Icons.print_outlined),
              label: Text(_printFailed ? 'Try printing again' : 'Print receipt'),
            ),
          ),
        ],
        const SizedBox(height: 24),
        FilledButton.icon(
          key: const Key('next-customer'),
          autofocus: true,
          style: FilledButton.styleFrom(minimumSize: const Size(0, 64), textStyle: const TextStyle(fontSize: 20)),
          onPressed: () => Navigator.of(context).pop(sale),
          icon: const Icon(Icons.arrow_forward),
          label: Text(_next != null ? 'Next customer ($_nextIn)' : 'Next customer'),
        ),
        if (_next != null)
          TextButton(key: const Key('stay-here'), onPressed: _stayHere, child: const Text('Stay on this screen')),
      ],
    );
    return LayoutBuilder(builder: (context, c) {
      final wide = c.maxWidth >= 800;
      return Padding(
        padding: const EdgeInsets.all(16),
        child: wide
            ? Row(children: [
                Expanded(child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 460), child: left))),
                const SizedBox(width: 24),
                SizedBox(width: 420, child: receipt),
              ])
            : Column(children: [left, const SizedBox(height: 16), Expanded(child: receipt)]),
      );
    });
  }

  Widget _figure(BuildContext context, String label, String value, {TextStyle? style, Key? key}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          Expanded(child: Text(label, style: Theme.of(context).textTheme.titleMedium)),
          Flexible(
            flex: 2,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(value, key: key, style: style ?? Theme.of(context).textTheme.titleLarge),
            ),
          ),
        ]),
      );
}
