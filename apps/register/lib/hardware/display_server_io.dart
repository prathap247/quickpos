import 'dart:async';
import 'dart:developer' as dev;
import 'dart:io';

import 'customer_display.dart';

/// Serves the customer display page on this till's network, port [port].
/// A tablet or second screen on the same Wi-Fi opens the address in its
/// browser; nothing goes through the internet.
class LocalCustomerDisplay implements CustomerDisplay {
  LocalCustomerDisplay._(this._server, this._ip);

  final HttpServer _server;
  final String? _ip;
  String _json = displayJson(const DisplayState());

  static const port = 8765;

  /// Starts the server, or returns null when the port can't be opened.
  static Future<LocalCustomerDisplay?> start({int port = LocalCustomerDisplay.port}) async {
    try {
      final server = await HttpServer.bind(InternetAddress.anyIPv4, port, shared: true);
      final d = LocalCustomerDisplay._(server, await _lanAddress());
      server.listen(d._handle, onError: (Object e) => dev.log('display: $e', name: 'quickpos'));
      return d;
    } catch (e) {
      dev.log('customer display could not start: $e', name: 'quickpos');
      return null;
    }
  }

  static Future<String?> _lanAddress() async {
    try {
      final ifaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
      for (final i in ifaces) {
        for (final a in i.addresses) {
          if (!a.isLoopback && !a.isLinkLocal) return a.address;
        }
      }
    } catch (_) {}
    return null;
  }

  void _handle(HttpRequest req) {
    final res = req.response;
    res.headers.set('Cache-Control', 'no-store');
    if (req.method != 'GET') {
      res.statusCode = HttpStatus.methodNotAllowed;
    } else if (req.uri.path == '/state') {
      res.headers.contentType = ContentType.json;
      res.write(_json);
    } else if (req.uri.path == '/' || req.uri.path == '/index.html') {
      res.headers.contentType = ContentType.html;
      res.write(customerDisplayPage);
    } else {
      res.statusCode = HttpStatus.notFound;
    }
    unawaited(res.close().catchError((Object _) {}));
  }

  @override
  void show(DisplayState state) => _json = displayJson(state);

  @override
  String? get address => 'http://${_ip ?? 'this-till'}:${_server.port}';

  Future<void> stop() => _server.close(force: true);
}

Future<CustomerDisplay?> startLocalDisplay() => LocalCustomerDisplay.start();

Future<void> stopLocalDisplay(CustomerDisplay d) async {
  if (d is LocalCustomerDisplay) await d.stop();
}
