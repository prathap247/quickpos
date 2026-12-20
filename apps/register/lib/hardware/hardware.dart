/// Hardware sits behind these interfaces because the pilot shop's scanner,
/// printer, drawer and scale models are not known yet. The register only
/// talks to these types; real drivers are added as new implementations.
library;

import 'dart:async';
import 'dart:developer' as dev;

import 'customer_display.dart';
import 'payment_terminal.dart';

export 'customer_display.dart';
export 'payment_terminal.dart';

/// Produces scanned barcodes. Most USB and Bluetooth scanners act as a
/// keyboard ("keyboard wedge"); others need a serial or SDK driver.
abstract class BarcodeScanner {
  Stream<String> get scans;
  Future<void> dispose();
}

/// Turns fast keystrokes ending in Enter into a scan. The register screen
/// feeds key events in; humans typing slowly are ignored.
class KeyboardWedgeScanner implements BarcodeScanner {
  KeyboardWedgeScanner({this.maxGap = const Duration(milliseconds: 60)});

  final Duration maxGap;
  final _controller = StreamController<String>.broadcast();
  final _buffer = StringBuffer();
  DateTime? _last;

  @override
  Stream<String> get scans => _controller.stream;

  /// Feed one printable character. Returns true if it was taken as scanner
  /// input (so the caller may stop it reaching a text field).
  bool addChar(String ch, {DateTime? at}) {
    final now = at ?? DateTime.now();
    if (_last != null && now.difference(_last!) > maxGap) _buffer.clear();
    _last = now;
    _buffer.write(ch);
    return _buffer.length > 1;
  }

  /// Feed Enter. Emits a scan if the buffer looks like a barcode.
  bool enter({DateTime? at}) {
    final now = at ?? DateTime.now();
    final fast = _last != null && now.difference(_last!) <= maxGap;
    final code = _buffer.toString();
    _buffer.clear();
    _last = null;
    if (fast && code.length >= 4) {
      _controller.add(code);
      return true;
    }
    return false;
  }

  @override
  Future<void> dispose() => _controller.close();
}

/// A receipt to print. Kept as plain lines so any printer type can render it.
class ReceiptDocument {
  const ReceiptDocument(this.lines, {this.logoPng});
  final List<String> lines;
  final List<int>? logoPng;
}

abstract class ReceiptPrinter {
  Future<void> print(ReceiptDocument receipt);
}

abstract class CashDrawer {
  /// Most drawers open through the receipt printer's kick port.
  Future<void> open();
}

abstract class Scale {
  /// Stable weight in grams, or null if the scale is unstable or absent.
  Future<int?> readGrams();
}

/// Stand-ins used until real drivers exist. They log instead of acting.
class LogReceiptPrinter implements ReceiptPrinter {
  LogReceiptPrinter([this.log = _defaultLog]);
  final void Function(String) log;
  static void _defaultLog(String s) => Zone.current.print(s);
  @override
  Future<void> print(ReceiptDocument receipt) async =>
      log(receipt.lines.join('\n'));
}

class NoCashDrawer implements CashDrawer {
  @override
  Future<void> open() async {}
}

class NoScale implements Scale {
  @override
  Future<int?> readGrams() async => null;
}

/// Everything the register needs from the shop's hardware, in one place.
class HardwareKit {
  HardwareKit({
    BarcodeScanner? scanner,
    ReceiptPrinter? printer,
    CashDrawer? drawer,
    Scale? scale,
    PaymentTerminal? terminal,
    CustomerDisplay? display,
  })  : terminal = terminal ?? SimulatedTerminal(),
        display = display ?? const NoCustomerDisplay(),
        scanner = scanner ?? KeyboardWedgeScanner(),
        printer = printer ?? LogReceiptPrinter(),
        drawer = drawer ?? NoCashDrawer(),
        scale = scale ?? NoScale();

  /// Prints, and says whether it worked. A printer fault must never undo a
  /// saved sale, so callers carry on and tell the cashier instead.
  Future<bool> tryPrint(ReceiptDocument doc) async {
    try {
      await printer.print(doc);
      return true;
    } catch (e) {
      dev.log('printer: $e', name: 'hardware');
      return false;
    }
  }

  /// Opens the cash drawer; false when it did not respond.
  Future<bool> tryOpenDrawer() async {
    try {
      await drawer.open();
      return true;
    } catch (e) {
      dev.log('drawer: $e', name: 'hardware');
      return false;
    }
  }

  /// The screen facing the customer; switched on in Store and printer.
  CustomerDisplay display;

  final BarcodeScanner scanner;
  final ReceiptPrinter printer;
  final CashDrawer drawer;
  final Scale scale;

  /// The card machine. Simulated until a real integration (Linkly Cloud,
  /// Tyro, Square) is chosen for the pilot shop.
  final PaymentTerminal terminal;
}
