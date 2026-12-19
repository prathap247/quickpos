import 'shift.dart';

/// End of the trading day for this till: what the system says was taken,
/// against the drawer count and the card machine's settlement slip.
/// Uber Eats and DoorDash are listed apart because the platforms pay the
/// shop's bank directly; they are not in the drawer or on the card machine.
class Settlement {
  const Settlement({
    required this.id,
    required this.registerId,
    required this.tradingDay,
    required this.from,
    required this.to,
    required this.totals,
    required this.floatCents,
    required this.counted,
    required this.createdAt,
    this.cardTerminalCents,
    this.staffName,
    this.note,
  });

  final String id;
  final String registerId;

  /// The day, as yyyy-mm-dd in the shop's time.
  final String tradingDay;
  final DateTime from;
  final DateTime to;
  final ShiftTotals totals;

  /// Opening floats of the shifts that started on the day.
  final int floatCents;

  /// Notes and coins counted in the drawer at close.
  final CashCount counted;

  /// Total on the card machine's settlement (or end-of-day) slip.
  final int? cardTerminalCents;
  final String? staffName;
  final String? note;
  final DateTime createdAt;

  int tender(String name) => totals.byTender[name] ?? 0;
  int get cashTakenCents => tender('cash');
  int get expectedCashCents => floatCents + cashTakenCents;
  int get cashVarianceCents => counted.totalCents - expectedCashCents;
  int get cardSystemCents => tender('card');
  int? get cardVarianceCents => cardTerminalCents == null ? null : cardTerminalCents! - cardSystemCents;
  int get deliveryCents => tender('ubereats') + tender('doordash');

  static String dayKey(DateTime t) {
    final l = t.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${l.year}-${two(l.month)}-${two(l.day)}';
  }

  /// Shape of POST /v1/sync/settlements.
  Map<String, Object?> toSyncJson() => {
        'id': id,
        'registerId': registerId,
        'tradingDay': tradingDay,
        'from': from.toUtc().toIso8601String(),
        'to': to.toUtc().toIso8601String(),
        'saleCount': totals.saleCount,
        'salesCents': totals.salesCents,
        'refundCents': totals.refundCents,
        'byTender': totals.byTender,
        'floatCents': floatCents,
        'expectedCashCents': expectedCashCents,
        'countedCashCents': counted.totalCents,
        'cardSystemCents': cardSystemCents,
        'cardTerminalCents': cardTerminalCents,
        'manualCardCount': totals.manualCardCount,
        'staffName': staffName,
        'note': note,
        'createdAt': createdAt.toUtc().toIso8601String(),
      };
}
