import 'package:material_ui/material_ui.dart';

import 'services.dart';
import 'ui/register_screen.dart';
import 'ui/shift_gate.dart';
import 'ui/theme.dart';

class QuickPosApp extends StatelessWidget {
  const QuickPosApp({super.key, required this.services});
  final RegisterServices services;

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'QuickPOS',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        home: services.staff != null && services.shifts != null
            ? ShiftGate(services: services)
            : RegisterScreen(services: services),
      );
}
