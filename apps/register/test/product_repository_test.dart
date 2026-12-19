import 'package:flutter_test/flutter_test.dart';
import 'package:quickpos_register/domain/product.dart';
import 'package:quickpos_register/data/database.dart';
import 'package:quickpos_register/data/demo_catalogue.dart';
import 'package:quickpos_register/data/sqlite_product_repository.dart';

void main() {
  late SqliteProductRepository repo;

  setUp(() async {
    repo = SqliteProductRepository(await LocalDb.openInMemory());
    await repo.upsertAll(demoCatalogue);
  });

  test('finds a product by barcode', () async {
    final p = await repo.findByBarcode('9300633603000');
    expect(p?.name, 'Full Cream Milk 2L');
    expect(p?.gstFree, isTrue);
    expect(await repo.findByBarcode('0000'), isNull);
  });

  test('search matches every word, in any order, ignoring case', () async {
    final r = await repo.search('milk choc');
    expect(r.map((p) => p.id), ['p-choc-200']);
    expect((await repo.search('MILK')).length, 2);
  });

  test('search by barcode prefix', () async {
    final r = await repo.search('93008300');
    expect(r.single.id, 'p-beer-6pk');
  });

  test('LIKE wildcards in input are treated as text', () async {
    expect(await repo.search('%'), isEmpty);
  });

  test('keeps the low stock alert level and sends it to the API', () async {
    final p = (await repo.findByBarcode('9300675024235'))!;
    await repo.upsertAll([p.copyWith(reorderAt: () => 12)]);
    final back = (await repo.findByBarcode('9300675024235'))!;
    expect(back.reorderAt, 12);
    expect(back.toSyncJson()['reorderAt'], 12);
    expect(back.copyWith(priceCents: 1).reorderAt, 12, reason: 'other edits keep it');
    expect(back.copyWith(reorderAt: () => null).reorderAt, isNull);
    expect(Product.fromApi({...back.toSyncJson(), 'reorderAt': 7}).reorderAt, 7);
  });

  test('upsert updates price and barcodes', () async {
    final milk = demoCatalogue.first;
    await repo.upsertAll([milk.copyWith(priceCents: 399, barcodes: ['111122'])]);
    expect(await repo.findByBarcode('9300633603000'), isNull);
    expect((await repo.findByBarcode('111122'))?.priceCents, 399);
    expect(await repo.count(), demoCatalogue.length);
  });
}
