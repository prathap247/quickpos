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
import 'package:quickpos_register/domain/shift.dart';
import 'package:quickpos_register/domain/staff.dart';
import 'package:quickpos_register/domain/store.dart';
import 'package:quickpos_register/hardware/hardware.dart';
import 'package:quickpos_register/receipt/shift_report.dart';
import 'package:quickpos_register/services.dart';

const cola = Product(id: 'cola', name: 'Cola 1.25L', priceCents: 352, costCents: 160);

class TestKit {
  TestKit() {
    var n = 0;
    String id() => 'id-${++n}';
    printed = [];
    services = RegisterServices(
      products: MemoryProductRepository(demoCatalogue),
      sales: sales,
      checkout: Checkout(registerId: 'reg-1', newId: id),
      hardware: HardwareKit(printer: LogReceiptPrinter((s) => printed.add(s))),
      staff: staff,
      shifts: shifts,
      newId: id,
    );
  }
  final sales = MemorySaleRepository();
  final staff = MemoryStaffRepository(demoStaff());
  late final shifts = MemoryShiftRepository(sales);
  late final RegisterServices services;
  late final List<String> printed;
}

Future<TestKit> pumpApp(WidgetTester tester, {Size size = const Size(1280, 800)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final s = TestKit();
  await tester.pumpWidget(QuickPosApp(services: s.services));
  await tester.pumpAndSettle();
  return s;
}

Future<void> enterPin(WidgetTester tester, String pin) async {
  for (final d in pin.split('')) {
    await tester.tap(find.byKey(Key('pin-$d')));
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

Future<void> openMenu(WidgetTester tester, String item) async {
  await tester.tap(find.byKey(const Key('staff-menu')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(Key(item)));
  await tester.pumpAndSettle();
}

void main() {
  group('staff', () {
    test('PINs are salted hashes, checked and changed', () {
      final a = Staff.withPin(id: 'a', name: 'A', role: StaffRole.cashier, pin: '1111');
      final b = Staff.withPin(id: 'b', name: 'B', role: StaffRole.cashier, pin: '1111');
      expect(a.pinHash, isNot(contains('1111')));
      expect(a.pinHash, isNot(b.pinHash), reason: 'same PIN, different salt');
      expect(a.checkPin('1111'), isTrue);
      expect(a.checkPin('1112'), isFalse);
      final c = a.copyWith(pin: '9876');
      expect(c.checkPin('9876'), isTrue);
      expect(c.checkPin('1111'), isFalse);
      expect(a.copyWith(name: 'Z').checkPin('1111'), isTrue);
      expect(Staff.validPin('123'), isFalse);
      expect(Staff.validPin('1234'), isTrue);
      expect(Staff.validPin('12345'), isFalse);
      expect(Staff.validPin('1234567'), isFalse);
      expect(Staff.validPin('12a4'), isFalse);
      expect(StaffRole.cashier.canManage, isFalse);
      expect(StaffRole.manager.canManage, isTrue);
    });

    test('cash count totals and round-trips', () {
      final c = const CashCount().set(5000, 1).set(2000, 2).set(200, 3).set(5, 4);
      expect(c.totalCents, 5000 + 4000 + 600 + 20);
      expect(CashCount.fromJson(c.toJson()).totalCents, c.totalCents);
      expect(c.set(5, -3).of(5), 0);
    });

    test('sqlite staff and shifts: PIN lookup, one open shift, totals, outbox', () async {
      final db = await LocalDb.openInMemory();
      final staff = SqliteStaffRepository(db);
      for (final s in demoStaff()) {
        await staff.save(s);
      }
      expect((await staff.byPin('1111'))?.name, 'Sam');
      expect(await staff.byPin('0000'), isNull);
      expect(await staff.pinTaken('2222'), isTrue);
      expect(await staff.pinTaken('2222', exceptId: 'staff-alex'), isFalse);
      final sam = (await staff.byPin('1111'))!;
      await staff.save(sam.copyWith(active: false));
      expect(await staff.byPin('1111'), isNull, reason: 'inactive staff cannot log in');

      final shifts = SqliteShiftRepository(db);
      expect(await shifts.openOn('reg-1'), isNull);
      final shift = Shift(
        id: 'sh-1',
        staffId: 'staff-alex',
        staffName: 'Alex',
        registerId: 'reg-1',
        openedAt: DateTime(2026, 12, 12, 8),
        opening: const CashCount({5000: 2, 1000: 5}),
      );
      await shifts.open(shift);
      expect((await shifts.openOn('reg-1'))?.floatCents, 15000);
      expect(await shifts.openOn('reg-2'), isNull);

      var n = 0;
      final checkout = Checkout(registerId: 'reg-1', newId: () => 'x-${++n}');
      final sales = SqliteSaleRepository(db);
      final basket = Basket()..add(cola)..add(cola); // $7.04 -> $7.05 cash
      await sales.save(checkout.cashSale(basket, tenderedCents: 1000, number: 1, shiftId: 'sh-1'));
      await sales.save(checkout.cashSale(basket, tenderedCents: 1000, number: 2)); // no shift
      final t = await shifts.totals('sh-1');
      expect(t.saleCount, 1);
      expect(t.salesCents, 704);
      expect(t.cashCents, 705);

      final closed = shift.close(
          at: DateTime(2026, 12, 12, 16), counted: const CashCount({10000: 1, 5000: 1, 200: 3}), expectedCents: 15705);
      await shifts.close(closed);
      expect(await shifts.openOn('reg-1'), isNull);
      expect(closed.varianceCents, -105);
      final out = await db.query('outbox', where: "kind = 'shift'");
      expect(out, hasLength(1));
      expect(out.first['payload'] as String, contains('"countedCashCents":15600'));
    });

    test('shift report shows expected, counted and short', () {
      final s = Shift(
        id: 's',
        staffId: 'a',
        staffName: 'Sam',
        registerId: 'r',
        openedAt: DateTime(2026, 12, 12, 8),
        opening: const CashCount({1000: 10}),
      ).close(at: DateTime(2026, 12, 12, 16), counted: const CashCount({5000: 2, 200: 5}), expectedCents: 11500, note: 'gave wrong change');
      final r = ShiftReportBuilder(demoStore).build(s, const ShiftTotals(saleCount: 3, salesCents: 1498, cashCents: 1500)).lines;
      expect(r, contains(matches(r'^Expected in drawer +\$115\.00$')));
      expect(r, contains(matches(r'^Counted +\$110\.00$')));
      expect(r, contains(matches(r'^Short +\$5\.00$')));
      expect(r.last, 'Note: gave wrong change');
      expect(r.every((l) => l.length <= 42), isTrue);
    });
  });

  group('shift flow', () {
    testWidgets('wrong PIN is refused', (tester) async {
      await pumpApp(tester);
      await enterPin(tester, '9999');
      expect(find.text('PIN not recognised'), findsOneWidget);
      expect(find.byKey(const Key('search-field')), findsNothing);
    });

    testWidgets('clock in with a float, sell, end shift with a count', (tester) async {
      final s = await pumpApp(tester);
      await enterPin(tester, '1111');
      expect(find.text('Start shift: Sam'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('count-5000')), '2');
      await tester.enterText(find.byKey(const Key('count-200')), '5');
      await tester.pump();
      expect(find.text('Start shift with \$110.00 float'), findsOneWidget);
      await tester.tap(find.byKey(const Key('start-shift')));
      await tester.pumpAndSettle();

      final shift = (await s.shifts.openOn('reg-1'))!;
      expect(shift.staffName, 'Sam');
      expect(shift.floatCents, 11000);

      // Sell one cola for exact cash: $3.50.
      await tester.enterText(find.byKey(const Key('search-field')), '9300675024235');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pay')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('exact-cash')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('next-customer')));
      await tester.pumpAndSettle();
      expect(s.sales.sales.single.shiftId, shift.id);

      await openMenu(tester, 'menu-end-shift');
      expect(find.text('End shift: count the drawer'), findsOneWidget);
      expect(find.textContaining('Expected'), findsNothing, reason: 'blind count');
      await tester.enterText(find.byKey(const Key('count-5000')), '2');
      await tester.enterText(find.byKey(const Key('count-200')), '6');
      await tester.enterText(find.byKey(const Key('count-100')), '1');
    await tester.enterText(find.byKey(const Key('count-50')), '1');
      await tester.pump();
      await tester.tap(find.byKey(const Key('count-done')));
      await tester.pumpAndSettle();

      final expected = tester.widget<Text>(find.byKey(const Key('expected'))).data;
      expect(expected, '\$113.50');
      expect(find.text('Balanced'), findsOneWidget);
      await tester.tap(find.byKey(const Key('close-shift')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shift-report')), findsOneWidget);
      expect(s.printed.last, contains('SHIFT REPORT'));
      expect(s.shifts.outbox, hasLength(1));
      await tester.tap(find.byKey(const Key('shift-done')));
      await tester.pumpAndSettle();
      expect(find.text('Enter your PIN'), findsOneWidget);
      expect(await s.shifts.openOn('reg-1'), isNull);
    });

    testWidgets('lock keeps the shift; anyone can take over by closing it', (tester) async {
      final s = await pumpApp(tester);
      await enterPin(tester, '1111');
      await tester.tap(find.byKey(const Key('start-shift')));
      await tester.pumpAndSettle();
      await openMenu(tester, 'menu-lock');
      expect(find.text('Enter your PIN'), findsOneWidget);

      // Another cashier is offered a handover, and can say not now.
      await s.staff.save(Staff.withPin(id: 'kim', name: 'Kim', role: StaffRole.cashier, pin: '3333'));
      await enterPin(tester, '3333');
      expect(find.textContaining("Sam's shift is still open"), findsOneWidget);
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();

      // Sam comes back to the same shift.
      final open = await s.shifts.openOn('reg-1');
      await enterPin(tester, '1111');
      expect(find.byKey(const Key('search-field')), findsOneWidget);
      await openMenu(tester, 'menu-lock');

      // Kim takes over: closes Sam's shift, then starts her own.
      await enterPin(tester, '3333');
      await tester.tap(find.byKey(const Key('end-other-shift')));
      await tester.pumpAndSettle();
      expect(find.text('Sam, count every note and coin in the drawer.'), findsOneWidget);
      await tester.tap(find.byKey(const Key('count-done')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('close-shift')));
      await tester.pumpAndSettle();
      expect(s.shifts.shifts[open!.id]!.isOpen, isFalse);
      await tester.tap(find.byKey(const Key('shift-done')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('start-shift')), findsOneWidget, reason: 'Kim goes straight to her float');
    });

    testWidgets('a manager adds a cashier; PINs must be unique', (tester) async {
      final s = await pumpApp(tester);
      await enterPin(tester, '2222');
      await tester.tap(find.byKey(const Key('start-shift')));
      await tester.pumpAndSettle();
      await openMenu(tester, 'menu-staff');
      expect(find.text('Staff'), findsWidgets);
      // A manager cannot edit the owner.
      expect(tester.widget<ListTile>(find.byKey(const Key('staff-staff-owner'))).enabled, isFalse);

      await tester.tap(find.byKey(const Key('add-staff')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('staff-name')), 'Priya');
      await tester.enterText(find.byKey(const Key('staff-pin')), '1111');
      await tester.tap(find.byKey(const Key('staff-save')));
      await tester.pumpAndSettle();
      expect(find.text('Someone else uses this PIN'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('staff-pin')), '4455');
      await tester.tap(find.byKey(const Key('staff-save')));
      await tester.pumpAndSettle();
      final priya = (await s.staff.byPin('4455'))!;
      expect(priya.name, 'Priya');
      expect(priya.role, StaffRole.cashier);

      // Two people with the same name are hard to tell apart in reports.
      await tester.tap(find.byKey(const Key('add-staff')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('staff-name')), 'priya');
      await tester.enterText(find.byKey(const Key('staff-pin')), '4466');
      await tester.tap(find.byKey(const Key('staff-save')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Someone is already called priya'), findsOneWidget);
    });

    testWidgets('a PIN two staff share is refused at login', (tester) async {
      final s = await pumpApp(tester);
      await s.staff.save(Staff.withPin(id: 'twin', name: 'Twin', role: StaffRole.cashier, pin: '1111'));
      await enterPin(tester, '1111');
      expect(find.textContaining('Two staff share this PIN'), findsOneWidget);
    });

    testWidgets('cashiers have no Staff menu', (tester) async {
      await pumpApp(tester, size: const Size(390, 844));
      await enterPin(tester, '1111');
      await tester.tap(find.byKey(const Key('start-shift')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('staff-menu')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('menu-staff')), findsNothing);
      expect(find.byKey(const Key('menu-end-shift')), findsOneWidget);
    });

    testWidgets('the till locks itself after 5 idle minutes, keeping the sale', (tester) async {
      await pumpApp(tester);
      await enterPin(tester, '1111');
      await tester.tap(find.byKey(const Key('start-shift')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('product-p-milk-2l')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(minutes: 4));
      await tester.tap(find.byKey(const Key('product-p-milk-2l')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(minutes: 4));
      expect(find.byKey(const Key('search-field')), findsOneWidget, reason: 'a tap resets the timer');

      // Not while paying.
      await tester.tap(find.byKey(const Key('pay')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(minutes: 6));
      expect(find.byKey(const Key('exact-cash')), findsOneWidget);
      Navigator.of(tester.element(find.byKey(const Key('exact-cash')))).pop();
      await tester.pumpAndSettle();

      await tester.pump(const Duration(minutes: 6));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('pin-enter')), findsOneWidget);
      await enterPin(tester, '1111');
      expect(find.byKey(const Key('line-p-milk-2l')), findsOneWidget);
    });
  });
}
