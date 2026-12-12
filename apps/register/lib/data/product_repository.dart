import '../domain/product.dart';

/// Where the register reads its catalogue from. The UI depends on this
/// interface only, so tests and future sync code can swap the source.
abstract class ProductRepository {
  Future<Product?> findByBarcode(String code);
  Future<List<Product>> search(String query, {int limit = 60});
  Future<void> upsertAll(Iterable<Product> products);
  Future<int> count();
}

