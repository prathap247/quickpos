import 'dart:math';

final _secure = Random.secure();

/// A new store credit or gift card code: 12 random digits, the last one a
/// Luhn check digit.
String newGiftCardCode() {
  final digits = [for (var i = 0; i < 11; i++) _secure.nextInt(10)];
  if (digits.first == 0) digits[0] = 1 + _secure.nextInt(9);
  final body = digits.join();
  return '$body${luhnDigit(body)}';
}

/// The Luhn check digit for [body].
int luhnDigit(String body) {
  var sum = 0;
  var double = true;
  for (var i = body.length - 1; i >= 0; i--) {
    var d = body.codeUnitAt(i) - 48;
    if (double) {
      d *= 2;
      if (d > 9) d -= 9;
    }
    sum += d;
    double = !double;
  }
  return (10 - sum % 10) % 10;
}

/// A code typed or scanned at the till, tidied: letters and digits, 6 to
/// 32 long (printed cards from a supplier use their own numbering).
String? cleanGiftCardCode(String raw) {
  final c = raw.replaceAll(RegExp(r'[\s-]'), '').toUpperCase();
  if (!RegExp(r'^[A-Z0-9]{6,32}$').hasMatch(c)) return null;
  return c;
}

/// Balance on a card, from the server.
class GiftCardBalance {
  const GiftCardBalance(this.code, this.balanceCents, {this.exists = true});
  final String code;
  final int balanceCents;
  final bool exists;
}
