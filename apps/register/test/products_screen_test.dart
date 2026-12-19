import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quickpos_register/data/demo_catalogue.dart';
import 'package:quickpos_register/data/memory_product_repository.dart';
import 'package:quickpos_register/data/sale_repository.dart';
import 'package:quickpos_register/domain/checkout.dart';
import 'package:quickpos_register/hardware/hardware.dart';
import 'package:quickpos_register/services.dart';
import 'package:quickpos_register/ui/products_screen.dart';
import 'package:quickpos_register/ui/register_screen.dart';

RegisterServices services(MemoryProductRepository repo) => RegisterServices(
      products: repo,
      sales: MemorySaleRepository(),
      checkout: Checkout(registerId: 't'),
      hardware: HardwareKit(),
    );

void main() {
  setUp(() {});

  Future<void> big(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  testWidgets('add a product with live profit, then find it', (tester) async {
    await big(tester);
    final repo = MemoryProductRepository(demoCatalogue);
    var n = 0;
    await tester.pumpWidget(MaterialApp(
        home: ProductsScreen(services: services(repo), newId: () => 'np-${++n}')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('add-product')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('edit-barcode')), '9312345000017');
    await tester.enterText(find.byKey(const Key('edit-name')), 'Lemonade 2L');
    await tester.enterText(find.byKey(const Key('edit-cost')), '1.50');
    await tester.enterText(find.byKey(const Key('edit-price')), '3.30');
    await tester.pump();
    expect(find.text('Profit 50.0%'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('edit-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('edit-save')));
    await tester.pumpAndSettle();

    final p = await repo.findByBarcode('9312345000017');
    expect(p!.name, 'Lemonade 2L');
    expect(p.costCents, 150);
    expect(find.byKey(const Key('product-row-np-1')), findsOneWidget);
  });

  testWidgets('a barcode used by another product is refused', (tester) async {
    await big(tester);
    final repo = MemoryProductRepository(demoCatalogue);
    await tester.pumpWidget(MaterialApp(home: ProductsScreen(services: services(repo), newId: () => 'x')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-product')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('edit-barcode')), '9300633603000');
    await tester.enterText(find.byKey(const Key('edit-name')), 'Other milk');
    await tester.enterText(find.byKey(const Key('edit-price')), '3');
    await tester.ensureVisible(find.byKey(const Key('edit-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('edit-save')));
    await tester.pumpAndSettle();
    expect(find.textContaining('already belongs to "Full Cream Milk 2L"'), findsOneWidget);
  });

  testWidgets('import a file: review, then save', (tester) async {
    await big(tester);
    final repo = MemoryProductRepository(demoCatalogue);
    final file = File('assets/sample-products.csv').readAsBytesSync();
    var n = 0;
    await tester.pumpWidget(MaterialApp(
        home: ProductsScreen(
      services: services(repo),
      newId: () => 'imp-${++n}',
      pick: () async => (name: 'supplier.csv', bytes: Uint8List.fromList(file)),
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('open-import')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pick-file')));
    await tester.pumpAndSettle();

    expect(find.textContaining('supplier.csv · 12 rows'), findsOneWidget);
    expect(find.text('2 skipped'), findsOneWidget);
    expect(find.textContaining('already on line 4'), findsOneWidget);
    await tester.scrollUntilVisible(find.byKey(const Key('do-import')), 300);
    await tester.tap(find.byKey(const Key('do-import')));
    await tester.pumpAndSettle();

    expect(find.text('Imported 10 products'), findsOneWidget);
    expect(await repo.count(), demoCatalogue.length + 7);
  });

  testWidgets('unknown barcode at the register offers Add product', (tester) async {
    await big(tester);
    final repo = MemoryProductRepository(demoCatalogue);
    await tester.pumpWidget(MaterialApp(home: RegisterScreen(services: services(repo))));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('search-field')), '9399999999999');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add product'));
    await tester.pumpAndSettle();
    expect(find.text('New product'), findsOneWidget);
    expect(find.text('9399999999999'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('edit-name')), 'New Thing');
    await tester.enterText(find.byKey(const Key('edit-price')), '2.00');
    await tester.ensureVisible(find.byKey(const Key('edit-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('edit-save')));
    await tester.pumpAndSettle();
    expect(find.text('New Thing'), findsWidgets);
    expect(find.text('Basket is empty. Scan an item to start.'), findsNothing);
  });

  testWidgets('import screen fits a phone', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = MemoryProductRepository(demoCatalogue);
    final file = File('assets/sample-products.csv').readAsBytesSync();
    await tester.pumpWidget(MaterialApp(
        home: ProductsScreen(
      services: services(repo),
      pick: () async => (name: 'supplier.csv', bytes: Uint8List.fromList(file)),
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('open-import')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pick-file')));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-product')));
    await tester.pumpAndSettle();
    expect(find.text('New product'), findsOneWidget);
  });
}
