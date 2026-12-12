import 'package:flutter/foundation.dart';

import '../core/money.dart';
import 'product.dart';

/// One line in the basket. Cost, GST flag and shelf price are copied from
/// the product when the line is added, so a later price change in the
/// catalogue never alters a sale in progress or a finished sale.
class BasketLine {
  BasketLine({
    required this.lineId,
    required this.productId,
    required this.name,
    required this.shelfPriceCents,
    required this.costCents,
    required this.gstFree,
    required this.unitPriceCents,
    this.quantity = 1,
  });

  factory BasketLine.fromProduct(String lineId, Product p) => BasketLine(
        lineId: lineId,
        productId: p.id,
        name: p.name,
        shelfPriceCents: p.priceCents,
        costCents: p.costCents,
        gstFree: p.gstFree,
        unitPriceCents: p.priceCents,
      );

  final String lineId;
  final String productId;
  final String name;
  final int shelfPriceCents;
  final int costCents;
  final bool gstFree;
  int unitPriceCents;
  int quantity;

  bool get priceOverridden => unitPriceCents != shelfPriceCents;
  int get totalCents => unitPriceCents * quantity;
  int get totalCostCents => costCents * quantity;
  int get exGstTotalCents => exGst(totalCents, gstFree: gstFree);
  int get profitCents => exGstTotalCents - totalCostCents;
  int? get marginBp => marginBasisPoints(
      priceCents: unitPriceCents, costCents: costCents, gstFree: gstFree);
  bool get belowCost => isBelowCost(
      priceCents: unitPriceCents, costCents: costCents, gstFree: gstFree);
}

/// The sale being rung up on the register.
class Basket extends ChangeNotifier {
  Basket({String Function()? newId}) : _newId = newId ?? _counterId;

  static int _counter = 0;
  static String _counterId() => 'line-${++_counter}';

  final String Function() _newId;
  final List<BasketLine> _lines = [];

  List<BasketLine> get lines => List.unmodifiable(_lines);
  bool get isEmpty => _lines.isEmpty;
  int get itemCount => _lines.fold(0, (s, l) => s + l.quantity);

  /// Adds a product. Scanning the same product again adds one to the
  /// existing line, unless that line's price was edited by hand.
  BasketLine add(Product p) {
    for (final l in _lines) {
      if (l.productId == p.id && !l.priceOverridden) {
        l.quantity += 1;
        notifyListeners();
        return l;
      }
    }
    final line = BasketLine.fromProduct(_newId(), p);
    _lines.add(line);
    notifyListeners();
    return line;
  }

  void setQuantity(String lineId, int quantity) {
    if (quantity <= 0) return remove(lineId);
    _find(lineId).quantity = quantity;
    notifyListeners();
  }

  void setUnitPrice(String lineId, int priceCents) {
    if (priceCents < 0) throw ArgumentError.value(priceCents, 'priceCents');
    _find(lineId).unitPriceCents = priceCents;
    notifyListeners();
  }

  void remove(String lineId) {
    _lines.removeWhere((l) => l.lineId == lineId);
    notifyListeners();
  }

  void clear() {
    _lines.clear();
    notifyListeners();
  }

  BasketLine _find(String id) => _lines.firstWhere((l) => l.lineId == id);

  int get totalCents => _lines.fold(0, (s, l) => s + l.totalCents);

  /// GST is worked out once on the taxable total, not per line.
  int get gstCents => gstIncluded(
      _lines.where((l) => !l.gstFree).fold(0, (s, l) => s + l.totalCents));

  int get costCents => _lines.fold(0, (s, l) => s + l.totalCostCents);
  int get exGstTotalCents => totalCents - gstCents;
  int get profitCents => exGstTotalCents - costCents;
  int? get marginBp => exGstTotalCents <= 0
      ? null
      : roundDiv(profitCents * 10000, exGstTotalCents);

  /// What the customer hands over if paying the whole sale in cash.
  int get cashTotalCents => roundCash(totalCents);
}
