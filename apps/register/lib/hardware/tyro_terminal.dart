import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'payment_terminal.dart';

/// Tyro set-up kept on this till: the merchant and terminal ids from Tyro,
/// and the integration key the terminal gives back when it pairs.
class TyroSettings {
  const TyroSettings({this.mid, this.tid, this.integrationKey, this.test = false, this.apiKey});
  final int? mid;
  final int? tid;
  final String? integrationKey;

  /// Tyro's test system and terminal simulator, for trying it out.
  final bool test;

  /// QuickPOS's API key from Tyro (given after Tyro accredits the app).
  /// The test system takes any key.
  final String? apiKey;

  bool get paired => mid != null && tid != null && (integrationKey ?? '').isNotEmpty;

  /// Where Tyro's iClient script comes from.
  String get scriptBase => test ? 'https://iclientsimulator.test.tyro.com' : 'https://iclient.tyro.com';

  TyroSettings copyWith({int? mid, int? tid, String? integrationKey, bool? test, String? apiKey}) => TyroSettings(
        mid: mid ?? this.mid,
        tid: tid ?? this.tid,
        integrationKey: integrationKey ?? this.integrationKey,
        test: test ?? this.test,
        apiKey: apiKey ?? this.apiKey,
      );

  String toJson() => jsonEncode({'mid': mid, 'tid': tid, 'integrationKey': integrationKey, 'test': test, 'apiKey': apiKey});

  static TyroSettings fromJson(String? s) {
    if (s == null || s.isEmpty) return const TyroSettings();
    try {
      final j = jsonDecode(s);
      if (j is! Map) return const TyroSettings();
      int? n(Object? v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}');
      return TyroSettings(
        mid: n(j['mid']),
        tid: n(j['tid']),
        integrationKey: j['integrationKey'] as String?,
        test: j['test'] == true,
        apiKey: j['apiKey'] as String?,
      );
    } catch (_) {
      return const TyroSettings(); // a damaged setting must not stop the till
    }
  }
}

/// What the Tyro terminal is showing the cashier: a status line, and a
/// question with buttons (such as "Signature OK?") that needs an answer.
class TyroPrompt {
  const TyroPrompt({this.status, this.question, this.options = const []});
  final String? status;
  final String? question;
  final List<String> options;
}

/// Runs Tyro's iClient script. On the till it is a hidden WebView; tests
/// use a fake. [call] runs one of the page's functions with JSON
/// arguments; [events] carries what the page posts back.
abstract class TyroBridge {
  /// False where no WebView can run (Windows, the browser preview).
  bool get available;

  /// Loads iClient for [settings]. Resolves when the page says it is ready.
  Future<void> load(TyroSettings settings);

  Future<void> call(String function, List<Object?> args);
  Stream<Map<String, dynamic>> get events;
}

/// Thrown when pairing fails; [message] is for the cashier.
class TyroException implements Exception {
  const TyroException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// A Tyro card machine through Tyro's iClient: the till sends the amount,
/// the terminal shows it, and the result comes back. Questions the
/// terminal asks (signature, and the like) show on the card screen.
///
/// Only APPROVED means the money was taken. DECLINED and CANCELLED let the
/// cashier try again or pay another way. Anything else (system error, no
/// answer, the script not loading) is "no answer": the cashier checks the
/// terminal's screen, so a customer is never charged twice.
class TyroTerminal implements PaymentTerminal {
  TyroTerminal(this.settings, this.bridge, {this.readyWait = const Duration(seconds: 20)});

  TyroSettings settings;
  final TyroBridge bridge;
  final Duration readyWait;

  /// What the card screen shows while a transaction runs.
  final prompt = ValueNotifier<TyroPrompt?>(null);

  bool _busy = false;
  TyroSettings? _loaded;

  @override
  String get name => 'Card machine (Tyro)';

  /// Phone orders are keyed on the terminal itself.
  bool get keysPhoneOrdersByHand => true;

