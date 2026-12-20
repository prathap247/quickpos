import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quickpos_register/core/cash.dart';
import 'package:quickpos_register/data/database.dart';
import 'package:quickpos_register/data/sqlite_sale_repository.dart';
import 'package:quickpos_register/domain/basket.dart';
import 'package:quickpos_register/domain/checkout.dart';
import 'package:quickpos_register/domain/product.dart';
import 'package:quickpos_register/domain/store.dart';
import 'package:quickpos_register/receipt/receipt_builder.dart';

const cola = Product(id: 'cola', name: 'Cola 1.25L', priceCents: 352, costCents: 160);
const milk = Product(id: 'milk', name: 'Milk 2L', priceCents: 350, costCents: 260, gstFree: true);

Checkout checkout() {
  var n = 0;
  return Checkout(
    registerId: 'reg-1',
    newId: () => 'id-${++n}',
    clock: () => DateTime(2026, 12, 12, 9, 30),
  );
}

void main() {
  test('cash due rounds to 5c and keeps the rounding', () {
    final d = CashDue(702);
    expect(d.dueCents, 700);
    expect(d.roundingCents, -2);
    expect(d.changeFor(1000), 300);
    expect(d.changeFor(695), isNull);
  });

  test('quick tenders are the next round notes', () {
    expect(quickTenders(700), [1000, 2000, 5000, 10000]);
    expect(quickTenders(1000), [1500, 2000, 5000, 10000]);
  });

  test('cash sale snapshots lines and pays the rounded amount', () {
    final b = Basket()..add(cola)..add(milk)..add(cola);
    final s = checkout().cashSale(b, tenderedCents: 2000, number: 7);
    expect(s.totalCents, 1054);
    expect(s.roundingCents, 1);
    expect(s.paidCents, 1055);
    expect(s.changeCents, 945);
    expect(s.gstCents, 64);
    expect(s.lines.first.quantity, 2);
    final json = s.toSyncJson();
    expect(json['registerId'], 'reg-1');
    expect(json['createdAt'], startsWith('2026-12-12T09:30:00.000'));
    expect((json['payments'] as List).single, containsPair('amountCents', 1055));
  });

  test('not enough cash is refused', () {
    final b = Basket()..add(cola);
    expect(() => checkout().cashSale(b, tenderedCents: 300, number: 1), throwsArgumentError);
  });

  test('receipt is a tax invoice with GST and GST-free marks', () {
    final b = Basket()..add(cola)..add(milk)..add(cola);
    final s = checkout().cashSale(b, tenderedCents: 2000, number: 7);
    final text = const ReceiptBuilder(demoStore).build(s).lines.join('\n');
    expect(text, contains('TAX INVOICE'));
    expect(text, contains('ABN 51 824 753 556'));
    expect(text, contains('Bill 01-000007'));
    expect(text, contains('Milk 2L *'));
    expect(text, contains(RegExp(r'^  2 Cola 1.25L +\$3.52 +\$7.04$', multiLine: true)));
    expect(text, contains('QTY ITEM'));
    expect(text, matches(RegExp(r'GST included +\$0\.64')));
    expect(text, matches(RegExp(r'Change +\$9\.45')));
    expect(text, contains('* GST-free item'));
    for (final line in text.split('\n')) {
      expect(line.length, lessThanOrEqualTo(42), reason: line);
    }
  });

  test('SQLite saves sale, lines, payment and outbox once', () async {
    final db = await LocalDb.openInMemory();
    final repo = SqliteSaleRepository(db);
    expect(await repo.nextNumber(), 1);
    final b = Basket()..add(cola)..add(milk);
    final s = checkout().cashSale(b, tenderedCents: 1000, number: await repo.nextNumber());
    await repo.save(s);
    await repo.save(s); // retry is harmless
    expect(await repo.nextNumber(), 2);
    expect(await repo.pendingSyncCount(), 1);
    expect((await db.query('sale_lines')).length, 2);
    final pay = (await db.query('payments')).single;
    expect(pay['tendered_cents'], 1000);
    expect(pay['change_cents'], 300);
    expect((await repo.recent()).single.totalCents, 702);
  });

  test('register id is made once and kept', () async {
    final db = await LocalDb.openInMemory();
    var n = 0;
    final a = await SqliteSaleRepository.registerId(db, () => 'r${++n}');
    final b = await SqliteSaleRepository.registerId(db, () => 'r${++n}');
    expect(a, b);
  });

  test('sync payload matches the shared example the API test posts', () {
    final b = Basket(clock: () => DateTime(2026, 12, 12, 9, 29, 15))..add(cola)..add(milk)..add(cola);
    final json = checkout().cashSale(b, tenderedCents: 2000, number: 7, staffId: 'st-1', staffName: 'Sam').toSyncJson();
    expect(json['startedAt'], isNotNull);
    // Machine time zone varies.
    json['createdAt'] = '2026-12-12T09:30:00.000+11:00';
    json['startedAt'] = '2026-12-12T09:29:15.000+11:00';
    // Random for every bill.
    expect(json['receiptKey'], matches(RegExp(r'^[a-z2-9]{16}$')));
    json['receiptKey'] = 'k7m2p9q4r8s3t6v5';
    final example = jsonDecode(
        File('../../packages/core-spec/sync-sale.example.json').readAsStringSync());
    expect(jsonDecode(jsonEncode(json)), example);
  });

  test('a bill remembers who served it and when its first item was scanned', () {
    var t = DateTime(2026, 12, 12, 9, 0);
    final b = Basket(clock: () => t);
    expect(b.startedAt, isNull);
    b.add(cola);
    t = t.add(const Duration(seconds: 20));
    b.add(milk);
    expect(b.startedAt, DateTime(2026, 12, 12, 9, 0), reason: 'the first scan starts the clock');
    b.remove(b.lines.first.lineId);
    b.remove(b.lines.first.lineId);
    expect(b.startedAt, isNull, reason: 'an emptied basket starts again');
    b.add(cola);
    expect(b.startedAt, t);
    final sale = Checkout(registerId: 'r', clock: () => t.add(const Duration(seconds: 45)))
        .cashSale(b, tenderedCents: 500, number: 1, staffId: 'st-2', staffName: 'Ann');
    expect(sale.createdAt.difference(sale.startedAt!), const Duration(seconds: 45));
    expect(sale.toSyncJson()['staffName'], 'Ann');
    b.clear();
    expect(b.startedAt, isNull);
    final lines = [BasketLine.fromProduct('x', cola)];
    t = t.add(const Duration(minutes: 30));
    b.restore(lines);
    expect(b.startedAt, t, reason: 'a recalled bill counts from when it came back');
  });
}
