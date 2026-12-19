import '../domain/product.dart';

/// Where the register reads its catalogue from. The UI depends on this
/// interface only, so tests and future sync code can swap the source.
abstract class ProductRepository {
  Future<Product?> findByBarcode(String code);

  /// An active product by id.
  Future<Product?> byId(String id);
  Future<List<Product>> search(String query, {int limit = 60});
  /// Saves products made or changed on this register. With [queueSync]
  /// they are also queued to send to the API.
  Future<void> upsertAll(Iterable<Product> products, {bool queueSync = true});
  Future<int> count();

  /// Applies changes pulled from the API (the server wins). Products in
  /// [inactiveIds] are hidden from sale. Nothing is queued to send back.
  Future<void> applyFromServer(Iterable<Product> active, Iterable<String> inactiveIds);
}

