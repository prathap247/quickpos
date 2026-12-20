import 'dart:convert';

import '../core/money.dart';
import 'basket.dart';

/// Ways a sale can be paid. Uber Eats and DoorDash orders are paid by the
/// platform, which settles to the shop's bank separately.
enum Tender {
  cash('Cash'),
  card('Card'),
  transfer('Bank transfer'),
  ubereats('Uber Eats'),
  doordash('DoorDash'),

  /// A gift card or store credit, by its code. The balance is kept on the
  /// server, so it needs the internet.
  giftcard('Gift card'),

  /// Pay later: the bill goes on a member's account. Paying it off is a
  /// bill with no lines and a minus account payment.
  account('Pay later');

  const Tender(this.label);
  final String label;
}

class SalePayment {
  const SalePayment({
    required this.id,
    required this.tender,
    required this.amountCents,
    this.tenderedCents,
    this.changeCents = 0,
    this.reference,
    this.cardLabel,
    this.moto = false,
    this.confirmedManually = false,
    this.cashOut = false,
  });

  final String id;
  final Tender tender;

  /// EFTPOS cash out: cash handed to the customer from the drawer and
  /// charged to their card. Saved as a cash payment of minus that amount
  /// beside the card payment that includes it, so the payments still add
  /// up to the bill and the drawer count stays right.
  final bool cashOut;

  /// Amount applied to the sale (for cash, the rounded amount due).
  final int amountCents;

  /// Cash physically handed over, and change given back.
  final int? tenderedCents;
  final int changeCents;
  /// Card: auth code. Transfer: bank reference. Delivery: order number.
  final String? reference;

  /// Card scheme or type the terminal reported, such as "Visa".
  final String? cardLabel;

  /// Phone order keyed on the pin pad (mail order / telephone order).
  final bool moto;

  /// The card machine lost connection and the cashier confirmed from the
  /// machine's screen or slip that it was approved. Checked at settlement.
  final bool confirmedManually;

  bool get inDrawer => tender == Tender.cash;

  /// How the payment reads on receipts and screens.
  String get label => cashOut
      ? 'Cash out'
      : tender == Tender.card && cardLabel != null
          ? cardLabel!
          : tender.label;
}

class SaleLineRecord {
  const SaleLineRecord({
    required this.id,
    required this.productId,
    required this.name,
    required this.quantity,
    required this.unitPriceCents,
    required this.shelfPriceCents,
    required this.costCents,
    required this.gstFree,
    this.originalLineId,
    this.priceNote,
    this.weightGrams,
    this.stockProductId,
    this.stockQuantity,
    this.giftCardCode,
  });

  /// The records for one basket line. A multi-buy discount is spread over
  /// the line's units in whole cents, so a line can become two records
  /// (say 2 at \$2.50 and 1 at \$2.49); each takes an id from [newId].
  static List<SaleLineRecord> fromBasket(String Function() newId, BasketLine l) {
    SaleLineRecord rec(int qty, int unit, String? note) => SaleLineRecord(
          id: newId(),
          productId: l.productId,
          name: l.name,
          quantity: qty,
          unitPriceCents: unit,
          shelfPriceCents: l.shelfPriceCents,
          costCents: l.costCents,
          gstFree: l.gstFree,
          priceNote: note,
          weightGrams: l.weightGrams,
          stockProductId: l.stockProductId == l.productId ? null : l.stockProductId,
          stockQuantity: !l.tracksStock
              ? 0
              : l.isWeighed
                  ? l.weightGrams! * qty
                  : l.stockUnitsEach == 1
                      ? null
                      : qty * l.stockUnitsEach,
          giftCardCode: l.giftCardCode,
        );
    final note = l.priceOverridden || l.notePrivate ? null : l.priceNote;
    if (l.dealDiscountCents <= 0 && l.billDiscountCents <= 0) return [rec(l.quantity, l.unitPriceCents, note)];
    final total = l.totalCents;
    final base = total ~/ l.quantity;
    final extra = total - base * l.quantity;
    final why = l.dealDiscountCents > 0 ? l.dealNote : 'Bill discount';
    return [
      rec(l.quantity - extra, base, why),
      if (extra > 0) rec(extra, base + 1, why),
    ];
  }

  final String id;
  final String productId;
  final String name;
  final int quantity;
  final int unitPriceCents;
  final int shelfPriceCents;
  final int costCents;
  final bool gstFree;

  /// On a refund line: the line of the original sale being returned.
  final String? originalLineId;

