import '../domain/sale.dart';

/// Where finished sales are kept on the register.
abstract class SaleRepository {
  /// Saves the sale, its lines and payments, and queues it for the API,
  /// all or nothing.
  Future<void> save(CompletedSale sale);

  /// Next receipt number for this register.
  Future<int> nextNumber();

  /// Most recent sales first; [number] finds one receipt number.
  Future<List<SaleSummary>> recent({int limit = 50, int? number});

  /// The whole sale with its lines and payments.
  Future<CompletedSale?> byId(String id);

  /// Quantities already returned from [saleId], by original line id.
  Future<Map<String, int>> returnedQuantities(String saleId);

  /// Sales saved but not yet sent to the API.
  Future<int> pendingSyncCount();
}

class SaleSummary {
  const SaleSummary(this.id, this.number, this.createdAt, this.totalCents, {this.isRefund = false});
  final String id;
  final int number;
  final DateTime createdAt;
  final int totalCents;
  final bool isRefund;
}

Map<String, int> returnedFrom(Iterable<CompletedSale> refunds) {
  final out = <String, int>{};
  for (final r in refunds) {
    for (final l in r.lines) {
      final o = l.originalLineId;
      if (o != null) out[o] = (out[o] ?? 0) - l.quantity;
    }
  }
  return out;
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
  Future<List<SaleSummary>> recent({int limit = 50, int? number}) async => sales.reversed
      .where((s) => number == null || s.number == number)
      .take(limit)
      .map((s) => SaleSummary(s.id, s.number, s.createdAt, s.totalCents, isRefund: s.isRefund))
      .toList();

  @override
  Future<CompletedSale?> byId(String id) async => sales.where((s) => s.id == id).firstOrNull;

  @override
  Future<Map<String, int>> returnedQuantities(String saleId) async =>
      returnedFrom(sales.where((s) => s.originalSaleId == saleId));

  @override
  Future<int> pendingSyncCount() async => outbox.length;
}
