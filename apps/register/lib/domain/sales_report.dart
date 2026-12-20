import '../core/money.dart';
import 'sale.dart';

/// One row of a breakdown: a name, how many, and how much.
class ReportRow {
  ReportRow(this.name);
  final String name;
  int count = 0;
  int cents = 0;
}

/// The till's sales report for a span of days, worked out from the bills
/// saved on this till.
class SalesReport {
  SalesReport._();

  int bills = 0;
  int salesCents = 0;
  int refunds = 0;
  int refundCents = 0;
  int gstCents = 0;
  int costCents = 0;
  int exGstCents = 0;
  int discountCents = 0;
  int roundingCents = 0;
  int items = 0;

  /// Put on pay later accounts, and paid off.
  int payLaterCents = 0;
  int paidOffCents = 0;

  final byTender = <String, ReportRow>{};
  final byCategory = <String, ReportRow>{};
  final byProduct = <String, ReportRow>{};
  final byStaff = <String, ReportRow>{};

  /// Sales by local hour of the day (0-23).
  final byHour = List<int>.filled(24, 0);

  int get netCents => salesCents - refundCents;
  int get profitCents => exGstCents - costCents;
  int get averageCents => bills == 0 ? 0 : roundDiv(salesCents, bills);

  /// Best sellers by amount, at most [n].
  List<ReportRow> topProducts([int n = 10]) =>
      (byProduct.values.toList()..sort((a, b) => b.cents.compareTo(a.cents))).take(n).toList();

  static List<ReportRow> sorted(Map<String, ReportRow> m) =>
      m.values.toList()..sort((a, b) => b.cents.compareTo(a.cents));

  /// [categoryOf] gives a product's category (null: Uncategorised).
  factory SalesReport.of(Iterable<CompletedSale> sales, {String? Function(String productId)? categoryOf}) {
    final r = SalesReport._();
    ReportRow row(Map<String, ReportRow> m, String k) => m[k] ??= ReportRow(k);
    for (final s in sales) {
      for (final p in s.payments) {
        if (p.tender == Tender.account) {
          if (p.amountCents > 0) r.payLaterCents += p.amountCents;
          if (p.amountCents < 0 && s.isAccountPayment) r.paidOffCents -= p.amountCents;
        }
        final t = row(r.byTender, p.label);
        t.count++;
        t.cents += p.amountCents;
      }
      if (s.isAccountPayment) continue;
      r.gstCents += s.gstCents;
      r.roundingCents += s.roundingCents;
      if (s.isRefund) {
        r.refunds++;
        r.refundCents -= s.totalCents;
      } else {
        r.bills++;
        r.salesCents += s.totalCents;
        r.discountCents += s.discountCents;
        r.byHour[s.createdAt.toLocal().hour] += s.totalCents;
        final who = row(r.byStaff, s.staffName ?? 'Not recorded');
        who.count++;
        who.cents += s.totalCents;
      }
      for (final l in s.lines) {
        final total = l.totalCents;
        r.costCents += l.costCents * l.quantity;
        r.exGstCents += exGst(total, gstFree: l.gstFree);
        if (!s.isRefund) r.items += l.weightGrams != null ? 1 : l.quantity;
        final c = row(r.byCategory, categoryOf?.call(l.productId) ?? 'Uncategorised');
        c.count += l.quantity;
        c.cents += total;
        final p = row(r.byProduct, l.name);
        p.count += l.quantity;
        p.cents += total;
      }
    }
    return r;
  }

  /// The report as receipt lines, [width] characters wide.
  List<String> printLines({required String title, required String span, int width = 42}) {
    final out = <String>[];
    void lr(String l, String rgt) {
      final space = width - rgt.length;
      out.add((l.length > space - 1 ? l.substring(0, space - 1) : l).padRight(space) + rgt);
    }

    void section(String name, Iterable<ReportRow> rows) {
      out
        ..add('')
        ..add(name.toUpperCase());
      for (final x in rows) {
        lr('${x.name} (${x.count})', formatCents(x.cents));
      }
    }

    out
      ..add(title)
      ..add(span)
      ..add('-' * width);
    lr('Bills', '$bills');
    lr('Sales', formatCents(salesCents));
    lr('Refunds ($refunds)', formatCents(-refundCents));
    lr('Net', formatCents(netCents));
    lr('GST included', formatCents(gstCents));
    if (discountCents > 0) lr('Bill discounts', formatCents(-discountCents));
    lr('Average bill', formatCents(averageCents));
    lr('Profit (ex GST)', formatCents(profitCents));
    if (payLaterCents > 0 || paidOffCents > 0) {
      lr('Put on pay later', formatCents(payLaterCents));
      lr('Pay later paid off', formatCents(paidOffCents));
    }
    section('Payments', sorted(byTender));
    section('Categories', sorted(byCategory));
    section('Top products', topProducts());
    section('Staff', sorted(byStaff));
    return out;
  }
}
