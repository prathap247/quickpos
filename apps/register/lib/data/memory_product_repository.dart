import '../domain/fuzzy.dart';
import '../domain/product.dart';
import 'product_repository.dart';

/// Catalogue held in memory. Used by the web preview (no SQLite there)
/// and by widget tests.
class MemoryProductRepository implements ProductRepository {
  MemoryProductRepository([Iterable<Product> items = const []]) {
    upsertAllSync(items);
  }

  final _items = <String, Product>{};

  void upsertAllSync(Iterable<Product> products) {
    for (final p in products) {
      _items[p.id] = p;
    }
  }

  List<Product> get _sorted => _items.values.toList()
    ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  @override
  Future<Product?> findByBarcode(String code) async {
    final c = code.trim();
    for (final p in _items.values) {
      if (p.barcodes.contains(c)) return p;
    }
    return null;
  }

  @override
  Future<Product?> byId(String id) async => _items[id];

  @override
  Future<List<Product>> search(String query, {int limit = 60}) async {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return _sorted.take(limit).toList();
    final words = q.split(RegExp(r'\s+'));
    final exact = _sorted
        .where((p) =>
            words.every((w) => p.name.toLowerCase().contains(w)) ||
            p.barcodes.any((b) => b.startsWith(q)))
        .take(limit)
        .toList();
    if (exact.isNotEmpty || !RegExp('[a-z]').hasMatch(q)) return exact;
    return [for (final id in fuzzyMatch(q, {for (final p in _sorted) p.id: p.name}, limit: limit)) _items[id]!];
  }

  @override
  Future<void> upsertAll(Iterable<Product> products, {bool queueSync = true}) async =>
      upsertAllSync(products);

  @override
  Future<void> applyFromServer(Iterable<Product> active, Iterable<String> inactiveIds) async {
    upsertAllSync(active);
    for (final id in inactiveIds) {
      _items.remove(id);
    }
  }

  @override
  Future<int> count() async => _items.length;
}
