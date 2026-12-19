import 'package:flutter/foundation.dart';

import '../core/money.dart';
import 'member.dart';
import 'offer.dart';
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
    int? autoPriceCents,
    this.priceNote,
    this.product,
    this.ageRestricted = false,
  }) : autoPriceCents = autoPriceCents ?? unitPriceCents;

  factory BasketLine.fromProduct(String lineId, Product p, [PriceChoice? price]) => BasketLine(
        lineId: lineId,
        productId: p.id,
        name: p.name,
        shelfPriceCents: p.priceCents,
        costCents: p.costCents,
        gstFree: p.gstFree,
        unitPriceCents: price?.priceCents ?? p.priceCents,
        priceNote: price?.note,
        product: p,
        ageRestricted: p.ageRestricted,
      );

  /// Saved with a parked sale.
  Map<String, Object?> toJson() => {
        'lineId': lineId,
        'productId': productId,
        'name': name,
        'shelfPriceCents': shelfPriceCents,
        'costCents': costCents,
        'gstFree': gstFree,
        'unitPriceCents': unitPriceCents,
        'autoPriceCents': autoPriceCents,
        'priceNote': priceNote,
        'quantity': quantity,
        'ageRestricted': ageRestricted,
      };

  factory BasketLine.fromJson(Map<String, dynamic> j) => BasketLine(
        lineId: j['lineId'] as String,
        productId: j['productId'] as String,
        name: j['name'] as String,
        shelfPriceCents: j['shelfPriceCents'] as int,
        costCents: j['costCents'] as int,
        gstFree: j['gstFree'] as bool,
        unitPriceCents: j['unitPriceCents'] as int,
        autoPriceCents: j['autoPriceCents'] as int?,
        priceNote: j['priceNote'] as String?,
        quantity: j['quantity'] as int,
        ageRestricted: j['ageRestricted'] as bool? ?? false,
      );

  final String lineId;
  final String productId;
  final String name;
  final int shelfPriceCents;
  final int costCents;
  final bool gstFree;
  int unitPriceCents;
  int quantity;

  /// The price the till chose: shelf, member price or an offer.
  int autoPriceCents;

  /// Why the price differs from the shelf: "Member price", an offer label.
  String? priceNote;

  /// The product, to re-price when a member is added. Null after recall.
  final Product? product;
  final bool ageRestricted;

  /// Changed by hand at the till.
  bool get priceOverridden => unitPriceCents != autoPriceCents;

  /// Saving against the shelf price, for the receipt.
  int get savingCents => (shelfPriceCents - unitPriceCents) * quantity;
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
  Basket({String Function()? newId, Pricer? pricer, DateTime Function()? clock})
      : _newId = newId ?? _counterId,
        pricer = pricer ?? Pricer(),
        _clock = clock ?? DateTime.now;

  static int _counter = 0;
  static String _counterId() => 'line-${++_counter}';

  final String Function() _newId;
  final DateTime Function() _clock;
  final List<BasketLine> _lines = [];

  /// Offers in force; replaced when they sync.
  Pricer pricer;

  /// The member on this sale, if any: member prices and member offers.
  Member? get member => _member;
  Member? _member;

  /// The cashier confirmed the customer is 18 or over (alcohol, tobacco).
  bool ageVerified = false;

  bool get needsAgeCheck => !ageVerified && _lines.any((l) => l.ageRestricted);

  PriceChoice _priceOf(Product p) => pricer.priceFor(p, member: _member != null, at: _clock());

  /// Adds or removes the member and re-prices lines not changed by hand.
  void setMember(Member? m) {
    _member = m;
    reprice();
  }

  /// Re-prices lines from their product (after a member or offers change).
  void reprice() {
    for (final l in _lines) {
      final p = l.product;
      if (p == null || l.priceOverridden) continue;
      final c = _priceOf(p);
      l.unitPriceCents = c.priceCents;
      l.autoPriceCents = c.priceCents;
      l.priceNote = c.note;
    }
    notifyListeners();
  }

  /// Puts a parked sale back.
  void restore(List<BasketLine> lines, {Member? member, bool ageVerified = false}) {
    _lines
      ..clear()
      ..addAll(lines);
    _member = member;
    this.ageVerified = ageVerified;
    notifyListeners();
  }

  /// Saving against shelf prices on this sale.
  int get savingCents => _lines.fold(0, (s, l) => s + (l.savingCents > 0 ? l.savingCents : 0));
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
    final line = BasketLine.fromProduct(_newId(), p, _priceOf(p));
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
    _member = null;
    ageVerified = false;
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
