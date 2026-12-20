import 'package:flutter/foundation.dart';

import '../core/money.dart';
import 'member.dart';
import 'offer.dart';
import 'product.dart';
import 'sale.dart' show AgeCheck;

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
    this.notePrivate = false,
    this.product,
    this.ageRestricted = false,
    this.weightGrams,
    this.labelPriceCents,
    this.perKgCents,
    String? stockProductId,
    this.stockUnitsEach = 1,
    this.tracksStock = true,
    this.giftCardCode,
  })  : autoPriceCents = autoPriceCents ?? unitPriceCents,
        stockProductId = stockProductId ?? productId;

  factory BasketLine.fromProduct(String lineId, Product p, [PriceChoice? price]) => BasketLine(
        lineId: lineId,
        productId: p.id,
        name: p.name,
        shelfPriceCents: p.priceCents,
        costCents: p.costCents,
        gstFree: p.gstFree,
        unitPriceCents: price?.priceCents ?? p.priceCents,
        priceNote: price?.note,
        notePrivate: price?.private ?? false,
        product: p,
        ageRestricted: p.ageRestricted,
        stockProductId: p.stockProductId,
        stockUnitsEach: p.stockUnitsEach,
      );

  /// A weighed item: [grams] of a product priced per kg, or a scale label
  /// carrying the price ([labelPriceCents]). Quantity stays 1.
  factory BasketLine.weighed(String lineId, Product p,
      {required int grams, int? labelPriceCents, PriceChoice? perKg}) {
    final choice = perKg ?? PriceChoice(p.priceCents);
    final shelf = labelPriceCents ?? weighedPrice(p.priceCents, grams);
    final price = weighedLinePrice(p, grams, labelPriceCents, choice);
    return BasketLine(
      lineId: lineId,
      productId: p.id,
      name: p.name,
      shelfPriceCents: shelf,
      costCents: weighedPrice(p.costCents, grams),
      gstFree: p.gstFree,
      unitPriceCents: price,
      priceNote: price < shelf ? choice.note : null,
      notePrivate: choice.private,
      product: p,
      ageRestricted: p.ageRestricted,
      weightGrams: grams,
      labelPriceCents: labelPriceCents,
      perKgCents: choice.priceCents,
    );
  }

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
        if (notePrivate) 'notePrivate': true,
        'quantity': quantity,
        'ageRestricted': ageRestricted,
        if (weightGrams != null) 'weightGrams': weightGrams,
        if (labelPriceCents != null) 'labelPriceCents': labelPriceCents,
        if (perKgCents != null) 'perKgCents': perKgCents,
        'stockProductId': stockProductId,
        'stockUnitsEach': stockUnitsEach,
        if (!tracksStock) 'tracksStock': false,
        if (giftCardCode != null) 'giftCardCode': giftCardCode,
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
        notePrivate: j['notePrivate'] as bool? ?? false,
        quantity: j['quantity'] as int,
        ageRestricted: j['ageRestricted'] as bool? ?? false,
        weightGrams: j['weightGrams'] as int?,
        labelPriceCents: j['labelPriceCents'] as int?,
        perKgCents: j['perKgCents'] as int?,
        stockProductId: j['stockProductId'] as String?,
        stockUnitsEach: j['stockUnitsEach'] as int? ?? 1,
        tracksStock: j['tracksStock'] as bool? ?? true,
        giftCardCode: j['giftCardCode'] as String?,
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

  /// [priceNote] is a staff-only offer name: keep it off the receipt.
  bool notePrivate;

  /// The product, to re-price when a member is added. Null after recall.
  final Product? product;
  final bool ageRestricted;

  /// A weighed line's weight; null for items sold by the unit.
  final int? weightGrams;

  /// The price printed on a scale label, when the item came with one.
  final int? labelPriceCents;

  /// The per-kg price used, for the basket and receipt.
  int? perKgCents;

  /// What this line takes out of stock: a pack moves its single's stock.
  final String stockProductId;
  final int stockUnitsEach;

  bool get isWeighed => weightGrams != null;

  /// False for department keys and gift cards: nothing comes out of stock.
  final bool tracksStock;

  /// Selling a gift card (or topping one up): the card's code. The amount
  /// goes onto the card when the bill reaches the server.
  final String? giftCardCode;

  /// Quantity and price are fixed (gift cards).
  bool get locked => giftCardCode != null;

  /// Taken off by a multi-buy deal, across this line's units. Worked out
  /// by the basket whenever it changes.
  int dealDiscountCents = 0;

  /// The deal's label, like "2 for \$5".
  String? dealNote;

  /// This line's share of a discount on the whole bill.
  int billDiscountCents = 0;

  /// Changed by hand at the till.
  bool get priceOverridden => unitPriceCents != autoPriceCents;

  /// Saving against the shelf price, for the receipt.
  int get savingCents => (shelfPriceCents - unitPriceCents) * quantity + dealDiscountCents + billDiscountCents;
  int get totalCents => unitPriceCents * quantity - dealDiscountCents - billDiscountCents;
  int get totalCostCents => costCents * quantity;
  int get exGstTotalCents => exGst(totalCents, gstFree: gstFree);
  int get profitCents => exGstTotalCents - totalCostCents;
  int? get marginBp => marginBasisPoints(
      priceCents: unitPriceCents, costCents: costCents, gstFree: gstFree);
  bool get belowCost => isBelowCost(
      priceCents: unitPriceCents, costCents: costCents, gstFree: gstFree);
}

