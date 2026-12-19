import '../core/money.dart';
import 'product.dart';

/// A special price for one product: a member offer (members only) or a
/// daily offer such as near-expiry stock (everyone), with a time window.
/// An offer never sells below cost: the price is raised to cost if needed.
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
  });

  final String id;
  final String productId;

  /// Offer price including GST.
  final int priceCents;

  /// Shown on the basket line and the receipt, e.g. "Near expiry".
  final String label;
  final bool membersOnly;
  final DateTime? startsAt;
  final DateTime? endsAt;
  final bool active;
  final DateTime? updatedAt;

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
  const PriceChoice(this.priceCents, [this.note]);
  final int priceCents;

  /// Null for the shelf price; otherwise "Member price" or the offer label.
  final String? note;
}

/// Picks the best price for a product: shelf, member price (members only)
/// or a live offer, whichever is lowest, never below cost.
class Pricer {
  Pricer([List<Offer> offers = const []]) {
    replace(offers);
  }

  final _byProduct = <String, List<Offer>>{};

  void replace(Iterable<Offer> offers) {
    _byProduct.clear();
    for (final o in offers) {
      (_byProduct[o.productId] ??= []).add(o);
    }
  }

  List<Offer> offersFor(String productId) => _byProduct[productId] ?? const [];

  PriceChoice priceFor(Product p, {required bool member, required DateTime at}) {
    var best = PriceChoice(p.priceCents);
    void consider(int price, String note) {
      if (price < best.priceCents) best = PriceChoice(price, note);
    }

    if (member && p.memberPriceCents != null) consider(p.memberPriceCents!, 'Member price');
    for (final o in offersFor(p.id)) {
      if (o.liveAt(at) && (!o.membersOnly || member)) consider(o.priceCents, o.label);
    }
    if (best.note != null) {
      final floor = costFloorCents(p.costCents, gstFree: p.gstFree);
      if (best.priceCents < floor) best = PriceChoice(floor < p.priceCents ? floor : p.priceCents, best.note);
      if (best.priceCents >= p.priceCents) best = PriceChoice(p.priceCents);
    }
    return best;
  }
}
