import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quickpos_register/data/database.dart';
import 'package:quickpos_register/data/member_repository.dart';
import 'package:quickpos_register/data/settlement_repository.dart';
import 'package:quickpos_register/data/sqlite_product_repository.dart';
import 'package:quickpos_register/data/sqlite_sale_repository.dart';
import 'package:quickpos_register/data/staff_repository.dart';
import 'package:quickpos_register/data/stock_repository.dart';
import 'package:quickpos_register/domain/basket.dart';
import 'package:quickpos_register/domain/checkout.dart';
import 'package:quickpos_register/domain/member.dart';
import 'package:quickpos_register/domain/offer.dart';
import 'package:quickpos_register/domain/settlement.dart';
import 'package:quickpos_register/domain/product.dart';
import 'package:quickpos_register/domain/sale.dart';
import 'package:quickpos_register/domain/refund.dart';
import 'package:quickpos_register/domain/shift.dart';
import 'package:quickpos_register/domain/stock.dart';
import 'package:quickpos_register/sync/api_client.dart';
import 'package:quickpos_register/sync/sync_service.dart';
import 'package:quickpos_register/ui/sync_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const cola = Product(id: 'cola', name: 'Cola 1.25L', priceCents: 352, costCents: 160, barcodes: ['9300675024235']);

/// Enough of apps/api to sync against, in memory.
class FakeApi {
  bool up = true;

  /// Answers like a Wi-Fi sign-in page: 200 with a web page.
  bool captivePortal = false;

  /// Answers product pulls with JSON of the wrong shape.
  bool garbled = false;
  String key = 'key-1';
  final calls = <String>[];
  final sales = <String, Map>{};
  final shifts = <String, Map>{};
  final pushedProducts = <Map>[];
  final serverProducts = <Map<String, dynamic>>[];
  final Set<String> badSaleIds = {};
  final stockMoves = <String, Map>{};
  final Set<String> badMoveIds = {};
  bool stockDown = false;
  final members = <String, Map>{};
  final offers = <String, Map>{};
  final settlements = <String, Map>{};
  final serverMembers = <Map<String, dynamic>>[];
  final serverOffers = <Map<String, dynamic>>[];

  /// Like the API: sales take stock out, refunds and deliveries put it back.
  Map<String, int> levels() {
    final out = <String, int>{};
    for (final s in sales.values) {
      for (final l in (s['lines'] as List).cast<Map>()) {
        out[l['productId'] as String] = (out[l['productId']] ?? 0) - (l['quantity'] as int);
      }
    }
    for (final m in stockMoves.values) {
      out[m['productId'] as String] = (out[m['productId']] ?? 0) + (m['quantity'] as int);
    }
    return out;
  }

