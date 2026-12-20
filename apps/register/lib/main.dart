import 'dart:developer' as dev;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import 'app.dart';
import 'data/database.dart';
import 'data/demo_catalogue.dart';
import 'data/member_repository.dart';
import 'data/parked_sale_repository.dart';
import 'data/settings_repository.dart';
import 'data/settlement_repository.dart';
import 'data/sqlite_product_repository.dart';
import 'data/sqlite_sale_repository.dart';
import 'data/staff_repository.dart';
import 'data/stock_repository.dart';
import 'domain/checkout.dart';
import 'domain/staff.dart';
import 'domain/store.dart';
import 'hardware/hardware.dart';
import 'hardware/display_server_io.dart';
import 'hardware/network_printer.dart';
import 'hardware/tyro_webview.dart';
import 'services.dart';
import 'sync/sync_service.dart';
import 'ui/problems.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  catchStrayErrors();
  try {
    await _start();
  } catch (e, st) {
    dev.log('startup failed', error: e, stackTrace: st, name: 'quickpos');
    runApp(StartupProblemApp(error: e, retry: main));
  }
}

/// Errors no screen caught: log them and tell the cashier instead of
/// crashing or freezing. Saved bills are on disk, so nothing is lost.
void catchStrayErrors() {
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    if (details.silent) return;
    tellCashier('Something went wrong on this screen. Go back and try again. Saved bills are safe.');
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    dev.log('uncaught', error: error, stackTrace: stack, name: 'quickpos');
    tellCashier('Something went wrong ($error). Saved bills are safe; try that again.');
    return true;
  };
  if (kReleaseMode) {
    // A broken widget shows a calm note, not a red or grey box.
    ErrorWidget.builder = (details) => const Material(
          child: Center(child: Padding(padding: EdgeInsets.all(16), child: Text('This part could not be shown. Go back and try again.'))),
        );
  }
}

Future<void> _start() async {
  final db = await LocalDb.open();
  final products = SqliteProductRepository(db);
  // Until CSV import and API sync land, seed a demo catalogue on first run.
  if (await products.count() == 0) await products.upsertAll(demoCatalogue, queueSync: false);
  final staff = SqliteStaffRepository(db);
  if ((await staff.all()).isEmpty) await staff.save(firstOwner());
  final members = SqliteMemberRepository(db);
  final offers = SqliteOfferRepository(db);
  final sync = SyncService(db: db, products: products, members: members, offers: offers)..start();
  final registerId = await SqliteSaleRepository.registerId(db, const Uuid().v7);
  final settings = SqliteSettingsRepository(db);
  final printer = NetworkPrinter(await settings.printer());
  final cardMode = await settings.get('card_machine');
  final linkly = LinklyCloudTerminal(LinklySettings.fromJson(await settings.get(linklySetting)));
  final tyroBridge = WebViewTyroBridge();
  final tyro = TyroTerminal(TyroSettings.fromJson(await settings.get(tyroSetting)), tyroBridge);
  final terminal = SwitchableTerminal(
      CardMachineMode.values.where((m) => m.name == cardMode).firstOrNull ?? CardMachineMode.standalone,
      linkly: linkly,
      tyro: tyro);
  final display = await settings.get(customerDisplaySetting) == 'on' ? await startLocalDisplay() : null;
  final services = RegisterServices(
      products: products,
      sales: SqliteSaleRepository(db),
      checkout: Checkout(registerId: registerId)..lane = int.tryParse(await settings.get(laneSetting) ?? '') ?? 1,
      hardware: HardwareKit(printer: printer, drawer: printer, terminal: terminal, display: display),
      staff: staff,
      shifts: SqliteShiftRepository(db),
      sync: sync,
      stock: SqliteStockRepository(db),
      members: members,
      offers: offers,
      parked: SqliteParkedSaleRepository(db),
      settings: settings,
      settlements: SqliteSettlementRepository(db),
      store: await settings.store() ?? demoStore,
    );
  // Store details changed on the owner site reach this till's receipts.
  sync.onStoreDetails = (store) => services.store = store;
  runApp(QuickPosApp(services: services, tyroBridge: tyroBridge));
}
