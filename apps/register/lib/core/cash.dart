/// Australian cash. Coins 5c to $2, notes $5 to $100 (no 1c or 2c coins).
library;

import 'money.dart';

const coinDenominations = [5, 10, 20, 50, 100, 200];
const noteDenominations = [500, 1000, 2000, 5000, 10000];
const allDenominations = [...coinDenominations, ...noteDenominations];

/// What a cash customer owes: the total rounded to 5c, and the rounding
/// amount kept as its own figure so reports still add up to the cent.
class CashDue {
  CashDue(this.totalCents)
      : dueCents = roundCash(totalCents),
        roundingCents = roundCash(totalCents) - totalCents;
  final int totalCents;
  final int dueCents;
  final int roundingCents;

  /// Change for [tenderedCents], or null if not enough was handed over.
  int? changeFor(int tenderedCents) =>
      tenderedCents >= dueCents ? tenderedCents - dueCents : null;
}

/// Suggests note amounts a customer is likely to hand over, above [due]:
/// the next whole $5, $10, $20, $50 and $100, without repeats.
List<int> quickTenders(int dueCents) {
  final out = <int>{};
  for (final step in [500, 1000, 2000, 5000, 10000]) {
    out.add((dueCents ~/ step + 1) * step);
  }
  return out.toList()..sort();
}

/// The cash keypad, smallest first: dollars from $1 to $100, then cents.
const dollarKeys = [100, 200, 500, 1000, 2000, 5000, 10000];
const centKeys = [5, 10, 20, 50];

/// The fewest notes and coins for [cents] of change: "1 × \$10, 2 × 20c".
String changeBreakdown(int cents) {
  var left = cents;
  final parts = <String>[];
  for (final d in allDenominations.reversed) {
    final n = left ~/ d;
    if (n > 0) {
      parts.add('$n × ${denominationLabel(d)}');
      left -= n * d;
    }
  }
  return parts.join(', ');
}

/// "5c", "50c", "$2", "$100".
String denominationLabel(int cents) => cents < 100 ? '${cents}c' : '\$${cents ~/ 100}';
