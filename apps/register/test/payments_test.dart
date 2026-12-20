import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quickpos_register/data/database.dart';
import 'package:quickpos_register/data/demo_catalogue.dart';
import 'package:quickpos_register/data/memory_product_repository.dart';
import 'package:quickpos_register/data/sale_repository.dart';
import 'package:quickpos_register/data/sqlite_sale_repository.dart';
import 'package:quickpos_register/data/staff_repository.dart';
import 'package:quickpos_register/domain/basket.dart';
import 'package:quickpos_register/domain/checkout.dart';
import 'package:quickpos_register/domain/payment_plan.dart';
import 'package:quickpos_register/domain/product.dart';
import 'package:quickpos_register/domain/sale.dart';
import 'package:quickpos_register/domain/shift.dart';
import 'package:quickpos_register/domain/store.dart';
import 'package:quickpos_register/hardware/hardware.dart';
import 'package:quickpos_register/receipt/receipt_builder.dart';
import 'package:quickpos_register/receipt/shift_report.dart';
import 'package:quickpos_register/services.dart';
import 'package:quickpos_register/ui/register_screen.dart';

const cola = Product(id: 'cola', name: 'Cola 1.25L', priceCents: 352, costCents: 160);

SalePayment card(String id, int cents, {bool manual = false}) => SalePayment(
    id: id, tender: Tender.card, amountCents: cents, reference: '123456', cardLabel: 'Visa', confirmedManually: manual);

/// Fails the next [failures] saves, like a full disk.
class FlakySaleRepository extends MemorySaleRepository {
  int failures = 0;
  @override
  Future<void> save(CompletedSale sale) {
    if (failures > 0) {
      failures--;
      throw StateError('disk full');
    }
    return super.save(sale);
  }
}

class BrokenPrinter implements ReceiptPrinter {
  int calls = 0;
  @override
  Future<void> print(ReceiptDocument receipt) async {
    calls++;
    throw StateError('printer offline');
  }
}

class BrokenTerminal implements PaymentTerminal {
  @override
  String get name => 'Broken';
  @override
  Future<TerminalResult> purchase(
          {required int amountCents, required String reference, bool moto = false, int cashOutCents = 0}) async =>
      throw StateError('driver crashed');
  @override
  Future<TerminalResult> refund({required int amountCents, required String reference}) async => throw StateError('driver crashed');
}

Future<MemorySaleRepository> pumpRegister(WidgetTester tester, PaymentTerminal terminal,
    {MemorySaleRepository? salesRepo, ReceiptPrinter? printer}) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final sales = salesRepo ?? MemorySaleRepository();
  await tester.pumpWidget(MaterialApp(
    home: RegisterScreen(
      services: RegisterServices(
        products: MemoryProductRepository(demoCatalogue),
        sales: sales,
        checkout: Checkout(registerId: 'test'),
        hardware: HardwareKit(terminal: terminal, printer: printer ?? LogReceiptPrinter((_) {})),
      ),
      basket: Basket(),
    ),
  ));
  await tester.pumpAndSettle();
  // Chips $4.95 + bananas $0.85 = $5.80
  await tester.tap(find.byKey(const Key('product-p-chips-175')));
  await tester.tap(find.byKey(const Key('product-p-bananas')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('pay')));
  await tester.pumpAndSettle();
  return sales;
}

Future<void> tap(WidgetTester tester, String key) async {
  await tester.tap(find.byKey(Key(key)));
  await tester.pumpAndSettle();
}

