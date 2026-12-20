import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quickpos_register/data/database.dart';
import 'package:quickpos_register/data/demo_catalogue.dart';
import 'package:quickpos_register/data/member_repository.dart';
import 'package:quickpos_register/data/memory_product_repository.dart';
import 'package:quickpos_register/data/parked_sale_repository.dart';
import 'package:quickpos_register/data/sale_repository.dart';
import 'package:quickpos_register/data/settings_repository.dart';
import 'package:quickpos_register/data/staff_repository.dart';
import 'package:quickpos_register/domain/basket.dart';
import 'package:quickpos_register/domain/checkout.dart';
import 'package:quickpos_register/domain/member.dart';
import 'package:quickpos_register/domain/product.dart';
import 'package:quickpos_register/domain/shift.dart';
import 'package:quickpos_register/domain/store.dart';
import 'package:quickpos_register/hardware/hardware.dart';
import 'package:quickpos_register/services.dart';
import 'package:quickpos_register/ui/login_screen.dart';
import 'package:quickpos_register/ui/register_screen.dart';

final noon = DateTime(2026, 12, 20, 12);

/// Parks fail while [broken] is set, like a full or locked disk.
class FlakyParked extends MemoryParkedSaleRepository {
  bool broken = false;
  @override
  Future<void> park(ParkedSale sale) {
    if (broken) throw StateError('disk I/O error');
    return super.park(sale);
  }
}

/// Product lookups fail while [broken] is set.
class FlakyProducts extends MemoryProductRepository {
  FlakyProducts(super.items);
  bool broken = false;
  @override
  Future<Product?> byId(String id) {
    if (broken) throw StateError('database is locked');
    return super.byId(id);
  }
}

/// Counts saves, and is slow, so a double tap lands while the first runs.
class SlowMembers extends MemoryMemberRepository {
  int saves = 0;
  @override
  Future<void> save(Member m) async {
    saves++;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    return super.save(m);
  }
}

void main() {
  group('data that cannot be read does not stop the till', () {
    test('a damaged cash count reads the parts it can', () {
      expect(CashCount.fromJson('{"500": 2, "x": 3, "1000": "lots", "200": -1}').totalCents, 1000);
      expect(CashCount.fromJson('[1,2]').totalCents, 0);
    });

    test('damaged store or printer settings fall back instead of failing start-up', () async {
      final s = MemorySettingsRepository();
      await s.set('store_info', '{"name": 42');
      await s.set('printer', 'not json');
      expect(await s.store(), isNull);
      expect((await s.printer()).configured, isFalse);
      await s.saveStore(demoStore);
      expect((await s.store())!.name, demoStore.name);
    });

    test('one unreadable parked sale does not hide the others', () async {
      final db = await LocalDb.openInMemory();
      final repo = SqliteParkedSaleRepository(db);
      await repo.park(ParkedSale(id: 'good', lines: const [], createdAt: noon, label: 'Blue shirt'));
      await db.insert('parked_sales', {'id': 'bad', 'payload': '{broken', 'created_at': noon.toUtc().toIso8601String()});
      expect([for (final p in await repo.all()) p.id], ['good']);
      await db.close();
    });

    test('changing a line that is no longer in the basket does nothing', () {
      final b = Basket(newId: () => 'l1');
      b.setQuantity('gone', 3);
      b.setUnitPrice('gone', 100);
      expect(b.isEmpty, isTrue);
    });
  });

  group('screens recover when a save fails', () {
    testWidgets('the PIN pad unlocks again if checking the PIN fails', (tester) async {
      var calls = 0;
      await tester.pumpWidget(MaterialApp(
        home: LoginScreen(
          storeName: 'Test Mart',
          onPin: (pin) async {
            calls++;
            if (calls == 1) throw StateError('database is locked');
            return 'Wrong PIN';
          },
        ),
      ));
      for (final d in '1111'.split('')) {
        await tester.tap(find.byKey(Key('pin-$d')));
      }
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not check the PIN'), findsOneWidget);
      for (final d in '2222'.split('')) {
        await tester.tap(find.byKey(Key('pin-$d')));
      }
      await tester.pumpAndSettle();
      expect(calls, 2, reason: 'the keypad took the second PIN');
      expect(find.text('Wrong PIN'), findsOneWidget);
    });

    Future<RegisterServices> pump(WidgetTester tester,
        {ParkedSaleRepository? parked, MemoryProductRepository? products, MemberRepository? members}) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final s = MemorySaleRepository();
      final services = RegisterServices(
        products: products ?? MemoryProductRepository(demoCatalogue),
        sales: s,
        checkout: Checkout(registerId: 'test', clock: () => noon),
        hardware: HardwareKit(),
        shifts: MemoryShiftRepository(s),
        members: members ?? MemoryMemberRepository(),
        parked: parked,
        clock: () => noon,
      );
      await tester.pumpWidget(MaterialApp(home: RegisterScreen(services: services)));
      await tester.pumpAndSettle();
      return services;
    }

    Future<void> tap(WidgetTester tester, String key) async {
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
    }

    testWidgets('a sale that could not be parked stays on screen', (tester) async {
      final parked = FlakyParked()..broken = true;
      await pump(tester, parked: parked);
      await tap(tester, 'product-p-milk-2l');
      await tap(tester, 'basket-park');
      await tap(tester, 'park-confirm');
      expect(find.textContaining('Could not park this sale'), findsOneWidget);
      expect(find.byKey(const Key('line-p-milk-2l')), findsOneWidget);
      expect(await parked.all(), isEmpty);
    });

    testWidgets('a parked sale that could not be brought back stays parked', (tester) async {
      final products = FlakyProducts(demoCatalogue);
      final svc = await pump(tester, products: products);
      await tap(tester, 'product-p-milk-2l');
      await tap(tester, 'basket-park');
      await tap(tester, 'park-confirm');
      final id = (await svc.parked.all()).single.id;
      products.broken = true;
      await tap(tester, 'basket-recall');
      await tap(tester, 'parked-$id');
      expect(find.textContaining('Could not bring back the parked sale'), findsOneWidget);
      expect((await svc.parked.all()).single.lines.single.productId, 'p-milk-2l', reason: 'the items are not lost');
      // Once the till recovers, recall works.
      products.broken = false;
      await tester.pump(const Duration(seconds: 7));
      await tap(tester, 'basket-recall');
      await tap(tester, 'parked-$id');
      expect(find.byKey(const Key('line-p-milk-2l')), findsOneWidget);
    });

    testWidgets('a double tap on Save signs up one member, not two', (tester) async {
      final members = SlowMembers();
      await pump(tester, members: members);
      await tap(tester, 'basket-member');
      await tester.enterText(find.byKey(const Key('member-search')), '0499 000 222');
      await tester.pump();
      await tap(tester, 'member-signup');
      await tester.enterText(find.byKey(const Key('member-name')), 'Robin Tan');
      await tester.tap(find.byKey(const Key('member-save')));
      await tester.tap(find.byKey(const Key('member-save')), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(members.saves, 1);
      expect(find.text('Robin Tan'), findsOneWidget);
    });
  });
}
