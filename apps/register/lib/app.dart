import 'package:material_ui/material_ui.dart';

import 'hardware/tyro_webview.dart';
import 'services.dart';
import 'ui/problems.dart';
import 'ui/register_screen.dart';
import 'ui/shift_gate.dart';
import 'ui/theme.dart';

class QuickPosApp extends StatelessWidget {
  const QuickPosApp({super.key, required this.services, this.tyroBridge});
  final RegisterServices services;

  /// Hosts Tyro's hidden WebView when the till uses a Tyro terminal.
  final WebViewTyroBridge? tyroBridge;

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'QuickPOS',
        debugShowCheckedModeBanner: false,
        scaffoldMessengerKey: appMessenger,
        theme: buildTheme(),
        builder: tyroBridge == null || !tyroBridge!.available
            ? null
            : (context, child) => TyroHost(bridge: tyroBridge!, child: child ?? const SizedBox.shrink()),
        home: services.staff != null && services.shifts != null
            ? ShiftGate(services: services)
            : RegisterScreen(services: services),
      );
}


/// Shown when the till cannot start (its database cannot be opened, the
/// disk is full). Sales already saved stay on the device; Try again restarts.
class StartupProblemApp extends StatelessWidget {
  const StartupProblemApp({super.key, required this.error, required this.retry});
  final Object error;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'QuickPOS',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        home: Scaffold(
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  const Icon(Icons.error_outline, size: 48),
                  const SizedBox(height: 12),
                  const Text('QuickPOS could not start',
                      textAlign: TextAlign.center, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  const Text(
                      'Bills already saved on this till are safe. Check the device has free storage, then try again. '
                      'If it keeps happening, restart the device.',
                      textAlign: TextAlign.center),
                  const SizedBox(height: 8),
                  Text('$error', key: const Key('startup-error'), textAlign: TextAlign.center, style: const TextStyle(fontSize: 12)),
                  const SizedBox(height: 16),
                  FilledButton(key: const Key('startup-retry'), onPressed: retry, child: const Text('Try again')),
                ]),
              ),
            ),
          ),
        ),
      );
}
