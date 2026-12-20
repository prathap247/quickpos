import 'package:material_ui/material_ui.dart';

import '../core/money.dart';
import '../domain/sales_report.dart';
import '../hardware/hardware.dart';
import '../services.dart';
import 'problems.dart';
import 'sales_history_screen.dart' show BillDays;

/// Sales on this till for a day or a span of days: totals, payments,
/// categories, best sellers, hours and staff. Can be printed.
class SalesReportScreen extends StatefulWidget {
  const SalesReportScreen({super.key, required this.services});
  final RegisterServices services;

  @override
  State<SalesReportScreen> createState() => _SalesReportScreenState();
}

class _SalesReportScreenState extends State<SalesReportScreen> {
  var _days = BillDays.today;
  DateTimeRange? _picked;
  SalesReport? _report;
  String? _error;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  (DateTime, DateTime) get _span {
    final now = widget.services.clock();
    final today = DateTime(now.year, now.month, now.day);
    return switch (_days) {
      BillDays.today => (today, today.add(const Duration(days: 1))),
      BillDays.yesterday => (today.subtract(const Duration(days: 1)), today),
      BillDays.week => (today.subtract(const Duration(days: 6)), today.add(const Duration(days: 1))),
      BillDays.pick => (_picked?.start ?? today, (_picked?.end ?? today).add(const Duration(days: 1))),
    };
  }

  String get _spanLabel {
    final (from, to) = _span;
    String d(DateTime t) => '${t.day}/${t.month}/${t.year}';
    final last = to.subtract(const Duration(days: 1));
    return from == last ? d(from) : '${d(from)} to ${d(last)}';
  }

  Future<void> _load() async {
    final seq = ++_seq;
    final svc = widget.services;
    try {
      final (from, to) = _span;
      final sales = await svc.sales.between(from, to);
      final categories = <String, String?>{};
      for (final id in {for (final s in sales) for (final l in s.lines) l.productId}) {
        categories[id] = (await svc.products.byId(id))?.category;
      }
      if (!mounted || seq != _seq) return;
      setState(() {
        _report = SalesReport.of(sales, categoryOf: (id) => categories[id]);
        _error = null;
      });
    } catch (e) {
      if (mounted && seq == _seq) setState(() => _error = 'Could not read the bills ($e).');
    }
  }

  Future<void> _choose(BillDays d) async {
    if (d == BillDays.pick) {
      final now = widget.services.clock();
      final r = await showDateRangePicker(
          context: context, firstDate: now.subtract(const Duration(days: 730)), lastDate: now, initialDateRange: _picked);
      if (r == null) return;
      _picked = r;
    }
    setState(() {
      _days = d;
      _report = null;
    });
    _load();
  }

  Future<void> _print() async {
    final r = _report;
    if (r == null) return;
    final svc = widget.services;
    final lines = r.printLines(
        title: '${svc.store.name} sales report', span: _spanLabel, width: svc.networkPrinter?.settings.columns ?? 42);
    final ok = await svc.hardware.tryPrint(ReceiptDocument(lines));
    if (mounted) tellCashier(ok ? 'Report printed' : printerProblem, context: context, error: !ok);
  }

  @override
  Widget build(BuildContext context) {
    final r = _report;
    return Scaffold(
      appBar: AppBar(title: const Text('Sales report'), actions: [
        IconButton(key: const Key('report-print'), tooltip: 'Print', onPressed: r == null ? null : _print, icon: const Icon(Icons.print_outlined)),
      ]),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (final d in BillDays.values)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    key: Key('report-days-${d.name}'),
                    label: Text(d == BillDays.pick && _days == BillDays.pick ? _spanLabel : d.label),
                    selected: _days == d,
                    onSelected: (_) => _choose(d),
                  ),
                ),
            ]),
          ),
        ),
        Expanded(
          child: _error != null
              ? Center(child: Text(_error!))
              : r == null
                  ? const Center(child: CircularProgressIndicator())
                  : _body(context, r),
        ),
      ]),
    );
  }

  Widget _body(BuildContext context, SalesReport r) {
    final t = Theme.of(context).textTheme;
    Widget tile(String label, String value, {Key? key}) => SizedBox(
          width: 170,
          child: Card.outlined(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(value, key: key, style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
                Text(label, style: t.bodySmall),
              ]),
            ),
          ),
        );
    Widget section(String title, List<ReportRow> rows, {String unit = ''}) => Card.outlined(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(title, style: t.titleMedium),
              const SizedBox(height: 4),
              if (rows.isEmpty) const Text('Nothing yet'),
              for (final x in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(children: [
                    Expanded(child: Text(x.name, overflow: TextOverflow.ellipsis)),
                    Text('${x.count}$unit', style: t.bodySmall),
                    const SizedBox(width: 12),
                    SizedBox(width: 96, child: Text(formatCents(x.cents), textAlign: TextAlign.right)),
                  ]),
                ),
            ]),
          ),
        );
    final peak = r.byHour.fold(0, (a, b) => b > a ? b : a);
    return ListView(padding: const EdgeInsets.all(12), children: [
      Text('This till only · $_spanLabel', style: t.bodySmall),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: [
        tile('Sales', formatCents(r.salesCents), key: const Key('report-sales')),
        tile('Bills', '${r.bills}', key: const Key('report-bills')),
        tile('Average bill', formatCents(r.averageCents)),
        tile('Refunds (${r.refunds})', formatCents(r.refundCents), key: const Key('report-refunds')),
        tile('Net', formatCents(r.netCents), key: const Key('report-net')),
        tile('Profit ex GST', formatCents(r.profitCents), key: const Key('report-profit')),
        tile('GST included', formatCents(r.gstCents)),
        if (r.discountCents > 0) tile('Bill discounts', formatCents(r.discountCents), key: const Key('report-discounts')),
        if (r.payLaterCents > 0 || r.paidOffCents > 0) ...[
          tile('Put on pay later', formatCents(r.payLaterCents), key: const Key('report-paylater')),
          tile('Pay later paid off', formatCents(r.paidOffCents)),
        ],
      ]),
      const SizedBox(height: 8),
      section('Payments', SalesReport.sorted(r.byTender)),
      section('Categories', SalesReport.sorted(r.byCategory)),
      section('Best sellers', r.topProducts()),
      section('Staff', SalesReport.sorted(r.byStaff), unit: ' bills'),
      if (peak > 0)
        Card.outlined(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('By hour', style: t.titleMedium),
              for (var h = 0; h < 24; h++)
                if (r.byHour[h] > 0)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(children: [
                      SizedBox(width: 52, child: Text('${h.toString().padLeft(2, '0')}:00')),
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: FractionallySizedBox(
                            widthFactor: r.byHour[h] / peak,
                            child: Container(height: 14, color: Theme.of(context).colorScheme.primary),
                          ),
                        ),
                      ),
                      SizedBox(width: 96, child: Text(formatCents(r.byHour[h]), textAlign: TextAlign.right)),
                    ]),
                  ),
            ]),
          ),
        ),
    ]);
  }
}
