import 'dart:math';

import 'package:uuid/uuid.dart';

import '../core/cash.dart';
import '../core/money.dart';
import 'basket.dart';
import 'payment_plan.dart';
import 'refund.dart';
import 'sale.dart';

/// Turns the basket into a completed cash sale. Ids are UUID v7, made on
/// the register, so the API can safely ignore a sale it already has.
/// Settings key for this till's lane number.
const laneSetting = 'till_lane';

class Checkout {
  Checkout({required this.registerId, String Function()? newId, DateTime Function()? clock})
      : _newId = newId ?? const Uuid().v7,
        _clock = clock ?? DateTime.now;

  final String registerId;

  /// This till's lane number, printed with every bill (01-000123).
  int lane = 1;
  final String Function() _newId;
  final DateTime Function() _clock;

  /// A sale paid by one cash tender.
  CompletedSale cashSale(Basket basket,
      {required int tenderedCents, required int number, String? shiftId, String? staffId, String? staffName}) {
    if (basket.isEmpty) throw StateError('basket is empty');
    final due = CashDue(basket.totalCents);
    if (due.changeFor(tenderedCents) == null) {
      throw ArgumentError.value(tenderedCents, 'tenderedCents', 'less than ${due.dueCents}');
    }
    // Ids in the order sale, lines, payment (the shared sync example relies on it).
    final saleId = _newId();
    final lines = [for (final l in basket.lines) ...SaleLineRecord.fromBasket(_newId, l)];
    final plan = PaymentPlan(basket.totalCents)..addCash(_newId(), tenderedCents);
    return _build(saleId, lines, basket, plan, number, shiftId, staffId, staffName);
  }

  /// A sale paid by everything in [plan], which must be fully paid.
  CompletedSale sale(Basket basket, PaymentPlan plan,
      {required int number, String? shiftId, String? staffId, String? staffName}) {
    if (basket.isEmpty) throw StateError('basket is empty');
    if (plan.totalCents != basket.totalCents) throw StateError('plan is for a different total');
    if (!plan.isPaid) throw StateError('not fully paid: ${plan.remainingCents} left');
    final saleId = _newId();
    final lines = [for (final l in basket.lines) ...SaleLineRecord.fromBasket(_newId, l)];
    return _build(saleId, lines, basket, plan, number, shiftId, staffId, staffName);
  }

  CompletedSale _build(String saleId, List<SaleLineRecord> lines, Basket basket, PaymentPlan plan, int number,
      String? shiftId, String? staffId, String? staffName) {
    final now = _clock();
    final started = basket.startedAt;
    return CompletedSale(
      id: saleId,
      number: number,
      lane: lane,
      registerId: registerId,
      shiftId: shiftId,
      createdAt: now,
      lines: lines,
      payments: List.unmodifiable(plan.payments),
      totalCents: basket.totalCents,
      gstCents: basket.gstCents,
      roundingCents: plan.roundingCents,
      memberId: basket.member?.id,
      memberName: basket.member?.name,
      ageVerified: basket.ageVerified,
      ageCheck: basket.ageVerified ? basket.ageCheck?.name : null,
      receiptKey: newReceiptKey(),
      note: basket.note,
      discountCents: basket.billDiscountCents,
      staffId: staffId,
      staffName: staffName,
      startedAt: started == null || started.isAfter(now) ? null : started,
    );
  }

  /// The refund for [request], paid back by [payment] (amount positive as
  /// handed back; it is stored negative). Cash is rounded to 5c.
  CompletedSale refund(
    ReturnRequest request, {
    required Tender tender,
    required int number,
    String? shiftId,
    String? approvedBy,
    String? reference,
    String? cardLabel,
    bool confirmedManually = false,
    String? memberId,
  }) {
    if (request.isEmpty) throw StateError('nothing to return');
    final total = request.totalCents;
    final rounding = tender == Tender.cash ? roundCash(total) - total : 0;
    final saleId = _newId();
    final lines = [
      for (final (l, q) in request.lines)
        SaleLineRecord(
          id: _newId(),
          productId: l.productId,
          name: l.name,
          quantity: -q,
          unitPriceCents: l.unitPriceCents,
          shelfPriceCents: l.shelfPriceCents,
          costCents: l.costCents,
          gstFree: l.gstFree,
          originalLineId: l.id,
          weightGrams: l.weightGrams,
          stockProductId: l.stockProductId,
          // Whole units of stock per item (a pack, or one weighed item).
          stockQuantity: l.stockQuantity == null ? null : -(l.stockQuantity! ~/ l.quantity) * q,
        )
    ];
    return CompletedSale(
      id: saleId,
      number: number,
      lane: lane,
      registerId: registerId,
      shiftId: shiftId,
      createdAt: _clock(),
      lines: lines,
      payments: [
        SalePayment(
          id: _newId(),
          tender: tender,
          amountCents: -(total + rounding),
          reference: reference,
          cardLabel: cardLabel,
          confirmedManually: confirmedManually,
        ),
      ],
      totalCents: -total,
      gstCents: -request.gstCents,
      roundingCents: -rounding,
      status: SaleStatus.refund,
      originalSaleId: request.original.id,
      approvedBy: approvedBy,
      memberId: memberId,
    );
  }

  /// Paying off a pay later account: a bill with no goods, the money
  /// taken, and a minus account payment for the same amount.
  CompletedSale accountPayment({
    required String memberId,
    required String memberName,
    required SalePayment paid,
    required int number,
    String? shiftId,
    String? staffId,
    String? staffName,
  }) {
    if (paid.amountCents <= 0) throw ArgumentError.value(paid.amountCents, 'amount');
    final saleId = _newId();
    return CompletedSale(
      id: saleId,
      number: number,
      lane: lane,
      registerId: registerId,
      shiftId: shiftId,
      createdAt: _clock(),
      lines: const [],
      payments: [
        paid,
        SalePayment(id: _newId(), tender: Tender.account, amountCents: -paid.amountCents),
      ],
      totalCents: 0,
      gstCents: 0,
      roundingCents: 0,
      memberId: memberId,
      memberName: memberName,
      receiptKey: newReceiptKey(),
      staffId: staffId,
      staffName: staffName,
    );
  }

  String newId() => _newId();
}

final _secure = Random.secure();

/// 16 random letters and digits (about 95 bits) for a receipt link.
String newReceiptKey() {
  const chars = 'abcdefghijkmnpqrstuvwxyz23456789';
  return String.fromCharCodes([for (var i = 0; i < 16; i++) chars.codeUnitAt(_secure.nextInt(chars.length))]);
}
