import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quickpos_register/core/money.dart';
import 'package:quickpos_register/data/database.dart';
import 'package:quickpos_register/data/demo_catalogue.dart';
import 'package:quickpos_register/data/member_repository.dart';
import 'package:quickpos_register/data/memory_product_repository.dart';
import 'package:quickpos_register/data/parked_sale_repository.dart';
import 'package:quickpos_register/data/sale_repository.dart';
import 'package:quickpos_register/data/sqlite_sale_repository.dart';
import 'package:quickpos_register/data/staff_repository.dart';
import 'package:quickpos_register/data/stock_repository.dart';
import 'package:quickpos_register/domain/basket.dart';
import 'package:quickpos_register/domain/checkout.dart';
import 'package:quickpos_register/domain/member.dart';
import 'package:quickpos_register/domain/payment_plan.dart';
import 'package:quickpos_register/domain/product.dart';
import 'package:quickpos_register/domain/sale.dart';
import 'package:quickpos_register/domain/sales_report.dart';
import 'package:quickpos_register/hardware/hardware.dart';
import 'package:quickpos_register/services.dart';
import 'package:quickpos_register/ui/account_payment_screen.dart';
import 'package:quickpos_register/ui/products_screen.dart';
import 'package:quickpos_register/ui/register_screen.dart';
import 'package:quickpos_register/ui/sales_history_screen.dart';
import 'package:quickpos_register/ui/sales_report_screen.dart';

const milk = Product(id: 'milk', name: 'Milk', priceCents: 350, costCents: 260, gstFree: true, category: 'Dairy');
const cola = Product(id: 'cola', name: 'Cola', priceCents: 400, costCents: 160, category: 'Drinks');
final noon = DateTime(2026, 12, 20, 12);

class CountingDrawer implements CashDrawer {
  int opened = 0;
  @override
  Future<void> open() async => opened++;
}

class KeepPrinter implements ReceiptPrinter {
  final printed = <ReceiptDocument>[];
  @override
  Future<void> print(ReceiptDocument receipt) async => printed.add(receipt);
}

