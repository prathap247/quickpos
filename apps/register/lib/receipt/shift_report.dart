import '../core/cash.dart';
import '../core/money.dart';
import '../domain/sale.dart';
import '../domain/shift.dart';
import '../domain/store.dart';
import '../hardware/hardware.dart';
import 'receipt_builder.dart';

/// End-of-shift slip for the till: float, cash taken, expected vs counted.
class ShiftReportBuilder {
  const ShiftReportBuilder(this.store, {this.width = 42});
  final StoreInfo store;
  final int width;

  ReceiptDocument build(Shift shift, ShiftTotals totals) {
    final out = <String>[];
    void center(String s) => out.add('${' ' * ((width - s.length) ~/ 2).clamp(0, width)}$s');
    void lr(String l, String r) => out.add(l.padRight(width - r.length) + r);
    final rule = '-' * width;

    center(store.name);
    center('SHIFT REPORT');
    out.add(rule);
    lr('Staff', shift.staffName);
    lr('Opened', ReceiptBuilder.date(shift.openedAt));
    if (shift.closedAt != null) lr('Closed', ReceiptBuilder.date(shift.closedAt!));
    out.add(rule);
    lr('Sales', '${totals.saleCount}');
    lr('Sales total', formatCents(totals.salesCents));
    if (totals.refundCount > 0) lr('Refunds (${totals.refundCount})', formatCents(-totals.refundCents));
    for (final t in Tender.values) {
      final amount = totals.byTender[t.name];
      if (amount != null && amount != 0) lr('  ${t.label}', formatCents(amount));
    }
    if (totals.manualCardCount > 0) {
      lr('  Card confirmed by staff', '${totals.manualCardCount}');
    }
    out.add(rule);
    lr('Opening float', formatCents(shift.floatCents));
    lr('Cash from sales', formatCents(totals.cashCents));
    if (shift.expectedCents != null) lr('Expected in drawer', formatCents(shift.expectedCents!));
    if (shift.countedCents != null) lr('Counted', formatCents(shift.countedCents!));
    final v = shift.varianceCents;
    if (v != null) lr(varianceLabel(v), formatCents(v.abs()));
    if (shift.closing != null) {
      out.add(rule);
      for (final d in allDenominations.reversed) {
        final n = shift.closing!.of(d);
        if (n > 0) lr('  ${denominationLabel(d)} x $n', formatCents(d * n));
      }
    }
    if (shift.note != null && shift.note!.isNotEmpty) {
      out.add(rule);
      out.add('Note: ${shift.note}');
    }
    return ReceiptDocument(out);
  }
}

String varianceLabel(int v) => v == 0 ? 'Balanced' : (v > 0 ? 'Over' : 'Short');
