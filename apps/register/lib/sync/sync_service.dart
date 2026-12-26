import 'dart:async';
import 'dart:developer' as dev;
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../data/member_repository.dart';
import '../domain/gift_card.dart';
import '../data/product_repository.dart';
import '../data/settings_repository.dart';
import '../data/stock_repository.dart';
import '../domain/store.dart';
import 'api_client.dart';

class SyncConfig {
  const SyncConfig(this.url, this.deviceKey, {this.storeId = '', this.storeName = ''});
  final String url;
  final String deviceKey;
  final String storeId;
  final String storeName;
}

class SyncStatus {
  const SyncStatus({
    this.configured = false,
    this.running = false,
    this.pending = 0,
    this.failed = 0,
    this.lastSuccess,
    this.error,
  });
  final bool configured;
  final bool running;

  /// Outbox rows waiting to send, and rows the server refused.
  final int pending;
  final int failed;
  final DateTime? lastSuccess;
  final String? error;

  SyncStatus copyWith({bool? configured, bool? running, int? pending, int? failed, DateTime? lastSuccess, String? error, bool clearError = false}) =>
      SyncStatus(
        configured: configured ?? this.configured,
        running: running ?? this.running,
        pending: pending ?? this.pending,
        failed: failed ?? this.failed,
        lastSuccess: lastSuccess ?? this.lastSuccess,
        error: clearError ? null : error ?? this.error,
      );
}

/// Keeps the register and the API in step. Sales, shifts and products made
/// here wait in the outbox and are sent in order; product changes are pulled
/// from a cursor. Selling never waits for this: the register works offline
/// and catches up when the server is back.
class SyncService {
  SyncService({
    required this.db,
    required this.products,
    this.members,
    this.offers,
    ApiClient Function(String url, String? deviceKey)? clientFor,
    DateTime Function()? clock,
    this.batchSize = 100,
    this.pullLimit = 500,
    this.seedCatalogue = true,
  })  : _clientFor = clientFor ?? ((url, key) => ApiClient(baseUrl: url, deviceKey: key)),
        _clock = clock ?? DateTime.now;

  final Database db;
  final ProductRepository products;

  /// Pulled after products, when given.
  final MemberRepository? members;
  final OfferRepository? offers;
  final ApiClient Function(String url, String? deviceKey) _clientFor;
  final DateTime Function() _clock;
  final int batchSize;
  final int pullLimit;

  /// Send this till's catalogue to a store that has none (see _seedCatalogue).
  final bool seedCatalogue;

  final status = ValueNotifier(const SyncStatus());

  /// Called when the owner site changes the store details for every till.
  void Function(StoreInfo store)? onStoreDetails;
  Future<SyncStatus>? _running;
  Timer? _timer;
  DateTime _nextRun = DateTime.fromMillisecondsSinceEpoch(0);

  /// When the background timer will run the next round.
  @visibleForTesting
  DateTime get nextRun => _nextRun;
  int _failures = 0;

  // --- settings ---------------------------------------------------------

  Future<String?> _setting(String key) async {
    final r = await db.query('settings', where: 'key = ?', whereArgs: [key]);
    return r.isEmpty ? null : r.first['value'] as String;
  }

  Future<void> _set(String key, String? value) => value == null
      ? db.delete('settings', where: 'key = ?', whereArgs: [key])
      : db.insert('settings', {'key': key, 'value': value}, conflictAlgorithm: ConflictAlgorithm.replace);

  Future<SyncConfig?> config() async {
    final url = await _setting('api_url');
    final key = await _setting('device_key');
    if (url == null || key == null) return null;
    return SyncConfig(url, key,
        storeId: await _setting('store_id') ?? '', storeName: await _setting('store_name') ?? '');
  }

