import 'package:material_ui/material_ui.dart';

/// Messages the till shows when something outside the app lets it down.
/// They say what still worked, so the cashier knows nothing was lost.
const printerProblem = 'The printer did not respond. Check it is on, has paper and is connected.';
const drawerProblem = 'The cash drawer did not open. Open it with its key if needed.';

/// The app keys its ScaffoldMessenger with this so errors from anywhere
/// (including ones no screen caught) can reach the cashier.
final appMessenger = GlobalKey<ScaffoldMessengerState>();

/// Shows [text] at the bottom of the screen, on the current screen if
/// [context] is given and still mounted, else on the app's messenger.
void tellCashier(String text, {BuildContext? context, bool error = true}) {
  final m = (context != null && context.mounted ? ScaffoldMessenger.maybeOf(context) : null) ?? appMessenger.currentState;
  m
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(text),
      duration: Duration(seconds: error ? 6 : 3),
      backgroundColor: error ? const Color(0xFFB3261E) : null,
    ));
}
