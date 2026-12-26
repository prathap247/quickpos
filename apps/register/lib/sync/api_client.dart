import 'dart:convert';

import 'package:http/http.dart' as http;

import '../domain/gift_card.dart';
import '../domain/member.dart';
import '../domain/offer.dart';
import '../domain/sale.dart';
import '../domain/product.dart';

/// The API refused or could not be reached.
class ApiException implements Exception {
  ApiException(this.message, {this.status});
  final String message;

  /// HTTP status, or null when the server could not be reached.
  final int? status;

  /// The request itself is bad (4xx): sending it again will not help.
  bool get rejected =>
      status != null && status! >= 400 && status! < 500 && !const {401, 403, 408, 429}.contains(status);

  /// The till's key is missing, wrong or blocked.
  bool get unauthorised => status == 401 || status == 403;

  @override
  String toString() => status == null ? message : '$status: $message';
}

class ProductPage {
  const ProductPage(this.active, this.inactiveIds, this.cursor);
  final List<Product> active;
  final List<String> inactiveIds;
  final String? cursor;
  int get length => active.length + inactiveIds.length;
}

class StockSnapshot {
  const StockSnapshot(this.levels, this.lowStockDefault);
  final Map<String, int> levels;
  final int? lowStockDefault;
}

class DeviceRegistration {
  const DeviceRegistration(this.deviceId, this.deviceKey, this.storeId, this.storeName);
  final String deviceId;
  final String deviceKey;
  final String storeId;
  final String storeName;
}

/// Talks to apps/api. Data calls carry this till's device key; the server
/// works out the store from it.
/// A bill found on the server, from any till, with what was already
/// returned from each of its lines (on any till).
class RemoteBill {
  const RemoteBill(this.sale, this.returned, this.tillName);
  final CompletedSale sale;
  final Map<String, int> returned;
  final String? tillName;
}

class ApiClient {
  ApiClient({required this.baseUrl, this.deviceKey, http.Client? client, this.timeout = const Duration(seconds: 20)})
      : _http = client ?? http.Client();

  final String baseUrl;
  final String? deviceKey;
  final Duration timeout;
  final http.Client _http;

  Uri _uri(String path, [Map<String, String>? query]) {
    final base = baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl;
    return Uri.parse('$base$path').replace(queryParameters: query);
  }

  Map<String, String> get _headers => {
        'content-type': 'application/json',
        if (deviceKey != null) 'authorization': 'Bearer $deviceKey',
      };

  Future<Map<String, dynamic>> _send(String method, String path, {Object? body, Map<String, String>? query}) async {
    final req = http.Request(method, _uri(path, query))..headers.addAll(_headers);
    if (body != null) req.body = jsonEncode(body);
    http.Response res;
    try {
      res = await http.Response.fromStream(await _http.send(req).timeout(timeout));
    } catch (e) {
      throw ApiException('Cannot reach the server ($e)');
    }
    if (res.statusCode >= 200 && res.statusCode < 300) {
      if (res.body.isEmpty) return const {};
      try {
        return jsonDecode(res.body) as Map<String, dynamic>;
      } catch (_) {
        // Hotel-style Wi-Fi sign-in pages and proxies answer with a web page.
        throw ApiException('The server sent an unexpected reply. If this Wi-Fi has a sign-in page, open a browser and sign in first.');
      }
    }
    var msg = res.reasonPhrase ?? 'error';
    try {
      msg = (jsonDecode(res.body) as Map)['error']?.toString() ?? msg;
    } catch (_) {}
    throw ApiException(msg, status: res.statusCode);
  }

  Future<void> health() async => _send('GET', '/health');

  /// The owner signs in once to connect this till. Only the returned key is
  /// kept; the password is not stored.
  Future<DeviceRegistration> registerDevice({required String email, required String password, required String deviceName}) async {
    final j = await _send('POST', '/v1/auth/register-device',
        body: {'email': email, 'password': password, 'deviceName': deviceName});
    return DeviceRegistration(
        j['deviceId'] as String, j['deviceKey'] as String, j['storeId'] as String, j['storeName'] as String);
  }

  Future<ProductPage> products({String? since, int limit = 500}) async {
    final j = await _send('GET', '/v1/products', query: {'limit': '$limit', 'since': ?since});
    final active = <Product>[];
    final inactive = <String>[];
    for (final p in (j['products'] as List).cast<Map<String, dynamic>>()) {
      if (p['active'] == false) {
        inactive.add(p['id'] as String);
      } else {
        active.add(Product.fromApi(p));
      }
    }
    return ProductPage(active, inactive, j['cursor'] as String?);
  }

  /// Sends one batch of outbox payloads of one kind.
  Future<void> push(String kind, List<Map<String, dynamic>> items) => switch (kind) {
        'sale' => _send('POST', '/v1/sync/sales', body: {'sales': items}),
        'shift' => _send('POST', '/v1/sync/shifts', body: {'shifts': items}),
        'product' => _send('PUT', '/v1/products', body: {'products': items}),
        'stock' => _send('POST', '/v1/sync/stock', body: {'moves': items}),
        'member' => _send('PUT', '/v1/members', body: {'members': items}),
        'offer' => _send('PUT', '/v1/offers', body: {'offers': items}),
        'settlement' => _send('POST', '/v1/sync/settlements', body: {'settlements': items}),
        'refusal' => _send('POST', '/v1/sync/refusals', body: {'refusals': items}),
        'drawer' => _send('POST', '/v1/sync/drawer-opens', body: {'opens': items}),
        _ => throw ApiException('unknown outbox kind $kind', status: 400),
      };

