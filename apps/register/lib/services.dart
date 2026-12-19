import 'package:uuid/uuid.dart';

import 'data/member_repository.dart';
import 'data/parked_sale_repository.dart';
import 'data/product_repository.dart';
import 'data/sale_repository.dart';
import 'data/settings_repository.dart';
import 'data/settlement_repository.dart';
import 'data/staff_repository.dart';
import 'data/stock_repository.dart';
import 'domain/checkout.dart';
import 'domain/store.dart';
import 'hardware/hardware.dart';
import 'hardware/network_printer.dart';
import 'receipt/receipt_builder.dart';
import 'sync/sync_service.dart';

/// Everything the register screens need, built once at start-up.
/// Tests and the browser preview build it with in-memory parts.
class RegisterServices {
  RegisterServices({
    required this.products,
    required this.sales,
    required this.checkout,
    required this.hardware,
    this.staff,
    this.shifts,
    this.store = demoStore,
    this.demoHints = false,
    this.sync,
    this.stock,
    MemberRepository? members,
    OfferRepository? offers,
    ParkedSaleRepository? parked,
    SettingsRepository? settings,
    SettlementRepository? settlements,
    String Function()? newId,
    DateTime Function()? clock,
  })  : newId = newId ?? const Uuid().v7,
        clock = clock ?? DateTime.now,
        members = members ?? MemoryMemberRepository(),
        offers = offers ?? MemoryOfferRepository(),
        parked = parked ?? MemoryParkedSaleRepository(),
        settings = settings ?? MemorySettingsRepository(),
        settlements = settlements ?? MemorySettlementRepository();

  final ProductRepository products;
  final SaleRepository sales;
  final Checkout checkout;
  final HardwareKit hardware;

  /// Staff PIN login and shifts. Without them the app opens straight on
  /// the register (some widget tests do this).
  final StaffRepository? staff;
  final ShiftRepository? shifts;

  /// Store details for receipts; changed on the store details screen.
  StoreInfo store;

  /// Shows the demo PINs on the login screen (browser preview only).
  final bool demoHints;

  /// Sends sales, shifts and products to the API and pulls product changes.
  /// Null in the browser preview and most tests.
  final SyncService? sync;

  /// Stock on hand, deliveries, adjustments and counts. Null hides stock.
  final StockRepository? stock;
  final MemberRepository members;
  final OfferRepository offers;
  final ParkedSaleRepository parked;
  final SettingsRepository settings;
  final SettlementRepository settlements;
  final String Function() newId;
  final DateTime Function() clock;

  String get registerId => checkout.registerId;

  /// The network printer, when this till drives one (not in the preview).
  NetworkPrinter? get networkPrinter => switch (hardware.printer) { NetworkPrinter p => p, _ => null };

  /// Receipts laid out for this till's paper width.
  ReceiptBuilder get receipts => ReceiptBuilder(store, width: networkPrinter?.settings.columns ?? 42);
}

/// Minutes of no taps or keys before the till locks; 0 is off. Default 5.
Future<int> autoLockMinutes(RegisterServices s) async =>
    int.tryParse(await s.settings.get('auto_lock_minutes') ?? '') ?? 5;
