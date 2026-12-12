import 'package:material_ui/material_ui.dart';

import 'data/product_repository.dart';
import 'hardware/hardware.dart';
import 'ui/register_screen.dart';
import 'ui/theme.dart';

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