  Future<void> _ensureLoaded() async {
    if (_loaded != null && _loaded!.test == settings.test && _loaded!.apiKey == settings.apiKey) return;
    await bridge.load(settings).timeout(readyWait);
    _loaded = settings;
  }

  /// Answers the question on screen with one of its options.
  Future<void> answer(String option) async {
    final p = prompt.value;
    prompt.value = TyroPrompt(status: p?.status);
    await bridge.call('qpAnswer', [option]);
  }

  /// Asks the terminal to stop the transaction (it may already be too late).
  Future<void> cancel() => bridge.call('qpCancel', const []);

  @override
  Future<TerminalResult> purchase(
          {required int amountCents, required String reference, bool moto = false, int cashOutCents = 0}) =>
      _run('qpPurchase', {
        'amount': '$amountCents',
        if (cashOutCents > 0) 'cashout': '$cashOutCents',
        'integratedReceipt': false,
        // Card surcharges are banned in Australia from 1 October 2026.
        'enableSurcharge': false,
        'transactionId': reference,
      });

  @override
  Future<TerminalResult> refund({required int amountCents, required String reference}) =>
      _run('qpRefund', {'amount': '$amountCents', 'integratedReceipt': false, 'transactionId': reference});

  Future<TerminalResult> _run(String function, Map<String, Object?> params) async {
    if (!settings.paired) return const TerminalResult(TerminalOutcome.connectionLost, message: 'Tyro is not paired');
    if (!bridge.available) {
      return const TerminalResult(TerminalOutcome.connectionLost, message: 'Tyro does not run on this device');
    }
    if (_busy) return const TerminalResult(TerminalOutcome.connectionLost, message: 'Another card payment is running');
    _busy = true;
    prompt.value = const TyroPrompt(status: 'Connecting to the Tyro terminal…');
    StreamSubscription<Map<String, dynamic>>? sub;
    try {
      await _ensureLoaded();
      final done = Completer<TerminalResult>();
      sub = bridge.events.listen((e) {
        switch (e['type']) {
          case 'status':
            prompt.value = TyroPrompt(status: e['message'] as String?, question: prompt.value?.question, options: prompt.value?.options ?? const []);
          case 'question':
            prompt.value = TyroPrompt(
              status: prompt.value?.status,
              question: e['text'] as String?,
              options: [for (final o in (e['options'] as List? ?? const [])) '$o'],
            );
          case 'complete':
            if (!done.isCompleted) done.complete(resultOf((e['result'] as Map?)?.cast<String, dynamic>() ?? const {}));
          case 'error':
            if (!done.isCompleted) {
              done.complete(TerminalResult(TerminalOutcome.connectionLost, message: e['message'] as String?));
            }
        }
      });
      await bridge.call(function, [
        {...params, 'mid': settings.mid, 'tid': settings.tid, 'integrationKey': settings.integrationKey},
      ]);
      return await done.future;
    } on TimeoutException {
      _loaded = null;
      return const TerminalResult(TerminalOutcome.connectionLost, message: 'Could not reach Tyro. Check the internet.');
    } catch (e) {
      _loaded = null;
      return TerminalResult(TerminalOutcome.connectionLost, message: '$e');
    } finally {
      // Not awaited: cancelling from inside an event can wait on that event.
      unawaited(sub?.cancel());
      prompt.value = null;
      _busy = false;
    }
  }

  /// Maps Tyro's transactionCompleteCallback response.
  static TerminalResult resultOf(Map<String, dynamic> r) {
    final result = '${r['result'] ?? ''}'.toUpperCase();
    final outcome = switch (result) {
      'APPROVED' => TerminalOutcome.approved,
      'DECLINED' => TerminalOutcome.declined,
      'CANCELLED' || 'NOT STARTED' => TerminalOutcome.cancelled,
      _ => TerminalOutcome.connectionLost, // REVERSED, SYSTEM ERROR, UNKNOWN
    };
    return TerminalResult(
      outcome,
      authCode: (r['authorisationCode'] ?? r['transactionReference']) as String?,
      cardLabel: r['cardType'] as String?,
      message: result == 'APPROVED' ? null : (result.isEmpty ? 'No answer from the terminal' : result),
    );
  }

