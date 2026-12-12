import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'data/demo_catalogue.dart';
import 'data/memory_product_repository.dart';
import 'data/sale_repository.dart';
import 'domain/checkout.dart';
import 'hardware/hardware.dart';
import 'services.dart';

/// Browser preview for reviewing the UI. Uses in-memory products and sales
/// because SQLite is not wired up for web. Not a supported target.
/// Build: flutter build web -t lib/main_web_preview.dart
void main() {
  runApp(QuickPosApp(
    services: RegisterServices(
      products: MemoryProductRepository(demoCatalogue),
      sales: MemorySaleRepository(),
      checkout: Checkout(registerId: 'web-preview'),
      hardware: HardwareKit(),
    ),
  ));
}
