import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quickpos_register/app.dart';
import 'package:quickpos_register/core/money.dart';
import 'package:quickpos_register/data/database.dart';
import 'package:quickpos_register/data/demo_catalogue.dart';
import 'package:quickpos_register/data/member_repository.dart';
import 'package:quickpos_register/data/memory_product_repository.dart';
import 'package:quickpos_register/data/sale_repository.dart';
import 'package:quickpos_register/data/settings_repository.dart';
import 'package:quickpos_register/data/sqlite_product_repository.dart';
import 'package:quickpos_register/data/sqlite_sale_repository.dart';
import 'package:quickpos_register/data/staff_repository.dart';
import 'package:quickpos_register/data/stock_repository.dart';
import 'package:quickpos_register/domain/basket.dart';
import 'package:quickpos_register/domain/checkout.dart';
import 'package:quickpos_register/domain/member.dart';
import 'package:quickpos_register/domain/offer.dart';
import 'package:quickpos_register/domain/product.dart';
import 'package:quickpos_register/domain/refund.dart';
import 'package:quickpos_register/domain/sale.dart';
import 'package:quickpos_register/domain/scale_barcode.dart';
import 'package:quickpos_register/domain/staff.dart';
import 'package:quickpos_register/domain/store.dart';
import 'package:quickpos_register/hardware/hardware.dart';
import 'package:quickpos_register/receipt/receipt_builder.dart';
import 'package:quickpos_register/services.dart';

const bananas = Product(id: 'banana', name: 'Bananas', priceCents: 399, costCents: 200, gstFree: true, soldByWeight: true, barcodes: ['00123']);
const can = Product(id: 'can', name: 'Lager can', priceCents: 400, costCents: 180, ageRestricted: true, barcodes: ['9300000000019']);
const carton = Product(id: 'carton', name: 'Lager carton 24', priceCents: 6500, costCents: 4320, packOfId: 'can', packUnits: 24, barcodes: ['9300000000026']);
const chips = Product(id: 'chips', name: 'Chips', priceCents: 495, costCents: 260);
const choc = Product(id: 'choc', name: 'Chocolate', priceCents: 600, costCents: 330);
final noon = DateTime(2026, 12, 19, 12);
const deal = Offer(id: 'd', productId: 'chips', productIds: ['chips', 'choc'], buyQuantity: 2, priceCents: 900, label: '2 for \$9');

