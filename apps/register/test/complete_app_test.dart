import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:quickpos_register/core/money.dart';
import 'package:quickpos_register/data/database.dart';
import 'package:quickpos_register/data/demo_catalogue.dart';
import 'package:quickpos_register/data/member_repository.dart';
import 'package:quickpos_register/data/memory_product_repository.dart';
import 'package:quickpos_register/data/parked_sale_repository.dart';
import 'package:quickpos_register/data/sale_repository.dart';
import 'package:quickpos_register/data/settings_repository.dart';
import 'package:quickpos_register/data/settlement_repository.dart';
import 'package:quickpos_register/data/sqlite_sale_repository.dart';
import 'package:quickpos_register/data/staff_repository.dart';
import 'package:quickpos_register/domain/basket.dart';
import 'package:quickpos_register/domain/checkout.dart';
import 'package:quickpos_register/domain/member.dart';
import 'package:quickpos_register/domain/offer.dart';
import 'package:quickpos_register/domain/product.dart';
import 'package:quickpos_register/domain/shift.dart';
import 'package:quickpos_register/domain/store.dart';
import 'package:quickpos_register/hardware/escpos.dart';
import 'package:quickpos_register/hardware/hardware.dart';
import 'package:quickpos_register/hardware/network_printer.dart';
import 'package:quickpos_register/services.dart';
import 'package:quickpos_register/ui/checkout_dialogs.dart';
import 'package:quickpos_register/ui/offers_screen.dart';
import 'package:quickpos_register/ui/register_screen.dart';
import 'package:quickpos_register/ui/settlement_screen.dart';
import 'package:quickpos_register/ui/store_settings_screen.dart';

const coffee = Product(id: 'coffee', name: 'Coffee', priceCents: 1400, costCents: 900, memberPriceCents: 1250, gstFree: true);
const cola = Product(id: 'cola', name: 'Cola', priceCents: 350, costCents: 160);
final noon = DateTime(2026, 12, 19, 12);

Product demo(String id) => demoCatalogue.firstWhere((p) => p.id == id);

