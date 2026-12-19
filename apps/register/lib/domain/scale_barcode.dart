/// What the 5-digit value on a scale label means. Australian deli and
/// produce scales print either the price or the weight; the store picks
/// which in Store and printer.
enum ScaleLabelValue {
  price('Price (cents)'),
  weight('Weight (grams)');

  const ScaleLabelValue(this.label);
  final String label;

  static ScaleLabelValue parse(String? s) =>
      ScaleLabelValue.values.firstWhere((v) => v.name == s, orElse: () => ScaleLabelValue.price);
}

/// A scanned scale label: the item's code (its PLU) and its price or weight.
class ScaleLabel {
  const ScaleLabel({required this.itemCode, this.priceCents, this.grams});
  final String itemCode;
  final int? priceCents;
  final int? grams;
}

/// Reads a price-embedded (variable measure) EAN-13 from a scale:
/// `2F IIIII VVVVV C`, where 2F is 20 to 29, IIIII the item code, VVVVV
/// the price in cents or weight in grams, and C the check digit. Null for
/// anything else, including a wrong check digit.
ScaleLabel? parseScaleLabel(String code, ScaleLabelValue value) {
  final c = code.trim();
  if (!RegExp(r'^2\d{12}$').hasMatch(c)) return null;
  final d = [for (final ch in c.split('')) int.parse(ch)];
  var sum = 0;
  for (var i = 0; i < 12; i++) {
    sum += d[i] * (i.isOdd ? 3 : 1);
  }
  if ((10 - sum % 10) % 10 != d[12]) return null;
  final item = c.substring(2, 7);
  final v = int.parse(c.substring(7, 12));
  if (v == 0) return null;
  return value == ScaleLabelValue.price
      ? ScaleLabel(itemCode: item, priceCents: v)
      : ScaleLabel(itemCode: item, grams: v);
}

/// The codes a scale label's item might be saved under: as printed
/// ("00123"), and without leading zeros ("123").
List<String> scaleItemCodes(String itemCode) {
  final trimmed = itemCode.replaceFirst(RegExp(r'^0+'), '');
  return {itemCode, if (trimmed.isNotEmpty) trimmed}.toList();
}

/// Kilograms typed by a cashier ("0.452", "1.2", ".5") as grams.
int? parseKg(String text) {
  final t = text.trim().replaceAll(',', '.');
  if (!RegExp(r'^\d{0,4}(\.\d{0,3})?$').hasMatch(t) || t.isEmpty || t == '.') return null;
  final parts = t.split('.');
  final whole = parts[0].isEmpty ? 0 : int.parse(parts[0]);
  final frac = parts.length > 1 ? parts[1].padRight(3, '0') : '000';
  final g = whole * 1000 + int.parse(frac);
  return g > 0 ? g : null;
}

/// Grams as "0.452 kg".
String formatKg(int grams) {
  final sign = grams < 0 ? '-' : '';
  final g = grams.abs();
  return '$sign${g ~/ 1000}.${(g % 1000).toString().padLeft(3, '0')} kg';
}