  late final client = MockClient((req) async {
    if (!up) throw const SocketException('connection refused');
    if (captivePortal) return http.Response('<html><body>Sign in to Cafe Wi-Fi</body></html>', 200);
    if (garbled && req.url.path == '/v1/products') return http.Response('{"products": "nope"}', 200);
    final path = req.url.path;
    if (path == '/v1/auth/register-device') {
      final b = jsonDecode(req.body) as Map;
      calls.add('POST $path');
      if (b['password'] != 'right password') return http.Response('{"error":"Email or password is wrong"}', 401);
      return http.Response(jsonEncode({'deviceId': 'dev-1', 'deviceKey': key, 'storeId': 'store-1', 'storeName': 'Test Mart'}), 200);
    }
    if (path != '/health' && req.headers['authorization'] != 'Bearer $key') {
      return http.Response('{"error":"not connected"}', 401);
    }
    calls.add('${req.method} $path${req.url.hasQuery ? '?${req.url.query}' : ''}');
    Map body() => jsonDecode(req.body) as Map;
    http.Response ok(Object o) => http.Response(jsonEncode(o), 200);
    switch ('${req.method} $path') {
      case 'GET /health':
        return ok({'ok': true});
      case 'GET /v1/store/till-settings':
        return ok({'settings': null, 'updatedAt': null});
      case 'GET /v1/sales/lookup':
        return ok({'sales': [
          {
            'id': 'other-1', 'registerId': 'reg-other', 'status': 'completed', 'number': int.parse(req.url.queryParameters['number']!),
            'createdAt': '2026-12-12T01:00:00.000Z', 'roundingCents': 0, 'totalCents': 1050, 'gstCents': 32,
            'tillName': 'Bottle shop till', 'staffName': 'Ann',
            'lines': [
              {'id': 'ol-1', 'productId': 'cola', 'name': 'Cola', 'quantity': 2, 'unitPriceCents': 350, 'shelfPriceCents': 350, 'costCents': 160, 'gstFree': false},
              {'id': 'ol-2', 'productId': 'milk', 'name': 'Milk', 'quantity': 1, 'unitPriceCents': 350, 'shelfPriceCents': 350, 'costCents': 260, 'gstFree': true, 'priceNote': null},
            ],
            'payments': [{'id': 'op-1', 'tender': 'card', 'amountCents': 1050, 'cardLabel': 'Visa', 'moto': false, 'confirmedManually': false}],
            'returned': {'ol-1': 1},
          }
        ]});
      case 'POST /v1/sync/sales':
        final list = (body()['sales'] as List).cast<Map>();
        if (list.any((s) => badSaleIds.contains(s['id']))) {
          return http.Response(jsonEncode({'error': 'bad sale'}), 400);
        }
        for (final s in list) {
          sales[s['id'] as String] = s;
        }
        return ok({'accepted': [for (final s in list) s['id']], 'duplicates': []});
      case 'POST /v1/sync/shifts':
        for (final s in (body()['shifts'] as List).cast<Map>()) {
          shifts[s['id'] as String] = s;
        }
        return ok({});
      case 'PUT /v1/products':
        pushedProducts.addAll((body()['products'] as List).cast<Map>());
        return ok({});
      case 'POST /v1/sync/stock':
        final list = (body()['moves'] as List).cast<Map>();
        if (list.any((m) => badMoveIds.contains(m['id']))) return http.Response('{"error":"bad move"}', 400);
        for (final m in list) {
          stockMoves[m['id'] as String] = m;
        }
        return ok({'accepted': [for (final m in list) m['id']], 'duplicates': []});
      case 'GET /v1/stock':
        if (stockDown) return http.Response('{"error":"down"}', 503);
        return ok({'levels': [for (final e in levels().entries) {'productId': e.key, 'onHand': e.value}], 'lowStockDefault': 8});
      case 'PUT /v1/members':
        for (final m in (body()['members'] as List).cast<Map>()) {
          members[m['id'] as String] = m;
        }
        return ok({});
      case 'PUT /v1/offers':
        for (final o in (body()['offers'] as List).cast<Map>()) {
          offers[o['id'] as String] = o;
        }
        return ok({});
      case 'POST /v1/sync/settlements':
        for (final x in (body()['settlements'] as List).cast<Map>()) {
          settlements[x['id'] as String] = x;
        }
        return ok({});
      case 'GET /v1/members':
        return ok({'members': req.url.queryParameters['since'] == null ? serverMembers : [], 'cursor': 'm1'});
      case 'GET /v1/offers':
        return ok({'offers': req.url.queryParameters['since'] == null ? serverOffers : [], 'cursor': 'o1'});
      case 'GET /v1/products':
        final since = req.url.queryParameters['since'];
        final limit = int.parse(req.url.queryParameters['limit']!);
        final rows = serverProducts.where((p) => since == null || (p['updatedAt'] as String).compareTo(since) > 0).take(limit).toList();
        return ok({'products': rows, 'cursor': rows.isEmpty ? since : rows.last['updatedAt']});
    }
    return http.Response('{"error":"not found"}', 404);
  });
}

