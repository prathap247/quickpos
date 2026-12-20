import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quickpos_register/data/database.dart';
import 'package:quickpos_register/data/settings_repository.dart';
import 'package:quickpos_register/data/sqlite_product_repository.dart';
import 'package:quickpos_register/domain/basket.dart';
import 'package:quickpos_register/domain/fuzzy.dart';
import 'package:quickpos_register/domain/gift_card.dart';
import 'package:quickpos_register/domain/payment_plan.dart';
import 'package:quickpos_register/domain/product.dart';
import 'package:quickpos_register/domain/sale.dart';
import 'package:quickpos_register/domain/store.dart';
import 'package:quickpos_register/hardware/customer_display.dart';
import 'package:quickpos_register/hardware/payment_terminal.dart';
import 'package:quickpos_register/sync/api_client.dart';
import 'package:quickpos_register/sync/sync_service.dart';

void main() {
  group('typo-tolerant search', () {
    const names = {
      'cola': 'Coca-Cola 1.25L',
      'milk': 'Full Cream Milk 2L',
      'bread': 'White Bread 700g',
      'vb': 'Victoria Bitter 375ml',
    };

    test('finds a product despite a typo or missing letters', () {
      expect(fuzzyMatch('coca cloa', names), contains('cola'));
      expect(fuzzyMatch('mlik', names), contains('milk'));
      expect(fuzzyMatch('victoria biter', names), contains('vb'));
      expect(fuzzyMatch('brd', names), contains('bread'));
    });

    test('does not match unrelated words', () {
      expect(fuzzyMatch('zzzz', names), isEmpty);
    });
  });

  group('gift cards', () {
    test('new codes are 12 digits with a valid Luhn check digit', () {
      for (var i = 0; i < 50; i++) {
        final c = newGiftCardCode();
        expect(c, matches(RegExp(r'^[1-9]\d{11}$')));
        expect(luhnDigit(c.substring(0, 11)), int.parse(c[11]));
      }
    });

    test('typed codes are tidied', () {
      expect(cleanGiftCardCode(' 1234-5678 9012 '), '123456789012');
      expect(cleanGiftCardCode('abc'), isNull);
    });

    test('a gift card line is GST-free and takes no stock', () {
      final b = Basket()..addGiftCard('123456789012', 5000);
      final l = b.lines.single;
      expect(l.gstFree, isTrue);
      expect(l.tracksStock, isFalse);
      expect(l.giftCardCode, '123456789012');
      expect(l.name, 'Gift card ****9012');
      expect(b.totalCents, 5000);
    });
  });

  test('a department key sells at the typed price without stock', () {
    const produce = Product(id: 'dept', name: 'Fruit & veg', priceCents: 0, costCents: 0, gstFree: true, openPrice: true);
    final b = Basket()..addOpenPrice(produce, 475);
    expect(b.totalCents, 475);
    expect(b.lines.single.tracksStock, isFalse);
    expect(() => b.addOpenPrice(produce, 0), throwsArgumentError);
  });

  test('cash out charges the card for bill plus cash and takes it from the drawer', () {
    final plan = PaymentPlan(2350);
    plan.addCardWithCashOut(
      const SalePayment(id: 'c1', tender: Tender.card, amountCents: 2350),
      cashOutId: 'co1',
      cashOutCents: 5000,
    );
    expect(plan.isPaid, isTrue);
    expect(plan.payments.map((p) => p.amountCents), [7350, -5000]);
    expect(plan.payments.last.cashOut, isTrue);
    expect(plan.payments.last.tender, Tender.cash);
  });

  test('the customer display shows the basket and a receipt QR code', () {
    final s = DisplayState(
      phase: DisplayPhase.done,
      storeName: 'Test Mart',
      lines: const [DisplayLine('Cola', 2, 700)],
      totalCents: 700,
      changeCents: 300,
      receiptUrl: 'https://example.test/r/abc',
    );
    final j = jsonDecode(displayJson(s)) as Map;
    expect(j['phase'], 'done');
    expect(j['qr'], startsWith('<svg'));
    expect(customerDisplayPage, contains('/state'));
  });

  group('Linkly card machine', () {
    const settings = LinklySettings(secret: 's3cret', posId: 'pos-1', sandbox: true);

    test('pairing returns the secret and a new till id', () async {
      final client = MockClient((req) async {
        expect(req.url.toString(), 'https://auth.sandbox.cloud.pceftpos.com/v1/pairing/cloudpos');
        expect(jsonDecode(req.body), {'username': 'u', 'password': 'p', 'pairCode': '1234'});
        return http.Response('{"secret":"abc"}', 200);
      });
      final s = await LinklyCloudTerminal.pair(username: 'u', password: 'p', pairCode: '1234', sandbox: true, client: client);
      expect(s.secret, 'abc');
      expect(s.paired, isTrue);
      expect(LinklySettings.fromJson(s.toJson()).secret, 'abc');
    });

    test('a purchase with cash out sends both amounts and reads the approval', () async {
      Map? sent;
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/tokens/cloudpos')) return http.Response('{"token":"t1","expirySeconds":3600}', 200);
        expect(req.headers['authorization'], 'Bearer t1');
        sent = (jsonDecode(req.body) as Map)['Request'] as Map;
        return http.Response(
            jsonEncode({'Response': {'Success': true, 'ResponseCode': '00', 'ResponseText': 'APPROVED', 'AuthCode': '123456', 'CardType': 'VISA'}}),
            200);
      });
      final t = LinklyCloudTerminal(settings, client: client);
      final r = await t.purchase(amountCents: 2350, reference: 'sale-0001-abcdefghijklmnop', cashOutCents: 5000);
      expect(r.outcome, TerminalOutcome.approved);
      expect(r.authCode, '123456');
      expect(r.cardLabel, 'VISA');
      expect(sent!['TxnType'], 'P');
      expect(sent!['AmtPurchase'], 2350);
      expect(sent!['AmtCash'], 5000);
      expect((sent!['TxnRef'] as String).length, lessThanOrEqualTo(16));
    });

    test('a lost answer is recovered from Linkly instead of charging again', () async {
      var posts = 0;
      var gets = 0;
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/tokens/cloudpos')) return http.Response('{"token":"t1","expirySeconds":3600}', 200);
        if (req.method == 'POST') {
          posts++;
          return http.Response('gateway timeout', 504);
        }
        gets++;
        if (gets == 1) return http.Response('', 202);
        return http.Response(jsonEncode({'Response': {'Success': true, 'ResponseText': 'APPROVED'}}), 200);
      });
      final t = LinklyCloudTerminal(settings, client: client, sleep: (_) async {});
      final r = await t.purchase(amountCents: 1000, reference: 'r1');
      expect(r.outcome, TerminalOutcome.approved);
      expect(posts, 1);
      expect(gets, 2);
    });

    test('a transaction that never reached the PIN pad is safe to try again', () async {
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/tokens/cloudpos')) return http.Response('{"token":"t1","expirySeconds":3600}', 200);
        if (req.method == 'POST') return http.Response('bad gateway', 502);
        return http.Response('', 404);
      });
      final r = await LinklyCloudTerminal(settings, client: client, sleep: (_) async {}).purchase(amountCents: 1000, reference: 'r1');
      expect(r.outcome, TerminalOutcome.declined);
    });

    test('no answer within the recovery window hands over to the cashier', () async {
      var now = DateTime(2026, 12, 20, 9);
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/tokens/cloudpos')) return http.Response('{"token":"t1","expirySeconds":3600}', 200);
        if (req.method == 'POST') return http.Response('oops', 500);
        return http.Response('', 202);
      });
      final t = LinklyCloudTerminal(settings,
          client: client, clock: () => now, sleep: (d) async => now = now.add(const Duration(seconds: 20)));
      final r = await t.purchase(amountCents: 1000, reference: 'r1');
      expect(r.outcome, TerminalOutcome.connectionLost);
    });

    test('declined and cancelled answers', () async {
      var text = 'DECLINED';
      var code = '51';
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/tokens/cloudpos')) return http.Response('{"token":"t1","expirySeconds":3600}', 200);
        return http.Response(jsonEncode({'Response': {'Success': false, 'ResponseCode': code, 'ResponseText': text}}), 200);
      });
      final t = LinklyCloudTerminal(settings, client: client);
      expect((await t.purchase(amountCents: 1, reference: 'a')).outcome, TerminalOutcome.declined);
      text = 'OPERATOR CANCELLED';
      code = 'TM';
      expect((await t.purchase(amountCents: 1, reference: 'a')).outcome, TerminalOutcome.cancelled);
    });

    test('Linkly mode uses the standalone flow until the till is paired', () {
      final unpaired = SwitchableTerminal(CardMachineMode.linkly, linkly: LinklyCloudTerminal(const LinklySettings()));
      expect(unpaired.current, isA<StandaloneTerminal>());
      final paired = SwitchableTerminal(CardMachineMode.linkly, linkly: LinklyCloudTerminal(settings));
      expect(paired.current, isA<LinklyCloudTerminal>());
    });
  });

  group('settings from the owner site', () {
    test('apply store details and till behaviour, keeping the logo', () async {
      final db = await LocalDb.openInMemory();
      final settings = SqliteSettingsRepository(db);
      await settings.saveStore(StoreInfo(name: 'Old', abn: '1', logoPng: Uint8List.fromList([1, 2, 3])));
      StoreInfo? pushed;
      final sync = SyncService(db: db, products: SqliteProductRepository(db), seedCatalogue: false)
        ..onStoreDetails = (s) => pushed = s;
      await sync.applyTillSettings({
        'name': 'Corner Mart',
        'abn': '51 824 753 556',
        'address': '',
        'phone': '03 9000 0000',
        'footer': 'See you soon',
        'printReceipts': 'always',
        'drawerOpenOn': 'pay',
        'autoLockMinutes': 10,
        'cashOutMaxCents': 50000,
        'scaleLabel': 'weight',
      });
      final store = (await settings.store())!;
      expect(store.name, 'Corner Mart');
      expect(store.address, isNull);
      expect(store.phone, '03 9000 0000');
      expect(store.footer, 'See you soon');
      expect(store.logoPng, [1, 2, 3]);
      expect(pushed?.name, 'Corner Mart');
      expect(await settings.get(printReceiptsSetting), 'always');
      expect(await settings.get(drawerOnPaySetting), 'pay');
      expect(await settings.get('auto_lock_minutes'), '10');
      expect(await settings.get(cashOutMaxSetting), '50000');
      expect(await settings.get('scale_label'), 'weight');
      await db.close();
    });
  });

  test('open supplier orders are read from the server', () {
    final o = OpenOrder.fromJson({
      'id': 7,
      'number': 12,
      'supplier': 'Metcash',
      'orderedOn': '2026-12-18',
      'lines': [
        {'lineId': '31', 'productId': 'cola', 'name': 'Cola', 'quantity': 24, 'unitCostCents': 160, 'barcodes': ['9300000000001']},
      ],
    });
    expect(o.id, '7');
    expect(o.lines.single.barcodes, ['9300000000001']);
    expect(o.lines.single.quantity, 24);
  });
}
