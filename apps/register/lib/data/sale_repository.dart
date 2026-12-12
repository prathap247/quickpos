import '../domain/sale.dart';

/// Where finished sales are kept on the register.
abstract class SaleRepository {
  /// Saves the sale, its lines and payments, and queues it for the API,
  /// all or nothing.
  Future<void> save(CompletedSale sale);

  /// Next receipt number for this register.
  Future<int> nextNumber();

  /// Most recent sales first.
  Future<List<SaleSummary>> recent({int limit = 50});

  /// Sales saved but not yet sent to the API.
  Future<int> pendingSyncCount();
}

class SaleSummary {
  const SaleSummary(this.id, this.number, this.createdAt, this.totalCents);
  final String id;
  final int number;
  final DateTime createdAt;
  final int totalCents;
}

/// Kept in memory: browser preview and tests.
class MemorySaleRepository implements SaleRepository {
  final sales = <CompletedSale>[];
  final outbox = <String>[];

  @override
  Future<void> save(CompletedSale sale) async {
    if (sales.any((s) => s.id == sale.id)) return;
    sales.add(sale);
    outbox.add(sale.toSyncPayload());
  }

  @override
  Future<int> nextNumber() async =>
      sales.fold(0, (m, s) => s.number > m ? s.number : m) + 1;

  @override
  Future<List<SaleSummary>> recent({int limit = 50}) async => sales.reversed
      .take(limit)
      .map((s) => SaleSummary(s.id, s.number, s.createdAt, s.totalCents))
      .toList();

  @override
  Future<int> pendingSyncCount() async => outbox.length;
}
