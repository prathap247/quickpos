import '../core/cash.dart';
import 'sale.dart';

/// The payments taken so far for one sale, possibly split across tenders.
/// Card, transfer and delivery pay exact cents. Cash that settles the rest
/// is rounded to 5c; cash handed over as part payment is not.
class PaymentPlan {
  PaymentPlan(this.totalCents);
  final int totalCents;
  final List<SalePayment> payments = [];
  int roundingCents = 0;

  int get paidCents => payments.fold(0, (s, p) => s + p.amountCents);
  int get remainingCents => totalCents + roundingCents - paidCents;
  bool get isPaid => payments.isNotEmpty && remainingCents == 0;

  /// What cash would settle the rest: the remaining amount rounded to 5c.
  CashDue get cashDue => CashDue(remainingCents);

  /// Cash handed over. Enough to settle: rounding and change apply.
  /// Less: taken as a part payment, the rest still to pay.
  SalePayment addCash(String id, int tenderedCents) {
    if (isPaid) throw StateError('already paid');
    if (tenderedCents <= 0) throw ArgumentError.value(tenderedCents, 'tenderedCents');
    final due = cashDue;
    final SalePayment p;
    if (tenderedCents >= due.dueCents) {
      roundingCents += due.roundingCents;
      p = SalePayment(
        id: id,
        tender: Tender.cash,
        amountCents: due.dueCents,
        tenderedCents: tenderedCents,
        changeCents: tenderedCents - due.dueCents,
      );
    } else {
      p = SalePayment(id: id, tender: Tender.cash, amountCents: tenderedCents, tenderedCents: tenderedCents);
    }
    payments.add(p);
    return p;
  }

  /// Settles cash when the rest rounds to nothing (1c or 2c left).
  void settleRounding() {
    final due = cashDue;
    if (due.dueCents == 0 && remainingCents != 0) roundingCents += due.roundingCents;
  }

  /// Cash rounded down by hand to a multiple of [stepCents] (10c, 50c or
  /// $1) when the drawer has no small change. Always in the customer's
  /// favour, at most 95c, and kept with the 5c rounding so reports add up.
  /// Returns the cents taken off, or 0 when nothing changes.
  int roundOff(int stepCents) {
    if (!const [10, 50, 100].contains(stepCents)) throw ArgumentError.value(stepCents, 'stepCents');
    final due = cashDue.dueCents;
    final target = due - due % stepCents;
    if (target <= 0 || target == due) return 0;
    final off = due - target;
    roundingCents += target - remainingCents;
    manualRoundOffCents += off;
    return off;
  }

  /// What [roundOff] took off so far.
  int manualRoundOffCents = 0;

  /// A card payment of [card]'s amount for the bill plus [cashOutCents]
  /// handed over from the drawer. Saves the card for the full amount
  /// charged and a cash payment of minus the cash out.
  void addCardWithCashOut(SalePayment card, {required String cashOutId, required int cashOutCents}) {
    if (card.tender != Tender.card) throw ArgumentError('cash out needs a card payment');
    if (cashOutCents <= 0) {
      add(card);
      return;
    }
    if (card.amountCents <= 0 || card.amountCents > remainingCents) {
      throw ArgumentError.value(card.amountCents, 'amountCents', 'must be 1..$remainingCents');
    }
    payments.add(SalePayment(
      id: card.id,
      tender: Tender.card,
      amountCents: card.amountCents + cashOutCents,
      reference: card.reference,
      cardLabel: card.cardLabel,
      moto: card.moto,
      confirmedManually: card.confirmedManually,
    ));
    payments.add(SalePayment(id: cashOutId, tender: Tender.cash, amountCents: -cashOutCents, cashOut: true));
  }

  /// Card, bank transfer or delivery platform, for at most what is left.
  SalePayment add(SalePayment p) {
    if (p.tender == Tender.cash) throw ArgumentError('use addCash');
    if (p.amountCents <= 0 || p.amountCents > remainingCents) {
      throw ArgumentError.value(p.amountCents, 'amountCents', 'must be 1..$remainingCents');
    }
    payments.add(p);
    return p;
  }
}
