import 'dart:convert';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../domain/sale.dart';
import '../domain/stock.dart';
import 'sale_repository.dart';

/// Stock on hand and the changes behind it.
abstract class StockRepository {
  /// On hand for each of [productIds]; products never moved are 0.
  Future<Map<String, int>> onHand(Iterable<String> productIds);

  /// Saves a delivery, adjustment or count, and queues it for the API.
  Future<void> record(StockMove move);

  /// Latest deliveries, adjustments and counts, newest first.
  Future<List<StockMoveView>> recent({int limit = 50, String? productId});

  /// The store's low stock level, for products without their own.
  Future<int> lowStockDefault();
}

/// Running low: at or below the product's alert level (or the store's), but not out.
bool isLow(int onHand, int? reorderAt, int storeDefault) => onHand > 0 && onHand <= (reorderAt ?? storeDefault);

const defaultLowStock = 5;

/// Moves for a sale: each line takes its quantity out (a refund's negative
/// lines put it back).
List<StockMove> movesForSale(CompletedSale sale) => [
      for (final l in sale.lines)
        if (l.stockQty != 0)
          StockMove(
            id: 'sm-${l.id}',
            productId: l.stockProduct,
            quantity: -l.stockQty,
            reason: sale.isRefund ? StockReason.refund : StockReason.sale,
            refId: sale.id,
            createdAt: sale.createdAt,
          ),
    ];

/// In memory: browser preview and tests. Sales come from [sales].
class MemoryStockRepository implements StockRepository {
  MemoryStockRepository(this.sales, {Map<String, int> start = const {}, this.names = const {}, this.lowDefault = defaultLowStock})
      : _start = Map.of(start);

  final MemorySaleRepository sales;
  final Map<String, int> _start;
  final Map<String, String> names;
  final int lowDefault;
  final moves = <StockMove>[];

  @override
  Future<int> lowStockDefault() async => lowDefault;

  @override
  Future<Map<String, int>> onHand(Iterable<String> productIds) async {
    final ids = productIds.toSet();
    final out = {for (final id in ids) id: _start[id] ?? 0};
    for (final m in [for (final s in sales.sales) ...movesForSale(s), ...moves]) {
      if (ids.contains(m.productId)) out[m.productId] = out[m.productId]! + m.quantity;
    }
    return out;
  }

  @override
  Future<void> record(StockMove move) async {
    if (!moves.any((m) => m.id == move.id)) moves.add(move);
  }

  @override
  Future<List<StockMoveView>> recent({int limit = 50, String? productId}) async => moves.reversed
      .where((m) => productId == null || m.productId == productId)
      .take(limit)
      .map((m) => StockMoveView(m, names[m.productId] ?? m.productId))
      .toList();
}

class SqliteStockRepository implements StockRepository {
  SqliteStockRepository(this._db);
  final Database _db;

  /// Pulled from the server with the stock levels.
  @override
  Future<int> lowStockDefault() async {
    final r = await _db.query('settings', where: 'key = ?', whereArgs: ['low_stock_default']);
    return r.isEmpty ? defaultLowStock : int.tryParse(r.first['value'] as String) ?? defaultLowStock;
  }

  /// Adds the moves inside the sale's own transaction (SqliteSaleRepository).
  static void addSaleMoves(Batch b, CompletedSale sale) {
    for (final m in movesForSale(sale)) {
      b.insert('stock_moves', _row(m), conflictAlgorithm: ConflictAlgorithm.ignore);
    }
  }

  static Map<String, Object?> _row(StockMove m) => {
        'id': m.id,
        'product_id': m.productId,
        'quantity': m.quantity,
        'reason': m.reason.name,
        'ref_id': m.refId,
        'note': m.note,
        'staff_name': m.staffName,
        'unit_cost_cents': m.unitCostCents,
        'created_at': m.createdAt.toUtc().toIso8601String(),
        'synced': 0,
      };

  @override
  Future<Map<String, int>> onHand(Iterable<String> productIds) async {
    final ids = productIds.toSet().toList();
    final out = {for (final id in ids) id: 0};
    // SQLite allows 999 parameters on older Android builds.
    for (var i = 0; i < ids.length; i += 400) {
      final part = ids.sublist(i, i + 400 > ids.length ? ids.length : i + 400);
      final marks = List.filled(part.length, '?').join(',');
      final rows = await _db.rawQuery('''
        SELECT id, SUM(q) AS q FROM (
          SELECT product_id AS id, on_hand AS q FROM stock_levels WHERE product_id IN ($marks)
          UNION ALL
          SELECT product_id AS id, quantity AS q FROM stock_moves WHERE synced <> 1 AND product_id IN ($marks)
        ) GROUP BY id''', [...part, ...part]);
      for (final r in rows) {
        out[r['id'] as String] = (r['q'] as num).toInt();
      }
    }
    return out;
  }

  @override
  Future<void> record(StockMove move) => _db.transaction((txn) async {
        final n = await txn.insert('stock_moves', _row(move), conflictAlgorithm: ConflictAlgorithm.ignore);
        if (n == 0) return;
        await txn.insert('outbox', {
          'kind': 'stock',
          'payload': jsonEncode(move.toSyncJson()),
          'created_at': move.createdAt.toUtc().toIso8601String(),
        });
      });

  @override
  Future<List<StockMoveView>> recent({int limit = 50, String? productId}) async {
    final rows = await _db.rawQuery('''
      SELECT m.*, COALESCE(p.name, m.product_id) AS product_name FROM stock_moves m
      LEFT JOIN products p ON p.id = m.product_id
      WHERE m.reason IN ('receive', 'adjust', 'stocktake') ${productId == null ? '' : 'AND m.product_id = ?'}
      ORDER BY m.created_at DESC LIMIT ?''', [?productId, limit]);
    return [
      for (final r in rows)
        StockMoveView(
          StockMove(
            id: r['id'] as String,
            productId: r['product_id'] as String,
            quantity: r['quantity'] as int,
            reason: StockReason.values.byName(r['reason'] as String),
            refId: r['ref_id'] as String?,
            note: r['note'] as String?,
            staffName: r['staff_name'] as String?,
            unitCostCents: r['unit_cost_cents'] as int?,
            createdAt: DateTime.parse(r['created_at'] as String),
          ),
          r['product_name'] as String,
        )
    ];
  }

  /// The server accepted these sales and moves (synced = 2). They count
  /// locally until the next levels pulled from the server include them.
  static Future<void> markSent(DatabaseExecutor db, {Iterable<String> saleIds = const [], Iterable<String> moveIds = const []}) async {
    final b = db.batch();
    for (final id in saleIds) {
      b.update('stock_moves', {'synced': 2}, where: 'ref_id = ? AND synced = 0', whereArgs: [id]);
    }
    for (final id in moveIds) {
      b.update('stock_moves', {'synced': 2}, where: 'id = ? AND synced = 0', whereArgs: [id]);
    }
    await b.commit(noResult: true);
  }

  /// Replaces the server's levels. They were pulled after pushing, so they
  /// include every sent move: those stop counting on their own (synced = 1).
  static Future<void> applyLevels(Database db, Map<String, int> levels) => db.transaction((txn) async {
        await txn.update('stock_moves', {'synced': 1}, where: 'synced = 2');
        await txn.delete('stock_levels');
        final b = txn.batch();
        levels.forEach((id, q) => b.insert('stock_levels', {'product_id': id, 'on_hand': q}));
        await b.commit(noResult: true);
      });
}
