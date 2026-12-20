import 'dart:convert';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../domain/fuzzy.dart';
import '../domain/product.dart';
import 'product_repository.dart';

class SqliteProductRepository implements ProductRepository {
  SqliteProductRepository(this._db);
  final Database _db;

  static const _select = '''
    SELECT p.*, (SELECT group_concat(code, ' ') FROM barcodes b
                 WHERE b.product_id = p.id) AS codes
    FROM products p''';

  Product _fromRow(Map<String, Object?> r) => Product(
        id: r['id'] as String,
        name: r['name'] as String,
        priceCents: r['price_cents'] as int,
        costCents: r['cost_cents'] as int,
        memberPriceCents: r['member_price_cents'] as int?,
        gstFree: (r['gst_free'] as int) == 1,
        category: r['category'] as String?,
        barcodes: ((r['codes'] as String?) ?? '')
            .split(' ')
            .where((c) => c.isNotEmpty)
            .toList(),
        updatedAt: DateTime.tryParse(r['updated_at'] as String),
        reorderAt: r['reorder_at'] as int?,
        ageRestricted: (r['age_restricted'] as int? ?? 0) == 1,
        soldByWeight: (r['sold_by_weight'] as int? ?? 0) == 1,
        packOfId: r['pack_of'] as String?,
        packUnits: r['pack_units'] as int?,
        openPrice: (r['open_price'] as int? ?? 0) == 1,
      );

  @override
  Future<Product?> findByBarcode(String code) async {
    final rows = await _db.rawQuery(
        '$_select WHERE p.active = 1 AND p.id = '
        '(SELECT product_id FROM barcodes WHERE code = ?)',
        [code.trim()]);
    return rows.isEmpty ? null : _fromRow(rows.first);
  }

  @override
  Future<Product?> byId(String id) async {
    final rows = await _db.rawQuery('$_select WHERE p.active = 1 AND p.id = ?', [id]);
    return rows.isEmpty ? null : _fromRow(rows.first);
  }

  @override
  Future<List<Product>> search(String query, {int limit = 60}) async {
    final q = query.trim();
    if (q.isEmpty) {
      final rows = await _db.rawQuery(
          '$_select WHERE p.active = 1 ORDER BY p.name COLLATE NOCASE LIMIT ?',
          [limit]);
      return rows.map(_fromRow).toList();
    }
    // Every typed word must appear in the name; or the text is a barcode
    // prefix. LIKE wildcards in the input are escaped.
    final words = q.split(RegExp(r'\s+'));
    String esc(String s) =>
        s.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');
    final nameClause =
        words.map((_) => r"p.name LIKE ? ESCAPE '\'").join(' AND ');
    final rows = await _db.rawQuery(
      '$_select WHERE p.active = 1 AND (($nameClause) OR p.id IN '
      r"(SELECT product_id FROM barcodes WHERE code LIKE ? ESCAPE '\')) "
      'ORDER BY p.name COLLATE NOCASE LIMIT ?',
      [...words.map((w) => '%${esc(w)}%'), '${esc(q)}%', limit],
    );
    if (rows.isNotEmpty || !RegExp('[A-Za-z]').hasMatch(q)) return rows.map(_fromRow).toList();
    // Nothing matched exactly: forgive typos and missing spaces.
    final all = await _db.rawQuery('SELECT id, name FROM products WHERE active = 1');
    final ids = fuzzyMatch(q, {for (final r in all) r['id'] as String: r['name'] as String}, limit: limit);
    if (ids.isEmpty) return const [];
    final found = await _db.rawQuery(
        '$_select WHERE p.active = 1 AND p.id IN (${List.filled(ids.length, '?').join(',')})', ids);
    final byId = {for (final r in found) r['id'] as String: _fromRow(r)};
    return [for (final id in ids) ?byId[id]];
  }

  @override
  Future<void> upsertAll(Iterable<Product> products, {bool queueSync = true}) =>
      _upsert(products, queueSync: queueSync);

  @override
  Future<void> applyFromServer(Iterable<Product> active, Iterable<String> inactiveIds) async {
    await _upsert(active, queueSync: false);
    final ids = inactiveIds.toList();
    if (ids.isEmpty) return;
    await _db.transaction((txn) async {
      final b = txn.batch();
      for (final id in ids) {
        b.update('products', {'active': 0}, where: 'id = ?', whereArgs: [id]);
        b.delete('barcodes', where: 'product_id = ?', whereArgs: [id]);
      }
      await b.commit(noResult: true);
    });
  }

  Future<void> _upsert(Iterable<Product> products, {required bool queueSync}) async {
    final now = DateTime.now().toUtc().toIso8601String();
    await _db.transaction((txn) async {
      final batch = txn.batch();
      for (final p in products) {
        batch.rawInsert(
          '''INSERT INTO products (id, name, price_cents, cost_cents,
               member_price_cents, gst_free, category, active, updated_at, reorder_at, age_restricted,
               sold_by_weight, pack_of, pack_units, open_price)
             VALUES (?, ?, ?, ?, ?, ?, ?, 1, ?, ?, ?, ?, ?, ?, ?)
             ON CONFLICT(id) DO UPDATE SET name = excluded.name,
               price_cents = excluded.price_cents,
               cost_cents = excluded.cost_cents,
               member_price_cents = excluded.member_price_cents,
               gst_free = excluded.gst_free, category = excluded.category,
               active = 1, updated_at = excluded.updated_at,
               reorder_at = excluded.reorder_at, age_restricted = excluded.age_restricted,
               sold_by_weight = excluded.sold_by_weight, pack_of = excluded.pack_of,
               pack_units = excluded.pack_units, open_price = excluded.open_price''',
          [
            p.id, p.name, p.priceCents, p.costCents, p.memberPriceCents,
            p.gstFree ? 1 : 0, p.category,
            (p.updatedAt ?? DateTime.now()).toUtc().toIso8601String(),
            p.reorderAt,
            p.ageRestricted ? 1 : 0,
            p.soldByWeight ? 1 : 0,
            p.isPack ? p.packOfId : null,
            p.isPack ? p.packUnits : null,
            p.openPrice ? 1 : 0,
          ],
        );
        batch.delete('barcodes', where: 'product_id = ?', whereArgs: [p.id]);
        for (final code in p.barcodes) {
          batch.rawInsert(
              'INSERT OR REPLACE INTO barcodes (code, product_id) VALUES (?, ?)',
              [code, p.id]);
        }
        if (queueSync) {
          batch.insert('outbox', {'kind': 'product', 'payload': jsonEncode(p.toSyncJson()), 'created_at': now});
        }
      }
      await batch.commit(noResult: true);
    });
  }

  @override
  Future<int> count() async {
    final rows =
        await _db.rawQuery('SELECT COUNT(*) AS n FROM products WHERE active = 1');
    return rows.first['n'] as int;
  }
}
