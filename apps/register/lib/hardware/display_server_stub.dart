import 'customer_display.dart';

/// Browsers can't serve pages: the web preview has no customer display.
Future<CustomerDisplay?> startLocalDisplay() async => null;

Future<void> stopLocalDisplay(CustomerDisplay d) async {}
