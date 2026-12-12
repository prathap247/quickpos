import 'package:material_ui/material_ui.dart';

import '../core/cash.dart';
import '../core/money.dart';
import '../domain/sale.dart';
import '../hardware/hardware.dart';

/// Completes the sale once enough cash is tendered. Returns the saved sale
/// and the receipt that was printed.
typedef CompleteCash = Future<(CompletedSale, ReceiptDocument)> Function(int tenderedCents);

/// Cash payment: tap the notes and coins the customer hands over, or
/// Exact cash. Shows change due, then the receipt, then "Next customer".
class PaymentScreen extends StatefulWidget {
  const PaymentScreen({super.key, required this.totalCents, required this.onComplete});
  final int totalCents;
  final CompleteCash onComplete;

  @override
  State<PaymentScreen> createState() => _PaymentScreenState();
}

class _PaymentScreenState extends State<PaymentScreen> {
  late final CashDue _due = CashDue(widget.totalCents);
  final List<int> _taps = [];
  bool _busy = false;
  CompletedSale? _sale;
  ReceiptDocument? _receipt;
  String? _error;

  int get _tendered => _taps.fold(0, (s, c) => s + c);

  Future<void> _complete(int tendered) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final (sale, receipt) = await widget.onComplete(tendered);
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

  @override
  Widget build(BuildContext context) {
    final done = _sale != null;
    return PopScope(
      // Once the sale is saved the only way out is "Next customer".
      canPop: !done && !_busy,
      child: Scaffold(
        appBar: AppBar(
          title: Text(done ? 'Sale complete' : 'Cash payment'),
          automaticallyImplyLeading: !done,
        ),
        body: done ? _doneView(context) : _payView(context),
      ),
    );
  }

  Widget _payView(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final change = _due.changeFor(_tendered);
    final remaining = _due.dueCents - _tendered;
    final summary = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _figure(context, 'Total', formatCents(_due.totalCents)),
        if (_due.roundingCents != 0)
          _figure(context, 'Cash rounding', formatCents(_due.roundingCents)),
        _figure(context, 'Cash due', formatCents(_due.dueCents),
            style: t.headlineMedium, key: const Key('cash-due')),
        const Divider(height: 24),
        _figure(context, 'Tendered', formatCents(_tendered),
            style: t.headlineSmall, key: const Key('tendered')),
        if (change != null)
          _figure(context, 'Change', formatCents(change),
              style: t.displaySmall?.copyWith(color: Theme.of(context).colorScheme.primary),
              key: const Key('change'))
        else
          _figure(context, 'Still to pay', formatCents(remaining), style: t.headlineSmall),
        const SizedBox(height: 16),
        FilledButton.tonal(
          key: const Key('exact-cash'),
          onPressed: _busy ? null : () => _complete(_due.dueCents),
          child: Text('Exact cash ${formatCents(_due.dueCents)}'),
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final q in quickTenders(_due.dueCents).take(3))
            OutlinedButton(
              key: Key('quick-$q'),
              onPressed: _busy ? null : () => _complete(q),
              child: Text(formatCents(q)),
            ),
        ]),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ],
      ],
    );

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
          child: OutlinedButton(
            onPressed: _taps.isEmpty || _busy ? null : () => setState(_taps.clear),
            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
            child: const Text('Clear'),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 2,
          child: FilledButton(
            key: const Key('complete-sale'),
            onPressed: change == null || _busy ? null : () => _complete(_tendered),
            child: Text(_busy ? 'Saving…' : 'Complete sale'),
          ),
        ),
      ]),
    ]);

    return LayoutBuilder(builder: (context, c) {
      final wide = c.maxWidth >= 800;
      return Padding(
        padding: const EdgeInsets.all(16),
        child: wide
            ? Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                SizedBox(width: 340, child: SingleChildScrollView(child: summary)),
                const SizedBox(width: 24),
                Expanded(child: keypad),
              ])
            : Column(children: [
                summary,
                const SizedBox(height: 12),
                Expanded(child: keypad),
              ]),
      );
    });
  }

  Widget _denominationGrid(List<int> values, {required bool notes}) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (context, c) {
      final cols = notes ? 5 : 6;
      final rows = (values.length / cols).ceil();
      final w = (c.maxWidth - 8 * (cols - 1)) / cols;
      final h = ((c.maxHeight - 8 * (rows - 1)) / rows).clamp(48.0, 120.0);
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
              child: Text(v < 100 ? '${v}c' : '\$${v ~/ 100}',
                  style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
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
              style: const TextStyle(fontFamily: 'monospace', fontFamilyFallback: ['Courier New', 'Courier'], fontSize: 13, height: 1.3)),
        ),
      ),
    );
    final left = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Change', textAlign: TextAlign.center, style: t.headlineSmall),
        Text(formatCents(sale.changeCents),
            key: const Key('change-final'),
            textAlign: TextAlign.center,
            style: t.displayLarge?.copyWith(color: Theme.of(context).colorScheme.primary)),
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

  Widget _figure(BuildContext context, String label, String value, {TextStyle? style, Key? key}) =>
      Padding(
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