void main() {
  group('discount and note on the whole bill', () {
    test('10% is spread over the lines in whole cents; GST and the saved lines add up', () {
      var n = 0;
      final b = Basket(newId: () => 'l${n++}', clock: () => noon)
        ..add(milk)
        ..add(cola)
        ..add(cola);
      b.setBillDiscount(const BillDiscount.percent(1000));
      b.setNote('Deliver Friday');
      expect(b.billDiscountCents, 115); // 10% of $11.50
      expect(b.totalCents, 1035);
      final sale = Checkout(registerId: 'r', clock: () => noon)
          .sale(b, PaymentPlan(b.totalCents)..addCash('p', 1035), number: 1);
      expect(sale.lines.fold(0, (s, l) => s + l.totalCents), 1035);
      expect(sale.discountCents, 115);
      expect(sale.note, 'Deliver Friday');
      expect(sale.lines.every((l) => l.priceNote == 'Bill discount'), isTrue);
      // GST only on the cola, after its share of the discount.
      final colaTotal = sale.lines.where((l) => l.productId == 'cola').fold(0, (s, l) => s + l.totalCents);
      expect(sale.gstCents, gstIncluded(colaTotal));
      final json = sale.toSyncJson();
      expect((json['note'], json['discountCents']), ('Deliver Friday', 115));
    });

    test('a dollar discount never goes past the bill, gift cards are left out, and clear removes it', () {
      final b = Basket(clock: () => noon)
        ..add(milk)
        ..addGiftCard('ABC123456', 5000);
      b.setBillDiscount(const BillDiscount.amount(1000));
      expect(b.billDiscountCents, 350, reason: 'only the milk can be discounted');
      expect(b.totalCents, 5000);
      b.clear();
      expect((b.billDiscount, b.note), (null, null));
    });

    test('round off comes after the discount, spread over the lines, and never past the bill', () {
      final b = Basket(clock: () => noon)
        ..add(milk)
        ..add(cola)
        ..add(cola); // $11.50
      b.setBillDiscount(const BillDiscount.percent(1000)); // -1.15
      b.setRoundOff(35);
      expect((b.discountOnlyCents, b.appliedRoundOffCents, b.totalCents), (115, 35, 1000));
      final sale = Checkout(registerId: 'r', clock: () => noon)
          .sale(b, PaymentPlan(b.totalCents)..addCash('p', 1000), number: 1);
      expect(sale.lines.fold(0, (s, l) => s + l.totalCents), 1000);
      b.setRoundOff(5000);
      expect(b.totalCents, 0);
      b.clear();
      expect(b.roundOffCents, 0);
    });

    test('a parked bill keeps its round off', () {
      final b = Basket(clock: () => noon)..add(cola);
      final p = ParkedSale(id: 'p', lines: b.lines, createdAt: noon, roundOffCents: 50);
      final back = ParkedSale.fromPayload('p', p.toPayload(), createdAt: noon);
      expect(back.roundOffCents, 50);
    });

    test('a parked bill keeps its discount and note', () {
      final b = Basket(clock: () => noon)..add(cola);
      final parked = ParkedSale(
          id: 'pk', lines: b.lines, createdAt: noon, note: 'Hold for Sam', discount: const BillDiscount.amount(50));
      final back = ParkedSale.fromPayload('pk', parked.toPayload(), createdAt: noon);
      expect((back.note, back.discount?.amountCents), ('Hold for Sam', 50));
    });

    test('SQLite keeps the note, discount and who served', () async {
      final db = await LocalDb.openInMemory();
      final repo = SqliteSaleRepository(db);
      final b = Basket(clock: () => noon)..add(cola);
      b.setBillDiscount(const BillDiscount.amount(40));
      b.setNote('Gift wrap');
      final sale = Checkout(registerId: 'r', clock: () => noon)
          .sale(b, PaymentPlan(b.totalCents)..addCash('p', 400), number: 1, staffName: 'Sam');
      await repo.save(sale);
      final back = (await repo.between(noon.subtract(const Duration(hours: 1)), noon.add(const Duration(hours: 1)))).single;
      expect((back.note, back.discountCents, back.staffName, back.totalCents), ('Gift wrap', 40, 'Sam', 360));
      await db.close();
    });
  });

  group('pay later', () {
    test('paying off is a bill with no goods: money in, minus on the account', () {
      final s = Checkout(registerId: 'r', clock: () => noon, newId: () => 'x').accountPayment(
        memberId: 'm1',
        memberName: 'Ravi',
        paid: const SalePayment(id: 'p', tender: Tender.cash, amountCents: 2000),
        number: 4,
      );
      expect(s.isAccountPayment, isTrue);
      expect([for (final p in s.payments) (p.tender, p.amountCents)], [(Tender.cash, 2000), (Tender.account, -2000)]);
      expect(s.toSyncJson()['memberId'], 'm1');
    });

    testWidgets('the account screen takes a cash payment and prints a receipt', (tester) async {
      final sales = MemorySaleRepository();
      final printer = KeepPrinter();
      final svc = RegisterServices(
        products: MemoryProductRepository(demoCatalogue),
        sales: sales,
        checkout: Checkout(registerId: 'r', clock: () => noon),
        hardware: HardwareKit(printer: printer),
        clock: () => noon,
      );
      await tester.pumpWidget(MaterialApp(
          home: AccountPaymentScreen(services: svc, member: const Member(id: 'm1', name: 'Ravi Tab'))));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('account-check-error')), findsOneWidget, reason: 'not connected');
      await tester.enterText(find.byKey(const Key('account-amount')), '25');
      await tester.pump();
      await tester.tap(find.byKey(const Key('account-cash')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('account-paid')), findsOneWidget);
      final s = sales.sales.single;
      expect((s.memberId, s.payments.last.tender, s.payments.last.amountCents), ('m1', Tender.account, -2500));
      expect(printer.printed.single.lines.join('\n'), contains('PAY LATER ACCOUNT PAYMENT'));
    });
  });

  group('till screens', () {
    late MemorySaleRepository sales;
    late CountingDrawer drawer;
    late RegisterServices svc;

    Future<void> pump(WidgetTester tester, {Size size = const Size(1280, 900), StockRepository? stock, Widget? home}) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      sales = MemorySaleRepository();
      drawer = CountingDrawer();
      svc = RegisterServices(
        products: MemoryProductRepository(demoCatalogue),
        sales: sales,
        checkout: Checkout(registerId: 'test', clock: () => noon),
        hardware: HardwareKit(drawer: drawer),
        shifts: MemoryShiftRepository(sales),
        stock: stock,
        members: MemoryMemberRepository(const [Member(id: 'm-1', name: 'Priya Sharma', phone: '0412 345 678')]),
        clock: () => noon,
      );
      await tester.pumpWidget(MaterialApp(home: home ?? RegisterScreen(services: svc)));
      await tester.pumpAndSettle();
    }

    Future<void> tap(WidgetTester tester, String key) async {
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
    }

    testWidgets('open the drawer with no sale: the reason is kept', (tester) async {
      await pump(tester);
      await tap(tester, 'more-menu');
      await tap(tester, 'menu-drawer');
      await tap(tester, 'drawer-reason-0');
      expect(drawer.opened, 1);
      expect(sales.drawerOpens.single.reason, 'Change for the till');
      expect(sales.drawerOpens.single.toSyncJson()['registerId'], 'test');
    });

    testWidgets('discount and note buttons on the basket, printed on the receipt', (tester) async {
      await pump(tester);
      await tap(tester, 'product-p-cola-1-25');
      await tap(tester, 'bill-discount');
      await tap(tester, 'discount-quick-10');
      expect(find.byKey(const Key('bill-discount-row')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const Key('basket-total'))).data, r'$3.15');
      await tap(tester, 'bill-note');
      await tester.enterText(find.byKey(const Key('note-text')), 'Deliver Friday');
      await tap(tester, 'note-ok');
      expect(find.text('Deliver Friday'), findsOneWidget);
      await tap(tester, 'pay');
      await tap(tester, 'exact-cash');
      final receipt = tester.widget<Text>(find.byKey(const Key('receipt-text'))).data!;
      expect(receipt, contains('Bill discount'));
      expect(receipt, contains('Note: Deliver Friday'));
      expect(sales.sales.single.discountCents, 35);
    });

    testWidgets('round off above the total: quick buttons or a typed total', (tester) async {
      await pump(tester);
      await tap(tester, 'product-p-cola-1-25');
      await tap(tester, 'product-p-cola-1-25'); // $7.00
      await tap(tester, 'product-p-milk-2l');
      final before = tester.widget<Text>(find.byKey(const Key('basket-total'))).data!;
      expect(before, isNot(r'$10.00'));
      await tap(tester, 'round-off');
      await tester.enterText(find.byKey(const Key('round-off-total')), '10');
      await tap(tester, 'round-off-ok');
      expect(tester.widget<Text>(find.byKey(const Key('basket-total'))).data, r'$10.00');
      expect(find.byKey(const Key('round-off-row')), findsOneWidget);
      await tap(tester, 'round-off');
      await tap(tester, 'round-off-remove');
      expect(tester.widget<Text>(find.byKey(const Key('basket-total'))).data, before);
    });

    testWidgets('pay later shows once a member is on the bill', (tester) async {
      await pump(tester);
      await tap(tester, 'product-p-cola-1-25');
      await tap(tester, 'pay');
      expect(find.byKey(const Key('method-account')), findsNothing);
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      await tap(tester, 'basket-member');
      await tester.enterText(find.byKey(const Key('member-search')), '0412345678');
      await tester.pumpAndSettle();
      await tap(tester, 'pay');
      await tap(tester, 'method-account');
      await tap(tester, 'account-confirm');
      final s = sales.sales.single;
      expect((s.memberId, s.payments.single.tender, s.payments.single.amountCents), ('m-1', Tender.account, 350));
    });

    testWidgets('Sold out on tiles once stock is kept; categories down the side', (tester) async {
      final stock = MemoryStockRepository(MemorySaleRepository(), start: {'p-milk-2l': 4});
      await pump(tester, stock: stock);
      expect(find.byKey(const Key('category-side')), findsOneWidget);
      expect(find.byKey(const Key('sold-out-p-milk-2l')), findsNothing);
      expect(find.byKey(const Key('sold-out-p-cola-1-25')), findsOneWidget);
      // Still sellable: the count can be wrong.
      await tap(tester, 'product-p-cola-1-25');
      expect(tester.widget<Text>(find.byKey(const Key('basket-total'))).data, r'$3.50');
    });

    testWidgets('no Sold out tags when the shop keeps no stock', (tester) async {
      await pump(tester, stock: MemoryStockRepository(MemorySaleRepository()));
      expect(find.byKey(const Key('sold-out-p-cola-1-25')), findsNothing);
    });

    testWidgets('bills list: filter refunds or card, reprint from the list', (tester) async {
      await pump(tester, home: const SizedBox());
      final printer = KeepPrinter();
      svc = RegisterServices(
        products: MemoryProductRepository(demoCatalogue),
        sales: sales,
        checkout: Checkout(registerId: 'test', clock: () => noon),
        hardware: HardwareKit(printer: printer),
        clock: () => noon,
      );
      final checkout = Checkout(registerId: 'test', clock: () => noon);
      Future<void> sell(Product p, Tender t, int n) async {
        final b = Basket(clock: () => noon)..add(p);
        final plan = PaymentPlan(b.totalCents);
        t == Tender.cash ? plan.addCash('c$n', b.totalCents) : plan.add(SalePayment(id: 'k$n', tender: t, amountCents: b.totalCents));
        await sales.save(checkout.sale(b, plan, number: n));
      }

      await sell(milk, Tender.cash, 1);
      await sell(cola, Tender.card, 2);
      await sales.save(CompletedSale(
          id: 'rf', number: 3, registerId: 'test', createdAt: noon, lines: const [], totalCents: -350, gstCents: 0,
          roundingCents: 0, status: SaleStatus.refund,
          payments: const [SalePayment(id: 'rp', tender: Tender.cash, amountCents: -350)]));
      await tester.pumpWidget(MaterialApp(home: SalesHistoryScreen(services: svc)));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('sale-1')), findsOneWidget);
      expect(find.byKey(const Key('sale-3')), findsOneWidget);
      await tap(tester, 'bills-status-refunds');
      expect(find.byKey(const Key('sale-1')), findsNothing);
      expect(find.byKey(const Key('sale-3')), findsOneWidget);
      await tap(tester, 'bills-status-sales');
      await tap(tester, 'bills-tender');
      await tap(tester, 'bills-tender-card');
      expect(find.byKey(const Key('sale-1')), findsNothing);
      expect(find.byKey(const Key('sale-2')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const Key('bills-summary'))).data, contains(r'$4.00'));
      await tap(tester, 'reprint-2');
      expect(printer.printed.single.lines.join('\n'), contains('*** COPY ***'));
      // Yesterday has nothing.
      await tap(tester, 'bills-days');
      await tap(tester, 'bills-days-yesterday');
      expect(find.byKey(const Key('sale-2')), findsNothing);
    });

    testWidgets('sales report: totals, payments, categories', (tester) async {
      await pump(tester, home: const SizedBox());
      final checkout = Checkout(registerId: 'test', clock: () => noon);
      final b = Basket(clock: () => noon)
        ..add(demoCatalogue.firstWhere((p) => p.id == 'p-milk-2l'))
        ..add(demoCatalogue.firstWhere((p) => p.id == 'p-cola-1-25'));
      await sales.save(checkout.sale(b, PaymentPlan(b.totalCents)..addCash('c', 700), number: 1, staffName: 'Sam'));
      await tester.pumpWidget(MaterialApp(home: SalesReportScreen(services: svc)));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(find.byKey(const Key('report-sales'))).data, r'$7.00');
      expect(tester.widget<Text>(find.byKey(const Key('report-bills'))).data, '1');
      expect(find.text('Dairy'), findsOneWidget);
      expect(find.text('Sam'), findsOneWidget);
      final r = SalesReport.of(sales.sales);
      // Milk GST-free 350 - 260; cola 350 - 32 GST - 160.
      expect(r.profitCents, 90 + 158);
      expect(r.printLines(title: 'T', span: 'today').join('\n'), contains('Profit (ex GST)'));
    });

    testWidgets('quick edit: a margin works out the price; a stock change is a count', (tester) async {
      final stock = MemoryStockRepository(MemorySaleRepository(), start: {'p-cola-1-25': 3});
      await pump(tester, stock: stock, home: const SizedBox());
      await tester.pumpWidget(MaterialApp(home: ProductsScreen(services: svc)));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('products-search')), 'Cola');
      await tester.pumpAndSettle();
      await tap(tester, 'quick-edit-p-cola-1-25');
      await tester.enterText(find.byKey(const Key('quick-margin')), '50');
      await tester.pump();
      // Cost $1.60 ex GST at 50%: $3.20 ex GST, $3.52 with GST.
      expect(tester.widget<TextField>(find.byKey(const Key('quick-price'))).controller!.text, '3.52');
      await tester.enterText(find.byKey(const Key('quick-stock')), '12');
      await tap(tester, 'quick-save');
      expect((await svc.products.byId('p-cola-1-25'))!.priceCents, 352);
      expect((await stock.onHand(['p-cola-1-25']))['p-cola-1-25'], 12);
    });
  });
}
