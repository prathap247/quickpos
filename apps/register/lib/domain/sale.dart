import 'dart:convert';

import 'basket.dart';

/// Ways a sale can be paid. Uber Eats and DoorDash orders are paid by the
/// platform, which settles to the shop's bank separately.
enum Tender {
  cash('Cash'),
  card('Card'),
  transfer('Bank transfer'),
  ubereats('Uber Eats'),
  doordash('DoorDash');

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
  });

  final String id;
  final Tender tender;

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
  });

  factory SaleLineRecord.fromBasket(String id, BasketLine l) => SaleLineRecord(
        id: id,
        productId: l.productId,
        name: l.name,
        quantity: l.quantity,
        unitPriceCents: l.unitPriceCents,
        shelfPriceCents: l.shelfPriceCents,
        costCents: l.costCents,
        gstFree: l.gstFree,
        priceNote: l.priceOverridden ? null : l.priceNote,
      );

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

  int get totalCents => unitPriceCents * quantity;
}

enum SaleStatus { completed, refund }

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
  });

  final String id;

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
        if (originalSaleId != null) 'originalSaleId': originalSaleId,
        if (approvedBy != null) 'approvedBy': approvedBy,
        if (memberId != null) 'memberId': memberId,
        if (ageVerified) 'ageVerified': true,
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
            }
        ],
      };

  String toSyncPayload() => jsonEncode(toSyncJson());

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
