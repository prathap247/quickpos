import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quickpos_register/app.dart';
import 'package:quickpos_register/data/database.dart';
import 'package:quickpos_register/data/demo_catalogue.dart';
import 'package:quickpos_register/data/memory_product_repository.dart';
import 'package:quickpos_register/data/sale_repository.dart';
import 'package:quickpos_register/data/sqlite_sale_repository.dart';
import 'package:quickpos_register/data/staff_repository.dart';
import 'package:quickpos_register/domain/basket.dart';
import 'package:quickpos_register/domain/checkout.dart';
import 'package:quickpos_register/domain/product.dart';
import 'package:quickpos_register/domain/refund.dart';
import 'package:quickpos_register/domain/sale.dart';
import 'package:quickpos_register/domain/staff.dart';
import 'package:quickpos_register/domain/store.dart';
import 'package:quickpos_register/hardware/hardware.dart';
import 'package:quickpos_register/receipt/receipt_builder.dart';
import 'package:quickpos_register/services.dart';
import 'package:quickpos_register/sync/api_client.dart';
import 'package:quickpos_register/ui/sales_history_screen.dart';

const cola = Product(id: 'cola', name: 'Cola 1.25L', priceCents: 352, costCents: 160);
const milk = Product(id: 'milk', name: 'Milk 2L', priceCents: 350, costCents: 260, gstFree: true);

CompletedSale sold(Checkout co, {int number = 1}) {
  final b = Basket()..add(cola)..add(cola)..add(milk); // 704 + 350 = 1054
  return co.cashSale(b, tenderedCents: 2000, number: number, shiftId: 'sh');
}

