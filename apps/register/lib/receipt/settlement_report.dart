import '../core/money.dart';
import '../domain/sale.dart';
import '../domain/settlement.dart';
import '../domain/store.dart';
import '../hardware/hardware.dart';
import 'receipt_builder.dart';

/// End-of-day slip: takings by tender, drawer and card machine checks.
class SettlementReportBuilder {
  const SettlementReportBuilder(this.store, {this.width = 42});
  final StoreInfo store;
  final int width;

  ReceiptDocument build(Settlement s) {
    final out = <String>[];
    void center(String t) => out.add('${' ' * ((width - t.length) ~/ 2).clamp(0, width)}$t');
    void lr(String l, String r) {
      final space = width - r.length;
      out.add((l.length > space - 1 ? l.substring(0, space - 1) : l).padRight(space) + r);
    }

    String signed(int c) => c > 0 ? '+${formatCents(c)}' : formatCents(c);
    final rule = '-' * width;
    center(store.name);
    center('END OF DAY ${s.tradingDay}');
    lr('Printed', ReceiptBuilder.date(s.createdAt));
    if (s.staffName != null) lr('Settled by', s.staffName!);
    out.add(rule);
    lr('Sales (${s.totals.saleCount})', formatCents(s.totals.salesCents));
    if (s.totals.refundCount > 0) lr('Refunds (${s.totals.refundCount})', formatCents(-s.totals.refundCents));
    out.add(rule);
    for (final t in Tender.values) {
      final v = s.tender(t.name);
      if (v != 0) lr(t.label, formatCents(v));
    }
    out.add(rule);
    out.add('CASH DRAWER');
    lr('  Opening floats', formatCents(s.floatCents));
    lr('  Cash taken', formatCents(s.cashTakenCents));
    lr('  Expected', formatCents(s.expectedCashCents));
    lr('  Counted', formatCents(s.counted.totalCents));
    lr('  ${s.cashVarianceCents == 0 ? 'Balanced' : s.cashVarianceCents > 0 ? 'Over' : 'Short'}', signed(s.cashVarianceCents));
    out.add('CARD MACHINE');
    lr('  QuickPOS card total', formatCents(s.cardSystemCents));
    if (s.cardTerminalCents != null) {
      lr('  Machine settlement', formatCents(s.cardTerminalCents!));
      lr('  Difference', signed(s.cardVarianceCents!));
    }
    if (s.totals.manualCardCount > 0) out.add('  ${s.totals.manualCardCount} confirmed by hand: check slips');
    if (s.deliveryCents != 0) {
      out.add('DELIVERY (paid to bank by platform)');
      if (s.tender('ubereats') != 0) lr('  Uber Eats', formatCents(s.tender('ubereats')));
      if (s.tender('doordash') != 0) lr('  DoorDash', formatCents(s.tender('doordash')));
    }
    if (s.tender('transfer') != 0) lr('Bank transfers to check', formatCents(s.tender('transfer')));
    if (s.note != null) {
      out.add(rule);
      out.add('Note: ${s.note}');
    }
    return ReceiptDocument(out);
  }
}
