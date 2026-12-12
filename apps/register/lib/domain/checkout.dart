import 'package:uuid/uuid.dart';

import '../core/cash.dart';
import 'basket.dart';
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

  CompletedSale cashSale(Basket basket, {required int tenderedCents, required int number, String? shiftId}) {
    if (basket.isEmpty) throw StateError('basket is empty');
    final due = CashDue(basket.totalCents);
    final change = due.changeFor(tenderedCents);
    if (change == null) {
      throw ArgumentError.value(tenderedCents, 'tenderedCents', 'less than ${due.dueCents}');
    }
    return CompletedSale(
      id: _newId(),
      number: number,
      registerId: registerId,
      shiftId: shiftId,
      createdAt: _clock(),
      lines: [for (final l in basket.lines) SaleLineRecord.fromBasket(_newId(), l)],
      payments: [
        SalePayment(
          id: _newId(),
          tender: Tender.cash,
          amountCents: due.dueCents,
          tenderedCents: tenderedCents,
          changeCents: change,
        ),
      ],
      totalCents: basket.totalCents,
      gstCents: basket.gstCents,
      roundingCents: due.roundingCents,
    );
  }
}
