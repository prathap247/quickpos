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
import 'hardware/network_printer.dart';
import 'services.dart';
import 'sync/sync_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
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
  final terminal = SwitchableTerminal(
      CardMachineMode.values.where((m) => m.name == cardMode).firstOrNull ?? CardMachineMode.standalone);
  runApp(QuickPosApp(
    services: RegisterServices(
      products: products,
      sales: SqliteSaleRepository(db),
      checkout: Checkout(registerId: registerId),
      hardware: HardwareKit(printer: printer, drawer: printer, terminal: terminal),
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
    ),
  ));
}
