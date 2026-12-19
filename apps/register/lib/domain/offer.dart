import '../core/money.dart';
import 'product.dart';

/// A special price for one product: a member offer (members only) or a
/// daily offer such as near-expiry stock (everyone), with a time window.
/// An offer never sells below cost: the price is raised to cost if needed.
///
/// A multi-buy deal has [buyQuantity] 2 or more: that many items, in any
/// mix of [productIds], sell for [priceCents] together ("2 for \$5", "any
/// 6 beers for \$30"). Each set is raised to cover its items' cost.
class Offer {
  const Offer({
    required this.id,
    required this.productId,
    required this.priceCents,
    required this.label,
    this.membersOnly = false,
    this.startsAt,
    this.endsAt,
    this.active = true,
    this.updatedAt,
    this.buyQuantity = 1,
    this.productIds = const [],
    this.showOnReceipt = false,
  });

  final String id;
  final String productId;

  /// Offer price including GST.
  final int priceCents;

  /// A name for staff, e.g. "Near expiry". Shown on the basket line; on
  /// the receipt only when [showOnReceipt]. May be empty.
  final String label;

  /// Print [label] (and the saving) on the customer's receipt. Off by
  /// default so offer names stay private.
  final bool showOnReceipt;

  /// The name the cashier sees: the label, or "Offer" when there is none.
  String get displayLabel => label.trim().isEmpty ? (membersOnly ? 'Member offer' : 'Offer') : label;
  final bool membersOnly;
  final DateTime? startsAt;
  final DateTime? endsAt;
  final bool active;
  final DateTime? updatedAt;
  final int buyQuantity;
  final List<String> productIds;

  bool get isMultiBuy => buyQuantity > 1;

  /// Products that count towards a multi-buy.
  Set<String> get dealProducts => {productId, ...productIds};

  bool liveAt(DateTime t) =>
      active && (startsAt == null || !t.isBefore(startsAt!)) && (endsAt == null || t.isBefore(endsAt!));

  Map<String, Object?> toSyncJson() => {
        'id': id,
        'productId': productId,
        'priceCents': priceCents,
        'label': label,
        'membersOnly': membersOnly,
        'startsAt': startsAt?.toUtc().toIso8601String(),
        'endsAt': endsAt?.toUtc().toIso8601String(),
        'active': active,
        'showOnReceipt': showOnReceipt,
        if (isMultiBuy) 'buyQuantity': buyQuantity,
        if (isMultiBuy) 'productIds': dealProducts.toList(),
      };

  factory Offer.fromApi(Map<String, dynamic> j) => Offer(
        id: j['id'] as String,
        productId: j['productId'] as String,
        priceCents: j['priceCents'] as int,
        label: j['label'] as String,
        membersOnly: j['membersOnly'] as bool? ?? false,
        startsAt: j['startsAt'] == null ? null : DateTime.parse(j['startsAt'] as String),
        endsAt: j['endsAt'] == null ? null : DateTime.parse(j['endsAt'] as String),
        active: j['active'] as bool? ?? true,
        updatedAt: j['updatedAt'] == null ? null : DateTime.parse(j['updatedAt'] as String),
        buyQuantity: j['buyQuantity'] as int? ?? 1,
        productIds: [for (final id in (j['productIds'] as List? ?? const [])) id as String],
        showOnReceipt: j['showOnReceipt'] as bool? ?? false,
      );
}

/// The lowest price (including GST) that still covers cost.
int costFloorCents(int costCents, {required bool gstFree}) {
  if (gstFree) return costCents;
  var p = (costCents * 11 + 9) ~/ 10;
  while (p > 0 && !isBelowCost(priceCents: p - 1, costCents: costCents, gstFree: false)) {
    p--;
  }
  while (isBelowCost(priceCents: p, costCents: costCents, gstFree: false)) {
    p++;
  }
  return p;
}

/// The price a product sells at, and why.
class PriceChoice {
  const PriceChoice(this.priceCents, [this.note, this.private = false]);
  final int priceCents;

  /// Null for the shelf price; otherwise "Member price" or the offer label.
  final String? note;

  /// The note is for staff only and stays off the receipt.
  final bool private;
}

/// Picks the best price for a product: shelf, member price (members only)
/// or a live offer, whichever is lowest, never below cost.
class Pricer {
  Pricer([List<Offer> offers = const []]) {
    replace(offers);
  }

  final _byProduct = <String, List<Offer>>{};
  final _deals = <Offer>[];

  void replace(Iterable<Offer> offers) {
    _byProduct.clear();
    _deals.clear();
    for (final o in offers) {
      if (o.isMultiBuy) {
        _deals.add(o);
      } else {
        (_byProduct[o.productId] ??= []).add(o);
      }
    }
    _deals.sort((a, b) => a.id.compareTo(b.id));
  }

  /// Multi-buy deals live at [at] for this customer.
  List<Offer> dealsAt(DateTime at, {required bool member}) =>
      [for (final d in _deals) if (d.liveAt(at) && (!d.membersOnly || member)) d];

  List<Offer> offersFor(String productId) => _byProduct[productId] ?? const [];

  PriceChoice priceFor(Product p, {required bool member, required DateTime at, int memberDiscountBp = 0}) {
    var best = PriceChoice(p.priceCents);
    void consider(int price, String note, [bool private = false]) {
      if (price < best.priceCents) best = PriceChoice(price, note, private);
    }

    if (member && p.memberPriceCents != null) consider(p.memberPriceCents!, 'Member price');
    if (member && memberDiscountBp > 0) {
      final off = (p.priceCents * memberDiscountBp + 5000) ~/ 10000;
      final pct = memberDiscountBp % 100 == 0 ? '${memberDiscountBp ~/ 100}' : (memberDiscountBp / 100).toString();
      consider(p.priceCents - off, 'Member $pct% off');
    }
    for (final o in offersFor(p.id)) {
      if (o.liveAt(at) && (!o.membersOnly || member)) consider(o.priceCents, o.displayLabel, !o.showOnReceipt);
    }
    if (best.note != null) {
      final floor = costFloorCents(p.costCents, gstFree: p.gstFree);
      if (best.priceCents < floor) best = PriceChoice(floor < p.priceCents ? floor : p.priceCents, best.note, best.private);
      if (best.priceCents >= p.priceCents) best = PriceChoice(p.priceCents);
    }
    return best;
  }
}
