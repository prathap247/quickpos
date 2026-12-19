import 'dart:convert';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../domain/settlement.dart';

/// Saved end-of-day settlements. Each is kept and sent to the server.
abstract class SettlementRepository {
  Future<void> save(Settlement s);

  /// Settlements already done for [tradingDay] (yyyy-mm-dd), as sent.
  Future<List<Map<String, dynamic>>> forDay(String tradingDay);
}

class MemorySettlementRepository implements SettlementRepository {
  final saved = <Settlement>[];

  @override
  Future<void> save(Settlement s) async => saved.add(s);

  @override
  Future<List<Map<String, dynamic>>> forDay(String tradingDay) async =>
      [for (final s in saved) if (s.tradingDay == tradingDay) s.toSyncJson()];
}

class SqliteSettlementRepository implements SettlementRepository {
  SqliteSettlementRepository(this._db);
  final Database _db;

  @override
  Future<void> save(Settlement s) => _db.transaction((txn) async {
        final payload = jsonEncode(s.toSyncJson());
        final at = s.createdAt.toUtc().toIso8601String();
        await txn.insert('settlements', {'id': s.id, 'trading_day': s.tradingDay, 'payload': payload, 'created_at': at});
        await txn.insert('outbox', {'kind': 'settlement', 'payload': payload, 'created_at': at});
      });

  @override
  Future<List<Map<String, dynamic>>> forDay(String tradingDay) async => [
        for (final r in await _db.query('settlements',
            where: 'trading_day = ?', whereArgs: [tradingDay], orderBy: 'created_at'))
          jsonDecode(r['payload'] as String) as Map<String, dynamic>
      ];
}
