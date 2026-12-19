import 'dart:async';

import '../domain/store.dart';
import 'escpos.dart';
import 'hardware.dart';
import 'socket_stub.dart' if (dart.library.io) 'socket_io.dart' as net;

typedef SendBytes = Future<void> Function(String host, int port, List<int> bytes);

/// A LAN or Wi-Fi receipt printer speaking ESC/POS on port 9100, with the
/// cash drawer plugged into its kick port. Reads the settings each time,
/// so a change on the printer screen takes effect at once. With no printer
/// set, receipts go to [fallback] (the log).
class NetworkPrinter implements ReceiptPrinter, CashDrawer {
  NetworkPrinter(this.settings, {SendBytes? send, ReceiptPrinter? fallback})
      : _send = send ?? ((h, p, b) => net.sendBytes(h, p, b)),
        _fallback = fallback ?? LogReceiptPrinter();

  /// Current settings; replaced when the manager saves new ones.
  PrinterSettings settings;
  final SendBytes _send;
  final ReceiptPrinter _fallback;

  int get _dots => settings.columns <= 32 ? 384 : 576;

  @override
  Future<void> print(ReceiptDocument receipt) async {
    if (!settings.configured) return _fallback.print(receipt);
    await _send(settings.host!, settings.port, EscPos.receipt(receipt, dots: _dots));
  }

  @override
  Future<void> open() async {
    if (!settings.configured || !settings.openDrawer) return;
    await _send(settings.host!, settings.port, EscPos.drawerKick());
  }

  /// Prints a short test slip. Returns an error to show, or null.
  Future<String?> test(StoreInfo store) async {
    if (!settings.configured) return 'Enter the printer address first';
    try {
      await print(ReceiptDocument([
        store.name,
        'Printer test',
        '-' * settings.columns,
        'If you can read this, the printer works.',
        'Paper width: ${settings.columns} characters',
      ], logoPng: store.logoPng));
      return null;
    } catch (e) {
      return 'Could not reach ${settings.host}:${settings.port} ($e)';
    }
  }
}
