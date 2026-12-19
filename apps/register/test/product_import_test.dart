import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quickpos_register/domain/product.dart';
import 'package:quickpos_register/data/demo_catalogue.dart';
import 'package:quickpos_register/data/memory_product_repository.dart';
import 'package:quickpos_register/import/product_import.dart';

Uint8List bytes(String s) => Uint8List.fromList(utf8.encode(s));

ProductImporter importer(MemoryProductRepository repo) {
  var n = 0;
  return ProductImporter(repo, newId: () => 'new-${++n}');
}

void main() {
  test('detects columns from common supplier headers', () {
    final m = ColumnMapping.detect(
        ['APN', 'Description', 'Dept', 'Unit Cost', 'RRP', 'Member Price', 'GST']);
    expect(m[ImportField.barcode], 0);
    expect(m[ImportField.name], 1);
    expect(m[ImportField.category], 2);
    expect(m[ImportField.cost], 3);
    expect(m[ImportField.price], 4);
    expect(m[ImportField.memberPrice], 5);
    expect(m[ImportField.gst], 6);
  });

  test('"Sell price" is the price and "Cost price" is the cost', () {
    final m = ColumnMapping.detect(['Name', 'Cost price', 'Sell price']);
    expect(m[ImportField.cost], 1);
    expect(m[ImportField.price], 2);
  });

  test('reads CSV with semicolons, BOM and Latin-1', () {
    final t = readTable('a.csv', Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode('Name;Price\nCafé;4.50\n')]));
    expect(t, [['Name', 'Price'], ['Café', '4.50']]);
    final l = readTable('b.csv', Uint8List.fromList(latin1.encode('Name,Price\nCrème,2\n')));
    expect(l[1][0], 'Crème');
  });

  test('reads xlsx and keeps long barcodes whole', () {
    final book = Excel.createExcel();
    final sheet = book[book.getDefaultSheet()!];
    sheet.appendRow([TextCellValue('Barcode'), TextCellValue('Name'), TextCellValue('Sell')]);
    sheet.appendRow([IntCellValue(9300633603000), TextCellValue('Milk'), DoubleCellValue(3.5)]);
    final t = readTable('p.xlsx', Uint8List.fromList(book.encode()!));
    expect(t[1], ['9300633603000', 'Milk', '3.50']);
  });

  test('old .xls gives a clear message', () {
    expect(() => readTable('x.xls', Uint8List(0)), throwsA(isA<FormatException>()));
  });

  test('the bundled sample file plans as expected', () async {
    final repo = MemoryProductRepository(demoCatalogue);
    final table = readTable('s.csv', File('assets/sample-products.csv').readAsBytesSync());
    final map = ColumnMapping.detect(table.first);
    final plan = await importer(repo).plan(table, map);

    expect(plan.rows, hasLength(12));
    final byLine = {for (final r in plan.rows) r.line: r};
    // Milk, bread and cola already exist in the demo catalogue: updated.
    expect(byLine[2]!.action, RowAction.update);
    expect(byLine[2]!.product!.id, 'p-milk-2l');
    expect(byLine[2]!.product!.gstFree, isTrue);
    expect(byLine[4]!.product!.gstFree, isFalse);
    expect(byLine[4]!.product!.memberPriceCents, 320);
    expect(byLine[5]!.action, RowAction.create);
    expect(byLine[9]!.product!.priceCents, 450);
    // No barcode: warning only.
    expect(byLine[10]!.action, RowAction.create);
    expect(byLine[10]!.warnings.single, contains('No barcode'));
    // No sell price: skipped.
    expect(byLine[11]!.action, RowAction.skip);
    expect(byLine[11]!.errors, contains('No sell price'));
    // Same barcode as line 4: skipped.
    expect(byLine[12]!.errors.single, contains('already on line 4'));
    // Coffee sells below cost: warning.
    expect(byLine[13]!.warnings, contains('Sells below cost'));

    expect(plan.skipped, 2);
    final saved = await importer(repo).apply(plan);
    expect(saved, 10);
    expect((await repo.findByBarcode('9300675024235'))!.priceCents, 350);
    expect((await repo.findByBarcode('9300830024375'))!.name, 'Pale Ale 24 x 375ml');
    expect(await repo.count(), demoCatalogue.length + 7);
  });

  test('GST-free column and decimal commas', () async {
    final repo = MemoryProductRepository();
    final table = readTable('x.csv', bytes('Name,Sell,Cost,GST free\nApples,"4,50",2,Yes\nSoap,3,1,No\n'));
    final plan = await importer(repo).plan(table, ColumnMapping.detect(table.first));
    expect(plan.rows[0].product!.gstFree, isTrue);
    expect(plan.rows[0].product!.priceCents, 450);
    expect(plan.rows[1].product!.gstFree, isFalse);
  });

  test('bad amounts are errors, missing cost is a warning', () async {
    final repo = MemoryProductRepository();
    final table = readTable('x.csv', bytes('Name,Sell,Cost\nA,abc,1\nB,2,\nC,2,x\n'));
    final plan = await importer(repo).plan(table, ColumnMapping.detect(table.first));
    expect(plan.rows[0].errors.single, contains('is not an amount'));
    expect(plan.rows[1].action, RowAction.create);
    expect(plan.rows[1].product!.costCents, 0);
    expect(plan.rows[2].action, RowAction.skip);
  });

  test('no barcode: matched by name, so the same file twice does not duplicate', () async {
    final repo = MemoryProductRepository([
      const Product(id: 'bananas', name: 'Bananas', priceCents: 399, costCents: 200, gstFree: true, soldByWeight: true, reorderAt: 5),
    ]);
    final table = readTable('x.csv', bytes('Name,Sell,Cost\nbananas ,4.29,2.10\nPears,3,1\npears,3,1\n'));
    final plan = await importer(repo).plan(table, ColumnMapping.detect(table.first));
    final b = plan.rows[0];
    expect((b.action, b.product!.id, b.product!.priceCents), (RowAction.update, 'bananas', 429));
    expect((b.product!.soldByWeight, b.product!.reorderAt), (true, 5), reason: 'an update keeps what the file has no column for');
    expect(plan.rows[1].action, RowAction.create);
    expect(plan.rows[2].errors.single, contains('already on line 3'));
  });
}
