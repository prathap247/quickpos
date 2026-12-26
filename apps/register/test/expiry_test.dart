import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quickpos_register/app.dart';
import 'package:quickpos_register/data/demo_catalogue.dart';
import 'package:quickpos_register/data/memory_product_repository.dart';
import 'package:quickpos_register/data/sale_repository.dart';
import 'package:quickpos_register/data/staff_repository.dart';
import 'package:quickpos_register/data/stock_repository.dart';
import 'package:quickpos_register/domain/best_before.dart';
import 'package:quickpos_register/domain/checkout.dart';
import 'package:quickpos_register/domain/staff.dart';
import 'package:quickpos_register/domain/stock.dart';
import 'package:quickpos_register/hardware/hardware.dart';
import 'package:quickpos_register/services.dart';

const cola = 'p-cola-1-25';

void main() {
  group('parseBestBefore', () {
    final today = DateTime(2026, 12, 26);
    test('day first, with or without a year', () {
      expect(parseBestBefore('12/1', today), DateTime(2027, 1, 12), reason: 'January is next year');
      expect(parseBestBefore('30/12', today), DateTime(2026, 12, 30));
      expect(parseBestBefore('12/01/27', today), DateTime(2027, 1, 12));
      expect(parseBestBefore('12.1.2027', today), DateTime(2027, 1, 12));
      expect(parseBestBefore('12-01', today), DateTime(2027, 1, 12));
      expect(parseBestBefore('1201', today), DateTime(2027, 1, 12));
      expect(parseBestBefore('120127', today), DateTime(2027, 1, 12));
      expect(parseBestBefore('20/12', today), DateTime(2026, 12, 20), reason: 'a few days back stays this year');
    });
    test('refuses what is not a real or sensible date', () {
      expect(parseBestBefore('', today), isNull);
      expect(parseBestBefore('31/2', today), isNull);
      expect(parseBestBefore('13/13', today), isNull);
      expect(parseBestBefore('soon', today), isNull);
      expect(parseBestBefore('1/1/2020', today), isNull, reason: 'long past');
      expect(parseBestBefore('1/1/2040', today), isNull, reason: 'too far ahead');
    });
    test('formats', () {
      expect(bestBeforeIso(DateTime(2027, 1, 2)), '2027-01-02');
      expect(bestBeforeText(DateTime(2027, 1, 2)), '2 Jan 2027');
    });
  });

  testWidgets('a delivery can carry a best-before date, sent with the stock move', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final sales = MemorySaleRepository();
    final stock = MemoryStockRepository(sales, start: {cola: 10}, names: {for (final p in demoCatalogue) p.id: p.name});
    var n = 0;
    await tester.pumpWidget(QuickPosApp(
      services: RegisterServices(
        products: MemoryProductRepository(demoCatalogue),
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
    Future<void> tap(String key) async {
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
    }

    for (final d in '1111'.split('')) {
      await tester.tap(find.byKey(Key('pin-$d')));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    await tap('start-shift');
    await tap('open-stock');

    final due = DateTime.now().add(const Duration(days: 10));
    await tap('stock-row-$cola');
    await tester.enterText(find.byKey(const Key('entry-qty')), '6');
    await tester.enterText(find.byKey(const Key('entry-expires')), 'not a date');
    await tap('entry-save');
    expect(find.textContaining('Enter the best-before date day first'), findsOneWidget);
    expect(stock.moves, isEmpty);

    await tester.enterText(find.byKey(const Key('entry-expires')), '${due.day}/${due.month}/${due.year}');
    await tester.pump();
    expect(find.text(bestBeforeText(DateTime(due.year, due.month, due.day))), findsOneWidget, reason: 'the date read back');
    await tap('entry-save');
    final move = stock.moves.single;
    expect(move.reason, StockReason.receive);
    expect(move.quantity, 6);
    expect(move.expiresOn, bestBeforeIso(due));
    expect(move.toSyncJson()['expiresOn'], bestBeforeIso(due));

    // Without a date nothing extra is sent.
    await tap('stock-row-$cola');
    await tester.enterText(find.byKey(const Key('entry-qty')), '2');
    await tap('entry-save');
    expect(stock.moves.last.toSyncJson().containsKey('expiresOn'), isFalse);
  });
}
