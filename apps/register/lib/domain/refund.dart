import '../core/money.dart';
import 'sale.dart';

/// Goods coming back from one completed sale. Quantities are per line of
/// the original sale and can never exceed what was sold minus what has
/// already been returned.
class ReturnRequest {
  ReturnRequest(this.original, {Map<String, int> alreadyReturned = const {}})
      : _returned = alreadyReturned {
    if (original.isRefund) throw ArgumentError('cannot return goods from a refund');
  }

  final CompletedSale original;
  final Map<String, int> _returned;
  final Map<String, int> _qty = {};

  /// Gift cards can't be returned here: their money is on the card.
  int returnable(SaleLineRecord l) => l.giftCardCode != null ? 0 : l.quantity - (_returned[l.id] ?? 0);
  int quantityOf(SaleLineRecord l) => _qty[l.id] ?? 0;

  bool get anyReturnable => original.lines.any((l) => returnable(l) > 0);

  void set(SaleLineRecord l, int qty) {
    if (qty < 0 || qty > returnable(l)) throw RangeError.range(qty, 0, returnable(l), 'qty');
    if (qty == 0) {
      _qty.remove(l.id);
    } else {
      _qty[l.id] = qty;
    }
  }

  /// Everything still returnable.
  void all() {
    for (final l in original.lines) {
      if (returnable(l) > 0) _qty[l.id] = returnable(l);
    }
  }

  bool get isEmpty => _qty.isEmpty;
  Iterable<(SaleLineRecord, int)> get lines =>
      original.lines.where((l) => quantityOf(l) > 0).map((l) => (l, quantityOf(l)));

  /// Refund value at the prices the customer paid (positive cents).
  int get totalCents => lines.fold(0, (s, e) => s + e.$1.unitPriceCents * e.$2);
  int get gstCents => gstIncluded(lines.where((e) => !e.$1.gstFree).fold(0, (s, e) => s + e.$1.unitPriceCents * e.$2));
}
