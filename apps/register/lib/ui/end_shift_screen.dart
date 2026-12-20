import 'package:material_ui/material_ui.dart';

import '../core/money.dart';
import '../domain/sale.dart';
import '../domain/shift.dart';
import '../hardware/hardware.dart';
import '../receipt/shift_report.dart';
import 'cash_count_editor.dart';
import 'problems.dart';
import 'theme.dart';

/// Clock out. The drawer is counted blind first, so the expected figure
/// cannot steer the count. Then expected vs counted, over or short, a note,
/// and the shift report.
class EndShiftScreen extends StatefulWidget {
  const EndShiftScreen({
    super.key,
    required this.shift,
    required this.totals,
    required this.onClose,
    required this.onCancel,
    required this.onDone,
  });

  final Shift shift;
  final Future<ShiftTotals> Function() totals;

  /// Saves the closed shift and prints the report, which it returns.
  final Future<ReceiptDocument> Function(CashCount counted, int expectedCents, String? note) onClose;
  final VoidCallback onCancel;
  final VoidCallback onDone;

  @override
  State<EndShiftScreen> createState() => _EndShiftScreenState();
}

enum _Step { count, review, done }

class _EndShiftScreenState extends State<EndShiftScreen> {
  var _step = _Step.count;
  CashCount _counted = const CashCount();
  ShiftTotals? _totals;
  ReceiptDocument? _report;
  final _note = TextEditingController();
  bool _busy = false;
  String? _error;

  int get _expected => widget.shift.floatCents + (_totals?.cashCents ?? 0);

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _review() async {
    setState(() => _busy = true);
    final ShiftTotals t;
    try {
      t = await widget.totals();
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        tellCashier('Could not add up this shift ($e). Try again.', context: context);
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _totals = t;
      _busy = false;
      _step = _Step.review;
    });
  }

  Future<void> _close() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final note = _note.text.trim();
      final report = await widget.onClose(_counted, _expected, note.isEmpty ? null : note);
      if (mounted) {
        setState(() {
          _report = report;
          _step = _Step.done;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not close the shift: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = switch (_step) {
      _Step.count => 'End shift: count the drawer',
      _Step.review => 'End shift: check',
      _Step.done => 'Shift closed',
    };
    return PopScope(
      canPop: false,
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          leading: _step == _Step.done
              ? null
              : IconButton(
                  tooltip: 'Back',
                  icon: const Icon(Icons.arrow_back),
                  onPressed: _busy
                      ? null
                      : () => _step == _Step.review ? setState(() => _step = _Step.count) : widget.onCancel(),
                ),
          title: Text(title),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: switch (_step) {
                  _Step.count => _countView(context),
                  _Step.review => _reviewView(context),
                  _Step.done => _doneView(context),
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _countView(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('${widget.shift.staffName}, count every note and coin in the drawer.',
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Expanded(
          child: CashCountEditor(initial: _counted, onChanged: (c) => setState(() => _counted = c)),
        ),
        FilledButton(
          key: const Key('count-done'),
          onPressed: _busy ? null : _review,
          child: const Text('Done counting'),
        ),
      ]);

  Widget _reviewView(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final totals = _totals!;
    final variance = _counted.totalCents - _expected;
    final color = variance == 0 ? profitColor : lossColor;
    Widget row(String l, String r, {TextStyle? style, Key? key}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            Expanded(child: Text(l, style: style ?? t.bodyLarge)),
            Text(r, key: key, style: style ?? t.bodyLarge),
          ]),
        );
    return ListView(children: [
      row('Sales', '${totals.saleCount}  ·  ${formatCents(totals.salesCents)}'),
      if (totals.refundCount > 0) row('Refunds (${totals.refundCount})', formatCents(-totals.refundCents)),
      for (final t in Tender.values)
        if ((totals.byTender[t.name] ?? 0) != 0)
          row('  ${t.label}', formatCents(totals.byTender[t.name]!)),
      if (totals.manualCardCount > 0)
        row('  Card confirmed by staff', '${totals.manualCardCount}', style: TextStyle(color: lossColor)),
      const Divider(),
      row('Opening float', formatCents(widget.shift.floatCents)),
      row('Cash from sales', formatCents(totals.cashCents)),
      row('Expected in drawer', formatCents(_expected), style: t.titleMedium, key: const Key('expected')),
      row('Counted', formatCents(_counted.totalCents), style: t.titleMedium),
      const Divider(),
      row(varianceLabel(variance), formatCents(variance.abs()),
          style: t.headlineSmall?.copyWith(color: color), key: const Key('variance')),
      const SizedBox(height: 12),
      TextField(
        key: const Key('shift-note'),
        controller: _note,
        maxLines: 2,
        decoration: InputDecoration(
          labelText: variance == 0 ? 'Note (optional)' : 'Why is the drawer ${varianceLabel(variance).toLowerCase()}?',
        ),
      ),
      if (_error != null) Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(_error!, style: t.bodyMedium?.copyWith(color: lossColor)),
      ),
      const SizedBox(height: 16),
      Row(children: [
        Expanded(
          child: OutlinedButton(
            onPressed: _busy ? null : () => setState(() => _step = _Step.count),
            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
            child: const Text('Recount'),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          flex: 2,
          child: FilledButton(
            key: const Key('close-shift'),
            onPressed: _busy ? null : _close,
            child: const Text('Close shift'),
          ),
        ),
      ]),
    ]);
  }

  Widget _doneView(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(
          child: Card.outlined(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.topLeft,
                child: Text(_report!.lines.join('\n'),
                    key: const Key('shift-report'),
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 13, height: 1.3)),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        FilledButton(key: const Key('shift-done'), onPressed: widget.onDone, child: const Text('Done')),
      ]);
}
