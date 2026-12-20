import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quickpos_register/app.dart';
import 'package:quickpos_register/data/demo_catalogue.dart';
import 'package:quickpos_register/data/memory_product_repository.dart';
import 'package:quickpos_register/data/sale_repository.dart';
import 'package:quickpos_register/data/staff_repository.dart';
import 'package:quickpos_register/data/stock_repository.dart';
import 'package:quickpos_register/domain/basket.dart';
import 'package:quickpos_register/domain/checkout.dart';
import 'package:quickpos_register/domain/staff.dart';
import 'package:quickpos_register/domain/stock.dart';
import 'package:quickpos_register/hardware/hardware.dart';
import 'package:quickpos_register/services.dart';

const cola = 'p-cola-1-25';

void main() {
  late MemorySaleRepository sales;
  late MemoryProductRepository products;
  late MemoryStockRepository stock;

  Future<void> pumpApp(WidgetTester tester, {Size size = const Size(1280, 800), int lowDefault = defaultLowStock}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    sales = MemorySaleRepository();
    products = MemoryProductRepository(demoCatalogue);
    stock = MemoryStockRepository(sales, start: {cola: 10}, names: {for (final p in demoCatalogue) p.id: p.name}, lowDefault: lowDefault);
    var n = 0;
    await tester.pumpWidget(QuickPosApp(
      services: RegisterServices(
        products: products,
        sales: sales,
        checkout: Checkout(registerId: 'reg-1'),
        hardware: HardwareKit(printer: LogReceiptPrinter((_) {})),
        staff: MemoryStaffRepository(demoStaff()),
        shifts: MemoryShiftRepository(sales),
        stock: stock,
        newId: () => 'id-${n++}',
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
    await tester.pumpAndSettle();
    await tap(tester, 'start-shift');
  }

  Future<void> sellCola(WidgetTester tester) async {
    await tester.enterText(find.byKey(const Key('search-field')), '9300675024235');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tap(tester, 'pay');
    await tap(tester, 'exact-cash');
    await tap(tester, 'next-customer');
  }

  String onHand(WidgetTester tester) => tester.widget<Text>(find.byKey(const Key('on-hand-$cola'))).data!;

  testWidgets('cashier receives a delivery; adjusting and counting need a manager', (tester) async {
    await pumpApp(tester);
    await login(tester, '1111'); // Sam, cashier
    await sellCola(tester);

    await tap(tester, 'open-stock');
    expect(onHand(tester), '9', reason: '10 to start, 1 sold');

    // Receive 12 at a new cost: stock and the product's cost both change.
    await tap(tester, 'stock-row-$cola');
    expect(find.text('On hand now: 9'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('entry-qty')), '12');
    await tester.enterText(find.byKey(const Key('entry-cost')), '1.70');
    await tap(tester, 'entry-save');
    // The new cost asks whether to keep the price.
    expect(find.byKey(const Key('cost-change')), findsOneWidget);
    await tap(tester, 'cost-keep');
    expect(onHand(tester), '21');
    expect((await products.findByBarcode('9300675024235'))!.costCents, 170);
    expect(stock.moves.single.reason, StockReason.receive);
    expect(stock.moves.single.staffName, 'Sam');

    // Adjust asks for a manager PIN; a wrong one is refused.
    await tap(tester, 'stock-mode-adjust');
    await tester.enterText(find.byKey(const Key('manager-pin')), '1111');
    await tester.pumpAndSettle(); // the fourth digit checks the PIN
    expect(find.text('Sam is not a manager'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('manager-pin')), '2222');
    await tester.pumpAndSettle(); // the fourth digit checks the PIN

    await tap(tester, 'stock-row-$cola');
    await tap(tester, 'adjust-Expired');
    await tester.enterText(find.byKey(const Key('entry-qty')), '2');
    await tap(tester, 'entry-save');
    expect(onHand(tester), '19');
    expect(stock.moves.last.note, 'Expired');
    expect(stock.moves.last.staffName, 'Alex', reason: 'the approving manager is recorded');

    // Count: the difference is recorded, not the count.
    await tap(tester, 'stock-mode-count');
    await tap(tester, 'stock-row-$cola');
    await tester.enterText(find.byKey(const Key('entry-qty')), '17');
    await tester.pump();
    expect(find.text('Difference -2'), findsOneWidget);
    await tap(tester, 'entry-save');
    expect(onHand(tester), '17');
    expect(stock.moves.last.quantity, -2);
    expect(stock.moves.last.reason, StockReason.stocktake);
    expect(find.textContaining('Stocktake · Alex'), findsOneWidget);

    // A count that matches records nothing.
    await tap(tester, 'stock-row-$cola');
    await tester.enterText(find.byKey(const Key('entry-qty')), '17');
    await tap(tester, 'entry-save');
    expect(stock.moves, hasLength(3));
  });

  testWidgets('a scanned barcode opens the product; the screen fits a phone', (tester) async {
    await pumpApp(tester, size: const Size(390, 844));
    await login(tester, '2222');
    // On a phone, Stock is in the side menu.
    await tester.tap(find.byTooltip('Open navigation menu'));
    await tester.pumpAndSettle();
    await tap(tester, 'open-stock');
    await tester.enterText(find.byKey(const Key('stock-search')), '9300675024235');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('On hand now: 10'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('entry-qty')), '6');
    await tap(tester, 'entry-save');
    expect(find.textContaining('now 16 on hand'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('running low uses the product\'s own level, else the store\'s', (tester) async {
    await pumpApp(tester, lowDefault: 10);
    await login(tester, '2222');
    await tap(tester, 'open-stock');
    String state(String id) => tester.widget<Text>(find.byKey(Key('stock-state-$id'))).data!;
    expect(state(cola), 'running low', reason: '10 on hand, store alerts at 10');
    final other = demoCatalogue.firstWhere((p) => p.id != cola).id;
    expect(state(other), 'out of stock');

    // Its own level of 4 overrides the store's 10.
    final p = (await products.findByBarcode('9300675024235'))!;
    await products.upsertAll([p.copyWith(reorderAt: () => 4)]);
    await tester.enterText(find.byKey(const Key('stock-search')), 'Cola');
    await tester.pumpAndSettle();
    expect(state(cola), 'on hand');
    expect(isLow(3, null, 5), isTrue);
    expect(isLow(0, null, 5), isFalse, reason: 'out, not low');
  });

  test('sale lines become stock moves', () {
    final p = demoCatalogue.firstWhere((p) => p.id == cola);
    var n = 0;
    final sale = Checkout(registerId: 'r', newId: () => 'x${n++}')
        .cashSale(Basket()..add(p)..add(p), tenderedCents: 1000, number: 1);
    final moves = movesForSale(sale);
    expect(moves.single.quantity, -2);
    expect(moves.single.reason, StockReason.sale);
  });
}
