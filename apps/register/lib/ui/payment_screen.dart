import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'checkout_dialogs.dart';
import '../core/cash.dart';
import '../core/money.dart';
import '../domain/payment_plan.dart';
import '../domain/sale.dart';
import '../hardware/hardware.dart';
import 'card_payment_dialog.dart';
import 'problems.dart';
import 'qr_view.dart';
import '../domain/gift_card.dart';
import '../receipt/receipt_builder.dart' show maskCode;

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
    this.autoNext = const Duration(seconds: 10),
    this.cashOutMaxCents = 0,
    this.giftCardBalance,
    this.onProgress,
    this.receiptUrl,
    this.payLaterName,
    this.owed,
  });

  /// The member on the bill: they can pay later (on their account).
  /// Null hides Pay later.
  final String? payLaterName;

  /// What the member already owes; null when not connected.
  final Future<int?> Function()? owed;

  /// Most EFTPOS cash out a customer can take with a card payment; 0 is off.
  final int cashOutMaxCents;


  /// Looks up a gift card or store credit; null hides gift cards (the till
  /// is not connected). Returns null when not connected.
  final Future<GiftCardBalance?> Function(String code)? giftCardBalance;

  /// Tells the customer display what is left to pay.
  final ValueChanged<int>? onProgress;

  /// The customer's receipt link, shown as a QR code once paid.
  final Future<String?> Function(CompletedSale sale)? receiptUrl;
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
  int _cashOut = 0;
  String? _receiptUrl;
  String? _giftError;

  List<Tender> get _tenders =>
      [for (final t in Tender.values)
        if ((t != Tender.giftcard || widget.giftCardBalance != null) && (t != Tender.account || widget.payLaterName != null)) t];

  Future<int?>? _owed;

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
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.onProgress?.call(_plan.remainingCents));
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
    _cashOut = 0;
    _giftError = null;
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
    widget.onProgress?.call(_plan.remainingCents);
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
        final url = await widget.receiptUrl?.call(sale).catchError((Object _) => null);
        if (mounted && url != null) setState(() => _receiptUrl = url);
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
    final cashOut = _moto ? 0 : _cashOut;
    final outcome = await showDialog<CardOutcome>(
      context: context,
      barrierDismissible: false,
      builder: (_) => CardPaymentDialog(
        terminal: widget.terminal,
        amountCents: amount,
        newReference: widget.newId,
        moto: _moto,
        cashOutCents: cashOut,
      ),
    );
    if (outcome == null || !mounted) return;
    _plan.addCardWithCashOut(
        SalePayment(
          id: widget.newId(),
          tender: Tender.card,
          amountCents: amount,
          reference: outcome.result.authCode,
          cardLabel: outcome.result.cardLabel,
          moto: _moto,
          confirmedManually: outcome.confirmedManually,
        ),
        cashOutId: widget.newId(),
        cashOutCents: cashOut);
    // The drawer opens when the bill is saved: cash out is a cash payment.
    await _afterPayment();
  }

  /// Gift card or store credit: look up the balance and use what covers the bill.
  Future<void> _giftCard() async {
    final code = cleanGiftCardCode(_reference.text);
    if (_busy) return;
    if (code == null) {
      setState(() => _giftError = 'Type or scan the card code (letters and digits).');
      return;
    }
    setState(() {
      _busy = true;
      _giftError = null;
    });
    try {
      final b = await widget.giftCardBalance!(code);
      if (!mounted) return;
      if (b == null) {
        setState(() => _giftError = 'This till is not connected to the server, so gift cards can\'t be checked.');
      } else if (!b.exists) {
        setState(() => _giftError = 'No gift card or store credit with code $code.');
      } else if (b.balanceCents <= 0) {
        setState(() => _giftError = 'Card $code has no money left.');
      } else {
        final use = b.balanceCents < _plan.remainingCents ? b.balanceCents : _plan.remainingCents;
        _plan.add(SalePayment(id: widget.newId(), tender: Tender.giftcard, amountCents: use, reference: code));
        final left = b.balanceCents - use;
        setState(() => _busy = false);
        if (mounted) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(
                content: Text('${formatCents(use)} from card ${maskCode(code)}. '
                    '${left > 0 ? '${formatCents(left)} stays on the card.' : 'The card is now empty.'}')));
        }
        await _afterPayment();
        return;
      }
    } catch (e) {
      if (mounted) setState(() => _giftError = 'Could not reach the server to check the card ($e). Take another payment.');
    } finally {
      if (mounted && _busy && _sale == null) setState(() => _busy = false);
    }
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
    // On a phone the cash box below already shows what to pay.
    final phone = MediaQuery.sizeOf(context).width < 600;
    final header = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (!phone || _method != Tender.cash || _plan.payments.isNotEmpty)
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
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          for (final m in _tenders)
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: ChoiceChip(
                visualDensity: phone ? VisualDensity.compact : null,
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
        ],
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
        Tender.giftcard => _giftCardView(context),
        Tender.account => _accountView(context),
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

    final phone = MediaQuery.sizeOf(context).width < 600;
    Widget section(String label) => Padding(
          padding: EdgeInsets.only(bottom: phone ? 4 : 6, top: phone ? 0 : 4),
          child: Text(label, style: t.labelLarge?.copyWith(letterSpacing: 1.2, color: scheme.onSurfaceVariant)),
        );
    final keypad = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (!phone) section('DOLLARS'),
      Expanded(flex: 2, child: _denominationGrid(dollarKeys, cols: wide ? 4 : 4, round: false)),
      const SizedBox(height: 8),
      if (!phone) section('CENTS'),
      Expanded(child: _denominationGrid(centKeys, cols: 4, round: true)),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(
          flex: 2,
          child: FilledButton(
            key: const Key('exact-cash'),
            style: FilledButton.styleFrom(minimumSize: Size(0, phone ? 44 : 52)),
            onPressed: _busy ? null : () => _cash(due.dueCents),
            child: FittedBox(child: Text('Exact cash ${formatCents(due.dueCents)}')),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: OutlinedButton(
            key: const Key('undo-tender'),
            onPressed: _taps.isEmpty || _busy ? null : () => setState(_taps.removeLast),
            style: OutlinedButton.styleFrom(minimumSize: Size(0, phone ? 44 : 52)),
            child: const Text('Undo'),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: OutlinedButton(
            key: const Key('clear-tender'),
            onPressed: _taps.isEmpty || _busy ? null : () => setState(_taps.clear),
            style: OutlinedButton.styleFrom(minimumSize: Size(0, phone ? 44 : 52)),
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

    if (MediaQuery.sizeOf(context).width < 600) {
      // Phone: what is due and the change on top, the keypad in the
      // middle, and the button to finish always in reach at the bottom.
      Widget cell(String label, String value, {Color? color, Key? key}) => Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: t.labelMedium?.copyWith(color: color ?? scheme.onSurfaceVariant)),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(value, key: key, style: t.titleLarge?.copyWith(fontWeight: FontWeight.w800, color: color)),
              ),
            ]),
          );
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: enough ? const Color(0xFFE9F5EC) : scheme.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: enough ? const Color(0xFF9BC9A6) : scheme.outlineVariant),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              cell('To pay', formatCents(due.dueCents), key: const Key('cash-due')),
              cell('Given', formatCents(_tendered), key: const Key('tendered')),
              if (partial)
                cell('Still to pay', formatCents(due.dueCents - _tendered),
                    color: const Color(0xFF8A3F00), key: const Key('still-to-pay'))
              else
                cell('Change', enough ? formatCents(change) : '–', color: enough ? green : null, key: const Key('change')),
            ]),
            if (enough && change > 0)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('Give: ${changeBreakdown(change)}',
                    key: const Key('change-hint'), style: t.bodySmall?.copyWith(color: green)),
              ),
            if (due.roundingCents != 0 || _plan.manualRoundOffCents != 0)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                    '${_plan.manualRoundOffCents != 0 ? 'Rounded off' : 'Cash rounding'} '
                    '${formatCents(due.roundingCents - _plan.manualRoundOffCents)}',
                    key: const Key('rounding'),
                    style: t.bodySmall),
              ),
          ]),
        ),
        const SizedBox(height: 10),
        Expanded(child: keypad),
        const SizedBox(height: 10),
        FilledButton(
          key: const Key('complete-sale'),
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 56),
            backgroundColor: enough ? const Color(0xFF1F7A3A) : null,
          ),
          onPressed: _tendered == 0 || _busy ? null : () => _cash(_tendered),
          child: FittedBox(
            child: Text(
                _busy
                    ? 'Saving…'
                    : partial
                        ? 'Take ${formatCents(_tendered)} cash'
                        : _tendered == 0
                            ? 'Tap the notes and coins given'
                            : 'Complete sale',
                style: const TextStyle(fontSize: 18)),
          ),
        ),
        Row(children: [
          Expanded(
            child: TextButton.icon(
              key: const Key('split-card'),
              onPressed: _busy || enough ? null : _payRestByCard,
              icon: const Icon(Icons.call_split, size: 18),
              label: const FittedBox(child: Text('Rest by card')),
            ),
          ),
          Expanded(
            child: TextButton.icon(
              key: const Key('round-off'),
              onPressed: _busy || due.dueCents < 100 ? null : _roundOff,
              icon: const Icon(Icons.price_change_outlined, size: 18),
              label: const FittedBox(child: Text('Round off')),
            ),
          ),
        ]),
      ]);
    }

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
        onChanged: (v) => setState(() {
          _moto = v;
          if (v) _cashOut = 0;
        }),
      ),
      if (widget.cashOutMaxCents > 0 && !_moto) ...[
        const SizedBox(height: 4),
        Text('Cash out', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final c in [0, 2000, 5000, 10000, 20000, 50000])
            if (c <= widget.cashOutMaxCents)
              ChoiceChip(
                key: Key('cashout-$c'),
                label: Text(c == 0 ? 'None' : formatCents(c).replaceAll('.00', '')),
                selected: _cashOut == c,
                onSelected: _busy ? null : (_) => setState(() => _cashOut = c),
              ),
          ActionChip(
            key: const Key('cashout-other'),
            avatar: const Icon(Icons.edit_outlined, size: 16),
            label: const Text('Other'),
            onPressed: _busy ? null : _otherCashOut,
          ),
        ]),
        const SizedBox(height: 4),
      ],
      const SizedBox(height: 8),
      FilledButton.icon(
        key: const Key('card-charge'),
        onPressed: amount == null || _busy ? null : _card,
        icon: const Icon(Icons.credit_card),
        label: Text(amount == null
            ? 'Enter an amount'
            : _cashOut > 0 && !_moto
                ? 'Charge ${formatCents(amount + _cashOut)} (incl. ${formatCents(_cashOut)} cash out)'
                : 'Charge ${formatCents(amount)} on card machine'),
      ),
      const SizedBox(height: 8),
      Text(widget.terminal.name, style: Theme.of(context).textTheme.bodySmall),
    ]);
  }

  Future<void> _otherCashOut() async {
    final c = TextEditingController();
    final cents = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cash out amount'),
        content: TextField(
          key: const Key('cashout-amount'),
          controller: c,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(prefixText: '\$ ', helperText: 'Up to ${formatCents(widget.cashOutMaxCents)}'),
          onSubmitted: (v) => Navigator.pop(ctx, parseDollars(v)),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(key: const Key('cashout-ok'), onPressed: () => Navigator.pop(ctx, parseDollars(c.text)), child: const Text('OK')),
        ],
      ),
    );
    c.dispose();
    if (cents == null || !mounted) return;
    if (cents < 0 || cents > widget.cashOutMaxCents || cents % 500 != 0) {
      tellCashier('Cash out must be in \$5 steps, up to ${formatCents(widget.cashOutMaxCents)}.', context: context);
      return;
    }
    setState(() => _cashOut = cents);
  }

  Widget _giftCardView(BuildContext context) => _form([
        TextField(
          key: const Key('giftcard-code'),
          controller: _reference,
          autofocus: true,
          textInputAction: TextInputAction.done,
          decoration: InputDecoration(
            labelText: 'Gift card or store credit code',
            helperText: 'Scan the card or type the code from the slip',
            errorText: _giftError,
          ),
          onSubmitted: (_) => _giftCard(),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          key: const Key('giftcard-use'),
          onPressed: _busy ? null : _giftCard,
          icon: const Icon(Icons.card_giftcard),
          label: Text(_busy ? 'Checking…' : 'Check balance and use it'),
        ),
        const SizedBox(height: 8),
        const Text('The balance is kept on the server, so this needs the internet. '
            'If the card covers less than the bill, take the rest another way.'),
      ]);

  Widget _accountView(BuildContext context) {
    _owed ??= widget.owed?.call().catchError((Object _) => null);
    final name = widget.payLaterName ?? '';
    return _form([
      FutureBuilder<int?>(
        future: _owed,
        builder: (context, snap) => Text(
          snap.connectionState != ConnectionState.done
              ? 'Checking what $name owes…'
              : snap.data == null
                  ? 'Could not check what $name already owes (not connected).'
                  : snap.data! <= 0
                      ? '$name owes nothing now.'
                      : '$name already owes ${formatCents(snap.data!)}.',
          key: const Key('account-owed'),
        ),
      ),
      const SizedBox(height: 12),
      FilledButton.icon(
        key: const Key('account-confirm'),
        onPressed: _busy || _plan.remainingCents <= 0 ? null : () => _other(Tender.account),
        icon: const Icon(Icons.schedule),
        label: Text('Put ${formatCents(_plan.remainingCents)} on $name\'s account'),
      ),
      const SizedBox(height: 8),
      const Text('They pay it off later at any till: ⋮, Pay later account. The owner site lists who owes what.'),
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
      final h = ((c.maxHeight - 10 * (rows - 1)) / rows).clamp(32.0, 96.0);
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
              child: Stack(fit: StackFit.expand, children: [
                Center(
                    child: FittedBox(
                        child: Text(denominationLabel(v), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)))),
                // How many of this note or coin were given, in the corner.
                if (_taps.contains(v))
                  Positioned(
                    top: 3,
                    right: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(color: scheme.primary, borderRadius: BorderRadius.circular(10)),
                      child: Text('× ${_taps.where((t) => t == v).length}',
                          key: Key('tender-count-$v'),
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: scheme.onPrimary)),
                    ),
                  ),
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
    final hasCash = sale.payments.any((p) => p.tender == Tender.cash && !p.cashOut);
    final cashOut = sale.cashOutCents;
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
        ] else if (cashOut <= 0)
          Text('Paid ${formatCents(sale.paidCents)}',
              key: const Key('paid-final'), textAlign: TextAlign.center,
              style: t.displaySmall?.copyWith(color: green, fontWeight: FontWeight.w800)),
        if (cashOut > 0) ...[
          Text('Cash out to give', textAlign: TextAlign.center, style: t.titleMedium),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(formatCents(cashOut),
                key: const Key('cashout-final'),
                textAlign: TextAlign.center,
                style: t.displayMedium?.copyWith(color: green, fontWeight: FontWeight.w800)),
          ),
          Text('Give: ${changeBreakdown(cashOut)}', textAlign: TextAlign.center, style: t.bodyLarge),
        ],
        const SizedBox(height: 16),
        Wrap(alignment: WrapAlignment.center, spacing: 8, runSpacing: 8, children: [
          for (final p in sale.payments)
            Chip(
              avatar: Icon(switch (p.tender) {
                Tender.cash => Icons.payments_outlined,
                Tender.card => Icons.credit_card,
                Tender.transfer => Icons.account_balance_outlined,
                Tender.giftcard => Icons.card_giftcard,
                Tender.account => Icons.schedule,
                _ => Icons.delivery_dining_outlined,
              }, size: 18),
              label: Text('${p.label} ${formatCents(p.cashOut ? -p.amountCents : p.amountCents)}'),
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
        if (_receiptUrl != null) ...[
          const SizedBox(height: 8),
          Center(
            child: TextButton.icon(
              key: const Key('receipt-qr'),
              onPressed: () {
                _stayHere();
                showDialog<void>(
                  context: context,
                  builder: (c) => AlertDialog(
                    title: const Text('Receipt on the customer\'s phone'),
                    content: SizedBox(width: 260, height: 260, child: QrView(_receiptUrl!)),
                    actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Done'))],
                  ),
                );
              },
              icon: const Icon(Icons.qr_code_2),
              label: const Text('Show receipt QR code'),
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