/// A discount on the whole bill: [amountCents] off, or [percentBp] off
/// (basis points, 1000 = 10%).
class BillDiscount {
  const BillDiscount.amount(int this.amountCents) : percentBp = null;
  const BillDiscount.percent(int this.percentBp) : amountCents = null;
  final int? amountCents;
  final int? percentBp;

  String get label => percentBp != null
      ? '${(percentBp! / 100).toStringAsFixed(percentBp! % 100 == 0 ? 0 : 1)}% off the bill'
      : 'Bill discount';
}

/// The product id on gift card lines. No product has it.
const giftCardProductId = 'gift-card';

/// [perKgCents] for [grams], to the nearest cent.
int weighedPrice(int perKgCents, int grams) => roundDiv(perKgCents * grams, 1000);

/// A weighed line's price at [choice] per kg. A scale label's price is kept
/// at the shelf price and scaled down for a member price or offer.
int weighedLinePrice(Product p, int grams, int? labelPriceCents, PriceChoice choice) {
  if (labelPriceCents == null) return weighedPrice(choice.priceCents, grams);
  if (choice.priceCents >= p.priceCents || p.priceCents == 0) return labelPriceCents;
  return roundDiv(labelPriceCents * choice.priceCents, p.priceCents);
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

  /// How it was checked, saved on the bill for the licence's records.
  AgeCheck? ageCheck;

  /// A note on the whole bill (printed on the receipt).
  String? note;

  /// Discount on the whole bill: a dollar amount, or a percentage in
  /// basis points (1000 = 10%). Null for none.
  BillDiscount? get billDiscount => _billDiscount;
  BillDiscount? _billDiscount;

  void setBillDiscount(BillDiscount? d) {
    _billDiscount = d;
    _changed();
  }

  /// Dollars knocked off to round the total, e.g. for a bulk buy. Taken
  /// after the bill discount and spread over the lines the same way.
  int get roundOffCents => _roundOffCents;
  int _roundOffCents = 0;

  /// The part of [roundOffCents] that fits on this bill.
  int get appliedRoundOffCents => _appliedRoundOffCents;
  int _appliedRoundOffCents = 0;

  /// The bill discount alone, without the round off.
  int get discountOnlyCents => billDiscountCents - _appliedRoundOffCents;

  void setRoundOff(int cents) {
    _roundOffCents = cents < 0 ? 0 : cents;
    _changed();
  }

  void setNote(String? text) {
    final t = text?.trim();
    note = t == null || t.isEmpty ? null : t;
    notifyListeners();
  }

  /// What the bill discount takes off now.
  int get billDiscountCents => _lines.fold(0, (s, l) => s + l.billDiscountCents);

  /// When the first item went on this bill (or a parked bill came back):
  /// the owner's cashier speed counts from here to payment.
  DateTime? get startedAt => _startedAt;
  DateTime? _startedAt;

  bool get needsAgeCheck => !ageVerified && _lines.any((l) => l.ageRestricted);

  PriceChoice _priceOf(Product p) =>
      pricer.priceFor(p, member: _member != null, memberDiscountBp: _member?.discountBp ?? 0, at: _clock());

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
      if (l.isWeighed) {
        final price = weighedLinePrice(p, l.weightGrams!, l.labelPriceCents, c);
        l.unitPriceCents = price;
        l.autoPriceCents = price;
        l.perKgCents = c.priceCents;
        l.priceNote = price < l.shelfPriceCents ? c.note : null;
      } else {
        l.unitPriceCents = c.priceCents;
        l.autoPriceCents = c.priceCents;
        l.priceNote = c.note;
      }
      l.notePrivate = c.private;
    }
    _changed();
  }

  /// Every change: work out multi-buy deals again, then tell the screen.
  void _changed() {
    if (_lines.isEmpty) {
      _startedAt = null;
    } else {
      _startedAt ??= _clock();
    }
    _applyDeals();
    _applyBillDiscount();
    notifyListeners();
  }

  /// Spreads the bill discount over the lines (not gift cards) by their
  /// value, in whole cents, so GST stays right per line. Never takes a
  /// line below zero.
  void _applyBillDiscount() {
    for (final l in _lines) {
      l.billDiscountCents = 0;
    }
    _appliedRoundOffCents = 0;
    final d = _billDiscount;
    if (d == null && _roundOffCents == 0) return;
    final eligible = [for (final l in _lines) if (!l.locked && l.totalCents > 0) l];
    final base = eligible.fold(0, (s, l) => s + l.totalCents);
    if (base <= 0) return;
    var disc = d == null ? 0 : d.percentBp != null ? roundDiv(base * d.percentBp!, 10000) : d.amountCents!;
    if (disc > base) disc = base;
    _appliedRoundOffCents = _roundOffCents > base - disc ? base - disc : _roundOffCents;
    final want = disc + _appliedRoundOffCents;
    if (want <= 0) return;
    var left = want;
    for (var i = 0; i < eligible.length; i++) {
      final l = eligible[i];
      final share = i == eligible.length - 1 ? left : want * l.totalCents ~/ base;
      l.billDiscountCents = share;
      left -= share;
    }
  }

  /// Multi-buy deals. Units of the deal's products (not weighed, not
  /// priced by hand) are grouped into sets, dearest first, and each set
  /// sells for the deal price, raised to cover the set's cost. Bigger deals
  /// go first, so with "2 for \$5" and "4 for \$9" six packets sell as one
  /// set of four and one of two. A unit takes part in one deal at most.
  void _applyDeals() {
    for (final l in _lines) {
      l.dealDiscountCents = 0;
      l.dealNote = null;
    }
    final used = <String, int>{};
    final deals = pricer.dealsAt(_clock(), member: _member != null)
      ..sort((a, b) {
        final c = b.buyQuantity.compareTo(a.buyQuantity);
        return c != 0 ? c : a.id.compareTo(b.id);
      });
    for (final d in deals) {
      final products = d.dealProducts;
      final units = [
        for (final l in _lines)
          if (!l.isWeighed && !l.priceOverridden && products.contains(l.productId))
            for (var i = used[l.lineId] ?? 0; i < l.quantity; i++) l
      ];
      final n = d.buyQuantity;
      if (units.length < n) continue;
      final order = [for (var i = 0; i < units.length; i++) i]
        ..sort((a, b) {
          final c = units[b].unitPriceCents.compareTo(units[a].unitPriceCents);
          return c != 0 ? c : a.compareTo(b);
        });
      final sorted = [for (final i in order) units[i]];
      for (var s = 0; s + n <= sorted.length; s += n) {
        final set = sorted.sublist(s, s + n);
        final sum = set.fold(0, (a, l) => a + l.unitPriceCents);
        final floor = set.fold(0, (a, l) => a + costFloorCents(l.costCents, gstFree: l.gstFree));
        final price = d.priceCents > floor ? d.priceCents : floor;
        final discount = sum - price;
        if (discount <= 0 || sum <= 0) continue;
        var left = discount;
        for (var i = 0; i < set.length; i++) {
          final share = i == set.length - 1 ? left : discount * set[i].unitPriceCents ~/ sum;
          set[i].dealDiscountCents += share;
          left -= share;
          set[i].dealNote ??= d.label;
          used[set[i].lineId] = (used[set[i].lineId] ?? 0) + 1;
        }
      }
    }
  }

  /// Puts a parked sale back.
  void restore(List<BasketLine> lines,
      {Member? member, bool ageVerified = false, String? note, BillDiscount? discount, int roundOffCents = 0}) {
    _lines
      ..clear()
      ..addAll(lines);
    _member = member;
    this.ageVerified = ageVerified;
    this.note = note;
    _billDiscount = discount;
    _roundOffCents = roundOffCents;
    _startedAt = lines.isEmpty ? null : _clock();
    _changed();
  }

  /// Saving against shelf prices on this sale.
  int get savingCents => _lines.fold(0, (s, l) => s + (l.savingCents > 0 ? l.savingCents : 0));
  List<BasketLine> get lines => List.unmodifiable(_lines);
  bool get isEmpty => _lines.isEmpty;
  int get itemCount => _lines.fold(0, (s, l) => s + l.quantity);

  /// Adds a product. Scanning the same product again adds one to the
  /// existing line, unless that line's price was edited by hand. A product
  /// sold by weight needs [addWeighed].
  BasketLine add(Product p) {
    if (p.soldByWeight) throw ArgumentError('${p.name} is sold by weight');
    for (final l in _lines) {
      if (l.productId == p.id && !l.priceOverridden) {
        l.quantity += 1;
        _changed();
        return l;
      }
    }
    final line = BasketLine.fromProduct(_newId(), p, _priceOf(p));
    _lines.add(line);
    _changed();
    return line;
  }

  /// Adds a weighed item as its own line: [grams] from the scale or typed
  /// in, or a scale label's price (the weight then follows from the
  /// per-kg price).
  BasketLine addWeighed(Product p, {int? grams, int? labelPriceCents}) {
    if (!p.soldByWeight) throw ArgumentError('${p.name} is not sold by weight');
    final g = grams ?? (labelPriceCents != null && p.priceCents > 0 ? roundDiv(labelPriceCents * 1000, p.priceCents) : null);
    if (g == null || g <= 0) throw ArgumentError('a weighed item needs its weight or label price');
    final line = BasketLine.weighed(_newId(), p, grams: g, labelPriceCents: labelPriceCents, perKg: _priceOf(p));
    _lines.add(line);
    _changed();
    return line;
  }

  /// A department key: its own line at the price the cashier typed.
  BasketLine addOpenPrice(Product p, int priceCents) {
    if (priceCents <= 0) throw ArgumentError.value(priceCents, 'priceCents');
    final line = BasketLine(
      lineId: _newId(),
      productId: p.id,
      name: p.name,
      shelfPriceCents: priceCents,
      costCents: 0,
      gstFree: p.gstFree,
      unitPriceCents: priceCents,
      ageRestricted: p.ageRestricted,
      tracksStock: false,
    );
    _lines.add(line);
    _changed();
    return line;
  }

  /// Sells a gift card, or tops one up: GST-free (GST is paid when the
  /// card is spent), no cost, no stock.
  BasketLine addGiftCard(String code, int amountCents) {
    if (amountCents <= 0) throw ArgumentError.value(amountCents, 'amountCents');
    final line = BasketLine(
      lineId: _newId(),
      productId: giftCardProductId,
      name: 'Gift card ${code.length <= 4 ? code : '****${code.substring(code.length - 4)}'}',
      shelfPriceCents: amountCents,
      costCents: 0,
      gstFree: true,
      unitPriceCents: amountCents,
      tracksStock: false,
      giftCardCode: code,
    );
    _lines.add(line);
    _changed();
    return line;
  }

  /// A weighed line's quantity stays 1; 0 removes it.
  /// No-op for a line no longer in the basket (removed while a dialog was open).
  void setQuantity(String lineId, int quantity) {
    if (quantity <= 0) return remove(lineId);
    final l = _findOrNull(lineId);
    if (l == null || l.isWeighed || l.locked) return;
    l.quantity = quantity;
    _changed();
  }

  void setUnitPrice(String lineId, int priceCents) {
    if (priceCents < 0) throw ArgumentError.value(priceCents, 'priceCents');
    final l = _findOrNull(lineId);
    if (l == null || l.locked) return;
    l.unitPriceCents = priceCents;
    _changed();
  }

  void remove(String lineId) {
    _lines.removeWhere((l) => l.lineId == lineId);
    _changed();
  }

  void clear() {
    _lines.clear();
    _member = null;
    ageVerified = false;
    ageCheck = null;
    note = null;
    _billDiscount = null;
    _roundOffCents = 0;
    _changed();
  }

  BasketLine? _findOrNull(String id) => _lines.where((l) => l.lineId == id).firstOrNull;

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