Map<String, dynamic> apiProduct(String id, String at, {bool active = true, int price = 500}) => {
      'id': id,
      'name': 'Item $id',
      'category': null,
      'priceCents': price,
      'costCents': 200,
      'memberPriceCents': null,
      'gstFree': false,
      'active': active,
      'barcodes': ['bc-$id'],
      'updatedAt': at,
    };

void main() {
  late Database db;
  late FakeApi api;
  late SqliteProductRepository products;
  late SyncService sync;
  var now = DateTime.utc(2026, 12, 13, 9);

  setUp(() async {
    db = await LocalDb.openInMemory();
    api = FakeApi();
    products = SqliteProductRepository(db);
    now = DateTime.utc(2026, 12, 13, 9);
    sync = SyncService(
      db: db,
      products: products,
      clientFor: (url, key) => ApiClient(baseUrl: url, deviceKey: key, client: api.client),
      clock: () => now,
      batchSize: 2,
      pullLimit: 2,
      seedCatalogue: false,
    );
  });

  Future<void> sell(String id) async {
    final b = Basket()..add(cola);
    await SqliteSaleRepository(db).save(Checkout(registerId: 'r', newId: () => '$id-${b.hashCode}-${DateTime.now().microsecondsSinceEpoch}')
        .cashSale(b, tenderedCents: 500, number: 1));
  }

  test('a Wi-Fi sign-in page or a garbled reply backs off like being offline, never throws', () async {
    await sync.saveConfig(const SyncConfig('https://api.test', 'key-1', storeId: 'store-1'));
    await sell('a');
    api.captivePortal = true;
    var s = await sync.syncNow();
    expect(s.error, contains('Wi-Fi has a sign-in page'));
    expect(s.pending, 1, reason: 'the bill stays queued');
    expect(sync.nextRun.isAfter(now.add(const Duration(seconds: 20))), isTrue, reason: 'backs off');
    api.captivePortal = false;
    api.garbled = true;
    s = await sync.syncNow();
    expect(s.error, startsWith('Sync problem'));
    expect(s.running, isFalse);
    final first = sync.nextRun;
    // Still failing: the wait doubles.
    s = await sync.syncNow();
    expect(sync.nextRun.isAfter(first), isTrue);
    // A new bill while failing asks for a retry within 30 seconds, not 10 minutes.
    sync.nudge();
    expect(sync.nextRun.isBefore(now.add(const Duration(seconds: 31))), isTrue);
    api.garbled = false;
    s = await sync.syncNow();
    expect(s.error, isNull);
    expect(s.pending, 0);
  });

  test('without a server nothing is sent and sales stay queued', () async {
    await sell('a');
    final s = await sync.syncNow();
    expect(s.configured, isFalse);
    expect(s.pending, 1);
    expect(api.calls, isEmpty);
  });

  test('offline: keeps the sale, backs off, sends it when the server is back', () async {
    await sync.saveConfig(const SyncConfig('https://api.test', 'key-1', storeId: 'store-1'));
    await sell('a');
    api.up = false;
    var s = await sync.syncNow();
    expect(s.error, contains('Cannot reach the server'));
    expect(s.pending, 1);
    expect(s.lastSuccess, isNull);

    api.up = true;
    s = await sync.syncNow();
    expect(s.error, isNull);
    expect(s.pending, 0);
    expect(api.sales, hasLength(1));
    expect(s.lastSuccess, now);
    // Sent rows are not sent again.
    await sync.syncNow();
    expect(api.calls.where((c) => c.startsWith('POST /v1/sync/sales')), hasLength(1));
  });

  test('outbox goes in order and in batches to the right endpoints', () async {
    await sync.saveConfig(const SyncConfig('https://api.test/', 'key-1', storeId: 'store-1'));
    await sell('a');
    await sell('b');
    await sell('c');
    await products.upsertAll([cola.copyWith(priceCents: 399)]);
    await SqliteShiftRepository(db).close(Shift(
      id: 'sh-1',
      staffId: 'staff-sam',
      staffName: 'Sam',
      registerId: 'r',
      openedAt: DateTime.utc(2026, 12, 13, 8),
      opening: const CashCount({1000: 2}),
    ).close(at: DateTime.utc(2026, 12, 13, 16), counted: const CashCount({1000: 2}), expectedCents: 2000));
    await sync.syncNow();
    expect(api.calls.where((c) => !c.startsWith('GET')), [
      'POST /v1/sync/sales',
      'POST /v1/sync/sales',
      'PUT /v1/products',
      'POST /v1/sync/shifts',
    ]);
    expect(api.sales, hasLength(3));
    expect(api.pushedProducts.single['priceCents'], 399);
    expect(api.shifts['sh-1']!['staffName'], 'Sam');
  });

  test('a refused sale is parked and does not block the others', () async {
    await sync.saveConfig(const SyncConfig('https://api.test', 'key-1', storeId: 'store-1'));
    await sell('a');
    await sell('b');
    final bad = (await db.query('outbox', orderBy: 'seq')).first;
    api.badSaleIds.add((jsonDecode(bad['payload'] as String) as Map)['id'] as String);
    final s = await sync.syncNow();
    expect(s.error, isNull);
    expect(s.pending, 0);
    expect(s.failed, 1);
    expect(api.sales, hasLength(1));
    expect((await sync.failures()).single.$2, contains('bad sale'));

    api.badSaleIds.clear();
    await sync.retryFailed();
    final again = await sync.syncNow();
    expect(again.failed, 0);
    expect(api.sales, hasLength(2));
  });

  test('pulls product changes page by page from a cursor; server wins; inactive hidden', () async {
    await products.upsertAll([cola], queueSync: false);
    api.serverProducts.addAll([
      apiProduct('p1', '2026-12-13T01:00:00.000001Z'),
      apiProduct('p2', '2026-12-13T01:00:00.000002Z'),
      {...apiProduct('cola', '2026-12-13T01:00:00.000003Z', price: 375), 'barcodes': ['9300675024235']},
    ]);
    await sync.saveConfig(const SyncConfig('https://api.test', 'key-1', storeId: 'store-1'));
    await sync.syncNow();
    expect(api.calls.where((c) => c.startsWith('GET /v1/products')).length, 2);
    expect((await products.findByBarcode('bc-p2'))?.name, 'Item p2');
    expect((await products.findByBarcode('9300675024235'))?.priceCents, 375);
    expect(await db.query('outbox'), isEmpty, reason: 'pulled products are not sent back');

    api.calls.clear();
    api.serverProducts.add(apiProduct('p1', '2026-12-13T02:00:00.000000Z', active: false));
    await sync.syncNow();
    expect(api.calls.where((c) => c.startsWith('GET /v1/products')).single, contains('since=2026-12-13T01%3A00%3A00.000003Z'));
    expect(await products.findByBarcode('bc-p1'), isNull);
    expect((await products.search('Item')).map((p) => p.id), ['cola', 'p2']);
  });

  test('changing the store starts the product pull again', () async {
    api.serverProducts.add(apiProduct('p1', '2026-12-13T01:00:00.000001Z'));
    await sync.saveConfig(const SyncConfig('https://api.test', 'key-1', storeId: 'store-1'));
    await sync.syncNow();
    await sync.saveConfig(const SyncConfig('https://api.test', 'key-1', storeId: 'store-1'));
    api.calls.clear();
    await sync.syncNow();
    expect(api.calls.where((c) => c.startsWith('GET /v1/products')).single, contains('since='));
    await sync.saveConfig(const SyncConfig('https://api2.test', 'key-1', storeId: 'store-1'));
    api.calls.clear();
    await sync.syncNow();
    expect(api.calls.where((c) => c.startsWith('GET /v1/products')).single, isNot(contains('since=')));
  });

  test('connect: owner signs in once, only the key is kept', () async {
    expect(await sync.connect(url: 'https://api.test', email: 'o@x', password: 'wrong', deviceName: 'Till 1'),
        'Email or password is wrong');
    expect(await sync.config(), isNull);
    expect(await sync.connect(url: 'https://api.test', email: 'o@x', password: 'right password', deviceName: 'Till 1'),
        isNull);
    final c = (await sync.config())!;
    expect((c.deviceKey, c.storeName), ('key-1', 'Test Mart'));
    final settings = await db.query('settings');
    expect(settings.any((r) => '${r['value']}'.contains('right password')), isFalse);
  });

  test('a blocked till says so and keeps its sales', () async {
    await sync.saveConfig(const SyncConfig('https://api.test', 'key-1', storeId: 'store-1'));
    await sell('a');
    api.key = 'other-key';
    final s = await sync.syncNow();
    expect(s.error, contains('Connect it again'));
    expect(s.pending, 1);
    expect(s.failed, 0, reason: 'a 401 is not a bad row');
  });

  test('shift sync payload matches the shared example the API test posts', () {
    final s = Shift(
      id: 'shift-1',
      staffId: 'staff-sam',
      staffName: 'Sam',
      registerId: 'reg-1',
      openedAt: DateTime.utc(2026, 12, 12, 8),
      opening: const CashCount({10000: 2}),
    ).close(at: DateTime.utc(2026, 12, 12, 16), counted: const CashCount({10000: 3, 2000: 2, 500: 1, 50: 1}), expectedCents: 34560, note: '10c short');
    final example = jsonDecode(File('../../packages/core-spec/sync-shift.example.json').readAsStringSync());
    expect(jsonDecode(jsonEncode(s.toSyncJson())), example);
  });

  test('quiet rounds every 10 seconds skip the stock list until 20 seconds pass or something is sent', () async {
    await sync.saveConfig(const SyncConfig('https://api.test', 'key-1', storeId: 'store-1'));
    await sync.syncNow();
    expect(api.calls.where((c) => c == 'GET /v1/stock'), hasLength(1));
    expect(sync.serverChanged.value, 1, reason: 'open screens reload the new levels');
    await sync.syncNow();
    expect(api.calls.where((c) => c == 'GET /v1/stock'), hasLength(1), reason: 'nothing sent, under 20 seconds');
    expect(sync.serverChanged.value, 1, reason: 'nothing new arrived, so screens stay put');
    await sell('q');
    await sync.syncNow();
    expect(api.calls.where((c) => c == 'GET /v1/stock'), hasLength(2), reason: 'a sale went up');
    expect(SyncService.autoEvery, const Duration(seconds: 10));
    expect(SyncService.stockEvery, const Duration(seconds: 20));
  });

  test('looks up a bill sold on another till, for a return', () async {
    expect(await sync.lookupBills(7), isNull, reason: 'not connected');
    await sync.saveConfig(const SyncConfig('https://api.test', 'key-1', storeId: 'store-1'));
    final found = await sync.lookupBills(7, registerId: 'reg-here');
    expect(api.calls.last, 'GET /v1/sales/lookup?number=7&excludeRegister=reg-here');
    final b = found!.single;
    expect((b.tillName, b.sale.number, b.sale.totalCents, b.sale.staffName), ('Bottle shop till', 7, 1050, 'Ann'));
    expect(b.sale.lines.map((l) => (l.id, l.quantity)), [('ol-1', 2), ('ol-2', 1)]);
    expect(b.sale.payments.single.tender, Tender.card);
    expect(b.returned, {'ol-1': 1});
    expect(ReturnRequest(b.sale, alreadyReturned: b.returned).returnable(b.sale.lines.first), 1);
    api.up = false;
    expect(() => sync.lookupBills(7), throwsA(isA<ApiException>()));
  });

  testWidgets('sync screen connects the till and syncs', (tester) async {
    await tester.runAsync(() async {
      await sell('a');
    });
    await tester.pumpWidget(MaterialApp(home: SyncScreen(sync: sync)));
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
    expect(find.textContaining('Not connected'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('sync-url')), 'api.test');
    await tester.pump();
    expect(find.text('Server address must start with https://'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('sync-url')), 'https://api.test');
    await tester.enterText(find.byKey(const Key('sync-email')), 'owner@test.example');
    await tester.enterText(find.byKey(const Key('sync-password')), 'right password');
    await tester.pump();
    await tester.tap(find.byKey(const Key('sync-connect')));
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    expect(find.text('Connected and synced.'), findsOneWidget);
    expect(find.text('Connected to Test Mart. Syncs by itself every 10 seconds.'), findsOneWidget);
    expect(find.text('Waiting to send: 0'), findsOneWidget);
    expect(api.sales, hasLength(1));
  });

  test('a store with no products gets this till\'s catalogue first, once', () async {
    final seeding = SyncService(
      db: db,
      products: products,
      clientFor: (url, key) => ApiClient(baseUrl: url, deviceKey: key, client: api.client),
      clock: () => now,
    );
    await products.upsertAll([cola], queueSync: false); // starter catalogue
    await seeding.saveConfig(const SyncConfig('https://api.test', 'key-1', storeId: 'store-1'));
    await sell('a');
    await seeding.syncNow();
    expect(api.calls.where((c) => !c.startsWith('GET')), ['PUT /v1/products', 'POST /v1/sync/sales'],
        reason: 'products go before the sale that needs them');
    expect(api.pushedProducts.single['id'], 'cola');
    api.serverProducts.add(apiProduct('p9', '2026-12-13T01:00:00.000000Z'));
    api.calls.clear();
    await seeding.syncNow();
    expect(api.calls.where((c) => c.startsWith('PUT')), isEmpty, reason: 'only once');
  });

  test('a store that already has products does not get this till\'s catalogue', () async {
    final seeding = SyncService(
      db: db,
      products: products,
      clientFor: (url, key) => ApiClient(baseUrl: url, deviceKey: key, client: api.client),
      clock: () => now,
    );
    await products.upsertAll([cola], queueSync: false);
    api.serverProducts.add(apiProduct('p1', '2026-12-13T01:00:00.000000Z'));
    await seeding.saveConfig(const SyncConfig('https://api.test', 'key-1', storeId: 'store-1'));
    await seeding.syncNow();
    expect(api.pushedProducts, isEmpty);
  });

  test('members, offers and settlements go up; members and offers come down', () async {
    final members = SqliteMemberRepository(db, clock: () => now);
    final offers = SqliteOfferRepository(db, clock: () => now);
    sync = SyncService(
      db: db,
      products: products,
      members: members,
      offers: offers,
      clientFor: (url, key) => ApiClient(baseUrl: url, deviceKey: key, client: api.client),
      clock: () => now,
      seedCatalogue: false,
    );
    await sync.saveConfig(const SyncConfig('https://api.test', 'key-1', storeId: 'store-1'));
    await members.save(const Member(id: 'm-1', name: 'Priya', phone: '0412 345 678'));
    await offers.save(Offer(id: 'o-1', productId: 'cola', priceCents: 200, label: 'Near expiry', endsAt: now.add(const Duration(days: 1))));
    await SqliteSettlementRepository(db).save(Settlement(
      id: 'st-1', registerId: 'r', tradingDay: '2026-12-13', from: now, to: now, totals: const ShiftTotals(saleCount: 0, salesCents: 0, cashCents: 0),
      floatCents: 0, counted: const CashCount(), createdAt: now));
    api.serverMembers.add({'id': 'm-2', 'name': 'Tom', 'phone': '0400 111 222', 'cardCode': 'M2', 'active': true, 'updatedAt': '2026-12-13T09:00:00Z'});
    api.serverOffers.add({'id': 'o-2', 'productId': 'cola', 'priceCents': 300, 'label': 'Member special', 'membersOnly': true, 'active': true});
    final s = await sync.syncNow();
    expect(s.error, isNull);
    expect(api.members['m-1']!['phone'], '0412 345 678');
    expect(api.offers['o-1']!['priceCents'], 200);
    expect(api.settlements['st-1']!['tradingDay'], '2026-12-13');
    expect((await members.byCode('M2'))!.name, 'Tom');
    expect((await offers.all()).map((o) => o.id).toSet(), {'o-1', 'o-2'});
    expect(api.calls, contains('GET /v1/members?limit=500'));
    await sync.syncNow();
    expect(api.calls, contains('GET /v1/members?limit=500&since=m1'));
  });

  group('stock', () {
    late SqliteStockRepository stock;
    setUp(() => stock = SqliteStockRepository(db));
    Future<int> onHand() async => (await stock.onHand(['cola']))['cola']!;
    StockMove move(String id, int q, [StockReason r = StockReason.receive]) =>
        StockMove(id: id, productId: 'cola', quantity: q, reason: r, staffName: 'Sam', createdAt: now);

    test('works offline: sales take stock out, deliveries and counts change it', () async {
      expect(await onHand(), 0);
      await stock.record(move('m1', 24));
      await sell('a');
      await sell('b');
      expect(await onHand(), 22);
      await stock.record(move('m2', -1, StockReason.adjust));
      await stock.record(move('m1', 24)); // same move again changes nothing
      expect(await onHand(), 21);
      expect((await stock.recent()).map((v) => v.move.id), ['m2', 'm1'], reason: 'sales are not in the stock history');
      expect((await db.query('outbox', where: "kind = 'stock'")).length, 2);
    });

    test('after syncing, the server level replaces sent moves without counting twice', () async {
      await sync.saveConfig(const SyncConfig('https://api.test', 'key-1', storeId: 'store-1'));
      await stock.record(move('m1', 24));
      await sell('a');
      await sync.syncNow();
      expect(api.stockMoves.keys, ['m1']);
      expect(api.levels()['cola'], 23);
      expect(await onHand(), 23);
      expect(await db.query('stock_moves', where: 'synced <> 1'), isEmpty);
      expect(await stock.lowStockDefault(), 8, reason: 'the store setting comes with the levels');

      // Another till sells 3 and receives 10; this till sells 1 offline.
      api.stockMoves['other-till'] = {'id': 'other-till', 'productId': 'cola', 'quantity': 7};
      api.up = false;
      await sell('b');
      await sync.syncNow();
      expect(await onHand(), 22, reason: 'offline: last known level and the local sale');
      api.up = true;
      await sync.syncNow();
      expect(await onHand(), 29, reason: '23 + 7 from the other till - 1 sold here');
    });

    test('a sent move keeps counting until levels that include it arrive', () async {
      await sync.saveConfig(const SyncConfig('https://api.test', 'key-1', storeId: 'store-1'));
      await stock.record(move('m1', 5));
      // Push works but the level pull fails.
      api.stockDown = true;
      await sync.syncNow();
      expect(api.stockMoves.keys, ['m1']);
      expect(await onHand(), 5);
      api.stockDown = false;
      now = now.add(const Duration(hours: 1));
      await sync.syncNow();
      expect(await onHand(), 5);
    });

    test('a refused move is parked; the others still go', () async {
      await sync.saveConfig(const SyncConfig('https://api.test', 'key-1', storeId: 'store-1'));
      api.badMoveIds.add('bad');
      await stock.record(move('bad', 3));
      await stock.record(move('good', 2));
      final s = await sync.syncNow();
      expect(s.failed, 1);
      expect(api.stockMoves.keys, ['good']);
      expect(await onHand(), 5, reason: 'the parked move still counts here');
    });
  });
}
