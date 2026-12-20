import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import 'payment_terminal.dart';

/// Linkly Cloud (formerly PC-EFTPOS) set-up kept on this till. [secret]
/// comes from pairing once with the PIN pad and lasts until the Linkly
/// password changes or another till pairs the same PIN pad.
class LinklySettings {
  const LinklySettings({this.secret, this.sandbox = false, this.posId});
  final String? secret;
  final bool sandbox;

  /// This till's id at Linkly (UUID v4), made once when it pairs.
  final String? posId;

  bool get paired => secret != null && secret!.isNotEmpty && posId != null;

  String get authBase => sandbox ? 'https://auth.sandbox.cloud.pceftpos.com/v1' : 'https://auth.cloud.pceftpos.com/v1';
  String get restBase =>
      sandbox ? 'https://rest.pos.sandbox.cloud.pceftpos.com/v1/sessions' : 'https://rest.pos.cloud.pceftpos.com/v1/sessions';

  String toJson() => jsonEncode({'secret': secret, 'sandbox': sandbox, 'posId': posId});

  static LinklySettings fromJson(String? s) {
    if (s == null || s.isEmpty) return const LinklySettings();
    Object? j;
    try {
      j = jsonDecode(s);
    } catch (_) {
      return const LinklySettings(); // a damaged setting must not stop the till
    }
    if (j is! Map) return const LinklySettings();
    return LinklySettings(
      secret: j['secret'] as String?,
      sandbox: j['sandbox'] == true,
      posId: j['posId'] as String?,
    );
  }
}

/// Thrown when pairing or signing in to Linkly fails; [message] is for the cashier.
class LinklyException implements Exception {
  const LinklyException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The card machine through Linkly Cloud: the till sends the amount, the
/// PIN pad shows it, and the answer comes back. Works with the PIN pads
/// of the big Australian banks (CBA, NAB, Westpac, ANZ and others) that
/// Linkly supports.
///
/// If the answer is lost (timeout, server error, no internet), the till
/// asks Linkly for that transaction's status for up to 3 minutes. Linkly
/// either gives the final answer or says it never reached the PIN pad;
/// anything else ends as "no answer" and the cashier checks the PIN pad's
/// screen by hand, so a customer is never charged twice.
class LinklyCloudTerminal implements PaymentTerminal {
  LinklyCloudTerminal(
    this.settings, {
    http.Client? client,
    this.posVersion = '1.0',
    this.operator,
    Duration? recoverFor,
    Duration? firstWait,
    DateTime Function()? clock,
    Future<void> Function(Duration)? sleep,
  })  : _client = client ?? http.Client(),
        recoverFor = recoverFor ?? const Duration(minutes: 3),
        firstWait = firstWait ?? const Duration(seconds: 200),
        _clock = clock ?? DateTime.now,
        _sleep = sleep ?? Future.delayed;

  LinklySettings settings;
  final http.Client _client;
  final String posVersion;

  /// Who is serving, sent to Linkly as "id|name" for its reports.
  String Function()? operator;

  /// How long to keep asking for a lost answer before handing over to the cashier.
  final Duration recoverFor;

  /// How long one request may wait: the customer may take a while at the PIN pad.
  final Duration firstWait;
  final DateTime Function() _clock;
  final Future<void> Function(Duration) _sleep;

  static const posName = 'QuickPOS';

  /// Identifies QuickPOS at Linkly; the same for every shop.
  static const posVendorId = '7b3c1f2e-5d4a-4c8b-9e61-2a0f6d9c4b17';

  String? _token;
  DateTime? _tokenExpires;

  @override
  String get name => 'Card machine (Linkly)';

  /// Phone orders are keyed on the PIN pad's own menu, so the card screen
  /// treats them like a standalone machine.
  bool get keysPhoneOrdersByHand => true;

  static const _json = {'Content-Type': 'application/json', 'Accept': 'application/json'};

  /// Pairs this till with a PIN pad: the Linkly Cloud username and
  /// password, and the code the PIN pad shows in its pairing menu.
  /// Returns the settings to save.
  static Future<LinklySettings> pair({
    required String username,
    required String password,
    required String pairCode,
    bool sandbox = false,
    http.Client? client,
  }) async {
    final c = client ?? http.Client();
    final base = LinklySettings(sandbox: sandbox);
    http.Response r;
    try {
      r = await c
          .post(Uri.parse('${base.authBase}/pairing/cloudpos'),
              headers: _json, body: jsonEncode({'username': username, 'password': password, 'pairCode': pairCode}))
          .timeout(const Duration(seconds: 30));
    } catch (e) {
      throw LinklyException('Could not reach Linkly ($e). Check the internet connection.');
    }
    if (r.statusCode == 401 || r.statusCode == 403) {
      throw const LinklyException('Linkly did not accept the username, password or pair code.');
    }
    if (r.statusCode != 200) throw LinklyException('Linkly refused the pairing (${r.statusCode}).');
    final secret = (jsonDecode(r.body) as Map)['secret'] as String?;
    if (secret == null || secret.isEmpty) throw const LinklyException('Linkly did not send a pairing secret.');
    return LinklySettings(secret: secret, sandbox: sandbox, posId: const Uuid().v4());
  }

