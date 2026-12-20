import 'package:material_ui/material_ui.dart';

import '../core/money.dart';
import '../domain/sale.dart';
import '../domain/settlement.dart';
import '../domain/shift.dart';
import '../hardware/hardware.dart';
import '../receipt/settlement_report.dart';
import '../services.dart';
import 'cash_count_editor.dart';
import 'checkout_dialogs.dart';
import 'theme.dart';
import 'problems.dart';

/// End of the trading day for this till: count the drawer, enter the card
/// machine's settlement total, and see both against what QuickPOS took.
class SettlementScreen extends StatefulWidget {
  const SettlementScreen({super.key, required this.services, this.staffName});
  final RegisterServices services;
  final String? staffName;

  @override
  State<SettlementScreen> createState() => _SettlementScreenState();
}

class _SettlementScreenState extends State<SettlementScreen> {
  RegisterServices get s => widget.services;
  late final DateTime _now = s.clock();
  late final DateTime _from = DateTime(_now.year, _now.month, _now.day);
  late final DateTime _to = _from.add(const Duration(days: 1));
  ShiftTotals? _totals;
  int _floats = 0;
  int _done = 0;
  CashCount _counted = const CashCount();

  /// Type the cash total (the default), or count notes and coins.
  bool _countCoins = false;
  final _cash = TextEditingController();
  final _card = TextEditingController();
  final _note = TextEditingController();
  ReceiptDocument? _report;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _cash.dispose();
    _card.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final t = await s.sales.totalsBetween(_from, _to);
    final shifts = await s.shifts?.openedBetween(_from, _to) ?? const <Shift>[];
    final done = await s.settlements.forDay(Settlement.dayKey(_from));
    if (mounted) {
      setState(() {
        _totals = t;
        _floats = shifts.fold(0, (a, sh) => a + sh.floatCents);
        _done = done.length;
      });
    }
  }

  Settlement get _settlement => Settlement(
        id: s.newId(),
        registerId: s.registerId,
        tradingDay: Settlement.dayKey(_from),
        from: _from,
        to: _to,
        totals: _totals!,
        floatCents: _floats,
        counted: _countCoins ? _counted : _typedCash,
        cardTerminalCents: parseDollars(_card.text),
        staffName: widget.staffName,
        note: _note.text.trim().isEmpty ? null : _note.text.trim(),
        createdAt: s.clock(),
      );

  /// A typed cash total, kept as that many 1c "coins" so it adds up the
  /// same way as a count.
  CashCount get _typedCash {
    final c = parseDollars(_cash.text.trim());
    return c == null || c <= 0 ? const CashCount() : CashCount({1: c});
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    final st = _settlement;
    try {
      await s.settlements.save(st);
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        tellCashier('End of day could not be saved on this till ($e). Nothing was lost; try again.', context: context);
      }
      return;
    }
    s.sync?.nudge();
    final report = SettlementReportBuilder(s.store, width: s.networkPrinter?.settings.columns ?? 42).build(st);
    if (!await s.hardware.tryPrint(report) && mounted) {
      tellCashier('$printerProblem The report is shown on screen.', context: context);
    }
    if (mounted) {
      setState(() {
        _report = report;
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final totals = _totals;
    return Scaffold(
      appBar: AppBar(title: Text('End of day ${Settlement.dayKey(_from)}')),
      body: totals == null
          ? const Center(child: CircularProgressIndicator())
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 600),
                child: _report != null ? _reportView() : _form(context, t, totals),
              ),
            ),
    );
  }

  Widget _expected(TextTheme t, String label, int cents, IconData icon, String key) => Card.filled(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(icon, size: 18),
              const SizedBox(width: 6),
              Flexible(child: Text(label, style: t.labelLarge)),
            ]),
            const SizedBox(height: 4),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(formatCents(cents), key: Key(key), style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
            ),
          ]),
        ),
      );

  Widget _reportView() => ListView(padding: const EdgeInsets.all(16), children: [
        Text('Day settled and sent to the owner page.', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
        Card.outlined(
            child: Padding(
                padding: const EdgeInsets.all(12),
                child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.topLeft,
                    child: ReceiptView(_report!, textKey: const Key('settle-report'))))),
        const SizedBox(height: 12),
        FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
      ]);

  Widget _form(BuildContext context, TextTheme t, ShiftTotals totals) {
    final st = _settlement;
    Widget row(String l, int cents, {Key? key, Color? color, bool bold = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            Expanded(child: Text(l, style: bold ? t.titleSmall : null)),
            Text(formatCents(cents), key: key, style: (bold ? t.titleSmall : t.bodyMedium)?.copyWith(color: color)),
          ]),
        );
    Color varColor(int v) => v == 0 ? profitColor : lossColor;
    String varLabel(int v) => v == 0 ? 'Balanced' : v > 0 ? 'Over' : 'Short';
    return ListView(padding: const EdgeInsets.all(16), children: [
      if (_done > 0)
        Card.filled(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Text('This till was already settled $_done time${_done == 1 ? '' : 's'} today. '
                'Settling again saves a new report with the totals so far.'),
          ),
        ),
      // What should be there, at a glance, before anything is counted.
      Row(children: [
        Expanded(child: _expected(t, 'Cash drawer expected', st.expectedCashCents, Icons.point_of_sale, 'settle-cash-expected')),
        const SizedBox(width: 12),
        Expanded(child: _expected(t, 'Card expected', st.cardSystemCents, Icons.credit_card, 'settle-card-expected')),
      ]),
      const SizedBox(height: 16),
      Text('Takings today', style: t.titleMedium),
      row('Sales (${totals.saleCount})', totals.salesCents),
      if (totals.refundCount > 0) row('Refunds (${totals.refundCount})', -totals.refundCents),
      const Divider(),
      for (final tender in Tender.values)
        if (st.tender(tender.name) != 0) row(tender.label, st.tender(tender.name), key: Key('settle-${tender.name}')),
      const SizedBox(height: 16),
      Text('Cash drawer', style: t.titleMedium),
      row('Opening floats', _floats),
      row('Cash taken', st.cashTakenCents),
      row('Expected in drawer', st.expectedCashCents, key: const Key('settle-expected'), bold: true),
      const SizedBox(height: 8),
      SegmentedButton<bool>(
        segments: const [
          ButtonSegment(value: false, label: Text('Type the amount', key: Key('settle-cash-mode-type'))),
          ButtonSegment(value: true, label: Text('Count notes and coins', key: Key('settle-cash-mode-count'))),
        ],
        selected: {_countCoins},
        onSelectionChanged: (v) => setState(() => _countCoins = v.first),
      ),
      const SizedBox(height: 8),
      if (_countCoins)
        SizedBox(height: 360, child: CashCountEditor(onChanged: (c) => setState(() => _counted = c)))
      else
        TextField(
          key: const Key('settle-cash'),
          controller: _cash,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Cash settled (counted in the drawer)', prefixText: r'$'),
          onChanged: (_) => setState(() {}),
        ),
      row('Counted', st.counted.totalCents, bold: true),
      row(varLabel(st.cashVarianceCents), st.cashVarianceCents,
          key: const Key('settle-cash-variance'), color: varColor(st.cashVarianceCents), bold: true),
      const SizedBox(height: 16),
      Text('Card machine', style: t.titleMedium),
      row('Card expected (QuickPOS)', st.cardSystemCents),
      const SizedBox(height: 8),
      TextField(
        key: const Key('settle-card'),
        controller: _card,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: const InputDecoration(
            labelText: 'Card settled (total on the card machine slip)', prefixText: r'$'),
        onChanged: (_) => setState(() {}),
      ),
      if (st.cardVarianceCents != null)
        row(st.cardVarianceCents == 0 ? 'Matches' : st.cardVarianceCents! > 0 ? 'Over' : 'Short', st.cardVarianceCents!,
            key: const Key('settle-card-variance'), color: varColor(st.cardVarianceCents!), bold: true),
      if (totals.manualCardCount > 0)
        Text('${totals.manualCardCount} card payment(s) were confirmed by hand. Check them against the machine slips.',
            style: t.bodySmall?.copyWith(color: lowStockColor)),
      if (st.deliveryCents != 0) ...[
        const SizedBox(height: 16),
        Text('Delivery apps', style: t.titleMedium),
        Text('Paid to your bank by the platform, not in the drawer or card machine.', style: t.bodySmall),
        if (st.tender('ubereats') != 0) row('Uber Eats', st.tender('ubereats')),
        if (st.tender('doordash') != 0) row('DoorDash', st.tender('doordash')),
      ],
      if (st.tender('transfer') != 0) ...[
        const SizedBox(height: 16),
        Text('Bank transfers', style: t.titleMedium),
        row('Check these arrived in the bank', st.tender('transfer')),
      ],
      const SizedBox(height: 16),
      TextField(
          key: const Key('settle-note'),
          controller: _note,
          decoration: const InputDecoration(labelText: 'Note (optional)', hintText: r'e.g. $5 short, coin roll miscounted')),
      const SizedBox(height: 16),
      FilledButton(
          key: const Key('settle-save'),
          onPressed: _busy ? null : _save,
          child: const Text('Save and print end-of-day report')),
    ]);
  }
}