/// The card dialog's spinner never settles: pump a few frames instead.
Future<void> tapWaiting(WidgetTester tester, String key) async {
  await tester.tap(find.byKey(Key(key)));
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  group('payment plan', () {
    test('card pays exact cents; no rounding', () {
      final p = PaymentPlan(702)..add(card('c', 702));
      expect(p.isPaid, isTrue);
      expect(p.roundingCents, 0);
    });

    test('part cash then card', () {
      final p = PaymentPlan(2503);
      p.addCash('a', 1000);
      expect(p.remainingCents, 1503);
      expect(p.payments.single.changeCents, 0);
      expect(() => p.add(card('c', 1504)), throwsArgumentError);
      p.add(card('c', 1503));
      expect(p.isPaid, isTrue);
      expect(p.roundingCents, 0);
    });

    test('card first, cash settles the rest with 5c rounding and change', () {
      final p = PaymentPlan(2503)..add(card('c', 1000));
      expect(p.cashDue.dueCents, 1505);
      p.addCash('a', 2000);
      expect(p.roundingCents, 2);
      expect(p.payments.last.amountCents, 1505);
      expect(p.payments.last.changeCents, 495);
      expect(p.isPaid, isTrue);
    });

    test('2c left rounds away', () {
      final p = PaymentPlan(1002)..add(card('c', 1000));
      expect(p.cashDue.dueCents, 0);
      p.settleRounding();
      expect(p.isPaid, isTrue);
      expect(p.roundingCents, -2);
    });

    test('a sale needs a fully paid plan', () {
      final b = Basket()..add(cola);
      final co = Checkout(registerId: 'r');
      expect(() => co.sale(b, PaymentPlan(352), number: 1), throwsStateError);
      final s = co.sale(b, PaymentPlan(352)..add(card('c', 352, manual: true)), number: 1);
      final pay = (s.toSyncJson()['payments'] as List).single as Map;
      expect(pay['tender'], 'card');
      expect(pay['confirmedManually'], true);
      expect(pay['cardLabel'], 'Visa');
      expect(s.roundingCents, 0);
    });
  });

  test('sqlite keeps tenders; shift totals split by tender', () async {
    final db = await LocalDb.openInMemory();
    final sales = SqliteSaleRepository(db);
    final co = Checkout(registerId: 'r');
    final b = Basket()..add(cola)..add(cola); // 704
    await sales.save(co.sale(b, PaymentPlan(704)..addCash('p1', 200)..add(card('p2', 504, manual: true)),
        number: 1, shiftId: 'sh'));
    await sales.save(co.sale(
        b,
        PaymentPlan(704)
          ..add(const SalePayment(id: 'p3', tender: Tender.ubereats, amountCents: 704, reference: 'UE-88')),
        number: 2,
        shiftId: 'sh'));
    final t = await SqliteShiftRepository(db).totals('sh');
    expect(t.cashCents, 200);
    expect(t.byTender, {'cash': 200, 'card': 504, 'ubereats': 704});
    expect(t.manualCardCount, 1);
    final row = (await db.query('payments', where: "id = 'p2'")).single;
    expect(row['confirmed_manually'], 1);
    expect(row['card_label'], 'Visa');

    final report = ShiftReportBuilder(demoStore).build(
        Shift(id: 'sh', staffId: 's', staffName: 'Sam', registerId: 'r', openedAt: DateTime(2026), opening: const CashCount()),
        t);
    expect(report.lines, contains(matches(r'^  Uber Eats +\$7\.04$')));
    expect(report.lines, contains(matches(r'^  Card confirmed by staff +1$')));
  });

  test('receipt shows card auth, phone order and manual confirm', () {
    final b = Basket()..add(cola);
    final s = Checkout(registerId: 'r').sale(
        b,
        PaymentPlan(352)
          ..add(const SalePayment(
              id: 'p', tender: Tender.card, amountCents: 352, reference: '777', cardLabel: 'Mastercard', moto: true, confirmedManually: true)),
        number: 3);
    final lines = ReceiptBuilder(demoStore).build(s).lines;
    expect(lines, contains(matches(r'^Mastercard +\$3\.52$')));
    expect(lines, contains('  Auth 777'));
    expect(lines, contains('  Phone order (card not present)'));
    expect(lines, contains('  Approved on card machine, confirmed by staff'));
    expect(lines.any((l) => l.startsWith('Cash rounding')), isFalse);
  });

  group('payment screen', () {
    testWidgets('bill not saved (disk full): payment is kept, Save again saves it once', (tester) async {
      final repo = FlakySaleRepository()..failures = 1;
      await pumpRegister(tester, SimulatedTerminal(auto: TerminalOutcome.approved, delay: Duration.zero), salesRepo: repo);
      await tap(tester, 'exact-cash');
      expect(find.byKey(const Key('payment-error')), findsOneWidget);
      expect(find.textContaining('Do not take the money again'), findsOneWidget);
      expect(repo.sales, isEmpty);
      await tap(tester, 'retry-save');
      expect(find.text('Bill 01-000001 paid'), findsOneWidget);
      expect(repo.sales, hasLength(1));
    });

    testWidgets('printer off: the bill is saved and the cashier is told, with Try printing again', (tester) async {
      final printer = BrokenPrinter();
      final sales = await pumpRegister(tester, SimulatedTerminal(auto: TerminalOutcome.approved, delay: Duration.zero), printer: printer);
      await tap(tester, 'exact-cash');
      expect(sales.sales, hasLength(1));
      await tap(tester, 'print-receipt');
      expect(printer.calls, 1);
      expect(find.byKey(const Key('print-failed')), findsOneWidget);
      expect(find.text('Receipt printed.'), findsNothing);
      expect(find.text('Try printing again'), findsOneWidget);
    });

    testWidgets('a card machine driver crash is treated as no answer, never as paid', (tester) async {
      final sales = await pumpRegister(tester, BrokenTerminal());
      await tap(tester, 'method-card');
      await tap(tester, 'card-charge');
      expect(find.text('No answer from the card machine'), findsOneWidget);
      expect(sales.sales, isEmpty);
    });

    testWidgets('one tap Card from the basket goes straight to the machine', (tester) async {
      final sales = await pumpRegister(tester, SimulatedTerminal(auto: TerminalOutcome.approved, delay: Duration.zero));
      Navigator.of(tester.element(find.byKey(const Key('exact-cash')))).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('quick-card')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('paid-final')), findsOneWidget);
      expect(sales.sales.single.payments.single.tender, Tender.card);
    });

    testWidgets('card approved on the machine', (tester) async {
      final sales = await pumpRegister(tester, SimulatedTerminal(auto: TerminalOutcome.approved, delay: Duration.zero));
      await tap(tester, 'method-card');
      await tap(tester, 'card-charge');
      expect(find.byKey(const Key('paid-final')), findsOneWidget);
      final p = sales.sales.single.payments.single;
      expect(p.tender, Tender.card);
      expect(p.amountCents, 580);
      expect(p.reference, isNotNull);
      expect(sales.sales.single.roundingCents, 0);
    });

    testWidgets('standalone machine: cashier keys the amount and taps Approved', (tester) async {
      final term = SwitchableTerminal(CardMachineMode.standalone);
      final sales = await pumpRegister(tester, term);
      await tap(tester, 'method-card');
      await tap(tester, 'card-charge');
      expect(tester.widget<Text>(find.byKey(const Key('standalone-amount'))).data, r'$5.80');
      await tester.enterText(find.byKey(const Key('manual-auth')), '123456');
      await tap(tester, 'standalone-approved');
      final p = sales.sales.single.payments.single;
      expect((p.tender, p.amountCents, p.reference, p.confirmedManually), (Tender.card, 580, '123456', false));
    });

    testWidgets('standalone machine declined: nothing is taken', (tester) async {
      final sales = await pumpRegister(tester, SwitchableTerminal(CardMachineMode.standalone));
      await tap(tester, 'method-card');
      await tap(tester, 'card-charge');
      await tap(tester, 'standalone-declined');
      expect(sales.sales, isEmpty);
      expect(find.byKey(const Key('method-card')), findsOneWidget);
    });

    testWidgets('split: \$5 cash, rest on card', (tester) async {
      final sales = await pumpRegister(tester, SimulatedTerminal(auto: TerminalOutcome.approved, delay: Duration.zero));
      await tap(tester, 'tender-500');
      expect(find.text(r'Take $5.00 cash'), findsOneWidget);
      await tap(tester, 'complete-sale');
      expect(tester.widget<Text>(find.byKey(const Key('remaining'))).data, r'$0.80');
      expect(find.byType(BackButton), findsNothing, reason: 'money taken: finish the sale');
      await tap(tester, 'method-card');
      await tap(tester, 'card-charge');
      final s = sales.sales.single;
      expect(s.payments.map((p) => (p.tender, p.amountCents)), [(Tender.cash, 500), (Tender.card, 80)]);
    });

    testWidgets('declined: cashier chooses to retry, never automatic', (tester) async {
      final term = SimulatedTerminal();
      final sales = await pumpRegister(tester, term);
      await tap(tester, 'method-card');
      await tapWaiting(tester, 'card-charge');
      term.answer(TerminalOutcome.declined);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('card-refused')), findsOneWidget);
      expect(term.waiting.value, isNull, reason: 'no new attempt until the cashier asks');
      await tapWaiting(tester, 'card-retry');
      expect(term.waiting.value, 580);
      await tap(tester, 'sim-approve');
      expect(sales.sales.single.payments.single.confirmedManually, isFalse);
    });

    testWidgets('connection lost: cashier confirms from the machine', (tester) async {
      final term = SimulatedTerminal();
      final sales = await pumpRegister(tester, term);
      await tap(tester, 'method-card');
      await tapWaiting(tester, 'card-charge');
      await tap(tester, 'sim-lost');
      expect(find.text('No answer from the card machine'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('manual-auth')), '445566');
      await tap(tester, 'manual-approved');
      final p = sales.sales.single.payments.single;
      expect(p.confirmedManually, isTrue);
      expect(p.reference, '445566');
    });

    testWidgets('no answer and not approved: back to choose a payment', (tester) async {
      final term = SimulatedTerminal();
      final sales = await pumpRegister(tester, term);
      await tap(tester, 'method-card');
      await tapWaiting(tester, 'card-charge');
      await tap(tester, 'card-no-answer');
      await tap(tester, 'manual-declined');
      // A late answer from the machine is ignored.
      term.answer(TerminalOutcome.approved);
      await tester.pumpAndSettle();
      expect(sales.sales, isEmpty);
      expect(find.byKey(const Key('card-charge')), findsOneWidget);
    });

    testWidgets('Uber Eats order number is optional', (tester) async {
      final sales = await pumpRegister(tester, SimulatedTerminal());
      await tap(tester, 'method-ubereats');
      final confirm = find.byKey(const Key('delivery-confirm'));
      expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);
      await tester.enterText(find.byKey(const Key('pay-reference')), 'UE-1234');
      await tester.pump();
      await tap(tester, 'delivery-confirm');
      final p = sales.sales.single.payments.single;
      expect((p.tender, p.reference, p.amountCents, p.inDrawer), (Tender.ubereats, 'UE-1234', 580, false));
    });

    testWidgets('DoorDash closes with one tap and no order number', (tester) async {
      final sales = await pumpRegister(tester, SimulatedTerminal());
      await tap(tester, 'method-doordash');
      await tap(tester, 'delivery-confirm');
      final p = sales.sales.single.payments.single;
      expect((p.tender, p.reference), (Tender.doordash, null));
    });

    testWidgets('split: part cash, rest by card', (tester) async {
      final sales = await pumpRegister(tester, SimulatedTerminal(auto: TerminalOutcome.approved, delay: Duration.zero));
      await tap(tester, 'tender-200');
      await tap(tester, 'split-card');
      expect(find.byKey(const Key('card-charge')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const Key('remaining'))).data, r'$3.80');
      await tap(tester, 'card-charge');
      final pays = sales.sales.single.payments;
      expect(pays.map((p) => (p.tender, p.amountCents)), [(Tender.cash, 200), (Tender.card, 380)]);
    });

    testWidgets('manual round off when there is no small change', (tester) async {
      final sales = await pumpRegister(tester, SimulatedTerminal());
      // $5.80 due: round down to the nearest $1.
      await tap(tester, 'round-off');
      await tap(tester, 'round-100');
      expect(tester.widget<Text>(find.byKey(const Key('cash-due'))).data, r'$5.00');
      await tap(tester, 'exact-cash');
      final s = sales.sales.single;
      expect((s.roundingCents, s.paidCents), (-80, 500));
    });

    testWidgets('bank transfer for part of the sale', (tester) async {
      final sales = await pumpRegister(tester, SimulatedTerminal());
      await tap(tester, 'method-transfer');
      await tester.enterText(find.byKey(const Key('pay-amount')), '3');
      await tester.pump();
      await tap(tester, 'transfer-confirm');
      expect(tester.widget<Text>(find.byKey(const Key('remaining'))).data, r'$2.80');
      await tap(tester, 'method-cash');
      await tap(tester, 'exact-cash');
      expect(sales.sales.single.payments.map((p) => p.tender), [Tender.transfer, Tender.cash]);
    });
  });
}