  /// Saves the connection. Another server or store starts the product
  /// pull from the beginning. Null disconnects this till.
  Future<void> saveConfig(SyncConfig? c) async {
    final old = await config();
    await _set('api_url', c?.url.trim());
    await _set('device_key', c?.deviceKey);
    await _set('store_id', c?.storeId);
    await _set('store_name', c?.storeName);
    if (old?.url != c?.url || old?.storeId != c?.storeId) {
      await _set('product_cursor', null);
      await _set('member_cursor', null);
      await _set('offer_cursor', null);
      await _set('catalogue_checked', null);
    }
    _failures = 0;
    _nextRun = DateTime.fromMillisecondsSinceEpoch(0);
    status.value = status.value.copyWith(clearError: true);
    await refreshCounts();
  }

  /// Connects this till: the owner signs in once and the server gives the
  /// till its own key. Returns an error to show, or null when connected.
  Future<String?> connect({
    required String url,
    required String email,
    required String password,
    required String deviceName,
  }) async {
    final client = _clientFor(url.trim(), null);
    try {
      final r = await client.registerDevice(email: email.trim(), password: password, deviceName: deviceName.trim());
      await saveConfig(SyncConfig(url.trim(), r.deviceKey, storeId: r.storeId, storeName: r.storeName));
      return null;
    } on ApiException catch (e) {
      return e.unauthorised ? 'Email or password is wrong' : e.message;
    } finally {
      client.close();
    }
  }

  Future<void> refreshCounts() async {
    final r = (await db.rawQuery('''SELECT
        COALESCE(SUM(CASE WHEN sent_at IS NULL AND error IS NULL THEN 1 ELSE 0 END), 0) AS p,
        COALESCE(SUM(CASE WHEN sent_at IS NULL AND error IS NOT NULL THEN 1 ELSE 0 END), 0) AS f
      FROM outbox'''))
        .first;
    final last = await _setting('last_sync');
    status.value = status.value.copyWith(
      configured: await config() != null,
      pending: r['p'] as int,
      failed: r['f'] as int,
      lastSuccess: last == null ? null : DateTime.parse(last),
    );
  }

  // --- running ------------------------------------------------------------

  /// How often a healthy till syncs by itself: sales out, prices, members
  /// and offers in. Stock levels (one larger list) come every [stockEvery],
  /// so a count made on the owner site shows on the till within seconds.
  static const autoEvery = Duration(seconds: 10);
  static const stockEvery = Duration(seconds: 20);
  DateTime? _lastStock;

  /// Goes up when anything from the owner site arrives (products, prices,
  /// stock levels, offers, members, till settings), so open screens reload.
  final serverChanged = ValueNotifier<int>(0);

  /// Runs in the background: every [autoEvery], plus straight after [nudge].
  /// Failures back off from 30 seconds up to 10 minutes.
  void start({Duration every = const Duration(seconds: 2)}) {
    _timer?.cancel();
    _timer = Timer.periodic(every, (_) {
      if (!_clock().isBefore(_nextRun)) syncNow();
    });
    refreshCounts();
    syncNow();
  }

  void stop() => _timer?.cancel();

  /// Bills with this number on other tills, for a return. Null when this
  /// till is not connected; throws [ApiException] when the server can't be reached.
  Future<List<RemoteBill>?> lookupBills(int number, {String? registerId}) async {
    final c = await config();
    if (c == null) return null;
    final client = _clientFor(c.url, c.deviceKey);
    try {
      return await client.lookupBills(number, excludeRegister: registerId);
    } finally {
      client.close();
    }
  }

  /// A gift card's balance on the server. Null when this till is not
  /// connected; throws [ApiException] when the server can't be reached.
  Future<GiftCardBalance?> giftCardBalance(String code) async {
    final c = await config();
    if (c == null) return null;
    final client = _clientFor(c.url, c.deviceKey);
    try {
      return await client.giftCard(code);
    } finally {
      client.close();
    }
  }

