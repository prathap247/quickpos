import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quickpos_register/data/demo_catalogue.dart';
import 'package:quickpos_register/data/product_repository.dart';
import 'package:quickpos_register/domain/basket.dart';
import 'package:quickpos_register/domain/product.dart';
import 'package:quickpos_register/hardware/hardware.dart';
import 'package:quickpos_register/ui/register_screen.dart';

/// In-memory catalogue so widget tests avoid real database I/O.
class FakeProducts implements ProductRepository {
  final items = [...demoCatalogue];
  @override
  Future<Product?> findByBarcode(String code) async {
    for (final p in items) {
      if (p.barcodes.contains(code)) return p;
    }
    return null;
  }

  @override
  Future<List<Product>> search(String q, {int limit = 60}) async => items
      .where((p) => p.name.toLowerCase().contains(q.toLowerCase()))
      .take(limit)
      .toList();
  @override
  Future<void> upsertAll(Iterable<Product> products) async {}
  @override
  Future<int> count() async => items.length;
}

Future<Basket> pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final basket = Basket();
  await tester.pumpWidget(MaterialApp(
    home: RegisterScreen(
        products: FakeProducts(), hardware: HardwareKit(), basket: basket),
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
}
