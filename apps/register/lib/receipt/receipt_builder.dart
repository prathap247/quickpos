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
    center(sale.isRefund ? 'REFUND / ADJUSTMENT NOTE' : sale.isAccountPayment ? 'RECEIPT' : 'TAX INVOICE');
    lr('${sale.isRefund ? 'Refund' : 'Bill'} ${sale.number.toString().padLeft(6, '0')}', _date(sale.createdAt));
    if (originalNumber != null) lr('For bill ${originalNumber.toString().padLeft(6, '0')}', '');
    out.add(rule);

    if (sale.memberName != null) {
      lr('Member: ${sale.memberName}', '');
      out.add(rule);
    }
    // Quantity has its own column on the left so it is easy to read:
    // QTY ITEM                  EACH    TOTAL
    final showEach = width >= 40;
    const qtyW = 4, totalW = 9, eachW = 8;
    final nameW = width - qtyW - totalW - (showEach ? eachW : 0);
    String fit(String s, int w) => s.length > w ? s.substring(0, w) : s.padRight(w);
    String row(String qty, String name, String each, String total) =>
        '${qty.padLeft(qtyW - 1)} ${fit(name, nameW)}${showEach ? each.padLeft(eachW) : ''}${total.padLeft(totalW)}';
    out.add(row('QTY', 'ITEM', 'EACH', 'TOTAL'));
    for (final l in sale.lines) {
      final name = '${l.name}${l.gstFree ? ' *' : ''}';
      final weighed = l.weightGrams != null;
      final qty = weighed ? (l.quantity < 0 ? '-1' : '1') : '${l.quantity}';
      final each = weighed ? '' : formatCents(l.unitPriceCents);
      out.add(row(qty, name, each, formatCents(l.totalCents)));
      final indent = ' ' * qtyW;
      // The rest of a long name wraps under the item column.
      for (var rest = name.length > nameW ? name.substring(nameW) : ''; rest.isNotEmpty;
          rest = rest.length > nameW ? rest.substring(nameW) : '') {
        out.add(indent + (rest.length > nameW ? rest.substring(0, nameW) : rest));
      }
      if (weighed) {
        out.add('$indent${formatKg(l.weightGrams!)} @ ${formatCents(l.unitPriceCents)}/kg');
      } else if (!showEach && l.quantity != 1) {
        out.add('$indent@ ${formatCents(l.unitPriceCents)} each');
      }
      if (l.unitPriceCents != l.shelfPriceCents && !weighed) out.add('${indent}was ${formatCents(l.shelfPriceCents)}');
      if (l.priceNote != null) out.add('$indent${l.priceNote}');
    }

    out.add(rule);
    final items = sale.lines.fold(0, (s, l) => s + l.quantity.abs());
    lr('$items item${items == 1 ? '' : 's'}', '');
    if (sale.discountCents > 0) lr('Bill discount (included)', formatCents(-sale.discountCents));
    if (sale.isAccountPayment) {
      out.add('PAY LATER ACCOUNT PAYMENT');
      if (sale.memberName != null) out.add(sale.memberName!);
    } else {
      lr(sale.isRefund ? 'REFUND TOTAL' : 'TOTAL', formatCents(sale.totalCents));
    }
    if (sale.roundingCents != 0) lr('Cash rounding', formatCents(sale.roundingCents));
    for (final p in sale.payments) {
      if (p.cashOut) {
        lr('Cash out', formatCents(-p.amountCents));
        continue;
      }
      lr(p.label, formatCents(p.tenderedCents ?? p.amountCents));
      final ref = switch (p.tender) {
        // Store credit given on a refund prints its whole code: it is the customer's proof.
        Tender.giftcard => p.reference == null
            ? null
            : sale.isRefund
                ? 'Store credit code ${p.reference}'
                : 'Card ${maskCode(p.reference!)}',
        Tender.card => p.reference == null ? null : 'Auth ${p.reference}',
        Tender.transfer => p.reference == null ? null : 'Ref ${p.reference}',
        Tender.ubereats || Tender.doordash => p.reference == null ? null : 'Order ${p.reference}',
        Tender.cash => null,
        Tender.account => sale.memberName == null ? null : 'Account: ${sale.memberName}',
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
    if (sale.note != null) {
      out.add('');
      out.add('Note: ${sale.note}');
    }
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

/// A gift card code with all but its last 4 characters hidden.
String maskCode(String code) => code.length <= 4 ? code : '****${code.substring(code.length - 4)}';
