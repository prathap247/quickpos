import 'dart:convert';
import 'dart:developer' as dev;

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../domain/basket.dart';
import '../domain/member.dart';

/// A sale put aside (customer forgot their wallet, a price check) so the
/// till can serve the next customer. Kept on this till until recalled.
class ParkedSale {
  const ParkedSale({
    required this.id,
    required this.lines,
    required this.createdAt,
    this.label,
    this.staffName,
    this.member,
    this.ageVerified = false,
    this.note,
    this.discount,
    this.roundOffCents = 0,
  });

  final String? note;
  final BillDiscount? discount;
  final int roundOffCents;

  final String id;
  final List<BasketLine> lines;
  final DateTime createdAt;

  /// What the cashier typed to find it again, such as "Blue shirt".
  final String? label;
  final String? staffName;
  final Member? member;
  final bool ageVerified;

  int get totalCents => lines.fold(0, (s, l) => s + l.totalCents);  // before any bill discount
  int get itemCount => lines.fold(0, (s, l) => s + l.quantity);

  String toPayload() => jsonEncode({
        'lines': [for (final l in lines) l.toJson()],
        'member': member == null ? null : {...member!.toSyncJson()},
        'ageVerified': ageVerified,
        if (note != null) 'note': note,
        if (discount?.amountCents != null) 'discountCents': discount!.amountCents,
        if (discount?.percentBp != null) 'discountBp': discount!.percentBp,
        if (roundOffCents > 0) 'roundOffCents': roundOffCents,
      });

  static ParkedSale fromPayload(String id, String payload,
      {required DateTime createdAt, String? label, String? staffName}) {
    final j = jsonDecode(payload) as Map<String, dynamic>;
    final m = j['member'] as Map<String, dynamic>?;
    return ParkedSale(
      id: id,
      createdAt: createdAt,
      label: label,
      staffName: staffName,
      lines: [for (final l in (j['lines'] as List).cast<Map<String, dynamic>>()) BasketLine.fromJson(l)],
      member: m == null ? null : Member.fromApi(m),
      ageVerified: j['ageVerified'] as bool? ?? false,
      note: j['note'] as String?,
      discount: j['discountBp'] is int
          ? BillDiscount.percent(j['discountBp'] as int)
          : j['discountCents'] is int
              ? BillDiscount.amount(j['discountCents'] as int)
              : null,
      roundOffCents: j['roundOffCents'] as int? ?? 0,
    );
  }
}

abstract class ParkedSaleRepository {
  Future<void> park(ParkedSale sale);

  /// Oldest first.
  Future<List<ParkedSale>> all();

  /// Removes and returns the parked sale, or null if another tap took it.
  Future<ParkedSale?> take(String id);
}

class MemoryParkedSaleRepository implements ParkedSaleRepository {
  final _sales = <ParkedSale>[];

  @override
  Future<void> park(ParkedSale sale) async =>
      // Round trip through JSON like SQLite does, so lines are copies.
      _sales.add(ParkedSale.fromPayload(sale.id, sale.toPayload(),
          createdAt: sale.createdAt, label: sale.label, staffName: sale.staffName));

  @override
  Future<List<ParkedSale>> all() async => List.of(_sales);

  @override
  Future<ParkedSale?> take(String id) async {
    final i = _sales.indexWhere((s) => s.id == id);
    return i < 0 ? null : _sales.removeAt(i);
  }
}

class SqliteParkedSaleRepository implements ParkedSaleRepository {
  SqliteParkedSaleRepository(this._db);
  final Database _db;

  @override
  Future<void> park(ParkedSale s) => _db.insert('parked_sales', {
        'id': s.id,
        'label': s.label,
        'staff_name': s.staffName,
        'payload': s.toPayload(),
        'created_at': s.createdAt.toUtc().toIso8601String(),
      });

  ParkedSale _fromRow(Map<String, Object?> r) => ParkedSale.fromPayload(r['id'] as String, r['payload'] as String,
      createdAt: DateTime.parse(r['created_at'] as String),
      label: r['label'] as String?,
      staffName: r['staff_name'] as String?);

  /// A row this version cannot read (damaged, or from a much older till) is
  /// left out and logged, so one bad row never hides every other parked sale.
  @override
  Future<List<ParkedSale>> all() async {
    final out = <ParkedSale>[];
    for (final r in await _db.query('parked_sales', orderBy: 'created_at')) {
      try {
        out.add(_fromRow(r));
      } catch (e, st) {
        dev.log('parked sale ${r['id']} could not be read', error: e, stackTrace: st, name: 'quickpos');
      }
    }
    return out;
  }

  @override
  Future<ParkedSale?> take(String id) => _db.transaction((txn) async {
        final r = await txn.query('parked_sales', where: 'id = ?', whereArgs: [id]);
        if (r.isEmpty) return null;
        await txn.delete('parked_sales', where: 'id = ?', whereArgs: [id]);
        return _fromRow(r.first);
      });
}