  /// Why it sold below the shelf price: "Member price" or an offer label.
  final String? priceNote;

  /// A weighed item's weight (its quantity is 1, or -1 when refunded).
  final int? weightGrams;

  /// Set when the line moves another product's stock (a pack moves its
  /// single) or a different amount (grams): signed like [quantity].
  final String? stockProductId;
  final int? stockQuantity;

  /// A gift card sold or topped up on this line: its code.
  final String? giftCardCode;

  String get stockProduct => stockProductId ?? productId;
  int get stockQty => stockQuantity ?? quantity;

  int get totalCents => unitPriceCents * quantity;
}

enum SaleStatus { completed, refund }

/// How the cashier checked a customer is 18 or over.
enum AgeCheck {
  id('Checked ID'),
  over25('Clearly over 25');

  const AgeCheck(this.label);
  final String label;
}

/// A finished sale, as saved on the register and sent to the API.
/// Nothing in it changes after it is saved; refunds are new sales.
class CompletedSale {
  const CompletedSale({
    required this.id,
    required this.number,
    required this.registerId,
    required this.createdAt,
    required this.lines,
    required this.payments,
    required this.totalCents,
    required this.gstCents,
    required this.roundingCents,
    this.shiftId,
    this.status = SaleStatus.completed,
    this.originalSaleId,
    this.approvedBy,
    this.memberId,
    this.memberName,
    this.ageVerified = false,
    this.staffId,
    this.staffName,
    this.startedAt,
    this.ageCheck,
    this.receiptKey,
    this.note,
    this.discountCents = 0,
    this.lane = 0,
  });

  final String id;

  /// The till's lane number (1–99), set in Store and printer; 0 on bills
  /// from before lanes.
  final int lane;

  /// The bill number as printed: lane and six digits, e.g. 01-000123.
  String get billLabel => laneBillNo(lane, number);

  /// A note on the whole bill, printed on the receipt.
  final String? note;

  /// Discount on the whole bill, already in the lines' prices.
  final int discountCents;

  /// Paying off a pay later account: no goods, just money.
  bool get isAccountPayment => lines.isEmpty && payments.any((p) => p.tender == Tender.account);

  /// How 18+ was checked: [AgeCheck.name] ('id' or 'over25').
  final String? ageCheck;

  /// Random key for the customer's receipt link (QR code), so the link
  /// can't be guessed from the bill id.
  final String? receiptKey;

  /// Who served the customer, and when the first item was scanned.
  final String? staffId;
  final String? staffName;
  final DateTime? startedAt;

  /// The member on the sale, if any.
  final String? memberId;
  final String? memberName;

  /// The cashier confirmed 18+ for alcohol or tobacco on this sale.
  final bool ageVerified;

  /// Short receipt number, counting up per register.
  final int number;
  final String registerId;
  final String? shiftId;
  final DateTime createdAt;
  final List<SaleLineRecord> lines;
  final List<SalePayment> payments;
  final int totalCents;
  final int gstCents;
  final int roundingCents;

  /// A refund has negative quantities, totals and payments, and points
  /// at the sale it returns goods from.
  final SaleStatus status;
  final String? originalSaleId;

  /// Staff id of the manager who approved a refund.
  final String? approvedBy;

  bool get isRefund => status == SaleStatus.refund;

  int get paidCents => totalCents + roundingCents;
  int get changeCents => payments.fold(0, (s, p) => s + p.changeCents);

