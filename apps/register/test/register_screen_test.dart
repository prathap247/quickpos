import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quickpos_register/data/demo_catalogue.dart';
import 'package:quickpos_register/data/memory_product_repository.dart';
import 'package:quickpos_register/data/sale_repository.dart';
import 'package:quickpos_register/domain/basket.dart';
import 'package:quickpos_register/domain/checkout.dart';
import 'package:quickpos_register/services.dart';
import 'package:quickpos_register/hardware/hardware.dart';
import 'package:quickpos_register/ui/register_screen.dart';

Future<Basket> pump(WidgetTester tester, {MemorySaleRepository? sales, Size size = const Size(1280, 800)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final basket = Basket();
  await tester.pumpWidget(MaterialApp(
    home: RegisterScreen(
        services: RegisterServices(
          products: MemoryProductRepository(demoCatalogue),
          sales: sales ?? MemorySaleRepository(),
          checkout: Checkout(registerId: 'test'),
          hardware: HardwareKit(),
        ),
        basket: basket),
  ));
  await tester.pumpAndSettle();
  return basket;
}

void main() {
  testWidgets('scanning a barcode adds the item to the basket', (tester) async {
    final basket = await pump(tester);
    await tester.enterText(find.byKey(const Key('search-field')), '9300675024235');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(basket.lines.single.name, 'Cola 1.25L');
    expect(find.byKey(const Key('line-p-cola-1-25')), findsOneWidget);
    expect(find.textContaining('Cost \$1.60 · Sell \$3.50'), findsOneWidget);
  });

  testWidgets('tapping a product tile adds it', (tester) async {
    final basket = await pump(tester);
    await tester.tap(find.byKey(const Key('product-p-milk-2l')));
    await tester.pumpAndSettle();
    expect(basket.totalCents, 350);
    expect(find.text(r'$3.50'), findsWidgets);
  });

  testWidgets('edit price and quantity; below cost needs confirmation',
      (tester) async {
    final basket = await pump(tester);
    await tester.tap(find.byKey(const Key('product-p-cola-1-25')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('line-p-cola-1-25')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('qty-plus')));
    await tester.enterText(find.byKey(const Key('price-field')), '1.00');
    await tester.pump();
    final save = find.byKey(const Key('save-line'));
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    await tester.tap(find.byKey(const Key('allow-below-cost')));
    await tester.pump();
    await tester.tap(save);
    await tester.pumpAndSettle();

    final line = basket.lines.single;
    expect(line.quantity, 2);
    expect(line.unitPriceCents, 100);
    expect(find.textContaining('BELOW COST'), findsOneWidget);
  });

  testWidgets('hiding profit hides cost figures', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('product-p-milk-2l')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Profit'), findsWidgets);
    await tester.tap(find.byKey(const Key('show-profit')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Profit'), findsNothing);
  });

  testWidgets('unknown barcode shows a message', (tester) async {
    final basket = await pump(tester);
    await tester.enterText(find.byKey(const Key('search-field')), '123456789');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(basket.isEmpty, isTrue);
    expect(find.text('No product for "123456789"'), findsOneWidget);
  });

  testWidgets('cash sale: tap notes, see change, receipt, next customer', (tester) async {
    final sales = MemorySaleRepository();
    final basket = await pump(tester, sales: sales);
    await tester.tap(find.byKey(const Key('product-p-chips-175'))); // $4.95
    await tester.tap(find.byKey(const Key('product-p-bananas'))); // $0.85
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pay')));
    await tester.pumpAndSettle();

    expect(find.text('Payment'), findsOneWidget);
    final complete = find.byKey(const Key('complete-sale'));
    expect(tester.widget<FilledButton>(complete).onPressed, isNull);
    await tester.tap(find.byKey(const Key('tender-500')));
    await tester.tap(find.byKey(const Key('tender-100')));
    await tester.pump();
    expect(tester.widget<Text>(find.byKey(const Key('change'))).data, r'$0.20');
    await tester.tap(complete);
    await tester.pumpAndSettle();

    expect(tester.widget<Text>(find.byKey(const Key('change-final'))).data, r'$0.20');
    expect(find.textContaining('TAX INVOICE'), findsOneWidget);
    expect(sales.sales.single.totalCents, 580);
    expect(sales.outbox, hasLength(1));

    await tester.tap(find.byKey(const Key('next-customer')));
    await tester.pumpAndSettle();
    expect(basket.isEmpty, isTrue);
  });

  testWidgets('cash rounding and exact cash', (tester) async {
    final sales = MemorySaleRepository();
    await pump(tester, sales: sales);
    await tester.tap(find.byKey(const Key('product-p-cola-1-25')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('line-p-cola-1-25')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('price-field')), '3.52');
    await tester.pump();
    await tester.tap(find.byKey(const Key('save-line')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pay')));
    await tester.pumpAndSettle();

    expect(tester.widget<Text>(find.byKey(const Key('cash-due'))).data, r'$3.50');
    expect(find.text('Cash rounding'), findsOneWidget);
    await tester.tap(find.byKey(const Key('exact-cash')));
    await tester.pumpAndSettle();
    expect(sales.sales.single.roundingCents, -2);
    expect(tester.widget<Text>(find.byKey(const Key('change-final'))).data, r'$0.00');
  });

  testWidgets('pay is disabled with an empty basket', (tester) async {
    await pump(tester);
    expect(tester.widget<FilledButton>(find.byKey(const Key('pay'))).onPressed, isNull);
  });

  for (final size in [const Size(800, 1280), const Size(412, 915)]) {
    testWidgets('cash sale fits a ${size.width.toInt()}px wide screen', (tester) async {
      final sales = MemorySaleRepository();
      await pump(tester, sales: sales, size: size);
      await tester.enterText(find.byKey(const Key('search-field')), '9300830006375');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      // Beer is 18+: the cashier confirms the ID check.
      await tester.tap(find.byKey(const Key('age-ok')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pay')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('tender-5000')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('complete-sale')));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(find.byKey(const Key('change-final'))).data, r'$25.00');
    });
  }
}
