import 'dart:convert';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../domain/shift.dart';
import '../domain/staff.dart';
import 'sale_repository.dart';

abstract class StaffRepository {
  Future<List<Staff>> all();
  Future<void> save(Staff staff);

  /// The active staff member with this PIN, if any.
  Future<Staff?> byPin(String pin) async {
    for (final s in await all()) {
      if (s.active && s.checkPin(pin)) return s;
    }
    return null;
  }

  /// How many active staff use this PIN. More than one means a login
  /// cannot tell them apart (older data, or two tills set up apart).
  Future<int> countWithPin(String pin) async =>
      (await all()).where((s) => s.active && s.checkPin(pin)).length;

  /// True if another active staff member already uses this PIN.
  Future<bool> pinTaken(String pin, {String? exceptId}) async {
    for (final s in await all()) {
      if (s.active && s.id != exceptId && s.checkPin(pin)) return true;
    }
    return false;
  }
}

abstract class ShiftRepository {
  Future<Shift?> openOn(String registerId);
  Future<void> open(Shift shift);
  Future<void> close(Shift closed);
  Future<ShiftTotals> totals(String shiftId);

  /// Shifts opened between two times (their floats count at settlement).
  Future<List<Shift>> openedBetween(DateTime from, DateTime to);
}

class MemoryStaffRepository extends StaffRepository {
  MemoryStaffRepository([Iterable<Staff> staff = const []]) : _staff = {for (final s in staff) s.id: s};
  final Map<String, Staff> _staff;
  @override
  Future<List<Staff>> all() async => _staff.values.toList()..sort((a, b) => a.name.compareTo(b.name));
  @override
  Future<void> save(Staff staff) async => _staff[staff.id] = staff;
}

class MemoryShiftRepository implements ShiftRepository {
  MemoryShiftRepository(this.sales);
  final MemorySaleRepository sales;
  final shifts = <String, Shift>{};
  final outbox = <String>[];

  @override
  Future<Shift?> openOn(String registerId) async =>
      shifts.values.where((s) => s.isOpen && s.registerId == registerId).firstOrNull;
  @override
  Future<void> open(Shift shift) async => shifts[shift.id] = shift;
  @override
  Future<void> close(Shift closed) async {
    shifts[closed.id] = closed;
    outbox.add(jsonEncode(closed.toSyncJson()));
  }

  @override
  Future<ShiftTotals> totals(String shiftId) async => totalsOf(sales.sales.where((s) => s.shiftId == shiftId));

  @override
  Future<List<Shift>> openedBetween(DateTime from, DateTime to) async =>
      shifts.values.where((s) => !s.openedAt.isBefore(from) && s.openedAt.isBefore(to)).toList();
}

class SqliteStaffRepository extends StaffRepository {
  SqliteStaffRepository(this._db);
  final Database _db;

  @override
  Future<List<Staff>> all() async => [
        for (final r in await _db.query('staff', orderBy: 'name COLLATE NOCASE'))
          Staff(
            id: r['id'] as String,
            name: r['name'] as String,
            role: StaffRole.values.byName(r['role'] as String),
            pinSalt: r['pin_salt'] as String,
            pinHash: r['pin_hash'] as String,
            active: (r['active'] as int) == 1,
          )
      ];

  @override
  Future<void> save(Staff s) => _db.insert(
        'staff',
        {'id': s.id, 'name': s.name, 'role': s.role.name, 'pin_salt': s.pinSalt, 'pin_hash': s.pinHash, 'active': s.active ? 1 : 0},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
}

class SqliteShiftRepository implements ShiftRepository {
  SqliteShiftRepository(this._db);
  final Database _db;

  Shift _fromRow(Map<String, Object?> r) => Shift(
        id: r['id'] as String,
        staffId: r['staff_id'] as String,
        staffName: r['staff_name'] as String,
        registerId: r['register_id'] as String,
        openedAt: DateTime.parse(r['opened_at'] as String),
        opening: CashCount.fromJson(r['opening_counts'] as String?),
        closedAt: r['closed_at'] == null ? null : DateTime.parse(r['closed_at'] as String),
        closing: r['closing_counts'] == null ? null : CashCount.fromJson(r['closing_counts'] as String),
        expectedCents: r['expected_cents'] as int?,
        note: r['note'] as String?,
      );

  @override
  Future<Shift?> openOn(String registerId) async {
    final r = await _db.query('shifts',
        where: 'register_id = ? AND closed_at IS NULL', whereArgs: [registerId], orderBy: 'opened_at DESC', limit: 1);
    return r.isEmpty ? null : _fromRow(r.first);
  }

  @override
  Future<void> open(Shift s) => _db.insert('shifts', {
        'id': s.id,
        'staff_id': s.staffId,
        'staff_name': s.staffName,
        'register_id': s.registerId,
        'opened_at': s.openedAt.toUtc().toIso8601String(),
        'opening_counts': s.opening.toJson(),
        'float_cents': s.floatCents,
      });

  @override
  Future<void> close(Shift s) => _db.transaction((txn) async {
        await txn.update(
          'shifts',
          {
            'closed_at': s.closedAt!.toUtc().toIso8601String(),
            'closing_counts': s.closing!.toJson(),
            'counted_cents': s.countedCents,
            'expected_cents': s.expectedCents,
            'note': s.note,
          },
          where: 'id = ?',
          whereArgs: [s.id],
        );
        await txn.insert('outbox', {
          'kind': 'shift',
          'payload': jsonEncode(s.toSyncJson()),
          'created_at': s.closedAt!.toUtc().toIso8601String(),
        });
      });

  @override
  Future<List<Shift>> openedBetween(DateTime from, DateTime to) async => [
        for (final r in await _db.query('shifts',
            where: 'opened_at >= ? AND opened_at < ?',
            whereArgs: [from.toUtc().toIso8601String(), to.toUtc().toIso8601String()]))
          _fromRow(r)
      ];

  @override
  Future<ShiftTotals> totals(String shiftId) => sqliteTotals(_db, 'shift_id = ?', [shiftId]);
}

/// Sales, refunds and takings by tender for the sales matching [where].
Future<ShiftTotals> sqliteTotals(DatabaseExecutor db, String where, List<Object?> args) async {
    final s = (await db.rawQuery(
            // No FILTER clause: older Android system SQLite lacks it.
            '''SELECT COALESCE(SUM(CASE WHEN status = 'completed' THEN 1 ELSE 0 END), 0) AS n,
                      COALESCE(SUM(CASE WHEN status = 'completed' THEN total_cents ELSE 0 END), 0) AS t,
                      COALESCE(SUM(CASE WHEN status = 'refund' THEN 1 ELSE 0 END), 0) AS rn,
                      COALESCE(-SUM(CASE WHEN status = 'refund' THEN total_cents ELSE 0 END), 0) AS rt
               FROM sales WHERE $where''', args))
        .first;
    final rows = await db.rawQuery(
        '''SELECT p.tender, SUM(p.amount_cents) AS amount, SUM(p.confirmed_manually) AS manual
           FROM payments p JOIN (SELECT id FROM sales WHERE $where) s ON s.id = p.sale_id
           GROUP BY p.tender''',
        args);
    final byTender = {for (final r in rows) r['tender'] as String: r['amount'] as int};
    return ShiftTotals(
      saleCount: s['n'] as int,
      salesCents: s['t'] as int,
      cashCents: byTender['cash'] ?? 0,
      byTender: byTender,
      manualCardCount: rows.fold(0, (t, r) => t + (r['manual'] as int)),
      refundCount: s['rn'] as int,
      refundCents: s['rt'] as int,
    );
}
