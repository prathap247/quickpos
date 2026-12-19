import 'package:uuid/uuid.dart';

import 'data/product_repository.dart';
import 'data/sale_repository.dart';
import 'data/staff_repository.dart';
import 'data/stock_repository.dart';
import 'domain/checkout.dart';
import 'domain/store.dart';
import 'hardware/hardware.dart';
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
    String Function()? newId,
    DateTime Function()? clock,
  })  : newId = newId ?? const Uuid().v7,
        clock = clock ?? DateTime.now;

  final ProductRepository products;
  final SaleRepository sales;
  final Checkout checkout;
  final HardwareKit hardware;

  /// Staff PIN login and shifts. Without them the app opens straight on
  /// the register (some widget tests do this).
  final StaffRepository? staff;
  final ShiftRepository? shifts;
  final StoreInfo store;

  /// Shows the demo PINs on the login screen (browser preview only).
  final bool demoHints;

  /// Sends sales, shifts and products to the API and pulls product changes.
  /// Null in the browser preview and most tests.
  final SyncService? sync;

  /// Stock on hand, deliveries, adjustments and counts. Null hides stock.
  final StockRepository? stock;
  final String Function() newId;
  final DateTime Function() clock;

  String get registerId => checkout.registerId;
}