void main() {
  group('scale labels and weights', () {
    test('reads a price-embedded EAN-13 and refuses a bad check digit', () {
      final l = parseScaleLabel('2000123003993', ScaleLabelValue.price)!;
      expect((l.itemCode, l.priceCents, l.grams), ('00123', 399, null));
      expect(parseScaleLabel('2000123004525', ScaleLabelValue.weight)?.grams, 452);
      expect(parseScaleLabel('2000123003994', ScaleLabelValue.price), isNull);
      expect(parseScaleLabel('9300675024235', ScaleLabelValue.price), isNull);
      expect(scaleItemCodes('00123'), ['00123', '123']);
    });

    test('kg typed by a cashier', () {
      expect(parseKg('0.452'), 452);
      expect(parseKg('1.2'), 1200);
      expect(parseKg('.5'), 500);
      expect(parseKg('2'), 2000);
      expect(parseKg('0'), isNull);
      expect(parseKg('abc'), isNull);
      expect(formatKg(1452), '1.452 kg');
    });
  });

  group('weighed items', () {
    test('a typed weight is priced per kg, with cost per kg', () {
      final b = Basket(clock: () => noon);
      final l = b.addWeighed(bananas, grams: 452);
      expect((l.unitPriceCents, l.costCents, l.quantity), (180, 90, 1)); // 3.99 x 0.452 = 1.80
      b.setQuantity(l.lineId, 3);
      expect(l.quantity, 1, reason: 'a weighed line stays at 1');
      expect(() => b.add(bananas), throwsArgumentError);
    });

    test('a scale label keeps its price; a member price scales it down', () {
      const memberBananas = Product(id: 'banana', name: 'Bananas', priceCents: 400, costCents: 200, gstFree: true, soldByWeight: true, memberPriceCents: 300);
      final b = Basket(clock: () => noon);
      final l = b.addWeighed(memberBananas, labelPriceCents: 250);
      expect((l.unitPriceCents, l.weightGrams), (250, 625));
      b.setMember(const Member(id: 'm', name: 'Priya'));
      expect((l.unitPriceCents, l.priceNote, l.perKgCents), (188, 'Member price', 300));
      expect(b.savingCents, 62);
    });

    test('the sale records weight and moves grams of stock; a refund puts them back', () {
      var n = 0;
      final co = Checkout(registerId: 'r', newId: () => 'id${n++}', clock: () => noon);
      final b = Basket(clock: () => noon)..addWeighed(bananas, grams: 452);
      final sale = co.cashSale(b, tenderedCents: 500, number: 1);
      final line = sale.lines.single;
      expect((line.weightGrams, line.stockQuantity, line.stockProductId), (452, 452, null));
      expect(movesForSale(sale).single.quantity, -452);
      final json = sale.toSyncJson()['lines'] as List;
      expect((json.single as Map)['weightGrams'], 452);
      final refund = co.refund(ReturnRequest(sale)..all(), tender: Tender.cash, number: 2);
      expect((refund.lines.single.weightGrams, refund.lines.single.stockQuantity), (452, -452));
      expect(movesForSale(refund).single.quantity, 452);
      final receipt = const ReceiptBuilder(demoStore).build(sale).lines.join('\n');
      expect(receipt, contains('0.452 kg'));
    });
  });

  group('packs', () {
    test('a carton sells from the singles\' stock, and comes back on a refund', () {
      var n = 0;
      final co = Checkout(registerId: 'r', newId: () => 'id${n++}', clock: () => noon);
      final b = Basket(clock: () => noon)
        ..add(carton)
        ..add(carton)
        ..add(can);
      final sale = co.cashSale(b, tenderedCents: 20000, number: 1);
      final moves = movesForSale(sale);
      expect([for (final m in moves) (m.productId, m.quantity)], [('can', -48), ('can', -1)]);
      final req = ReturnRequest(sale)..set(sale.lines.first, 1);
      final refund = co.refund(req, tender: Tender.cash, number: 2);
      expect(movesForSale(refund).single.quantity, 24);
      expect(carton.toSyncJson()['packOf'], 'can');
      expect(Product.fromApi({...carton.toSyncJson(), 'updatedAt': null}).packUnits, 24);
    });
  });

  group('multi-buy deals', () {
    test('any 2 of chips and chocolate for \$9, dearest first, never below cost', () {
      final b = Basket(clock: () => noon, pricer: Pricer([deal]))
        ..add(chips)
        ..add(choc)
        ..add(chips);
      // Sets: choc 6.00 + chips 4.95 = 10.95 -> 9.00; one chips left at 4.95.
      expect(b.totalCents, 900 + 495);
      expect(b.lines.map((l) => l.dealNote), ['2 for \$9', '2 for \$9']);
      expect(b.savingCents, 195);
      expect(Pricer([deal]).priceFor(chips, member: false, at: noon).priceCents, 495, reason: 'not a per-item offer');

      final cheap = Basket(clock: () => noon, pricer: Pricer([const Offer(id: 'c', productId: 'chips', productIds: ['chips'], buyQuantity: 2, priceCents: 100, label: '2 for \$1')]))
        ..add(chips)
        ..add(chips);
      expect(cheap.totalCents, 2 * costFloorCents(260, gstFree: false), reason: 'raised to cover cost');
    });

    test('a hand-priced line stays out; removing an item drops the deal', () {
      final b = Basket(clock: () => noon, pricer: Pricer([deal]))
        ..add(chips)
        ..add(choc);
      expect(b.totalCents, 900);
      b.remove(b.lines.last.lineId);
      expect(b.totalCents, 495);
      expect(b.lines.single.dealNote, isNull);
    });

    test('the sale spreads the discount in whole cents and still adds up', () {
      var n = 0;
      final co = Checkout(registerId: 'r', newId: () => 'id${n++}', clock: () => noon);
      final three = Basket(clock: () => noon, pricer: Pricer([const Offer(id: 't', productId: 'chips', productIds: ['chips'], buyQuantity: 3, priceCents: 1000, label: '3 for \$10')]))
        ..add(chips)
        ..add(chips)
        ..add(chips);
      final sale = co.cashSale(three, tenderedCents: 1000, number: 1);
      expect([for (final l in sale.lines) (l.quantity, l.unitPriceCents, l.priceNote)], [(2, 333, '3 for \$10'), (1, 334, '3 for \$10')]);
      expect(sale.lines.fold(0, (s, l) => s + l.totalCents), 1000);
      expect(sale.totalCents, 1000);
    });

    test('offers keep their deal fields through JSON', () {
      final back = Offer.fromApi({...deal.toSyncJson(), 'updatedAt': null});
      expect(back.buyQuantity, 2);
      expect(back.dealProducts, {'chips', 'choc'});
    });
  });

  test('suggested price keeps the margin and ends in 9c', () {
    expect(priceForMargin(costCents: 200, marginBp: 5000, gstFree: false), 449);
    expect(priceForMargin(costCents: 200, marginBp: 5000, gstFree: true), 409);
  });

  group('SQLite', () {
    late dynamic db;
    setUp(() async => db = await LocalDb.openInMemory());

    test('products, sale lines and deals keep the new fields', () async {
      final products = SqliteProductRepository(db);
      await products.upsertAll([bananas, can, carton]);
      expect((await products.byId('banana'))!.soldByWeight, isTrue);
      final c = (await products.byId('carton'))!;
      expect((c.packOfId, c.packUnits, c.stockProductId, c.stockUnitsEach), ('can', 24, 'can', 24));

      var n = 0;
      final sales = SqliteSaleRepository(db);
      final b = Basket(clock: () => noon)
        ..addWeighed(bananas, grams: 1000)
        ..add(carton);
      final sale = Checkout(registerId: 'r', newId: () => 'x${n++}', clock: () => noon).cashSale(b, tenderedCents: 7000, number: 1);
      await sales.save(sale);
      final back = (await sales.byId(sale.id))!;
      expect([for (final l in back.lines) (l.weightGrams, l.stockProductId, l.stockQuantity)], [(1000, null, 1000), (null, 'can', 24)]);

      final offers = SqliteOfferRepository(db);
      await offers.save(deal);
      expect((await offers.all()).single.dealProducts, {'chips', 'choc'});
    });
  });

  group('at the till', () {
    late MemorySaleRepository sales;
    late MemoryProductRepository products;
    late MemoryStockRepository stock;
    late MemorySettingsRepository settings;

    Future<void> pumpApp(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      sales = MemorySaleRepository();
      products = MemoryProductRepository([...demoCatalogue, bananas, can, carton]);
      stock = MemoryStockRepository(sales, start: {'can': 48, 'banana': 10000}, names: {'can': 'Lager can', 'banana': 'Bananas'});
      settings = MemorySettingsRepository();
      var n = 0;
      await tester.pumpWidget(QuickPosApp(
        services: RegisterServices(
          products: products,
          sales: sales,
          checkout: Checkout(registerId: 'reg-1', clock: () => noon),
          hardware: HardwareKit(printer: LogReceiptPrinter((_) {})),
          staff: MemoryStaffRepository(demoStaff()),
          shifts: MemoryShiftRepository(sales),
          stock: stock,
          settings: settings,
          newId: () => 'id-${n++}',
          clock: () => noon,
        ),
      ));
      await tester.pumpAndSettle();
    }

    Future<void> tap(WidgetTester tester, String key) async {
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
    }

    Future<void> login(WidgetTester tester, String pin) async {
      for (final d in pin.split('')) {
        await tester.tap(find.byKey(Key('pin-$d')));
        await tester.pump();
      }
      await tap(tester, 'pin-enter');
      await tap(tester, 'start-shift');
    }

    Future<void> scan(WidgetTester tester, String code) async {
      await tester.enterText(find.byKey(const Key('search-field')), code);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
    }

    testWidgets('scale label, typed weight and a carton, then stock', (tester) async {
      await pumpApp(tester);
      await login(tester, '1111');
      await scan(tester, '2000123003993');
      expect(find.textContaining('kg @ \$3.99/kg'), findsOneWidget);
      // Typing the PLU asks for the weight.
      await scan(tester, '00123');
      await tester.enterText(find.byKey(const Key('weight-kg')), '0.5');
      await tester.pump();
      expect(find.text('\$2.00'), findsWidgets);
      await tap(tester, 'weight-ok');
      expect(find.textContaining('0.500 kg'), findsOneWidget);
      await scan(tester, '9300000000026');
      await tap(tester, 'pay');
      await tap(tester, 'exact-cash');
      final sale = sales.sales.single;
      expect(sale.totalCents, 399 + 200 + 6500);
      final levels = await stock.onHand(['can', 'banana']);
      expect(levels, {'can': 24, 'banana': 10000 - 1000 - 500});
    });

    testWidgets('a scale code nobody has says so', (tester) async {
      await pumpApp(tester);
      await login(tester, '1111');
      await scan(tester, '2099999001004');
      expect(find.textContaining('No product with scale code 99999'), findsOneWidget);
    });

    testWidgets('a carton delivery adds singles; a cost rise offers a price that keeps the margin', (tester) async {
      await pumpApp(tester);
      await login(tester, '2222');
      await tap(tester, 'open-stock');
      await tester.enterText(find.byKey(const Key('stock-search')), '9300000000026');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.textContaining('singles of Lager can'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('entry-qty')), '2');
      await tester.enterText(find.byKey(const Key('entry-cost')), '48.00');
      await tap(tester, 'entry-save');
      expect(find.byKey(const Key('cost-suggest')), findsOneWidget);
      await tap(tester, 'cost-reprice');
      expect((await stock.onHand(['can']))['can'], 48 + 48);
      final c = (await products.byId('carton'))!;
      final single = (await products.byId('can'))!;
      expect(c.costCents, 4800);
      expect(c.priceCents, greaterThan(6500));
      expect(c.priceCents % 10, 9);
      expect(single.costCents, 200, reason: '48.00 / 24');
      expect(stock.moves.single.unitCostCents, 200);
    });
  });
}
