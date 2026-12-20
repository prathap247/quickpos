import 'dart:convert';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../domain/sale.dart';
import '../domain/shift.dart';
import 'sale_repository.dart';
import 'staff_repository.dart';
import 'stock_repository.dart';

class SqliteSaleRepository implements SaleRepository {
  SqliteSaleRepository(this._db);
  final Database _db;

  @override
  Future<void> save(CompletedSale sale) => _db.transaction((txn) async {
        final created = sale.createdAt.toUtc().toIso8601String();
        final inserted = await txn.rawInsert(
          '''INSERT OR IGNORE INTO sales (id, status, total_cents, gst_cents,
               rounding_cents, created_at, number, register_id, shift_id,
               original_sale_id, approved_by, member_id, member_name, age_verified,
               age_check, receipt_key, note, discount_cents, staff_name, lane)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)''',
          [sale.id, sale.status.name, sale.totalCents, sale.gstCents, sale.roundingCents, created,
            sale.number, sale.registerId, sale.shiftId, sale.originalSaleId, sale.approvedBy,
            sale.memberId, sale.memberName, sale.ageVerified ? 1 : 0, sale.ageCheck, sale.receiptKey,
            sale.note, sale.discountCents, sale.staffName, sale.lane],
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
            'original_line_id': l.originalLineId,
            'price_note': l.priceNote,
            'weight_grams': l.weightGrams,
            'stock_product_id': l.stockProductId,
            'stock_quantity': l.stockQuantity,
            'gift_card_code': l.giftCardCode,
          });
        }
        for (final p in sale.payments) {
          b.insert('payments', {
            'id': p.id, 'sale_id': sale.id, 'tender': p.tender.name,
            'amount_cents': p.amountCents, 'tendered_cents': p.tenderedCents,
            'change_cents': p.changeCents, 'in_drawer': p.inDrawer ? 1 : 0,
            'reference': p.reference, 'card_label': p.cardLabel,
            'moto': p.moto ? 1 : 0, 'confirmed_manually': p.confirmedManually ? 1 : 0,
            'cash_out': p.cashOut ? 1 : 0,
          });
        }
        SqliteStockRepository.addSaleMoves(b, sale);
        b.insert('outbox', {
          'kind': 'sale',
          'payload': sale.toSyncPayload(),
          'created_at': created,
        });
        await b.commit(noResult: true);
      });

  @override
  Future<void> logRefusal(AgeRefusal r) => _db.insert('outbox', {
        'kind': 'refusal',
        'payload': jsonEncode(r.toSyncJson()),
        'created_at': r.at.toUtc().toIso8601String(),
      });

  @override
  Future<List<String>> topProductIds({required DateTime since, required int hour, int limit = 12}) async {
    final rows = await _db.rawQuery(
      '''SELECT l.product_id AS id, COUNT(DISTINCT s.id) AS n
           FROM sales s JOIN sale_lines l ON l.sale_id = s.id
          WHERE s.status = 'completed' AND s.created_at >= ?
            AND ABS(CAST(strftime('%H', s.created_at, 'localtime') AS INTEGER) - ?) <= 1
          GROUP BY l.product_id ORDER BY n DESC, l.product_id LIMIT ?''',
      [since.toUtc().toIso8601String(), hour, limit],
    );
    return [for (final r in rows) r['id'] as String];
  }

  @override
  Future<int> nextNumber() async {
    final r = await _db.rawQuery('SELECT COALESCE(MAX(number), 0) + 1 AS n FROM sales');
    return r.first['n'] as int;
  }

  @override
  Future<List<SaleSummary>> recent({int limit = 50, int? number}) async {
    final rows = await _db.query('sales',
        columns: ['id', 'number', 'created_at', 'total_cents', 'status'],
        where: number == null ? null : 'number = ?',
        whereArgs: number == null ? null : [number],
        orderBy: 'created_at DESC',
        limit: limit);
    return [
      for (final r in rows)
        SaleSummary(r['id'] as String, (r['number'] as int?) ?? 0,
            DateTime.parse(r['created_at'] as String), r['total_cents'] as int,
            isRefund: r['status'] == 'refund')
    ];
  }

  @override
  Future<CompletedSale?> byId(String id) async {
    final s = await _db.query('sales', where: 'id = ?', whereArgs: [id]);
    if (s.isEmpty) return null;
    final lines = await _db.query('sale_lines', where: 'sale_id = ?', whereArgs: [id], orderBy: 'rowid');
    final pays = await _db.query('payments', where: 'sale_id = ?', whereArgs: [id], orderBy: 'rowid');
    return _sale(s.first, lines, pays);
  }

  @override
  Future<List<CompletedSale>> between(DateTime from, DateTime to) async {
    final args = [from.toUtc().toIso8601String(), to.toUtc().toIso8601String()];
    final sales = await _db.query('sales',
        where: 'created_at >= ? AND created_at < ?', whereArgs: args, orderBy: 'created_at DESC');
    const inRange = 'sale_id IN (SELECT id FROM sales WHERE created_at >= ? AND created_at < ?)';
    final lines = await _db.query('sale_lines', where: inRange, whereArgs: args, orderBy: 'rowid');
    final pays = await _db.query('payments', where: inRange, whereArgs: args, orderBy: 'rowid');
    final linesBy = <String, List<Map<String, Object?>>>{};
    for (final l in lines) {
      (linesBy[l['sale_id'] as String] ??= []).add(l);
    }
    final paysBy = <String, List<Map<String, Object?>>>{};
    for (final p in pays) {
      (paysBy[p['sale_id'] as String] ??= []).add(p);
    }
    return [
      for (final r in sales) _sale(r, linesBy[r['id']] ?? const [], paysBy[r['id']] ?? const []),
    ];
  }

  @override
  Future<void> logDrawerOpen(DrawerOpen d) => _db.insert('outbox', {
        'kind': 'drawer',
        'payload': jsonEncode(d.toSyncJson()),
        'created_at': d.at.toUtc().toIso8601String(),
      });

  static CompletedSale _sale(
      Map<String, Object?> r, List<Map<String, Object?>> lines, List<Map<String, Object?>> pays) {
    final id = r['id'] as String;
    return CompletedSale(
      id: id,
      note: r['note'] as String?,
      discountCents: r['discount_cents'] as int? ?? 0,
      staffName: r['staff_name'] as String?,
      lane: r['lane'] as int? ?? 0,
      number: (r['number'] as int?) ?? 0,
      registerId: (r['register_id'] as String?) ?? '',
      shiftId: r['shift_id'] as String?,
      createdAt: DateTime.parse(r['created_at'] as String),
      status: SaleStatus.values.byName(r['status'] as String),
      originalSaleId: r['original_sale_id'] as String?,
      approvedBy: r['approved_by'] as String?,
      memberId: r['member_id'] as String?,
      memberName: r['member_name'] as String?,
      ageVerified: (r['age_verified'] as int? ?? 0) == 1,
      ageCheck: r['age_check'] as String?,
      receiptKey: r['receipt_key'] as String?,
      totalCents: r['total_cents'] as int,
      gstCents: r['gst_cents'] as int,
      roundingCents: r['rounding_cents'] as int,
      lines: [
        for (final l in lines)
          SaleLineRecord(
            id: l['id'] as String,
            productId: l['product_id'] as String,
            name: l['name'] as String,
            quantity: l['quantity'] as int,
            unitPriceCents: l['unit_price_cents'] as int,
            shelfPriceCents: l['shelf_price_cents'] as int,
            costCents: l['cost_cents'] as int,
            gstFree: (l['gst_free'] as int) == 1,
            originalLineId: l['original_line_id'] as String?,
            priceNote: l['price_note'] as String?,
            weightGrams: l['weight_grams'] as int?,
            stockProductId: l['stock_product_id'] as String?,
            stockQuantity: l['stock_quantity'] as int?,
            giftCardCode: l['gift_card_code'] as String?,
          )
      ],
      payments: [
        for (final p in pays)
          SalePayment(
            id: p['id'] as String,
            tender: Tender.values.byName(p['tender'] as String),
            amountCents: p['amount_cents'] as int,
            tenderedCents: p['tendered_cents'] as int?,
            changeCents: p['change_cents'] as int,
            reference: p['reference'] as String?,
            cardLabel: p['card_label'] as String?,
            moto: (p['moto'] as int) == 1,
            confirmedManually: (p['confirmed_manually'] as int) == 1,
            cashOut: (p['cash_out'] as int? ?? 0) == 1,
          )
      ],
    );
  }

  @override
  Future<Map<String, int>> returnedQuantities(String saleId) async {
    final rows = await _db.rawQuery(
        '''SELECT l.original_line_id AS line, -SUM(l.quantity) AS q FROM sale_lines l
           JOIN sales s ON s.id = l.sale_id
           WHERE s.original_sale_id = ? AND l.original_line_id IS NOT NULL
           GROUP BY l.original_line_id''',
        [saleId]);
    return {for (final r in rows) r['line'] as String: r['q'] as int};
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

  @override
  Future<ShiftTotals> totalsBetween(DateTime from, DateTime to) => sqliteTotals(
      _db, 'created_at >= ? AND created_at < ?', [from.toUtc().toIso8601String(), to.toUtc().toIso8601String()]);
}
