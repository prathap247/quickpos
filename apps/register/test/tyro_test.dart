import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quickpos_register/hardware/payment_terminal.dart';
import 'package:quickpos_register/hardware/tyro_terminal.dart';
import 'package:quickpos_register/ui/card_payment_dialog.dart';

/// Stands in for the WebView running Tyro's iClient.
class FakeTyroBridge implements TyroBridge {
  FakeTyroBridge({this.available = true});
  @override
  final bool available;
  final calls = <(String, List<Object?>)>[];
  final _events = StreamController<Map<String, dynamic>>.broadcast();
  int loads = 0;

  /// What to do when the till calls a page function.
  void Function(String function, List<Object?> args)? onCall;

  void emit(Map<String, dynamic> e) => _events.add(e);

  @override
  Stream<Map<String, dynamic>> get events => _events.stream;

  @override
  Future<void> load(TyroSettings settings) async => loads++;

  @override
  Future<void> call(String function, List<Object?> args) async {
    calls.add((function, args));
    onCall?.call(function, args);
  }
}

const paired = TyroSettings(mid: 123, tid: 456, integrationKey: 'ik-1', test: true);

void main() {
  test('a purchase sends cents as text, no surcharge, and maps APPROVED', () async {
    final bridge = FakeTyroBridge();
    bridge.onCall = (f, a) {
      if (f != 'qpPurchase') return;
      Future(() {
        bridge.emit({'type': 'status', 'message': 'Present card'});
        bridge.emit({
          'type': 'complete',
          'result': {'result': 'APPROVED', 'cardType': 'Visa', 'authorisationCode': '123456'},
        });
      });
    };
    final t = TyroTerminal(paired, bridge);
    final r = await t.purchase(amountCents: 1250, reference: 'ref-1', cashOutCents: 2000);
    expect((r.outcome, r.cardLabel, r.authCode), (TerminalOutcome.approved, 'Visa', '123456'));
    final args = bridge.calls.single.$2.single as Map;
    expect(args['amount'], '1250');
    expect(args['cashout'], '2000');
    expect(args['enableSurcharge'], false);
    expect((args['mid'], args['tid'], args['integrationKey'], args['transactionId']), (123, 456, 'ik-1', 'ref-1'));
    expect(t.prompt.value, isNull, reason: 'prompt cleared when done');
  });

  test('results map to outcomes; anything unclear is "no answer"', () {
    TerminalOutcome o(String r) => TyroTerminal.resultOf({'result': r}).outcome;
    expect(o('APPROVED'), TerminalOutcome.approved);
    expect(o('DECLINED'), TerminalOutcome.declined);
    expect(o('CANCELLED'), TerminalOutcome.cancelled);
    expect(o('REVERSED'), TerminalOutcome.connectionLost);
    expect(o('SYSTEM ERROR'), TerminalOutcome.connectionLost);
    expect(o('UNKNOWN'), TerminalOutcome.connectionLost);
    expect(TyroTerminal.resultOf(const {}).outcome, TerminalOutcome.connectionLost);
  });

  test('a page error ends as no answer, not a charge', () async {
    final bridge = FakeTyroBridge();
    bridge.onCall = (f, a) => Future(() => bridge.emit({'type': 'error', 'message': 'boom'}));
    final r = await TyroTerminal(paired, bridge).refund(amountCents: 500, reference: 'r');
    expect(r.outcome, TerminalOutcome.connectionLost);
    expect(bridge.calls.single.$1, 'qpRefund');
  });

  test('unpaired, or no WebView on this device: the till works as standalone', () {
    final unpaired = SwitchableTerminal(CardMachineMode.tyro, tyro: TyroTerminal(const TyroSettings(), FakeTyroBridge()));
    expect(unpaired.current, isA<StandaloneTerminal>());
    final windows = SwitchableTerminal(CardMachineMode.tyro, tyro: TyroTerminal(paired, FakeTyroBridge(available: false)));
    expect(windows.current, isA<StandaloneTerminal>());
    final ok = SwitchableTerminal(CardMachineMode.tyro, tyro: TyroTerminal(paired, FakeTyroBridge()));
    expect(ok.current, isA<TyroTerminal>());
  });

  test('pairing keeps the integration key; failure says why', () async {
    final bridge = FakeTyroBridge();
    bridge.onCall = (f, a) => Future(() {
          bridge.emit({'type': 'pair', 'result': {'status': 'inProgress', 'message': 'Pairing…'}});
          bridge.emit({'type': 'pair', 'result': {'status': 'success', 'message': 'Paired', 'integrationKey': 'ik-9'}});
        });
    final seen = <String>[];
    final s = await TyroTerminal.pair(bridge, const TyroSettings(test: true), mid: 1, tid: 2, onStatus: seen.add);
    expect((s.mid, s.tid, s.integrationKey, s.test, s.paired), (1, 2, 'ik-9', true, true));
    expect(seen, ['Pairing…', 'Paired']);
    expect(TyroSettings.fromJson(s.toJson()).integrationKey, 'ik-9');

    bridge.onCall = (f, a) => Future(() => bridge.emit({'type': 'pair', 'result': {'status': 'failure', 'message': 'Wrong TID'}}));
    await expectLater(TyroTerminal.pair(bridge, const TyroSettings(), mid: 1, tid: 3),
        throwsA(isA<TyroException>().having((e) => e.message, 'message', 'Wrong TID')));
  });

  test('the page loads the simulator script on the test system, with a key', () {
    expect(tyroPage(paired), contains('https://iclientsimulator.test.tyro.com/iclient-v1.js'));
    expect(tyroPage(const TyroSettings(apiKey: 'k1')), contains('https://iclient.tyro.com/iclient-v1.js'));
    expect(tyroPage(const TyroSettings(apiKey: 'k1')), contains('"k1"'));
  });

  testWidgets('the card screen shows the terminal\'s question and sends the answer', (tester) async {
    final bridge = FakeTyroBridge();
    bridge.onCall = (f, a) {
      if (f == 'qpPurchase') {
        Future(() => bridge.emit({'type': 'question', 'text': 'Signature OK?', 'options': ['Yes', 'No']}));
      } else if (f == 'qpAnswer') {
        Future(() => bridge.emit({'type': 'complete', 'result': {'result': 'APPROVED', 'cardType': 'Mastercard'}}));
      }
    };
    final term = SwitchableTerminal(CardMachineMode.tyro, tyro: TyroTerminal(paired, bridge));
    CardOutcome? outcome;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => outcome = await showDialog<CardOutcome>(
              context: context,
              builder: (_) => CardPaymentDialog(terminal: term, amountCents: 900, newReference: () => 'r1')),
          child: const Text('go'),
        ),
      ),
    ));
    await tester.tap(find.text('go'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byKey(const Key('tyro-question')), findsOneWidget);
    await tester.tap(find.byKey(const Key('tyro-answer-Yes')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(CardPaymentDialog), findsNothing);
    expect((bridge.calls.last.$1, bridge.calls.last.$2.single), ('qpAnswer', 'Yes'));
    expect(outcome?.result.cardLabel, 'Mastercard');
  });
}