  /// What a member owes on pay later. Null when this till is not
  /// connected; throws [ApiException] when the server can't be reached.
  Future<int?> owedBy(String memberId) async {
    final c = await config();
    if (c == null) return null;
    final client = _clientFor(c.url, c.deviceKey);
    try {
      return await client.owedBy(memberId);
    } finally {
      client.close();
    }
  }

  /// The customer's receipt link for a bill, or null when not connected.
  Future<String?> receiptUrl(String saleId, String? key) async {
    if (key == null) return null;
    final c = await config();
    if (c == null) return null;
    final base = c.url.endsWith('/') ? c.url.substring(0, c.url.length - 1) : c.url;
    return '$base/r/$saleId.$key';
  }

  /// After a failed round wait 30 s, 1, 2, 4, 8 min, then every 10 min,
  /// until a round succeeds or a new bill nudges it.
  void _backOff(String message) {
    _failures++;
    final wait = Duration(seconds: min(600, 30 * pow(2, _failures - 1).toInt()));
    _nextRun = _clock().add(wait);
    status.value = status.value.copyWith(error: message);
  }

  /// Something new is in the outbox: send it at the next tick, or, while
  /// the server can't be reached, try again within 30 seconds (so a new
  /// bill after the Wi-Fi comes back goes up quickly).
  void nudge() {
    final now = _clock();
    final soon = _failures == 0 ? now : now.add(const Duration(seconds: 30));
    if (soon.isBefore(_nextRun)) _nextRun = soon;
    refreshCounts().catchError((Object e) => dev.log('counts: $e', name: 'sync'));
  }

  /// One full round: push the outbox, then pull products and stock levels. Safe to call
  /// while a round is running; it joins that round.
  Future<SyncStatus> syncNow() => _running ??= _round().catchError((Object e, StackTrace st) {
        dev.log('sync round failed', error: e, stackTrace: st, name: 'sync');
        _backOff('Sync problem: $e');
        status.value = status.value.copyWith(running: false);
        return status.value;
      }).whenComplete(() => _running = null);

  Future<SyncStatus> _round() async {
    final c = await config();
    if (c == null) {
      await refreshCounts();
      return status.value;
    }
    status.value = status.value.copyWith(running: true, configured: true);
    final client = _clientFor(c.url, c.deviceKey);
    try {
      await _seedCatalogue(client);
      final sending = ((await db.rawQuery('SELECT COUNT(*) AS n FROM outbox WHERE sent_at IS NULL AND error IS NULL')).first['n'] as int) > 0;
      await _push(client);
      var changed = await _pull(client);
      if (members != null && await _pullList('member_cursor', (since) => client.members(since: since, limit: pullLimit), members!.applyFromServer)) changed = true;
      if (offers != null && await _pullList('offer_cursor', (since) => client.offers(since: since, limit: pullLimit), offers!.applyFromServer)) changed = true;
      // Fresh levels after this till sends sales or stock moves, else once a minute.
      if (sending || _lastStock == null || !_clock().isBefore(_lastStock!.add(stockEvery))) {
        final stock = await client.stockLevels();
        await SqliteStockRepository.applyLevels(db, stock.levels);
        changed = true;
        if (stock.lowStockDefault != null) await _set('low_stock_default', '${stock.lowStockDefault}');
        if (await _pullTillSettings(client)) changed = true;
        _lastStock = _clock();
      }
      if (changed) serverChanged.value++;
      final now = _clock();
      await _set('last_sync', now.toUtc().toIso8601String());
      _failures = 0;
      _nextRun = now.add(autoEvery);
      status.value = status.value.copyWith(clearError: true);
    } on ApiException catch (e) {
      _backOff(e.unauthorised ? 'This till is not connected or was blocked. Connect it again.' : e.toString());
    } catch (e, st) {
      // A reply the till could not read, or a local database problem: never
      // let it escape the background timer, and never retry in a tight loop.
      dev.log('sync round failed', error: e, stackTrace: st, name: 'sync');
      _backOff('Sync problem: $e');
    } finally {
      client.close();
      status.value = status.value.copyWith(running: false);
      await refreshCounts();
    }
    return status.value;
  }