  /// The shape POST /v1/sync/sales expects (apps/api/src/routes/sync.ts).
  Map<String, Object?> toSyncJson() => {
        'id': id,
        'registerId': registerId,
        'shiftId': shiftId,
        'status': status.name,
        'number': number,
        if (lane > 0) 'lane': lane,
        if (originalSaleId != null) 'originalSaleId': originalSaleId,
        if (approvedBy != null) 'approvedBy': approvedBy,
        if (memberId != null) 'memberId': memberId,
        if (ageVerified) 'ageVerified': true,
        if (ageCheck != null) 'ageCheck': ageCheck,
        if (receiptKey != null) 'receiptKey': receiptKey,
        if (note != null) 'note': note,
        if (discountCents != 0) 'discountCents': discountCents,
        if (staffId != null) 'staffId': staffId,
        if (staffName != null) 'staffName': staffName,
        if (startedAt != null) 'startedAt': _isoWithOffset(startedAt!),
        'createdAt': _isoWithOffset(createdAt),
        'roundingCents': roundingCents,
        'lines': [
          for (final l in lines)
            {
              'id': l.id,
              'productId': l.productId,
              'name': l.name,
              'quantity': l.quantity,
              'unitPriceCents': l.unitPriceCents,
              'shelfPriceCents': l.shelfPriceCents,
              'costCents': l.costCents,
              'gstFree': l.gstFree,
              if (l.originalLineId != null) 'originalLineId': l.originalLineId,
              if (l.priceNote != null) 'priceNote': l.priceNote,
              if (l.weightGrams != null) 'weightGrams': l.weightGrams,
              if (l.stockProductId != null) 'stockProductId': l.stockProductId,
              if (l.stockQuantity != null) 'stockQuantity': l.stockQuantity,
              if (l.giftCardCode != null) 'giftCardCode': l.giftCardCode,
            }
        ],
        'payments': [
          for (final p in payments)
            {
              'id': p.id,
              'tender': p.tender.name,
              'amountCents': p.amountCents,
              'reference': p.reference,
              if (p.cardLabel != null) 'cardLabel': p.cardLabel,
              if (p.moto) 'moto': true,
              if (p.confirmedManually) 'confirmedManually': true,
              if (p.cashOut) 'cashOut': true,
            }
        ],
      };

  String toSyncPayload() => jsonEncode(toSyncJson());

  /// A sale as the server sends it back (GET /v1/sales/lookup): the sync
  /// shape plus its totals. Cash tendered and change are not kept there.
  factory CompletedSale.fromSyncJson(Map<String, dynamic> j) {
    int i(Object? v) => (v as num?)?.toInt() ?? 0;
    return CompletedSale(
      id: j['id'] as String,
      number: i(j['number']),
      lane: i(j['lane']),
      registerId: j['registerId'] as String,
      shiftId: j['shiftId'] as String?,
      status: j['status'] == 'refund' ? SaleStatus.refund : SaleStatus.completed,
      createdAt: DateTime.parse(j['createdAt'] as String).toLocal(),
      memberId: j['memberId'] as String?,
      ageVerified: j['ageVerified'] == true,
      ageCheck: j['ageCheck'] as String?,
      staffName: j['staffName'] as String?,
      note: j['note'] as String?,
      discountCents: i(j['discountCents']),
      roundingCents: i(j['roundingCents']),
      totalCents: i(j['totalCents']),
      gstCents: i(j['gstCents']),
      lines: [
        for (final l in (j['lines'] as List).cast<Map<String, dynamic>>())
          SaleLineRecord(
            id: l['id'] as String,
            productId: l['productId'] as String,
            name: l['name'] as String,
            quantity: i(l['quantity']),
            unitPriceCents: i(l['unitPriceCents']),
            shelfPriceCents: i(l['shelfPriceCents']),
            costCents: i(l['costCents']),
            gstFree: l['gstFree'] == true,
            priceNote: l['priceNote'] as String?,
            weightGrams: (l['weightGrams'] as num?)?.toInt(),
            stockProductId: l['stockProductId'] as String?,
            stockQuantity: (l['stockQuantity'] as num?)?.toInt(),
            giftCardCode: l['giftCardCode'] as String?,
          )
      ],
      payments: [
        for (final p in (j['payments'] as List? ?? const []).cast<Map<String, dynamic>>())
          SalePayment(
            id: p['id'] as String,
            tender: Tender.values.firstWhere((t) => t.name == p['tender'], orElse: () => Tender.cash),
            amountCents: i(p['amountCents']),
            reference: p['reference'] as String?,
            cardLabel: p['cardLabel'] as String?,
            moto: p['moto'] == true,
            confirmedManually: p['confirmedManually'] == true,
            cashOut: p['cashOut'] == true,
          )
      ],
    );
  }

  /// Cash handed out on card (EFTPOS cash out), as a positive amount.
  int get cashOutCents => -payments.where((p) => p.cashOut).fold(0, (s, p) => s + p.amountCents);

  static String _isoWithOffset(DateTime t) {
    final local = t.toLocal();
    final off = local.timeZoneOffset;
    final sign = off.isNegative ? '-' : '+';
    String two(int n) => n.abs().toString().padLeft(2, '0');
    final base = local.toIso8601String().split('.').first;
    final ms = local.millisecond.toString().padLeft(3, '0');
    return '$base.$ms$sign${two(off.inHours)}:${two(off.inMinutes % 60)}';
  }
}
