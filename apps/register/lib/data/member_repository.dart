import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../domain/member.dart';
import '../domain/offer.dart';

/// Loyalty members, looked up at the till by phone, card or name.
abstract class MemberRepository {
  /// Matches card code or phone exactly, or every word of the name.
  Future<List<Member>> search(String query, {int limit = 50});

  /// The active member with this email, ignoring case.
  Future<Member?> byEmail(String email);

  /// A scanned member card, or a full phone number.
  Future<Member?> byCode(String code);

  /// Saves the member and queues it for the server.
  Future<void> save(Member m);

  /// Members added or changed on the owner page or another till.
  Future<void> applyFromServer(List<Member> members);
}

bool _nameMatches(String name, String q) {
  final n = name.toLowerCase();
  return q.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).every(n.contains);
}

class MemoryMemberRepository implements MemberRepository {
  MemoryMemberRepository([Iterable<Member> start = const []]) {
    for (final m in start) {
      _members[m.id] = m;
    }
  }
  final _members = <String, Member>{};
  final outbox = <Member>[];

  @override
  Future<List<Member>> search(String query, {int limit = 50}) async {
    final q = query.trim();
    final exact = q.isEmpty ? null : await byCode(q);
    if (exact != null) return [exact];
    return _members.values
        .where((m) => m.active && (q.isEmpty || _nameMatches(m.name, q) ||
            (Member.digits(q).length >= 3 && Member.digits(m.phone ?? '').contains(Member.digits(q)))))
        .take(limit)
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));
  }

  @override
  Future<Member?> byEmail(String email) async {
    final e = email.trim().toLowerCase();
    return _members.values.where((m) => m.active && (m.email ?? '').trim().toLowerCase() == e).firstOrNull;
  }

  @override
  Future<Member?> byCode(String code) async {
    final c = code.trim();
    final d = Member.digits(c);
    return _members.values
        .where((m) => m.active && (m.cardCode == c || (d.length >= 8 && Member.digits(m.phone ?? '') == d)))
        .firstOrNull;
  }

  @override
  Future<void> save(Member m) async {
    _members[m.id] = m;
    outbox.add(m);
  }

  @override
  Future<void> applyFromServer(List<Member> members) async {
    for (final m in members) {
      _members[m.id] = m;
    }
  }
}

