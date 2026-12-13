import 'package:material_ui/material_ui.dart';

import '../core/cash.dart';
import '../core/money.dart';
import '../domain/payment_plan.dart';
import '../domain/sale.dart';
import '../hardware/hardware.dart';
import 'card_payment_dialog.dart';

/// Saves the fully paid sale. Returns the saved sale and the printed receipt.
typedef CompletePayment = Future<(CompletedSale, ReceiptDocument)> Function(PaymentPlan plan);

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
  });
  final int totalCents;
  final CompletePayment onComplete;
  final PaymentTerminal terminal;
  final String Function() newId;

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

  @override
  void initState() {
    super.initState();
    _resetFields();
  }

  @override
  void dispose() {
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
      final (sale, receipt) = await widget.onComplete(_plan);
      if (mounted) {
        setState(() {
          _sale = sale;
          _receipt = receipt;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not save the sale: $e');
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
        Text(_error!, style: TextStyle(color: scheme.error)),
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

  Widget _cashView(BuildContext context, bool wide) {
    final t = Theme.of(context).textTheme;
    final due = _plan.cashDue;
    final change = due.changeFor(_tendered);
    final summary = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (due.roundingCents != 0) _figure(context, 'Cash rounding', formatCents(due.roundingCents)),
        _figure(context, 'Cash due', formatCents(due.dueCents), style: t.headlineMedium, key: const Key('cash-due')),
        _figure(context, 'Tendered', formatCents(_tendered), style: t.headlineSmall, key: const Key('tendered')),
        if (change != null && _tendered > 0)
          _figure(context, 'Change', formatCents(change),
              style: t.displaySmall?.copyWith(color: Theme.of(context).colorScheme.primary), key: const Key('change')),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton.tonal(
            key: const Key('exact-cash'),
            onPressed: _busy ? null : () => _cash(due.dueCents),
            child: Text('Exact cash ${formatCents(due.dueCents)}'),
          ),
          for (final q in quickTenders(due.dueCents).take(wide ? 3 : 2))
            OutlinedButton(
              key: Key('quick-$q'),
              onPressed: _busy ? null : () => _cash(q),
              child: Text(formatCents(q)),
            ),
        ]),
      ],
    );

    final partial = _tendered > 0 && change == null;
    final keypad = Column(children: [
      Expanded(child: _denominationGrid(noteDenominations.reversed.toList(), notes: true)),
      const SizedBox(height: 8),
      Expanded(child: _denominationGrid(coinDenominations.reversed.toList(), notes: false)),
      const SizedBox(height: 8),
      Row(children: [
        Expanded(
          child: OutlinedButton.icon(
            key: const Key('undo-tender'),
            onPressed: _taps.isEmpty || _busy ? null : () => setState(_taps.removeLast),
            icon: const Icon(Icons.undo),
            label: const Text('Undo'),
            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 2,
          child: FilledButton(
            key: const Key('complete-sale'),
            onPressed: _tendered == 0 || _busy ? null : () => _cash(_tendered),
            child: FittedBox(
              child: Text(_busy
                  ? 'Saving…'
                  : partial
                      ? 'Take ${formatCents(_tendered)} cash'
                      : 'Complete sale'),
            ),
          ),
        ),
      ]),
    ]);

    return wide
        ? Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SizedBox(width: 340, child: SingleChildScrollView(child: summary)),
            const SizedBox(width: 24),
            Expanded(child: keypad),
          ])
        : Column(children: [summary, const SizedBox(height: 12), Expanded(child: keypad)]);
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
          decoration: InputDecoration(labelText: '${platform.label} order number'),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 8),
        Text('${platform.label} pays the shop directly. This order is kept apart from the till and settled separately.'),
        const SizedBox(height: 12),
        FilledButton(
          key: const Key('delivery-confirm'),
          onPressed: _busy || _reference.text.trim().isEmpty ? null : () => _other(platform),
          child: Text('Close as ${platform.label} order ${formatCents(_plan.remainingCents)}'),
        ),
      ]);

  Widget _denominationGrid(List<int> values, {required bool notes}) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (context, c) {
      final cols = notes ? 5 : 6;
      final rows = (values.length / cols).ceil();
      final w = (c.maxWidth - 8 * (cols - 1)) / cols;
      final h = ((c.maxHeight - 8 * (rows - 1)) / rows).clamp(40.0, 120.0);
      return Wrap(spacing: 8, runSpacing: 8, children: [
        for (final v in values)
          SizedBox(
            width: w,
            height: h,
            child: FilledButton(
              key: Key('tender-$v'),
              onPressed: _busy ? null : () => setState(() => _taps.add(v)),
              style: FilledButton.styleFrom(
                backgroundColor: notes ? scheme.primaryContainer : scheme.secondaryContainer,
                foregroundColor: notes ? scheme.onPrimaryContainer : scheme.onSecondaryContainer,
                padding: EdgeInsets.zero,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(notes ? 8 : 40)),
              ),
              child: Text(denominationLabel(v), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
            ),
          ),
      ]);
    });
  }

  Widget _doneView(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final sale = _sale!;
    final receipt = Card.outlined(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: SingleChildScrollView(
          child: Text(_receipt!.lines.join('\n'),
              key: const Key('receipt-text'),
              style: const TextStyle(
                  fontFamily: 'monospace', fontFamilyFallback: ['Courier New', 'Courier'], fontSize: 13, height: 1.3)),
        ),
      ),
    );
    final hasCash = sale.payments.any((p) => p.tender == Tender.cash);
    final left = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hasCash) ...[
          Text('Change', textAlign: TextAlign.center, style: t.headlineSmall),
          Text(formatCents(sale.changeCents),
              key: const Key('change-final'),
              textAlign: TextAlign.center,
              style: t.displayLarge?.copyWith(color: Theme.of(context).colorScheme.primary)),
        ] else
          Text('Paid', key: const Key('paid-final'), textAlign: TextAlign.center, style: t.displayMedium),
        const SizedBox(height: 8),
        Text('Sale ${sale.number} saved. Receipt printed.', textAlign: TextAlign.center),
        const SizedBox(height: 24),
        FilledButton(
          key: const Key('next-customer'),
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(sale),
          child: const Text('Next customer'),
        ),
      ],
    );
    return LayoutBuilder(builder: (context, c) {
      final wide = c.maxWidth >= 800;
      return Padding(
        padding: const EdgeInsets.all(16),
        child: wide
            ? Row(children: [
                Expanded(child: left),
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