  /// Stock on hand per product across every till in the store, and the
  /// store's default low stock level.
  Future<StockSnapshot> stockLevels() async {
    final j = await _send('GET', '/v1/stock');
    return StockSnapshot({
      for (final l in (j['levels'] as List).cast<Map<String, dynamic>>())
        l['productId'] as String: (l['onHand'] as num).toInt()
    }, (j['lowStockDefault'] as num?)?.toInt());
  }

  /// What a member owes on pay later, across every till.
  Future<int> owedBy(String memberId) async {
    final j = await _send('GET', '/v1/members/${Uri.encodeComponent(memberId)}/account');
    return (j['owedCents'] as num).toInt();
  }

  /// Members changed since [since], and the next cursor.
  Future<(List<Member>, String?)> members({String? since, int limit = 500}) async {
    final j = await _send('GET', '/v1/members', query: {'limit': '$limit', 'since': ?since});
    return ([for (final m in (j['members'] as List).cast<Map<String, dynamic>>()) Member.fromApi(m)], j['cursor'] as String?);
  }

  /// Offers changed since [since] (ended ones too), and the next cursor.
  Future<(List<Offer>, String?)> offers({String? since, int limit = 500}) async {
    final j = await _send('GET', '/v1/offers', query: {'limit': '$limit', 'since': ?since});
    return ([for (final o in (j['offers'] as List).cast<Map<String, dynamic>>()) Offer.fromApi(o)], j['cursor'] as String?);
  }

  /// Completed bills with this number from every till in the store.
  /// Refunds from [excludeRegister] are left out of `returned`: that till
  /// counts its own, including ones not sent yet.
  Future<List<RemoteBill>> lookupBills(int number, {String? excludeRegister}) async {
    final j = await _send('GET', '/v1/sales/lookup', query: {'number': '$number', 'excludeRegister': ?excludeRegister});
    return [
      for (final s in (j['sales'] as List).cast<Map<String, dynamic>>())
        RemoteBill(
          CompletedSale.fromSyncJson(s),
          {for (final e in ((s['returned'] as Map?) ?? const {}).entries) e.key as String: (e.value as num).toInt()},
          s['tillName'] as String?,
        )
    ];
  }

  /// A gift card's balance; exists is false for a code the store never issued.
  Future<GiftCardBalance> giftCard(String code) async {
    final j = await _send('GET', '/v1/giftcards/${Uri.encodeComponent(code)}');
    return GiftCardBalance(code, (j['balanceCents'] as num?)?.toInt() ?? 0, exists: j['exists'] == true);
  }

  /// What the owner set for every till on the owner site, and when (both
  /// null when never set there).
  Future<(Map<String, dynamic>?, String?)> tillSettings() async {
    final j = await _send('GET', '/v1/store/till-settings');
    return (j['settings'] as Map<String, dynamic>?, j['updatedAt'] as String?);
  }

  /// Purchase orders waiting for their delivery.
  Future<List<OpenOrder>> openOrders() async {
    final j = await _send('GET', '/v1/orders/open');
    return [for (final o in (j['orders'] as List? ?? const [])) OpenOrder.fromJson(o as Map<String, dynamic>)];
  }

  /// Books a delivery in: units received per order line.
  /// [expires]: best-before dates (YYYY-MM-DD) by line id, where entered.
  Future<void> receiveOrder(String orderId, Map<String, int> received,
      {String? staffName, Map<String, String> expires = const {}}) async {
    await _send('POST', '/v1/orders/${Uri.encodeComponent(orderId)}/receive', body: {
      'lines': [
        for (final e in received.entries)
          {'lineId': e.key, 'quantity': e.value, if (expires[e.key] != null) 'expiresOn': expires[e.key]}
      ],
      'staffName': staffName,
    });
  }

  void close() => _http.close();
}

/// A purchase order sent to a supplier and not yet received.
class OpenOrder {
  const OpenOrder({required this.id, required this.number, required this.supplier, this.orderedOn, required this.lines});
  final String id;
  final int number;
  final String supplier;
  final String? orderedOn;
  final List<OpenOrderLine> lines;

  factory OpenOrder.fromJson(Map<String, dynamic> j) => OpenOrder(
        id: '${j['id']}',
        number: (j['number'] as num).toInt(),
        supplier: j['supplier'] as String? ?? '',
        orderedOn: j['orderedOn'] as String?,
        lines: [for (final l in (j['lines'] as List? ?? const [])) OpenOrderLine.fromJson(l as Map<String, dynamic>)],
      );
}

class OpenOrderLine {
  const OpenOrderLine({required this.lineId, required this.productId, required this.name, required this.quantity, this.barcodes = const []});
  final String lineId;
  final String productId;
  final String name;
  final int quantity;
  final List<String> barcodes;

  factory OpenOrderLine.fromJson(Map<String, dynamic> j) => OpenOrderLine(
        lineId: '${j['lineId']}',
        productId: j['productId'] as String,
        name: j['name'] as String? ?? '',
        quantity: (j['quantity'] as num).toInt(),
        barcodes: [for (final b in (j['barcodes'] as List? ?? const [])) '$b'],
      );
}
