/// Money rules for QuickPOS. Every amount is an integer number of cents.
/// Never use doubles for money. The same rules live in the API
/// (apps/api/src/core/money.ts) and both are checked against
/// packages/core-spec/vectors.json.
library;

/// Integer division rounded half away from zero. [b] must be positive.
int roundDiv(int a, int b) {
  assert(b > 0);
  if (a >= 0) return (2 * a + b) ~/ (2 * b);
  return -((-2 * a + b) ~/ (2 * b));
}

/// GST contained in a GST-inclusive price (Australia, 10%): price / 11.
int gstIncluded(int priceCents) => roundDiv(priceCents, 11);

/// Price without GST. For GST-free goods the price is already ex GST.
int exGst(int priceCents, {required bool gstFree}) =>
    gstFree ? priceCents : priceCents - gstIncluded(priceCents);

/// Rounds a cash amount to the nearest 5 cents (no 1c or 2c coins).
/// Endings 1, 2 go down; 3, 4 go up to 5; 6, 7 go down to 5; 8, 9 go up.
/// Only the cash part of a total is rounded, never individual lines.
int roundCash(int cents) {
  if (cents < 0) return -roundCash(-cents);
  final r = cents % 5;
  return r <= 2 ? cents - r : cents + 5 - r;
}

/// Gross margin on the ex-GST sell price, in basis points (4000 = 40.00%).
/// Cost prices are stored ex GST, as suppliers invoice them.
/// Returns null when the sell price is zero.
int? marginBasisPoints({
  required int priceCents,
  required int costCents,
  required bool gstFree,
}) {
  final sell = exGst(priceCents, gstFree: gstFree);
  if (sell == 0) return null;
  final profit = sell - costCents;
  return roundDiv(profit * 10000, sell);
}

/// True when selling at [priceCents] would lose money against cost.
bool isBelowCost({
  required int priceCents,
  required int costCents,
  required bool gstFree,
}) =>
    exGst(priceCents, gstFree: gstFree) < costCents;

/// Formats cents as Australian dollars, e.g. 1234 -> "$12.34", -50 -> "-$0.50".
String formatCents(int cents) {
  final neg = cents < 0;
  final abs = cents.abs();
  final dollars = abs ~/ 100;
  final c = (abs % 100).toString().padLeft(2, '0');
  final d = dollars.toString().replaceAllMapped(
      RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
  return '${neg ? '-' : ''}\$$d.$c';
}

/// Formats basis points as a percent, e.g. 4000 -> "40.0%".
String formatBasisPoints(int? bp) {
  if (bp == null) return '—';
  final neg = bp < 0;
  final tenths = roundDiv(bp.abs(), 10);
  return '${neg ? '-' : ''}${tenths ~/ 10}.${tenths % 10}%';
}

/// Parses a dollar string typed by staff ("12", "12.5", "$12.50") into cents.
/// Returns null if the text is not a valid amount.
int? parseDollars(String text) {
  final t = text.trim().replaceAll('\$', '').replaceAll(',', '');
  final m = RegExp(r'^(\d{0,7})(?:\.(\d{0,2}))?$').firstMatch(t);
  if (m == null || t.isEmpty || t == '.') return null;
  final whole = int.parse(m.group(1)!.isEmpty ? '0' : m.group(1)!);
  final frac = (m.group(2) ?? '').padRight(2, '0');
  return whole * 100 + int.parse(frac);
}

/// The sell price (including GST unless [gstFree]) that keeps [marginBp] at
/// [costCents], rounded up to end in 9 cents (3.42 becomes 3.49). Null for
/// a margin of 100% or more. Matches the owner page's suggestion.
int? priceForMargin({required int costCents, required int marginBp, required bool gstFree}) {
  if (marginBp >= 10000) return null;
  final ex = (costCents * 10000 + (10000 - marginBp) - 1) ~/ (10000 - marginBp);
  final incl = gstFree ? ex : (ex * 11 + 9) ~/ 10;
  return (incl + 10) ~/ 10 * 10 - 1;
}

/// A bill, refund or order number as printed: six digits, in order
/// (000001, 000002 …), the same on screen, on the receipt and on the owner site.
String billNo(int n) => n.toString().padLeft(6, '0');

/// A bill with its till (lane) in front, supermarket style: 01-000123.
/// Each till counts its own bills, so the lane tells two 000123s apart.
String laneBillNo(int lane, int n) => lane > 0 ? '${lane.toString().padLeft(2, '0')}-${billNo(n)}' : billNo(n);

/// Reads "01-000123", "000123" or "123": the lane (null if not typed) and
/// the bill number, or null when it is not a bill number.
(int?, int)? parseBillNo(String text) {
  final m = RegExp(r'^\s*(?:(\d{1,2})\s*-\s*)?(\d{1,9})\s*$').firstMatch(text);
  if (m == null) return null;
  return (m.group(1) == null ? null : int.parse(m.group(1)!), int.parse(m.group(2)!));
}
