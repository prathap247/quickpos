import 'dart:async';

import 'package:flutter/foundation.dart';

enum TerminalOutcome { approved, declined, cancelled, connectionLost }

class TerminalResult {
  const TerminalResult(this.outcome, {this.authCode, this.cardLabel, this.message});
  final TerminalOutcome outcome;
  final String? authCode;
  final String? cardLabel;

  /// What the terminal said, such as "INSUFFICIENT FUNDS".
  final String? message;
}

/// The card machine (EFTPOS / credit). The register sends an amount and
/// waits for one answer. It never retries by itself: a retry could charge
/// the customer twice, so only the cashier starts another attempt.
abstract class PaymentTerminal {
  String get name;

  /// Purchase. [reference] is unique per attempt so the terminal provider
  /// can tell attempts apart. [moto] keys a phone order on the pin pad.
  Future<TerminalResult> purchase({required int amountCents, required String reference, bool moto = false});

  /// Refund to the customer's card. Same rules: one answer, no auto retry.
  Future<TerminalResult> refund({required int amountCents, required String reference});
}

/// Stands in for a real card machine. With [auto] set every purchase ends
/// that way (tests). Otherwise it waits for [answer], which the card screen
/// offers as "Simulate" buttons, so the whole flow can be tried on a phone.
class SimulatedTerminal implements PaymentTerminal {
  SimulatedTerminal({this.auto, this.delay = const Duration(milliseconds: 600)});
  final TerminalOutcome? auto;
  final Duration delay;
  Completer<TerminalOutcome>? _pending;
  int _auth = 100000;

  /// Amount waiting for an answer, or null.
  final waiting = ValueNotifier<int?>(null);

  @override
  String get name => 'Card machine (simulated)';

  bool get interactive => auto == null;

  void answer(TerminalOutcome outcome) {
    final c = _pending;
    if (c != null && !c.isCompleted) c.complete(outcome);
  }

  @override
  Future<TerminalResult> refund({required int amountCents, required String reference}) =>
      purchase(amountCents: amountCents, reference: reference);

  @override
  Future<TerminalResult> purchase({required int amountCents, required String reference, bool moto = false}) async {
    final c = _pending = Completer<TerminalOutcome>();
    waiting.value = amountCents;
    if (auto != null) Timer(delay, () => answer(auto!));
    final outcome = await c.future;
    waiting.value = null;
    return switch (outcome) {
      TerminalOutcome.approved =>
        TerminalResult(outcome, authCode: '${++_auth}', cardLabel: moto ? 'Visa (keyed)' : 'Visa'),
      TerminalOutcome.declined => const TerminalResult(TerminalOutcome.declined, message: 'DECLINED'),
      TerminalOutcome.cancelled => const TerminalResult(TerminalOutcome.cancelled, message: 'CANCELLED'),
      TerminalOutcome.connectionLost => const TerminalResult(TerminalOutcome.connectionLost),
    };
  }
}
