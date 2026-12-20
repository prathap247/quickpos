import '../domain/sale.dart';
import '../domain/shift.dart';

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

  /// Takings between two times (end-of-day settlement).
  Future<ShiftTotals> totalsBetween(DateTime from, DateTime to);

  /// A sale of an 18+ item refused at the till, kept for the liquor
  /// licence's refusal records and sent to the server.
  Future<void> logRefusal(AgeRefusal r);

  /// Every bill and refund made between two times, newest first.
  Future<List<CompletedSale>> between(DateTime from, DateTime to);

  /// The drawer opened with no sale: kept and sent to the server.
  Future<void> logDrawerOpen(DrawerOpen d);

  /// Quick keys: the products on the most sales since [since], made within
  /// an hour either side of [hour] (local time), best first.
  Future<List<String>> topProductIds({required DateTime since, required int hour, int limit = 12});
}

/// Ranks product ids by how many sales they were on.
List<String> rankTop(Iterable<CompletedSale> sales, {required DateTime since, required int hour, int limit = 12}) {
  final counts = <String, int>{};
  for (final s in sales) {
    if (s.isRefund || s.createdAt.isBefore(since)) continue;
    if ((s.createdAt.toLocal().hour - hour).abs() > 1) continue;
    for (final id in {for (final l in s.lines) l.productId}) {
      counts[id] = (counts[id] ?? 0) + 1;
    }
  }
  final ids = counts.keys.toList()..sort((a, b) => counts[b]!.compareTo(counts[a]!));
  return ids.take(limit).toList();
}

/// Adds up sales and refunds by tender.
ShiftTotals totalsOf(Iterable<CompletedSale> all) {
  final mine = all.where((s) => !s.isRefund);
  final refunds = all.where((s) => s.isRefund);
  final pays = all.expand((s) => s.payments);
  final byTender = <String, int>{};
  for (final p in pays) {
    byTender[p.tender.name] = (byTender[p.tender.name] ?? 0) + p.amountCents;
  }
  return ShiftTotals(
    saleCount: mine.length,
    salesCents: mine.fold(0, (t, s) => t + s.totalCents),
    cashCents: pays.where((p) => p.inDrawer).fold(0, (t, p) => t + p.amountCents),
    byTender: byTender,
    manualCardCount: pays.where((p) => p.confirmedManually).length,
    refundCount: refunds.length,
    refundCents: refunds.fold(0, (t, s) => t - s.totalCents),
  );
}

/// An 18+ item the cashier refused to sell.
class AgeRefusal {
  const AgeRefusal({required this.id, required this.registerId, required this.item, required this.at, this.staffName});
  final String id;
  final String registerId;
  final String item;
  final DateTime at;
  final String? staffName;

  Map<String, Object?> toSyncJson() => {
        'id': id,
        'registerId': registerId,
        'item': item,
        'staffName': staffName,
        'createdAt': at.toUtc().toIso8601String(),
      };
}

/// The cash drawer opened without a sale, and why.
class DrawerOpen {
  const DrawerOpen({required this.id, required this.registerId, required this.reason, required this.at, this.staffName});
  final String id;
  final String registerId;
  final String reason;
  final DateTime at;
  final String? staffName;

  Map<String, Object?> toSyncJson() => {
        'id': id,
        'registerId': registerId,
        'reason': reason,
        'staffName': staffName,
        'createdAt': at.toUtc().toIso8601String(),
      };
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
  final refusals = <AgeRefusal>[];

  final drawerOpens = <DrawerOpen>[];

  @override
  Future<void> logRefusal(AgeRefusal r) async => refusals.add(r);

  @override
  Future<void> logDrawerOpen(DrawerOpen d) async => drawerOpens.add(d);

  @override
  Future<List<CompletedSale>> between(DateTime from, DateTime to) async => sales.reversed
      .where((s) => !s.createdAt.isBefore(from) && s.createdAt.isBefore(to))
      .toList();

  @override
  Future<void> save(CompletedSale sale) async {
    if (sales.any((s) => s.id == sale.id)) return;
    sales.add(sale);
    outbox.add(sale.toSyncPayload());
  }

  @override
  Future<List<String>> topProductIds({required DateTime since, required int hour, int limit = 12}) async =>
      rankTop(sales, since: since, hour: hour, limit: limit);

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

  @override
  Future<ShiftTotals> totalsBetween(DateTime from, DateTime to) async =>
      totalsOf(sales.where((s) => !s.createdAt.isBefore(from) && s.createdAt.isBefore(to)));
}
