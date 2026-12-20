import 'dart:convert';

/// Notes and coins counted in a drawer: denomination in cents -> how many.
class CashCount {
  const CashCount([this.counts = const {}]);
  final Map<int, int> counts;

  int get totalCents => counts.entries.fold(0, (s, e) => s + e.key * e.value);
  int of(int denom) => counts[denom] ?? 0;

  CashCount set(int denom, int qty) => CashCount({...counts, denom: qty < 0 ? 0 : qty});

  String toJson() => jsonEncode({for (final e in counts.entries) if (e.value > 0) '${e.key}': e.value});

  static CashCount fromJson(String? s) {
    if (s == null || s.isEmpty) return const CashCount();
    // Entries that are not a coin or note with a whole count are skipped.
    final m = jsonDecode(s);
    if (m is! Map) return const CashCount();
    return CashCount({
      for (final e in m.entries)
        if (int.tryParse('${e.key}') != null && e.value is int && (e.value as int) >= 0)
          int.parse('${e.key}'): e.value as int,
    });
  }
}

/// One person's time on one register, from clock-in to clock-out, with the
/// cash in the drawer at both ends. Expected cash is the opening float plus
/// cash taken; the difference from what is counted is the variance.
class Shift {
  const Shift({
    required this.id,
    required this.staffId,
    required this.staffName,
    required this.registerId,
    required this.openedAt,
    required this.opening,
    this.closedAt,
    this.closing,
    this.expectedCents,
    this.note,
  });

  final String id;
  final String staffId;
  final String staffName;
  final String registerId;
  final DateTime openedAt;
  final CashCount opening;
  final DateTime? closedAt;
  final CashCount? closing;
  final int? expectedCents;
  final String? note;

  bool get isOpen => closedAt == null;
  int get floatCents => opening.totalCents;
  int? get countedCents => closing?.totalCents;
  int? get varianceCents =>
      countedCents == null || expectedCents == null ? null : countedCents! - expectedCents!;

  Shift close({required DateTime at, required CashCount counted, required int expectedCents, String? note}) => Shift(
        id: id,
        staffId: staffId,
        staffName: staffName,
        registerId: registerId,
        openedAt: openedAt,
        opening: opening,
        closedAt: at,
        closing: counted,
        expectedCents: expectedCents,
        note: note,
      );

  /// Shape for the API outbox (endpoint arrives with sync, M5).
  Map<String, Object?> toSyncJson() => {
        'id': id,
        'staffId': staffId,
        'staffName': staffName,
        'registerId': registerId,
        'openedAt': openedAt.toUtc().toIso8601String(),
        'closedAt': closedAt?.toUtc().toIso8601String(),
        'floatCents': floatCents,
        'countedCashCents': countedCents,
        'expectedCashCents': expectedCents,
        'note': note,
      };
}

/// What happened during a shift, for the close-out screen and report.
class ShiftTotals {
  const ShiftTotals({
    required this.saleCount,
    required this.salesCents,
    required this.cashCents,
    this.byTender = const {},
    this.manualCardCount = 0,
    this.refundCount = 0,
    this.refundCents = 0,
  });
  final int saleCount;
  final int salesCents;

  /// Cash kept in the drawer from sales (rounded amounts, change already given).
  final int cashCents;

  /// Amount taken per tender name (cash, card, transfer, ubereats, doordash).
  final Map<String, int> byTender;

  /// Card payments the cashier confirmed by hand after the terminal dropped.
  final int manualCardCount;

  /// Refunds given during the shift (count, and value as a positive amount).
  /// [salesCents] counts completed sales only; payments are net of refunds.
  final int refundCount;
  final int refundCents;
}