void main() {
  group('pricing', () {
    test('members get the member price; others pay the shelf price', () {
      final p = Pricer();
      expect(p.priceFor(coffee, member: false, at: noon).priceCents, 1400);
      final m = p.priceFor(coffee, member: true, at: noon);
      expect((m.priceCents, m.note), (1250, 'Member price'));
    });

    test('an offer never sells below cost, and only while it runs', () {
      final p = Pricer([
        Offer(id: 'o', productId: 'cola', priceCents: 100, label: 'Near expiry', endsAt: noon.add(const Duration(hours: 1))),
      ]);
      final c = p.priceFor(cola, member: false, at: noon);
      // Cost 160 ex GST: the lowest price covering cost is 176 incl GST.
      expect((c.priceCents, c.note), (176, 'Near expiry'));
      expect(isBelowCost(priceCents: c.priceCents, costCents: 160, gstFree: false), isFalse);
      expect(p.priceFor(cola, member: false, at: noon.add(const Duration(hours: 2))).priceCents, 350);
    });

    test('members-only offers need a member; the lowest price wins', () {
      final p = Pricer([const Offer(id: 'o', productId: 'coffee', priceCents: 1100, label: 'Member special', membersOnly: true)]);
      expect(p.priceFor(coffee, member: false, at: noon).priceCents, 1400);
      expect(p.priceFor(coffee, member: true, at: noon).note, 'Member special');
    });

    test('adding a member re-prices the basket but keeps hand-edited prices', () {
      final b = Basket(clock: () => noon)
        ..add(coffee)
        ..add(cola);
      b.setUnitPrice(b.lines[1].lineId, 300);
      b.setMember(const Member(id: 'm', name: 'Priya'));
      expect(b.lines[0].unitPriceCents, 1250);
      expect(b.lines[1].unitPriceCents, 300);
      expect(b.savingCents, 150 + 50);
      b.setMember(null);
      expect(b.lines[0].unitPriceCents, 1400);
    });

    test('ID check: born on or before today 18 years ago', () {
      expect(adultBornBy(DateTime(2026, 12, 19)), DateTime(2008, 12, 19));
      expect(adultBornBy(DateTime(2027, 2, 28)), DateTime(2009, 2, 28));
    });

    test('ABN checksum', () {
      expect(validAbn('51 824 753 556'), isTrue);
      expect(validAbn('51 824 753 557'), isFalse);
      expect(validAbn('123'), isFalse);
    });
  });

  group('SQLite', () {
    late dynamic db;
    setUp(() async => db = await LocalDb.openInMemory());

    test('members: find by phone, card or name; saves queue for the server', () async {
      final r = SqliteMemberRepository(db);
      await r.save(const Member(id: 'm-1', name: 'Priya Sharma', phone: '0412 345 678', cardCode: 'M1001'));
      await r.save(const Member(id: 'm-2', name: 'Tom Nguyen', phone: '0400 111 222'));
      expect((await r.byCode('0412345678'))!.id, 'm-1');
      expect((await r.byCode('M1001'))!.id, 'm-1');
      expect((await r.search('sharma pri')).single.id, 'm-1');
      expect((await r.search('111')).single.id, 'm-2');
      expect((await r.search('100%')), isEmpty);
      final out = await db.query('outbox', where: "kind = 'member'");
      expect(out, hasLength(2));
    });

    test('parked sales come back once, with member and lines', () async {
      final r = SqliteParkedSaleRepository(db);
      final b = Basket(clock: () => noon)
        ..add(coffee)
        ..add(coffee);
      b.setMember(const Member(id: 'm', name: 'Priya'));
      await r.park(ParkedSale(id: 'p1', lines: b.lines, createdAt: noon, label: 'Blue shirt', member: b.member));
      final all = await r.all();
      expect(all.single.totalCents, 2500);
      final back = await r.take('p1');
      expect(back!.member!.name, 'Priya');
      expect(back.lines.single.quantity, 2);
      expect(back.lines.single.priceNote, 'Member price');
      expect(await r.take('p1'), isNull);
    });

    test('takings between two times, for settlement', () async {
      final sales = SqliteSaleRepository(db);
      final b = Basket()..add(cola);
      await sales.save(Checkout(registerId: 'r', clock: () => noon).cashSale(b, tenderedCents: 500, number: 1));
      final t = await sales.totalsBetween(DateTime(2026, 12, 19), DateTime(2026, 12, 20));
      expect((t.saleCount, t.byTender['cash']), (1, 350));
      final none = await sales.totalsBetween(DateTime(2026, 12, 20), DateTime(2026, 12, 21));
      expect(none.saleCount, 0);
    });
  });

  group('ESC/POS', () {
    test('receipt bytes: initialise, text, cut; odd characters made safe', () {
      final bytes = EscPos.receipt(const ReceiptDocument(['Coffee × 2', 'Total \$5']));
      expect(bytes.sublist(0, 2), [0x1B, 0x40]);
      expect(String.fromCharCodes(bytes), contains('Coffee x 2\nTotal \$5\n'));
      expect(bytes.sublist(bytes.length - 4), [0x1D, 0x56, 0x42, 0x00]);
      expect(EscPos.drawerKick(), [0x1B, 0x70, 0x00, 0x19, 0xFA]);
    });

    test('logo becomes a raster image, dark pixels black', () {
      final image = img.Image(width: 16, height: 2);
      img.fill(image, color: img.ColorRgb8(255, 255, 255));
      for (var x = 0; x < 8; x++) {
        image.setPixelRgb(x, 0, 0, 0, 0);
      }
      final r = EscPos.raster(img.encodePng(image))!;
      expect(r.sublist(0, 8), [0x1D, 0x76, 0x30, 0x00, 2, 0, 2, 0]);
      expect(r.sublist(8), [0xFF, 0x00, 0x00, 0x00]);
      expect(EscPos.raster([1, 2, 3]), isNull);
    });

    test('network printer sends to the address; drawer only when asked', () async {
      final sent = <(String, int, int)>[];
      final p = NetworkPrinter(const PrinterSettings(host: '192.168.1.50'),
          send: (h, port, b) async => sent.add((h, port, b.length)));
      await p.print(const ReceiptDocument(['hi']));
      await p.open();
      expect(sent.map((s) => (s.$1, s.$2)), [('192.168.1.50', 9100), ('192.168.1.50', 9100)]);
      p.settings = const PrinterSettings(host: '192.168.1.50', openDrawer: false);
      await p.open();
      expect(sent, hasLength(2));
      final failing = NetworkPrinter(const PrinterSettings(host: '10.0.0.9'), send: (_, _, _) async => throw 'refused');
      expect(await failing.test(demoStore), contains('Could not reach 10.0.0.9:9100'));
    });
  });

  group('till screens', () {
    Future<RegisterServices> pump(WidgetTester tester, {MemorySaleRepository? sales}) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final s = sales ?? MemorySaleRepository();
      final services = RegisterServices(
        products: MemoryProductRepository(demoCatalogue),
        sales: s,
        checkout: Checkout(registerId: 'test', clock: () => noon),
        hardware: HardwareKit(),
        shifts: MemoryShiftRepository(s),
        members: MemoryMemberRepository(const [Member(id: 'm-1', name: 'Priya Sharma', phone: '0412 345 678', cardCode: 'M1001')]),
        clock: () => noon,
      );
      await tester.pumpWidget(MaterialApp(home: RegisterScreen(services: services)));
      await tester.pumpAndSettle();
      return services;
    }

    Future<void> tap(WidgetTester tester, String key) async {
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
    }

    testWidgets('member scanned at the till gets member prices on the receipt', (tester) async {
      final sales = MemorySaleRepository();
      await pump(tester, sales: sales);
      await tap(tester, 'product-p-coffee-200');
      expect(find.text(r'$14.00'), findsWidgets);
      await tap(tester, 'basket-member');
      await tester.enterText(find.byKey(const Key('member-search')), 'M1001');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('Priya Sharma'), findsOneWidget);
      expect(find.byKey(const Key('note-p-coffee-200')), findsOneWidget);
      expect(find.text(r'Saving $1.50'), findsOneWidget);
      await tap(tester, 'pay');
      await tap(tester, 'exact-cash');
      final sale = sales.sales.single;
      expect((sale.memberId, sale.totalCents), ('m-1', 1250));
      final receipt = tester.widget<Text>(find.byKey(const Key('receipt-text'))).data!;
      expect(receipt, contains('Member: Priya Sharma'));
      expect(receipt, contains('Member price'));
      expect(receipt, contains('You saved'));
    });

    testWidgets('remove a member from the till', (tester) async {
      final svc = await pump(tester);
      await svc.members.save(const Member(id: 'm-gone', name: 'Gone Soon', phone: '0411 222 333'));
      await tap(tester, 'basket-member');
      await tester.enterText(find.byKey(const Key('member-search')), 'Gone');
      await tester.pumpAndSettle();
      await tap(tester, 'member-remove-m-gone');
      await tap(tester, 'member-remove-ok');
      expect(find.text('Gone Soon'), findsNothing);
      expect(await svc.members.byCode('0411222333'), isNull);
    });

    testWidgets('sign up a new member at the till', (tester) async {
      final svc = await pump(tester);
      await tap(tester, 'basket-member');
      await tester.enterText(find.byKey(const Key('member-search')), '0499 000 111');
      await tester.pump();
      await tap(tester, 'member-new');
      expect(tester.widget<TextField>(find.byKey(const Key('member-phone'))).controller!.text, '0499 000 111');
      await tester.enterText(find.byKey(const Key('member-name')), 'Alex Lee');
      await tap(tester, 'member-save');
      expect(find.text('Alex Lee'), findsOneWidget);
      expect((await svc.members.byCode('0499000111'))!.name, 'Alex Lee');
    });

    testWidgets('members are quick: full mobile picks, last 4 digits find, card scan on the sale screen, sign up from no match', (tester) async {
      final svc = await pump(tester);
      await svc.members.save(const Member(id: 'm-jo', name: 'Jo Park', phone: '0433 765 432', cardCode: 'M2002'));
      await svc.members.save(const Member(id: 'm-al', name: 'Al Ng', phone: '0400 111 222'));
      // A full mobile picks the member with no Enter.
      await tap(tester, 'basket-member');
      await tester.enterText(find.byKey(const Key('member-search')), '0433765432');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('member-search')), findsNothing);
      expect(find.text('Jo Park'), findsOneWidget);
      // On the bill: the dialog shows them on top with Remove.
      await tap(tester, 'basket-member');
      expect(find.byKey(const Key('member-current')), findsOneWidget);
      await tap(tester, 'member-remove');
      expect(find.text('Add member'), findsOneWidget);
      // Last 4 digits.
      await tap(tester, 'basket-member');
      await tester.enterText(find.byKey(const Key('member-search')), '1222');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('member-m-al')), findsOneWidget);
      expect(find.byKey(const Key('member-m-jo')), findsNothing);
      // No match: sign up straight from the search, phone carried over.
      await tester.enterText(find.byKey(const Key('member-search')), '0499 555 666');
      await tester.pumpAndSettle();
      await tap(tester, 'member-signup');
      expect(tester.widget<TextField>(find.byKey(const Key('member-phone'))).controller!.text, '0499 555 666');
      expect(find.byKey(const Key('member-email')), findsNothing, reason: 'extras stay folded away');
      await tester.enterText(find.byKey(const Key('member-name')), 'Sam Lee');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('Sam Lee'), findsOneWidget);
      expect((await svc.members.byCode('0499555666'))!.name, 'Sam Lee');
      // A member card scanned into the sale screen's search box.
      await tester.enterText(find.byKey(const Key('search-field')), 'M2002');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('Jo Park'), findsWidgets);
      expect(find.text('Member Jo Park added to this bill'), findsOneWidget);
    });

    testWidgets('a second member with the same email is refused', (tester) async {
      final svc = await pump(tester);
      await svc.members.save(const Member(id: 'm-x', name: 'Kim', email: 'kim@test.example'));
      await tap(tester, 'basket-member');
      await tap(tester, 'member-new');
      await tester.enterText(find.byKey(const Key('member-name')), 'Kim Two');
      await tap(tester, 'member-more');
      await tester.enterText(find.byKey(const Key('member-email')), 'KIM@test.example');
      await tap(tester, 'member-save');
      expect(find.text('A member already has this email'), findsOneWidget);
    });

    testWidgets('park and recall', (tester) async {
      final svc = await pump(tester);
      await tap(tester, 'product-p-milk-2l');
      await tap(tester, 'product-p-bread-white');
      await tap(tester, 'basket-park');
      await tester.enterText(find.byKey(const Key('park-label')), 'Blue shirt');
      await tap(tester, 'park-confirm');
      expect(find.text('Basket is empty. Scan an item to start.'), findsOneWidget);
      // Serve the next customer, then bring the first sale back.
      await tap(tester, 'product-p-cola-1-25');
      await tap(tester, 'basket-recall');
      expect(find.textContaining('Finish or park'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      await tap(tester, 'pay');
      await tap(tester, 'exact-cash');
      await tap(tester, 'next-customer');
      await tap(tester, 'basket-recall');
      final id = (await svc.parked.all()).single.id;
      expect(find.text('Blue shirt'), findsOneWidget);
      await tap(tester, 'parked-$id');
      expect(find.byKey(const Key('line-p-milk-2l')), findsOneWidget);
      expect(find.byKey(const Key('line-p-bread-white')), findsOneWidget);
      expect(await svc.parked.all(), isEmpty);
    });

    testWidgets('alcohol needs an ID check; refusing removes it', (tester) async {
      await pump(tester);
      await tap(tester, 'product-p-beer-6pk');
      expect(find.text('Check ID: 18+ only'), findsOneWidget);
      expect(find.text('19 Dec 2008'), findsOneWidget);
      await tap(tester, 'age-refuse');
      expect(find.byKey(const Key('line-p-beer-6pk')), findsNothing);
      await tap(tester, 'product-p-wine-red');
      await tap(tester, 'age-ok');
      // Asked again for every 18+ item tapped, even on the same bill.
      await tap(tester, 'product-p-beer-6pk');
      expect(find.text('Check ID: 18+ only'), findsOneWidget);
      await tap(tester, 'age-ok');
      expect(find.byKey(const Key('line-p-beer-6pk')), findsOneWidget);
    });

    testWidgets('a near-expiry offer below cost sells at cost', (tester) async {
      final svc = await pump(tester);
      await tester.pumpWidget(MaterialApp(home: OffersScreen(services: svc)));
      await tester.pumpAndSettle();
      await tap(tester, 'offer-add');
      await tester.enterText(find.byKey(const Key('offer-product-search')), '9300652000123');
      await tester.pumpAndSettle();
      await tap(tester, 'offer-pick-p-eggs-12');
      await tester.enterText(find.byKey(const Key('offer-price')), '4.00');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('offer-floor')), findsOneWidget);
      await tap(tester, 'offer-save');
      final o = (await svc.offers.all()).single;
      expect((o.priceCents, o.label, o.showOnReceipt, o.endsAt), (520, '', false, DateTime(2026, 12, 20)));
      expect(find.text('Free Range Eggs 12pk'), findsOneWidget);

      // The cashier sees "Offer"; the receipt does not.
      final b = Basket(clock: svc.clock, pricer: Pricer(await svc.offers.all()))..add(demo('p-eggs-12'));
      expect((b.totalCents, b.lines.single.priceNote, b.lines.single.notePrivate), (520, 'Offer', true));
      final sale = svc.checkout.cashSale(b, tenderedCents: 520, number: 1);
      expect(sale.lines.single.priceNote, isNull);
    });

    testWidgets('a mix and match multi-buy with two steps, made on the till', (tester) async {
      final svc = await pump(tester);
      await tester.pumpWidget(MaterialApp(home: OffersScreen(services: svc)));
      await tester.pumpAndSettle();
      await tap(tester, 'deal-add');
      await tester.enterText(find.byKey(const Key('deal-search')), 'water');
      await tester.pumpAndSettle();
      await tap(tester, 'deal-pick-p-water-600');
      await tester.enterText(find.byKey(const Key('deal-search')), '9300675024235');
      await tester.pumpAndSettle();
      await tap(tester, 'deal-add-all');
      expect(find.byKey(const Key('deal-chosen-p-cola-1-25')), findsOneWidget);
      await tester.enterText(find.byKey(const Key('deal-qty-0')), '2');
      await tester.enterText(find.byKey(const Key('deal-price-0')), '5');
      await tap(tester, 'deal-add-tier');
      await tester.enterText(find.byKey(const Key('deal-qty-1')), '4');
      await tester.enterText(find.byKey(const Key('deal-price-1')), '9');
      await tester.pumpAndSettle();
      await tap(tester, 'deal-save');
      final offers = await svc.offers.all();
      offers.sort((a, b) => a.buyQuantity.compareTo(b.buyQuantity));
      expect([for (final o in offers) (o.buyQuantity, o.priceCents, o.label, o.productIds.join(','))], [
        (2, 500, r'2 for $5.00', 'p-water-600,p-cola-1-25'),
        (4, 900, r'4 for $9.00', 'p-water-600,p-cola-1-25'),
      ]);
      expect(find.text('Any 4 of 2 products'), findsOneWidget);

      // Seven mixed bottles: one set of four, one of two, one at shelf price.
      final b = Basket(clock: svc.clock, pricer: Pricer(offers));
      for (var i = 0; i < 4; i++) {
        b.add(demo('p-cola-1-25'));
      }
      for (var i = 0; i < 3; i++) {
        b.add(demo('p-water-600'));
      }
      expect(b.totalCents, 900 + 500 + 250);
    });

    testWidgets('an offer can run on picked dates and print its name', (tester) async {
      final svc = await pump(tester);
      await tester.pumpWidget(MaterialApp(home: OffersScreen(services: svc)));
      await tester.pumpAndSettle();
      await tap(tester, 'offer-add');
      await tester.enterText(find.byKey(const Key('offer-product-search')), '9300652000123');
      await tester.pumpAndSettle();
      await tap(tester, 'offer-pick-p-eggs-12');
      await tester.enterText(find.byKey(const Key('offer-price')), '6.00');
      await tester.enterText(find.byKey(const Key('offer-label')), 'Weekend special');
      await tap(tester, 'offer-on-receipt');
      await tap(tester, 'offer-length-custom');
      // The date range picker opens on the next 7 days; accept it.
      await tester.tap(find.text('Save').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('offer-range')), findsOneWidget);
      await tap(tester, 'offer-save');
      final o = (await svc.offers.all()).single;
      expect((o.label, o.showOnReceipt, o.startsAt, o.endsAt),
          ('Weekend special', true, DateTime(2026, 12, 19), DateTime(2026, 12, 26)));
    });

    testWidgets('end of day: drawer count and card machine against the system', (tester) async {
      final sales = MemorySaleRepository();
      final svc = await pump(tester, sales: sales);
      await (svc.shifts as MemoryShiftRepository).open(Shift(
          id: 'sh', staffId: 's', staffName: 'Sam', registerId: 'test', openedAt: noon.subtract(const Duration(hours: 3)),
          opening: const CashCount({2000: 5})));
      await sales.save(svc.checkout.cashSale(Basket()..add(demo('p-cola-1-25')), tenderedCents: 500, number: 1));
      await tester.pumpWidget(MaterialApp(home: SettlementScreen(services: svc, staffName: 'Alex')));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(find.byKey(const Key('settle-expected'))).data, r'$103.50');
      expect(tester.widget<Text>(find.byKey(const Key('settle-cash-expected'))).data, r'$103.50');
      expect(tester.widget<Text>(find.byKey(const Key('settle-card-expected'))).data, r'$0.00');
      // Typed by default: a typed total works out the difference.
      await tester.enterText(find.byKey(const Key('settle-cash')), '103.50');
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(find.byKey(const Key('settle-cash-variance'))).data, r'$0.00');
      await tap(tester, 'settle-cash-mode-count');
      await tester.ensureVisible(find.byKey(const Key('count-2000')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('count-2000')), '5');
      await tester.ensureVisible(find.byKey(const Key('settle-card')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('settle-card')), '0');
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(find.byKey(const Key('settle-cash-variance'))).data, r'-$3.50');
      tester.view.physicalSize = const Size(1280, 2400);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('settle-save')));
      await tester.pumpAndSettle();
      await tap(tester, 'settle-save');
      final report = tester.widget<Text>(find.byKey(const Key('settle-report'))).data!;
      expect(report, contains('Short'));
      expect((svc.settlements as MemorySettlementRepository).saved.single.cashVarianceCents, -350);
    });

    testWidgets('store details and logo go on the receipt', (tester) async {
      final svc = await pump(tester);
      final logo = img.Image(width: 20, height: 10);
      await tester.pumpWidget(MaterialApp(
          home: StoreSettingsScreen(
              services: svc,
              pickFile: () async => (name: 'logo.png', bytes: Uint8List.fromList(img.encodePng(logo))))));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('store-name')), 'Corner Mart');
      await tester.enterText(find.byKey(const Key('store-abn')), '51 824 753 557');
      await tester.pumpAndSettle();
      expect(find.text('This ABN does not pass the ATO check'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('store-abn')), '51 824 753 556');
      await tap(tester, 'store-logo');
      expect(find.byKey(const Key('store-logo-preview')), findsOneWidget);
      tester.view.physicalSize = const Size(1280, 2400);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('store-save')));
      await tester.pumpAndSettle();
      await tap(tester, 'store-save');
      expect(svc.store.name, 'Corner Mart');
      expect((await (svc.settings as MemorySettingsRepository).store())!.abn, '51 824 753 556');
      final r = svc.receipts.build(svc.checkout.cashSale(Basket()..add(cola), tenderedCents: 500, number: 7));
      expect(r.lines.first.trim(), 'Corner Mart');
      expect(r.logoPng, isNotNull);
    });
  });
}
