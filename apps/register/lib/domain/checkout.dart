import 'package:uuid/uuid.dart';

import '../core/cash.dart';
import 'basket.dart';
import 'payment_plan.dart';
import 'sale.dart';

/// Turns the basket into a completed cash sale. Ids are UUID v7, made on
/// the register, so the API can safely ignore a sale it already has.
class Checkout {
  Checkout({required this.registerId, String Function()? newId, DateTime Function()? clock})
      : _newId = newId ?? const Uuid().v7,
        _clock = clock ?? DateTime.now;

  final String registerId;
  final String Function() _newId;
  final DateTime Function() _clock;

  /// A sale paid by one cash tender.
  CompletedSale cashSale(Basket basket, {required int tenderedCents, required int number, String? shiftId}) {
    if (basket.isEmpty) throw StateError('basket is empty');
    final due = CashDue(basket.totalCents);
    if (due.changeFor(tenderedCents) == null) {
      throw ArgumentError.value(tenderedCents, 'tenderedCents', 'less than ${due.dueCents}');
    }
    // Ids in the order sale, lines, payment (the shared sync example relies on it).
    final saleId = _newId();
    final lines = [for (final l in basket.lines) SaleLineRecord.fromBasket(_newId(), l)];
    final plan = PaymentPlan(basket.totalCents)..addCash(_newId(), tenderedCents);
    return _build(saleId, lines, basket, plan, number, shiftId);
  }

  /// A sale paid by everything in [plan], which must be fully paid.
  CompletedSale sale(Basket basket, PaymentPlan plan, {required int number, String? shiftId}) {
    if (basket.isEmpty) throw StateError('basket is empty');
    if (plan.totalCents != basket.totalCents) throw StateError('plan is for a different total');
    if (!plan.isPaid) throw StateError('not fully paid: ${plan.remainingCents} left');
    final saleId = _newId();
    final lines = [for (final l in basket.lines) SaleLineRecord.fromBasket(_newId(), l)];
    return _build(saleId, lines, basket, plan, number, shiftId);
  }

  CompletedSale _build(
      String saleId, List<SaleLineRecord> lines, Basket basket, PaymentPlan plan, int number, String? shiftId) {
    return CompletedSale(
      id: saleId,
      number: number,
      registerId: registerId,
      shiftId: shiftId,
      createdAt: _clock(),
      lines: lines,
      payments: List.unmodifiable(plan.payments),
      totalCents: basket.totalCents,
      gstCents: basket.gstCents,
      roundingCents: plan.roundingCents,
    );
  }

  String newId() => _newId();
}