void main() {
  group('return rules', () {
    test('cannot return more than sold minus already returned', () {
      final s = sold(Checkout(registerId: 'r'));
      final colaLine = s.lines.firstWhere((l) => l.productId == 'cola');
      final r = ReturnRequest(s, alreadyReturned: {colaLine.id: 1});
      expect(r.returnable(colaLine), 1);
      expect(() => r.set(colaLine, 2), throwsRangeError);
      r.set(colaLine, 1);
      expect(r.totalCents, 352);
      expect(r.gstCents, 32);
    });

    test('cash refund is negative and rounded to 5c', () {
      final co = Checkout(registerId: 'r');
      final s = sold(co);
      final r = ReturnRequest(s)..set(s.lines.firstWhere((l) => l.productId == 'cola'), 1); // 352 -> 350
      final refund = co.refund(r, tender: Tender.cash, number: 2, approvedBy: 'staff-alex');
      expect(refund.isRefund, isTrue);
      expect(refund.totalCents, -352);
      expect(refund.roundingCents, 2);
      expect(refund.payments.single.amountCents, -350);
      expect(refund.paidCents, -350);
      expect(refund.lines.single.quantity, -1);
      final json = refund.toSyncJson();
      expect(json['status'], 'refund');
      expect(json['originalSaleId'], s.id);
      expect(json['approvedBy'], 'staff-alex');
      expect(((json['lines'] as List).single as Map)['originalLineId'], r.lines.single.$1.id);
    });

    test('card refund is exact cents', () {
      final co = Checkout(registerId: 'r');
      final s = sold(co);
      final refund = co.refund(ReturnRequest(s)..all(), tender: Tender.card, number: 2);
      expect(refund.totalCents, -1054);
      expect(refund.roundingCents, 0);
      expect(refund.payments.single.amountCents, -1054);
    });

    test('goods from a refund cannot be returned', () {
      final co = Checkout(registerId: 'r');
      final refund = co.refund(ReturnRequest(sold(co))..all(), tender: Tender.cash, number: 2);
      expect(() => ReturnRequest(refund), throwsArgumentError);
    });
  });

  test('sqlite: refund saved, loaded, counted against the original and the shift', () async {
    final db = await LocalDb.openInMemory();
    final repo = SqliteSaleRepository(db);
    final co = Checkout(registerId: 'r');
    final s = sold(co);
    await repo.save(s);
    final loaded = (await repo.byId(s.id))!;
    expect(loaded.lines.map((l) => l.quantity), [2, 1]);
    expect(loaded.payments.single.tenderedCents, 2000);

    final colaLine = s.lines.first;
    final refund = co.refund(ReturnRequest(s)..set(colaLine, 1), tender: Tender.cash, number: 2, shiftId: 'sh');
    await repo.save(refund);
    expect(await repo.returnedQuantities(s.id), {colaLine.id: 1});
    final back = (await repo.byId(refund.id))!;
    expect(back.isRefund, isTrue);
    expect(back.originalSaleId, s.id);
    expect(back.lines.single.originalLineId, colaLine.id);
    expect((await repo.recent(number: 2)).single.isRefund, isTrue);

    final t = await SqliteShiftRepository(db).totals('sh');
    expect(t.saleCount, 1);
    expect(t.salesCents, 1054);
    expect(t.refundCount, 1);
    expect(t.refundCents, 352);
    expect(t.cashCents, 1055 - 350);
  });

  test('refund receipt is an adjustment note naming the original sale', () {
    final co = Checkout(registerId: 'r');
    final s = sold(co, number: 41);
    final refund = co.refund(ReturnRequest(s)..all(), tender: Tender.cash, number: 42);
    final lines = ReceiptBuilder(demoStore).build(refund, originalBill: '000041').lines;
    expect(lines, contains(contains('REFUND / ADJUSTMENT NOTE')));
    expect(lines, contains(startsWith('For bill 000041')));
    expect(lines, contains(matches(r'^REFUND TOTAL +-\$10\.54$')));
    expect(lines, contains(matches(r'^Cash +-\$10\.55$')));
  });

  group('return flow', () {
    late MemorySaleRepository sales;
    late MemoryStaffRepository staff;

    Future<void> pumpApp(WidgetTester tester, {PaymentTerminal? terminal}) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      sales = MemorySaleRepository();
      staff = MemoryStaffRepository(demoStaff());
      await tester.pumpWidget(QuickPosApp(
        services: RegisterServices(
          products: MemoryProductRepository(demoCatalogue),
          sales: sales,
          checkout: Checkout(registerId: 'reg-1'),
          hardware: HardwareKit(terminal: terminal, printer: LogReceiptPrinter((_) {})),
          staff: staff,
          shifts: MemoryShiftRepository(sales),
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

    Future<void> sellColaTwice(WidgetTester tester, {bool card = false}) async {
      for (var i = 0; i < 2; i++) {
        await tester.enterText(find.byKey(const Key('search-field')), '9300675024235');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
      }
      await tap(tester, 'pay');
      if (card) {
        await tap(tester, 'method-card');
        await tap(tester, 'card-charge');
      } else {
        await tap(tester, 'exact-cash');
      }
      await tap(tester, 'next-customer');
    }

    testWidgets('cashier returns one item for cash with a manager PIN', (tester) async {
      await pumpApp(tester);
      await login(tester, '1111');
      await sellColaTwice(tester);
      final original = sales.sales.single;

      await tap(tester, 'open-sales');
      await tap(tester, 'sale-1');
      await tap(tester, 'return-items');
      final line = original.lines.single;
      await tap(tester, 'ret-plus-${line.id}');
      await tap(tester, 'ret-plus-${line.id}');
      expect(tester.widget<IconButton>(find.byKey(Key('ret-plus-${line.id}'))).onPressed, isNull);
      await tap(tester, 'ret-minus-${line.id}');
      expect(tester.widget<Text>(find.byKey(const Key('refund-amount'))).data, r'$3.50');
      await tap(tester, 'do-refund');

      // A cashier's PIN does not approve.
      await tester.enterText(find.byKey(const Key('manager-pin')), '1111');
      await tester.pumpAndSettle(); // the fourth digit checks the PIN
      expect(find.text('Sam is not a manager'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('manager-pin')), '2222');
      await tester.pumpAndSettle(); // the fourth digit checks the PIN
      expect(find.text(r'Give the customer $3.50 cash.'), findsOneWidget);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();

      final refund = sales.sales.last;
      expect(refund.isRefund, isTrue);
      expect(refund.approvedBy, 'staff-alex');
      expect(refund.shiftId, original.shiftId);
      expect(find.byKey(const Key('returned-note')), findsOneWidget);
    });

    testWidgets('manager refunds a card sale back to the card without a PIN prompt', (tester) async {
      await pumpApp(tester, terminal: SimulatedTerminal(auto: TerminalOutcome.approved, delay: Duration.zero));
      await login(tester, '2222');
      await sellColaTwice(tester, card: true);
      await tap(tester, 'open-sales');
      await tap(tester, 'sale-1');
      await tap(tester, 'return-items');
      await tap(tester, 'return-all');
      expect(tester.widget<ChoiceChip>(find.byKey(const Key('refund-card'))).selected, isTrue);
      await tap(tester, 'do-refund');
      expect(find.byKey(const Key('manager-pin')), findsNothing);
      expect(find.text(r'$7.00 refunded to the card.'), findsOneWidget);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(find.byKey(const Key('return-items'))).onPressed, isNull,
          reason: 'everything returned');
      final p = sales.sales.last.payments.single;
      expect((p.tender, p.amountCents), (Tender.card, -700));
    });
  });

  testWidgets('a bill from another till can be returned here, net of returns on any till', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final other = Checkout(registerId: 'reg-other');
    final bill = sold(other, number: 41);
    final colaLine = bill.lines.firstWhere((l) => l.productId == 'cola');
    final milkLine = bill.lines.firstWhere((l) => l.productId == 'milk');
    final sales = MemorySaleRepository();
    // This till already took one milk back earlier.
    await sales.save(Checkout(registerId: 'reg-1').refund(
        ReturnRequest(bill)..set(milkLine, 1), tender: Tender.cash, number: 1));
    final svc = RegisterServices(
      products: MemoryProductRepository(demoCatalogue),
      sales: sales,
      checkout: Checkout(registerId: 'reg-1'),
      hardware: HardwareKit(printer: LogReceiptPrinter((_) {})),
    );
    await tester.pumpWidget(MaterialApp(
        home: SaleDetailScreen(
            services: svc, saleId: bill.id, remote: RemoteBill(bill, {colaLine.id: 1}, 'Bottle shop till'))));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('returned-note')), findsOneWidget);
    await tester.tap(find.byKey(const Key('return-items')));
    await tester.pumpAndSettle();
    // Cola: 2 sold, 1 returned on the other till. Milk: returned here already.
    expect(find.text('\$3.52 each · sold 2 · returned 1'), findsOneWidget);
    expect(find.text('\$3.50 each · sold 1 · returned 1'), findsOneWidget);
    expect(tester.widget<ListTile>(find.byKey(Key('ret-line-${milkLine.id}'))).enabled, isFalse);
    await tester.tap(find.byKey(Key('ret-plus-${colaLine.id}')));
    await tester.tap(find.byKey(Key('ret-plus-${colaLine.id}')));
    await tester.pump();
    expect(find.text('1'), findsWidgets);
    expect(tester.widget<Text>(find.byKey(Key('ret-qty-${colaLine.id}'))).data, '1', reason: 'only 1 cola is left to return');
  });
}
