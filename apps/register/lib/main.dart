import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import 'app.dart';
import 'data/database.dart';
import 'data/demo_catalogue.dart';
import 'data/sqlite_product_repository.dart';
import 'data/sqlite_sale_repository.dart';
import 'data/staff_repository.dart';
import 'domain/checkout.dart';
import 'domain/staff.dart';
import 'hardware/hardware.dart';
import 'services.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final db = await LocalDb.open();
  final products = SqliteProductRepository(db);
  // Until CSV import and API sync land, seed a demo catalogue on first run.
  if (await products.count() == 0) await products.upsertAll(demoCatalogue);
  final staff = SqliteStaffRepository(db);
  if ((await staff.all()).isEmpty) await staff.save(firstOwner());
  final registerId = await SqliteSaleRepository.registerId(db, const Uuid().v7);
  runApp(QuickPosApp(
    services: RegisterServices(
      products: products,
      sales: SqliteSaleRepository(db),
      checkout: Checkout(registerId: registerId),
      hardware: HardwareKit(),
      staff: staff,
      shifts: SqliteShiftRepository(db),
    ),
  ));
}
