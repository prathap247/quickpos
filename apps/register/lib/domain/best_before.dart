/// Best-before dates typed off the packet at receiving.
library;

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// Reads a date the Australian way, day first: "12/1", "12/01/27",
/// "12.1.2027", "12-01" or just digits "1201", "120127", "12012027".
/// Without a year it is the next 12 Jan from [today] (a date up to 30 days
/// back counts as this year, since stock can arrive already past it).
/// Null when blank, not a real date, more than 60 days back, or more than
/// 5 years ahead.
DateTime? parseBestBefore(String text, DateTime today) {
  final t = text.trim();
  if (t.isEmpty) return null;
  int? d, m, y;
  final parts = t.split(RegExp(r'[/.\-\s]+'));
  if (parts.length >= 2 && parts.length <= 3 && parts.every((p) => RegExp(r'^\d{1,4}$').hasMatch(p))) {
    d = int.parse(parts[0]);
    m = int.parse(parts[1]);
    if (parts.length == 3) y = int.parse(parts[2]);
  } else if (RegExp(r'^\d+$').hasMatch(t) && (t.length == 4 || t.length == 6 || t.length == 8)) {
    d = int.parse(t.substring(0, 2));
    m = int.parse(t.substring(2, 4));
    if (t.length > 4) y = int.parse(t.substring(4));
  } else {
    return null;
  }
  final day = DateTime(today.year, today.month, today.day);
  if (y != null && y < 100) y += 2000;
  DateTime? build(int year) {
    final r = DateTime(year, m!, d!);
    return r.year == year && r.month == m && r.day == d ? r : null;
  }

  DateTime? r;
  if (y != null) {
    r = build(y);
  } else {
    r = build(day.year);
    if (r != null && r.isBefore(day.subtract(const Duration(days: 30)))) r = build(day.year + 1);
  }
  if (r == null) return null;
  if (r.isBefore(day.subtract(const Duration(days: 60))) || r.isAfter(DateTime(day.year + 5, day.month, day.day))) return null;
  return r;
}

/// YYYY-MM-DD, as the server takes it.
String bestBeforeIso(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// "12 Jan 2027".
String bestBeforeText(DateTime d) => '${d.day} ${_months[d.month - 1]} ${d.year}';