  Future<String> _bearer({bool fresh = false}) async {
    final t = _token;
    final exp = _tokenExpires;
    if (!fresh && t != null && exp != null && _clock().isBefore(exp.subtract(const Duration(minutes: 5)))) return t;
    if (!settings.paired) throw const LinklyException('This till is not paired with a Linkly PIN pad.');
    final r = await _client
        .post(Uri.parse('${settings.authBase}/tokens/cloudpos'),
            headers: _json,
            body: jsonEncode({
              'secret': settings.secret,
              'posName': posName,
              'posVersion': posVersion,
              'posId': settings.posId,
              'posVendorId': posVendorId,
            }))
        .timeout(const Duration(seconds: 30));
    if (r.statusCode != 200) throw LinklyException('Linkly sign-in failed (${r.statusCode}). Pair the PIN pad again.');
    final j = jsonDecode(r.body) as Map;
    _token = j['token'] as String;
    _tokenExpires = _clock().add(Duration(seconds: (j['expirySeconds'] as num?)?.toInt() ?? 600));
    return _token!;
  }

  @override
  Future<TerminalResult> purchase(
          {required int amountCents, required String reference, bool moto = false, int cashOutCents = 0}) =>
      _transaction({
        'TxnType': 'P',
        'AmtPurchase': amountCents,
        if (cashOutCents > 0) 'AmtCash': cashOutCents,
      }, amountCents + cashOutCents, reference);

  @override
  Future<TerminalResult> refund({required int amountCents, required String reference}) =>
      _transaction({'TxnType': 'R', 'AmtPurchase': amountCents}, amountCents, reference);

  Future<TerminalResult> _transaction(Map<String, Object> fields, int totalCents, String reference) async {
    // A new session id for every attempt, as Linkly requires.
    final session = const Uuid().v4();
    final url = Uri.parse('${settings.restBase}/$session/transaction?async=false');
    final body = jsonEncode({
      'Request': {
        'Merchant': '00',
        ...fields,
        'TxnRef': _txnRef(reference),
        'CurrencyCode': 'AUD',
        'CutReceipt': '0',
        'ReceiptAutoPrint': '0',
        'Application': '00',
        'PurchaseAnalysisData': {
          'OPR': (operator?.call() ?? '0|QuickPOS').replaceAll(RegExp(r'[^ -~]'), ''),
          'AMT': '$totalCents',
          'PCM': '1000',
        },
      },
    });

    String token;
    try {
      token = await _bearer();
    } catch (_) {
      // Nothing reached the PIN pad: safe for the cashier to try again.
      return const TerminalResult(TerminalOutcome.declined, message: 'Could not sign in to Linkly');
    }

    http.Response? r;
    try {
      r = await _client
          .post(url, headers: {..._json, 'Authorization': 'Bearer $token'}, body: body)
          .timeout(firstWait);
      if (r.statusCode == 401) {
        token = await _bearer(fresh: true);
        r = await _client
            .post(url, headers: {..._json, 'Authorization': 'Bearer $token'}, body: body)
            .timeout(firstWait);
      }
    } catch (_) {
      r = null; // lost on the way: ask Linkly what happened
    }
    if (r != null) {
      if (r.statusCode == 200) return _result(r.body);
      if (r.statusCode == 400) {
        return const TerminalResult(TerminalOutcome.declined, message: 'Linkly refused the request');
      }
    }
    return _recover(session);
  }

  /// Asks for a lost answer with backoff until Linkly gives one or time runs out.
  Future<TerminalResult> _recover(String session) async {
    final url = Uri.parse('${settings.restBase}/$session/transaction');
    final until = _clock().add(recoverFor);
    var wait = const Duration(seconds: 1);
    final rnd = Random();
    while (_clock().isBefore(until)) {
      await _sleep(wait + Duration(milliseconds: rnd.nextInt(400)));
      try {
        final token = await _bearer();
        final r = await _client
            .get(url, headers: {..._json, 'Authorization': 'Bearer $token'})
            .timeout(const Duration(seconds: 30));
        switch (r.statusCode) {
          case 200:
            return _result(r.body);
          case 404:
            // Never reached the PIN pad, so nothing was charged.
            return const TerminalResult(TerminalOutcome.declined, message: 'Did not reach the card machine');
          case 202:
            wait = const Duration(seconds: 2); // still at the PIN pad
            continue;
          case 400:
            return const TerminalResult(TerminalOutcome.connectionLost);
          case 401:
            await _bearer(fresh: true);
        }
      } catch (_) {
        // keep trying until time runs out
      }
      wait = Duration(milliseconds: min(wait.inMilliseconds * 2, 16000));
    }
    return const TerminalResult(TerminalOutcome.connectionLost);
  }

  static TerminalResult _result(String body) {
    final j = jsonDecode(body);
    final res = j is Map ? (j['Response'] ?? j['response'] ?? j) as Map : const {};
    Object? f(String k) => res[k] ?? res['${k[0].toLowerCase()}${k.substring(1)}'];
    final ok = f('Success') == true;
    final text = (f('ResponseText') as String?)?.trim();
    if (ok) {
      final auth = (f('AuthCode') as String?)?.trim();
      final card = (f('CardType') as String?)?.trim();
      return TerminalResult(TerminalOutcome.approved,
          authCode: auth == null || auth.isEmpty ? null : auth,
          cardLabel: card == null || card.isEmpty ? null : card,
          message: text);
    }
    final code = (f('ResponseCode') as String?)?.trim();
    final cancelled = code == 'TM' || (text?.toUpperCase().contains('CANCEL') ?? false);
    return TerminalResult(cancelled ? TerminalOutcome.cancelled : TerminalOutcome.declined,
        message: text == null || text.isEmpty ? 'DECLINED' : text);
  }

  /// Linkly takes up to 16 characters, printed on the bank slip.
  static String _txnRef(String reference) {
    final clean = reference.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
    return clean.length <= 16 ? clean : clean.substring(clean.length - 16);
  }
}
