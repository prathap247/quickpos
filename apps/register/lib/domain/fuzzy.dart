import 'dart:math';

/// Forgiving product search, used when the exact search finds nothing:
/// "cocacola" finds "Coca-Cola", "chese" finds "Cheese", "mlk" finds
/// "Milk". Each typed word must match a word of the name closely; names
/// are ranked by how close.
///
/// Returns the ids of [names] (id -> name) that match, best first.
List<String> fuzzyMatch(String query, Map<String, String> names, {int limit = 60}) {
  final words = _words(query);
  if (words.isEmpty) return const [];
  final joined = words.join();
  final scored = <(String, int, String)>[];
  for (final e in names.entries) {
    final nameWords = _words(e.value);
    if (nameWords.isEmpty) continue;
    final nameJoined = nameWords.join();
    int? score;
    // Spaces typed in the wrong place: "coca cola" vs "cocacola" and back.
    if (joined.length >= 4 && nameJoined.contains(joined)) score = 1;
    if (score == null) {
      var total = 0;
      for (final w in words) {
        final best = _bestWord(w, nameWords);
        if (best == null) {
          total = -1;
          break;
        }
        total += best;
      }
      if (total >= 0) score = total;
    }
    if (score != null) scored.add((e.key, score, e.value.toLowerCase()));
  }
  scored.sort((a, b) {
    final c = a.$2.compareTo(b.$2);
    return c != 0 ? c : a.$3.compareTo(b.$3);
  });
  return [for (final s in scored.take(limit)) s.$1];
}

List<String> _words(String s) =>
    s.toLowerCase().split(RegExp(r'[^a-z0-9]+')).where((w) => w.isNotEmpty).toList();

/// How far [w] is from its closest word in [nameWords] (0 = a word starts
/// with it), or null when none is close enough.
int? _bestWord(String w, List<String> nameWords) {
  int? best;
  for (final n in nameWords) {
    int? d;
    if (n.startsWith(w) || (w.length >= 3 && n.contains(w))) {
      d = 0;
    } else if (w.length >= 3) {
      // Compare with the start of the name word, so "chees" ~ "cheese".
      final head = n.length > w.length + 1 ? n.substring(0, w.length + 1) : n;
      final dist = min(_distance(w, n), _distance(w, head));
      if (dist <= _allowed(w.length)) d = dist;
      // Letters left out: "mlk" in "milk", "chkn" in "chicken".
      if (d == null && _isSubsequence(w, n) && w[0] == n[0] && w.length * 2 >= n.length) d = 2;
    }
    if (d != null && (best == null || d < best)) best = d;
  }
  return best;
}

int _allowed(int length) => length <= 4 ? 1 : 2;

bool _isSubsequence(String w, String n) {
  var i = 0;
  for (var j = 0; j < n.length && i < w.length; j++) {
    if (n[j] == w[i]) i++;
  }
  return i == w.length;
}

/// Edit distance with swapped neighbours counting as one edit ("chesee").
int _distance(String a, String b) {
  final m = a.length, n = b.length;
  final d = List.generate(m + 1, (_) => List.filled(n + 1, 0));
  for (var i = 0; i <= m; i++) {
    d[i][0] = i;
  }
  for (var j = 0; j <= n; j++) {
    d[0][j] = j;
  }
  for (var i = 1; i <= m; i++) {
    for (var j = 1; j <= n; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      var v = min(min(d[i - 1][j] + 1, d[i][j - 1] + 1), d[i - 1][j - 1] + cost);
      if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1]) v = min(v, d[i - 2][j - 2] + 1);
      d[i][j] = v;
    }
  }
  return d[m][n];
}
