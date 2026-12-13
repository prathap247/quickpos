import 'dart:convert';

import 'package:http/http.dart' as http;

import '../domain/product.dart';

/// The API refused or could not be reached.
class ApiException implements Exception {
  ApiException(this.message, {this.status});
  final String message;

  /// HTTP status, or null when the server could not be reached.
  final int? status;

  /// The request itself is bad (4xx): sending it again will not help.
  bool get rejected => status != null && status! >= 400 && status! < 500 && status != 408 && status != 429;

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

/// Talks to apps/api. Every call is scoped to one store by the x-store-id
/// header until API login lands.
class ApiClient {
  ApiClient({required this.baseUrl, required this.storeId, http.Client? client, this.timeout = const Duration(seconds: 20)})
      : _http = client ?? http.Client();

  final String baseUrl;
  final String storeId;
  final Duration timeout;
  final http.Client _http;

  Uri _uri(String path, [Map<String, String>? query]) {
    final base = baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl;
    return Uri.parse('$base$path').replace(queryParameters: query);
  }

  Map<String, String> get _headers => {'content-type': 'application/json', 'x-store-id': storeId};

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
      return res.body.isEmpty ? const {} : jsonDecode(res.body) as Map<String, dynamic>;
    }
    var msg = res.reasonPhrase ?? 'error';
    try {
      msg = (jsonDecode(res.body) as Map)['error']?.toString() ?? msg;
    } catch (_) {}
    throw ApiException(msg, status: res.statusCode);
  }

  Future<void> health() async => _send('GET', '/health');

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
        _ => throw ApiException('unknown outbox kind $kind', status: 400),
      };

  void close() => _http.close();
}
