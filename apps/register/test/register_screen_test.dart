import 'package:flutter/services.dart';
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

    // Right on the line: + for quantity, then type a price.
    await tester.tap(find.byKey(const Key('qty-plus-p-cola-1-25')));
    await tester.pumpAndSettle();
    expect(basket.lines.single.quantity, 2);
    await tester.tap(find.byKey(const Key('price-p-cola-1-25')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('price-edit')), '1.00');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    // Below cost asks first; cancel keeps the old price.
    expect(find.text('Sell below cost?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(basket.lines.single.unitPriceCents, 350);

    await tester.tap(find.byKey(const Key('price-p-cola-1-25')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('price-edit')), '1.00');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('allow-below-cost')));
    await tester.pumpAndSettle();

    final line = basket.lines.single;
    expect(line.quantity, 2);
    expect(line.unitPriceCents, 100);
    expect(find.textContaining('BELOW COST'), findsOneWidget);

    // − on a single item removes it.
    await tester.tap(find.byKey(const Key('qty-minus-p-cola-1-25')));
    await tester.tap(find.byKey(const Key('qty-minus-p-cola-1-25')));
    await tester.pumpAndSettle();
    expect(basket.isEmpty, isTrue);
  });

  testWidgets('categories down the side filter the products on a wide screen', (tester) async {
    await pump(tester);
    expect(find.byKey(const Key('category-all')), findsOneWidget);
    expect(find.byKey(const Key('category-chips')), findsNothing, reason: 'wide screens list them down the side');
    final cats = tester
        .widgetList<ListTile>(find.descendant(of: find.byKey(const Key('category-side')), matching: find.byType(ListTile)))
        .map((c) => (c.title as Text).data!)
        .skip(1)
        .toList();
    expect(cats, isNotEmpty);
    await tester.tap(find.byKey(Key('category-${cats.first}')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('product-p-milk-2l')).evaluate().length + find.byKey(const Key('product-p-cola-1-25')).evaluate().length, lessThan(2));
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
    await tester.tap(find.byKey(const Key('price-p-cola-1-25')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('price-edit')), '3.52');
    await tester.testTextInput.receiveAction(TextInputAction.done);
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
      await tester.ensureVisible(find.byKey(const Key('complete-sale')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('complete-sale')));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(find.byKey(const Key('change-final'))).data, r'$25.00');
    });
  }

  testWidgets('on an iPhone: products and basket tabs, the pay bar always shows', (tester) async {
    await pump(tester, size: const Size(390, 844));
    // Phones show a side menu instead of the till's top bar buttons.
    expect(find.byKey(const Key('open-stock')), findsNothing);
    expect(find.byTooltip('Open navigation menu'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('search-field')), 'chips');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('product-p-chips-175')));
    await tester.pumpAndSettle();
    expect(find.text('Basket · 1'), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const Key('basket-total'))).data, r'$4.95');
    expect(find.byKey(const Key('pay')).hitTestable(), findsOneWidget);
    await tester.tap(find.byKey(const Key('phone-tab-basket')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('basket-clear')).hitTestable(), findsOneWidget);
    expect(find.byKey(const Key('pay')).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('checkout speed', () {
    testWidgets('one tap exact cash from the basket, then next customer by itself', (tester) async {
      final sales = MemorySaleRepository();
      final basket = await pump(tester, sales: sales);
      await tester.tap(find.byKey(const Key('product-p-chips-175'))); // $4.95
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('quick-cash')));
      await tester.pumpAndSettle();
      expect(sales.sales.single.payments.single.amountCents, 495);
      expect(find.byKey(const Key('print-receipt')), findsOneWidget, reason: 'paper only on request');
      await tester.pump(const Duration(seconds: 11));
      await tester.pumpAndSettle();
      expect(basket.isEmpty, isTrue);
      expect(find.byKey(const Key('search-field')), findsOneWidget);
    });

    testWidgets('stay on the done screen when asked', (tester) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('product-p-chips-175')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('quick-cash')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('stay-here')));
      await tester.pump(const Duration(seconds: 6));
      expect(find.byKey(const Key('change-final')), findsOneWidget);
    });

    testWidgets('6× then scan adds six', (tester) async {
      final basket = await pump(tester);
      await tester.enterText(find.byKey(const Key('search-field')), '6*');
      await tester.pump();
      expect(find.byKey(const Key('multiplier')), findsOneWidget);
      await tester.enterText(find.byKey(const Key('search-field')), '6*9300675024235');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(basket.lines.single.quantity, 6);
      // The next scan is one again.
      await tester.enterText(find.byKey(const Key('search-field')), '9300675024235');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(basket.lines.single.quantity, 7);
    });

    testWidgets('quick keys show what sold most at this hour; F1 pays exact cash', (tester) async {
      final sales = MemorySaleRepository();
      await pump(tester, sales: sales);
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.byKey(const Key('product-p-bananas')));
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.f1);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('next-customer')));
        await tester.pumpAndSettle();
      }
      expect(sales.sales, hasLength(2));
      expect(find.byKey(const Key('quick-key-p-bananas')), findsOneWidget);
    });
  });
}
