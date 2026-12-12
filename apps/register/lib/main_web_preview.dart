import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'data/demo_catalogue.dart';
import 'data/memory_product_repository.dart';
import 'hardware/hardware.dart';

/// Browser preview for reviewing the UI. Uses an in-memory demo catalogue
/// because SQLite is not wired up for web. Not a supported target.
/// Build: flutter build web -t lib/main_web_preview.dart
void main() {
  runApp(QuickPosApp(
    products: MemoryProductRepository(demoCatalogue),
    hardware: HardwareKit(),
  ));
}