  /// Pairs with the terminal: on the terminal open Tyro's integration
  /// pairing menu first. [onStatus] gets each message to show. Returns the
  /// settings to save.
  static Future<TyroSettings> pair(TyroBridge bridge, TyroSettings base,
      {required int mid, required int tid, void Function(String)? onStatus, Duration wait = const Duration(minutes: 2)}) async {
    if (!bridge.available) throw const TyroException('Tyro pairing works in the installed Android, iPhone or Mac app.');
    final s = base.copyWith(mid: mid, tid: tid);
    try {
      await bridge.load(s).timeout(const Duration(seconds: 20));
    } on TimeoutException {
      throw const TyroException('Could not reach Tyro. Check the internet.');
    }
    final done = Completer<TyroSettings>();
    final sub = bridge.events.listen((e) {
      if (e['type'] != 'pair') return;
      final r = (e['result'] as Map?)?.cast<String, dynamic>() ?? const {};
      final status = '${r['status'] ?? ''}';
      final msg = r['message'] as String?;
      if (msg != null) onStatus?.call(msg);
      if (status == 'success' && !done.isCompleted) {
        done.complete(s.copyWith(integrationKey: r['integrationKey'] as String?));
      } else if (status == 'failure' && !done.isCompleted) {
        done.completeError(TyroException(msg ?? 'Pairing failed'));
      }
    });
    try {
      await bridge.call('qpPair', ['$mid', '$tid']);
      return await done.future.timeout(wait);
    } on TimeoutException {
      throw const TyroException('The terminal did not answer. Open its pairing menu and try again.');
    } finally {
      // Not awaited: cancelling from inside an event can wait on that event.
      unawaited(sub.cancel());
    }
  }
}

/// The page that hosts iClient in the WebView. Everything it hears goes
/// back through the QuickPos channel as JSON.
String tyroPage(TyroSettings s, {String version = '1.0'}) {
  final key = jsonEncode(s.apiKey?.isNotEmpty == true ? s.apiKey : 'quickpos-test');
  return '''<!DOCTYPE html><html><head><meta charset="utf-8">
<script src="${s.scriptBase}/iclient-v1.js"></script></head><body><script>
function send(o){ QuickPos.postMessage(JSON.stringify(o)); }
window.onerror = function(m){ send({type:'error', message:String(m)}); };
var pendingAnswer = null;
if (typeof TYRO === 'undefined') { send({type:'error', message:'Could not load Tyro'}); } else {
var client = new TYRO.IClient($key, {posProductVendor:'QuickPOS', posProductName:'QuickPOS Register', posProductVersion:${jsonEncode(version)}});
function callbacks(){ return {
  statusMessageCallback: function(m){ send({type:'status', message:m}); },
  questionCallback: function(q, answer){ pendingAnswer = answer; send({type:'question', text:q.text, options:q.options}); },
  receiptCallback: function(r){ send({type:'receipt', signatureRequired: !!(r && r.signatureRequired)}); },
  transactionCompleteCallback: function(r){ send({type:'complete', result:r}); }
}; }
window.qpPurchase = function(p){ try { client.initiatePurchase(p, callbacks()); } catch (e) { send({type:'error', message:String(e)}); } };
window.qpRefund = function(p){ try { client.initiateRefund(p, callbacks()); } catch (e) { send({type:'error', message:String(e)}); } };
window.qpAnswer = function(a){ if (pendingAnswer) { var f = pendingAnswer; pendingAnswer = null; f(a); } };
window.qpCancel = function(){ try { client.cancelCurrentTransaction(); } catch (e) {} };
window.qpPair = function(mid, tid){ client.pairTerminal(mid, tid, function(r){ send({type:'pair', result:r}); }); };
send({type:'ready'});
}
</script></body></html>''';
}
