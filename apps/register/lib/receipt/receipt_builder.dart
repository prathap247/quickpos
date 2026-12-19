import '../core/money.dart';
import '../domain/sale.dart';
import '../domain/scale_barcode.dart';
import '../domain/store.dart';
import '../hardware/hardware.dart';

/// Lays a sale out as fixed-width text for a receipt printer.
/// 42 columns suits 80 mm paper; use 32 for 58 mm.
class ReceiptBuilder {
  const ReceiptBuilder(this.store, {this.width = 42});
  final StoreInfo store;
  final int width;

  /// [originalNumber]: for a refund, the receipt number of the sale the
  /// goods came from.
  ReceiptDocument build(CompletedSale sale, {int? originalNumber, bool copy = false}) {
    final out = <String>[];
    void center(String s) {
      final pad = ((width - s.length) / 2).floor().clamp(0, width);
      out.add('${' ' * pad}$s');
    }

    void lr(String left, String right) {
      final space = width - right.length;
      final l = left.length > space - 1 ? left.substring(0, space - 1) : left;
      out.add(l.padRight(space) + right);
    }

    final rule = '-' * width;
    center(store.name);
    if (store.address != null) center(store.address!);
    if (store.phone != null) center('Ph ${store.phone}');
    center('ABN ${store.abn}');
    out.add('');
    if (copy) center('*** COPY ***');
    center(sale.isRefund ? 'REFUND / ADJUSTMENT NOTE' : 'TAX INVOICE');
    lr('${sale.isRefund ? 'Refund' : 'Sale'} ${sale.number.toString().padLeft(6, '0')}', _date(sale.createdAt));
    if (originalNumber != null) lr('For sale ${originalNumber.toString().padLeft(6, '0')}', '');
    out.add(rule);

    if (sale.memberName != null) lr('Member: ${sale.memberName}', '');
    for (final l in sale.lines) {
      final name = '${l.name}${l.gstFree ? ' *' : ''}';
      if (l.weightGrams != null) {
        out.add(name.length > width ? name.substring(0, width) : name);
        final was = l.unitPriceCents != l.shelfPriceCents ? ' (was ${formatCents(l.shelfPriceCents)})' : '';
        lr('  ${l.quantity < 0 ? '-' : ''}${formatKg(l.weightGrams!)}$was', formatCents(l.totalCents));
      } else if (l.quantity == 1 && l.unitPriceCents == l.shelfPriceCents) {
        lr(name, formatCents(l.totalCents));
      } else {
        out.add(name.length > width ? name.substring(0, width) : name);
        final was = l.unitPriceCents != l.shelfPriceCents
            ? ' (was ${formatCents(l.shelfPriceCents)})'
            : '';
        lr('  ${l.quantity} x ${formatCents(l.unitPriceCents)}$was', formatCents(l.totalCents));
      }
      if (l.priceNote != null) out.add('  ${l.priceNote}');
    }

    out.add(rule);
    final items = sale.lines.fold(0, (s, l) => s + l.quantity.abs());
    lr('$items item${items == 1 ? '' : 's'}', '');
    lr(sale.isRefund ? 'REFUND TOTAL' : 'TOTAL', formatCents(sale.totalCents));
    if (sale.roundingCents != 0) lr('Cash rounding', formatCents(sale.roundingCents));
    for (final p in sale.payments) {
      final label = p.tender == Tender.card && p.cardLabel != null ? p.cardLabel! : p.tender.label;
      lr(label, formatCents(p.tenderedCents ?? p.amountCents));
      final ref = switch (p.tender) {
        Tender.card => p.reference == null ? null : 'Auth ${p.reference}',
        Tender.transfer => p.reference == null ? null : 'Ref ${p.reference}',
        Tender.ubereats || Tender.doordash => p.reference == null ? null : 'Order ${p.reference}',
        Tender.cash => null,
      };
      if (ref != null) out.add('  $ref');
      if (p.moto) out.add('  Phone order (card not present)');
      if (p.confirmedManually) out.add('  Approved on card machine, confirmed by staff');
    }
    if (sale.changeCents > 0) lr('Change', formatCents(sale.changeCents));
    out.add('');
    final allTaxable = sale.lines.every((l) => !l.gstFree);
    lr(allTaxable ? 'Total includes GST' : 'GST included', formatCents(sale.gstCents));
    if (sale.lines.any((l) => l.gstFree)) out.add('* GST-free item');
    final saved = sale.lines.fold(0, (s, l) {
      final d = (l.shelfPriceCents - l.unitPriceCents) * l.quantity;
      return l.priceNote != null && d > 0 ? s + d : s;
    });
    if (!sale.isRefund && saved > 0) lr('You saved', formatCents(saved));
    if (sale.ageVerified) out.add('Age checked (18+)');
    out.add('');
    center(store.footer);
    return ReceiptDocument(out, logoPng: store.logoPng);
  }

  static String date(DateTime t) => _date(t);

  static String _date(DateTime t) {
    final l = t.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(l.day)}/${two(l.month)}/${l.year} ${two(l.hour)}:${two(l.minute)}';
  }
}
