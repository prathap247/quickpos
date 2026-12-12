import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'data/database.dart';
import 'data/demo_catalogue.dart';
import 'data/sqlite_product_repository.dart';
import 'hardware/hardware.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final db = await LocalDb.open();
  final products = SqliteProductRepository(db);
  // Until CSV import and API sync land, seed a demo catalogue on first run.
  if (await products.count() == 0) await products.upsertAll(demoCatalogue);
  runApp(QuickPosApp(products: products, hardware: HardwareKit()));
}