  /// Once per store: if the server has no products yet, send this till's
  /// catalogue (products made before it was connected, or the starter
  /// catalogue), so sales and stock moves for them count on the server.
  /// A store that already has products keeps its own.
  Future<void> _seedCatalogue(ApiClient client) async {
    if (!seedCatalogue || await _setting('catalogue_checked') != null) return;
    final first = await client.products(limit: 1);
    if (first.length == 0) {
      final local = await products.search('', limit: 1 << 30);
      final at = _clock().toUtc().toIso8601String();
      // Before anything already queued, so the products arrive first.
      final firstSeq = (await db.rawQuery('SELECT COALESCE(MIN(seq), 1) AS s FROM outbox')).first['s'] as int;
      await db.transaction((txn) async {
        final b = txn.batch();
        var seq = firstSeq - local.length - 1;
        for (final p in local) {
          b.insert('outbox', {'seq': seq++, 'kind': 'product', 'payload': jsonEncode(p.toSyncJson()), 'created_at': at});
        }
        await b.commit(noResult: true);
      });
    }
    await _set('catalogue_checked', '1');
  }

  Future<void> _push(ApiClient client) async {
    while (true) {
      final rows = await db.query('outbox',
          where: 'sent_at IS NULL AND error IS NULL', orderBy: 'seq', limit: batchSize);
      if (rows.isEmpty) return;
      // Consecutive rows of one kind go together, keeping outbox order.
      final kind = rows.first['kind'] as String;
      final batch = rows.takeWhile((r) => r['kind'] == kind).toList();
      try {
        await client.push(kind, [for (final r in batch) jsonDecode(r['payload'] as String) as Map<String, dynamic>]);
        await _markSent(batch, kind);
      } on ApiException catch (e) {
        if (!e.rejected) rethrow;
        // One bad row must not hold up the rest: send one at a time and
        // park the ones the server refuses.
        for (final r in batch) {
          try {
            await client.push(kind, [jsonDecode(r['payload'] as String) as Map<String, dynamic>]);
            await _markSent([r], kind);
          } on ApiException catch (e) {
            if (!e.rejected) rethrow;
            await db.update('outbox', {'error': e.toString(), 'attempts': (r['attempts'] as int) + 1},
                where: 'seq = ?', whereArgs: [r['seq']]);
          }
        }
      }
    }
  }

  Future<void> _markSent(List<Map<String, Object?>> rows, String kind) async {
    final at = _clock().toUtc().toIso8601String();
    await db.transaction((txn) async {
      final b = txn.batch();
      for (final r in rows) {
        b.update('outbox', {'sent_at': at}, where: 'seq = ?', whereArgs: [r['seq']]);
      }
      await b.commit(noResult: true);
      if (kind == 'sale' || kind == 'stock') {
        final ids = [for (final r in rows) (jsonDecode(r['payload'] as String) as Map<String, dynamic>)['id'] as String];
        await SqliteStockRepository.markSent(txn,
            saleIds: kind == 'sale' ? ids : const [], moveIds: kind == 'stock' ? ids : const []);
      }
    });
  }

  /// Products changed since the cursor. True when any arrived.
  Future<bool> _pull(ApiClient client) async {
    final limit = pullLimit;
    var cursor = await _setting('product_cursor');
    var any = false;
    while (true) {
      final page = await client.products(since: cursor, limit: limit);
      if (page.length > 0) {
        await products.applyFromServer(page.active, page.inactiveIds);
        any = true;
      }
      if (page.cursor != null && page.cursor != cursor) {
        cursor = page.cursor;
        await _set('product_cursor', cursor);
      }
      if (page.length < limit) return any;
    }
  }

