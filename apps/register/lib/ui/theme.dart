import 'package:material_ui/material_ui.dart';

/// Light, high-contrast theme sized for touchscreens.
ThemeData buildTheme() {
  const seed = Color(0xFF0F766E);
  final scheme = ColorScheme.fromSeed(seedColor: seed);
  return ThemeData(
    colorScheme: scheme,
    visualDensity: VisualDensity.standard,
    materialTapTargetSize: MaterialTapTargetSize.padded,
    inputDecorationTheme: const InputDecorationTheme(
      border: OutlineInputBorder(),
      isDense: true,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(minimumSize: const Size(64, 52)),
    ),
  );
}

/// Colours for profit figures.
const lossColor = Color(0xFFB42318);
const profitColor = Color(0xFF067647);
const lowStockColor = Color(0xFFB54708);