class SqliteMemberRepository implements MemberRepository {
  SqliteMemberRepository(this._db, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;
  final Database _db;
  final DateTime Function() _clock;

  Member _fromRow(Map<String, Object?> r) => Member(
        id: r['id'] as String,
        name: r['name'] as String,
        phone: r['phone'] as String?,
        email: r['email'] as String?,
        cardCode: r['card_code'] as String?,
        active: (r['active'] as int) == 1,
        discountBp: r['discount_bp'] as int? ?? 0,
        updatedAt: DateTime.parse(r['updated_at'] as String),
      );

  Map<String, Object?> _row(Member m) => {
        'id': m.id,
        'name': m.name,
        'phone': m.phone,
        'phone_digits': m.phone == null ? null : Member.digits(m.phone!),
        'email': m.email,
        'card_code': m.cardCode,
        'active': m.active ? 1 : 0,
        'discount_bp': m.discountBp,
        'updated_at': (m.updatedAt ?? _clock()).toUtc().toIso8601String(),
      };

  @override
  Future<List<Member>> search(String query, {int limit = 50}) async {
    final q = query.trim();
    final exact = q.isEmpty ? null : await byCode(q);
    if (exact != null) return [exact];
    final words = q.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final digits = Member.digits(q);
    String esc(String s) => s.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');
    final nameWhere = words.map((_) => r"LOWER(name) LIKE ? ESCAPE '\'").join(' AND ');
    final where = [
      'active = 1',
      if (words.isNotEmpty)
        '(${nameWhere.isEmpty ? '0' : nameWhere}${digits.length >= 3 ? r" OR phone_digits LIKE ? ESCAPE '\'" : ''})',
    ].join(' AND ');
    final rows = await _db.query('members',
        where: where,
        whereArgs: [
          if (words.isNotEmpty) ...[for (final w in words) '%${esc(w)}%', if (digits.length >= 3) '%${esc(digits)}%'],
        ],
        orderBy: 'name COLLATE NOCASE',
        limit: limit);
    return rows.map(_fromRow).toList();
  }

  @override
  Future<Member?> byEmail(String email) async {
    final rows = await _db.query('members',
        where: 'active = 1 AND LOWER(TRIM(email)) = ?', whereArgs: [email.trim().toLowerCase()], limit: 1);
    return rows.isEmpty ? null : _fromRow(rows.first);
  }

  @override
  Future<Member?> byCode(String code) async {
    final c = code.trim();
    final d = Member.digits(c);
    final rows = await _db.query('members',
        where: 'active = 1 AND (card_code = ? OR (? AND phone_digits = ?))',
        whereArgs: [c, d.length >= 8 ? 1 : 0, d],
        limit: 1);
    return rows.isEmpty ? null : _fromRow(rows.first);
  }

  @override
  Future<void> save(Member m) => _db.transaction((txn) async {
        await txn.insert('members', _row(m), conflictAlgorithm: ConflictAlgorithm.replace);
        await txn.insert('outbox', {
          'kind': 'member',
          'payload': jsonEncode(m.toSyncJson()),
          'created_at': _clock().toUtc().toIso8601String(),
        });
      });

  @override
  Future<void> applyFromServer(List<Member> members) async {
    final b = _db.batch();
    for (final m in members) {
      b.insert('members', _row(m), conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await b.commit(noResult: true);
  }
}

/// Member offers and daily offers. [changed] ticks whenever they change, so
/// the register can re-price the basket.
abstract class OfferRepository {
  final changed = ValueNotifier(0);

  /// Every active offer, including ones that start later.
  Future<List<Offer>> all();

  /// Saves the offer and queues it for the server.
  Future<void> save(Offer o);

  Future<void> applyFromServer(List<Offer> offers);
}

class MemoryOfferRepository extends OfferRepository {
  MemoryOfferRepository([Iterable<Offer> start = const []]) {
    for (final o in start) {
      _offers[o.id] = o;
    }
  }
  final _offers = <String, Offer>{};
  final outbox = <Offer>[];

  @override
  Future<List<Offer>> all() async => _offers.values.where((o) => o.active).toList();

  @override
  Future<void> save(Offer o) async {
    _offers[o.id] = o;
    outbox.add(o);
    changed.value++;
  }

  @override
  Future<void> applyFromServer(List<Offer> offers) async {
    for (final o in offers) {
      _offers[o.id] = o;
    }
    if (offers.isNotEmpty) changed.value++;
  }
}

class SqliteOfferRepository extends OfferRepository {
  SqliteOfferRepository(this._db, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;
  final Database _db;
  final DateTime Function() _clock;

  Map<String, Object?> _row(Offer o) => {
        'id': o.id,
        'product_id': o.productId,
        'price_cents': o.priceCents,
        'label': o.label,
        'members_only': o.membersOnly ? 1 : 0,
        'starts_at': o.startsAt?.toUtc().toIso8601String(),
        'ends_at': o.endsAt?.toUtc().toIso8601String(),
        'active': o.active ? 1 : 0,
        'updated_at': (o.updatedAt ?? _clock()).toUtc().toIso8601String(),
        'buy_quantity': o.buyQuantity,
        'product_ids': jsonEncode(o.productIds),
        'show_on_receipt': o.showOnReceipt ? 1 : 0,
      };

  @override
  Future<List<Offer>> all() async => [
        for (final r in await _db.query('offers', where: 'active = 1'))
          Offer(
            id: r['id'] as String,
            productId: r['product_id'] as String,
            priceCents: r['price_cents'] as int,
            label: r['label'] as String,
            membersOnly: (r['members_only'] as int) == 1,
            startsAt: r['starts_at'] == null ? null : DateTime.parse(r['starts_at'] as String),
            endsAt: r['ends_at'] == null ? null : DateTime.parse(r['ends_at'] as String),
            updatedAt: DateTime.parse(r['updated_at'] as String),
            buyQuantity: r['buy_quantity'] as int? ?? 1,
            productIds: [for (final id in jsonDecode(r['product_ids'] as String? ?? '[]') as List) id as String],
            showOnReceipt: (r['show_on_receipt'] as int? ?? 0) == 1,
          )
      ];

  @override
  Future<void> save(Offer o) async {
    await _db.transaction((txn) async {
      await txn.insert('offers', _row(o), conflictAlgorithm: ConflictAlgorithm.replace);
      await txn.insert('outbox', {
        'kind': 'offer',
        'payload': jsonEncode(o.toSyncJson()),
        'created_at': _clock().toUtc().toIso8601String(),
      });
    });
    changed.value++;
  }

  @override
  Future<void> applyFromServer(List<Offer> offers) async {
    final b = _db.batch();
    for (final o in offers) {
      b.insert('offers', _row(o), conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await b.commit(noResult: true);
    if (offers.isNotEmpty) changed.value++;
  }
}