  /// True when any item arrived.
  Future<bool> _pullList<T>(String key, Future<(List<T>, String?)> Function(String? since) fetch,
      Future<void> Function(List<T>) apply) async {
    var cursor = await _setting(key);
    var any = false;
    while (true) {
      final (items, next) = await fetch(cursor);
      if (items.isNotEmpty) {
        await apply(items);
        any = true;
      }
      if (next != null && next != cursor) {
        cursor = next;
        await _set(key, cursor);
      }
      if (items.length < pullLimit) return any;
    }
  }

  /// Applies the owner site's settings for every till, once per change.
  /// Keys the owner never set keep this till's own value.
  Future<bool> _pullTillSettings(ApiClient client) async {
    final Map<String, dynamic>? settings;
    final String? at;
    try {
      (settings, at) = await client.tillSettings();
    } on ApiException catch (e) {
      if (e.status == 404) return false; // a server from before till settings
      rethrow;
    }
    if (settings == null || at == null || at == await _setting('till_settings_at')) return false;
    await applyTillSettings(settings);
    await _set('till_settings_at', at);
    return true;
  }

  @visibleForTesting
  Future<void> applyTillSettings(Map<String, dynamic> s) async {
    String? text(String k) => s[k] is String ? (s[k] as String).trim() : null;
    if (text('name')?.isNotEmpty == true) {
      StoreInfo? current;
      final saved = await _setting('store_info');
      try {
        current = saved == null ? null : StoreInfo.fromJson(saved);
      } catch (_) {
        current = null;
      }
      final base = current ?? demoStore;
      final store = base.copyWith(
        name: text('name'),
        abn: text('abn') ?? base.abn,
        address: s.containsKey('address') ? () => text('address')?.isEmpty == true ? null : text('address') : null,
        phone: s.containsKey('phone') ? () => text('phone')?.isEmpty == true ? null : text('phone') : null,
        footer: text('footer') ?? base.footer,
      );
      await _set('store_info', store.toJson());
      onStoreDetails?.call(store);
    }
    if (text('printReceipts') != null) await _set(printReceiptsSetting, text('printReceipts'));
    if (text('drawerOpenOn') != null) await _set(drawerOnPaySetting, text('drawerOpenOn'));
    if (text('scaleLabel') != null) await _set('scale_label', text('scaleLabel'));
    if (s['autoLockMinutes'] is num) await _set('auto_lock_minutes', '${(s['autoLockMinutes'] as num).toInt()}');
    if (s['cashOutMaxCents'] is num) await _set(cashOutMaxSetting, '${(s['cashOutMaxCents'] as num).toInt()}');
  }

  /// Purchase orders waiting for delivery. Null when this till is not
  /// connected; throws [ApiException] when the server can't be reached.
  Future<List<OpenOrder>?> openOrders() async {
    final c = await config();
    if (c == null) return null;
    final client = _clientFor(c.url, c.deviceKey);
    try {
      return await client.openOrders();
    } finally {
      client.close();
    }
  }

  /// Books a delivery in on the server, then refreshes stock levels.
  Future<void> receiveOrder(String orderId, Map<String, int> received,
      {String? staffName, Map<String, String> expires = const {}}) async {
    final c = await config();
    if (c == null) throw ApiException('This till is not connected.');
    final client = _clientFor(c.url, c.deviceKey);
    try {
      await client.receiveOrder(orderId, received, staffName: staffName, expires: expires);
    } finally {
      client.close();
    }
    _lastStock = null;
    nudge();
  }

  /// Puts refused rows back in the queue, after the data was fixed.
  Future<void> retryFailed() async {
    await db.update('outbox', {'error': null}, where: 'sent_at IS NULL AND error IS NOT NULL');
    nudge();
  }

  /// Refused rows with their error, for the sync screen.
  Future<List<(String kind, String error)>> failures() async => [
        for (final r in await db.query('outbox',
            columns: ['kind', 'error'], where: 'sent_at IS NULL AND error IS NOT NULL', orderBy: 'seq', limit: 50))
          (r['kind'] as String, r['error'] as String)
      ];
}
