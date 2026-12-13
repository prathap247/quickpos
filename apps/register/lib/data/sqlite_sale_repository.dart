import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../domain/sale.dart';
import 'sale_repository.dart';

class SqliteSaleRepository implements SaleRepository {
  SqliteSaleRepository(this._db);
  final Database _db;

  @override
  Future<void> save(CompletedSale sale) => _db.transaction((txn) async {
        final created = sale.createdAt.toUtc().toIso8601String();
        final inserted = await txn.rawInsert(
          '''INSERT OR IGNORE INTO sales (id, status, total_cents, gst_cents,
               rounding_cents, created_at, number, register_id, shift_id)
             VALUES (?, 'completed', ?, ?, ?, ?, ?, ?, ?)''',
          [sale.id, sale.totalCents, sale.gstCents, sale.roundingCents, created,
            sale.number, sale.registerId, sale.shiftId],
        );
        if (inserted == 0) return; // already saved
        final b = txn.batch();
        for (final l in sale.lines) {
          b.insert('sale_lines', {
            'id': l.id, 'sale_id': sale.id, 'product_id': l.productId,
            'name': l.name, 'quantity': l.quantity,
            'unit_price_cents': l.unitPriceCents,
            'shelf_price_cents': l.shelfPriceCents,
            'cost_cents': l.costCents, 'gst_free': l.gstFree ? 1 : 0,
          });
        }
        for (final p in sale.payments) {
          b.insert('payments', {
            'id': p.id, 'sale_id': sale.id, 'tender': p.tender.name,
            'amount_cents': p.amountCents, 'tendered_cents': p.tenderedCents,
            'change_cents': p.changeCents, 'in_drawer': p.inDrawer ? 1 : 0,
            'reference': p.reference, 'card_label': p.cardLabel,
            'moto': p.moto ? 1 : 0, 'confirmed_manually': p.confirmedManually ? 1 : 0,
          });
        }
        b.insert('outbox', {
          'kind': 'sale',
          'payload': sale.toSyncPayload(),
          'created_at': created,
        });
        await b.commit(noResult: true);
      });

  @override
  Future<int> nextNumber() async {
    final r = await _db.rawQuery('SELECT COALESCE(MAX(number), 0) + 1 AS n FROM sales');
    return r.first['n'] as int;
  }

  @override
  Future<List<SaleSummary>> recent({int limit = 50}) async {
    final rows = await _db.rawQuery(
        'SELECT id, number, created_at, total_cents FROM sales ORDER BY created_at DESC LIMIT ?',
        [limit]);
    return [
      for (final r in rows)
        SaleSummary(r['id'] as String, (r['number'] as int?) ?? 0,
            DateTime.parse(r['created_at'] as String), r['total_cents'] as int)
    ];
  }

  @override
  Future<int> pendingSyncCount() async {
    final r = await _db.rawQuery('SELECT COUNT(*) AS n FROM outbox WHERE sent_at IS NULL');
    return r.first['n'] as int;
  }

  /// Register id, made once on first run and kept.
  static Future<String> registerId(Database db, String Function() newId) async {
    final r = await db.query('settings', where: 'key = ?', whereArgs: ['register_id']);
    if (r.isNotEmpty) return r.first['value'] as String;
    final id = newId();
    await db.insert('settings', {'key': 'register_id', 'value': id});
    return id;
  }
}
