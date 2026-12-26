/// Why stock changed. Sales and refunds are recorded with the sale; the
/// rest are made on the Stock screen.
enum StockReason {
  sale('Sale'),
  refund('Refund'),
  receive('Delivery'),
  adjust('Adjustment'),
  stocktake('Stocktake');

  const StockReason(this.label);
  final String label;

  /// Made on the Stock screen and sent to the API as stock moves. Sales and
  /// refunds reach the API inside the sale instead.
  bool get manual => this == receive || this == adjust || this == stocktake;
}

/// Ready-made notes for an adjustment, so reports group them.
const adjustNotes = ['Damaged', 'Expired', 'Stolen', 'Found', 'Other'];

/// The most one stock move can change (units, or grams for weighed items):
/// the server refuses more, so the till never queues a move it would park.
const maxStockMove = 10000000;

class StockMove {
  const StockMove({
    required this.id,
    required this.productId,
    required this.quantity,
    required this.reason,
    required this.createdAt,
    this.refId,
    this.note,
    this.staffName,
    this.unitCostCents,
    this.expiresOn,
  }) : assert(quantity != 0);

  final String id;
  final String productId;

  /// Positive adds stock, negative takes it away.
  final int quantity;
  final StockReason reason;
  final DateTime createdAt;

  /// The sale a sale or refund move came from.
  final String? refId;
  final String? note;
  final String? staffName;

  /// Cost per unit on the delivery, when known.
  final int? unitCostCents;

  /// Best-before date of a delivery (YYYY-MM-DD). Sent to the server, which
  /// keeps each dated delivery as a batch; not kept on the till.
  final String? expiresOn;

  /// Shape of POST /v1/sync/stock (apps/api/src/routes/stock.ts).
  Map<String, Object?> toSyncJson() => {
        'id': id,
        'productId': productId,
        'quantity': quantity,
        'reason': reason.name,
        'note': note,
        'staffName': staffName,
        'unitCostCents': unitCostCents,
        if (expiresOn != null) 'expiresOn': expiresOn,
        'createdAt': createdAt.toUtc().toIso8601String(),
      };
}

/// A move with its product name, for the Stock screen's history.
class StockMoveView {
  const StockMoveView(this.move, this.productName);
  final StockMove move;
  final String productName;
}
