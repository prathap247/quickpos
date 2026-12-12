import 'package:material_ui/material_ui.dart';

import 'data/database.dart';
import 'data/demo_catalogue.dart';
import 'data/product_repository.dart';
import 'hardware/hardware.dart';
import 'ui/register_screen.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final db = await LocalDb.open();
  final products = SqliteProductRepository(db);
  // Until CSV import and API sync land, seed a demo catalogue on first run.
  if (await products.count() == 0) await products.upsertAll(demoCatalogue);
  runApp(QuickPosApp(products: products, hardware: HardwareKit()));
}

class QuickPosApp extends StatelessWidget {
  const QuickPosApp({super.key, required this.products, required this.hardware});
  final ProductRepository products;
  final HardwareKit hardware;

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'QuickPOS',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        home: RegisterScreen(products: products, hardware: hardware),
      );
}
