import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'hardware.dart';

/// Turns a receipt into ESC/POS bytes, the command set nearly every
/// thermal receipt printer understands (Epson, Star in ESC/POS mode,
/// Bixolon, Xprinter and the cheap no-name ones).
class EscPos {
  static const _esc = 0x1B, _gs = 0x1D, _lf = 0x0A;

  /// [dots]: printable width, 576 for 80 mm paper, 384 for 58 mm.
  static Uint8List receipt(ReceiptDocument r, {int dots = 576, bool cut = true}) {
    final b = BytesBuilder()..add([_esc, 0x40]); // initialise
    final logo = r.logoPng == null ? null : raster(r.logoPng!, maxWidth: dots ~/ 2);
    if (logo != null) {
      b
        ..add([_esc, 0x61, 1]) // centre
        ..add(logo)
        ..add([_lf, _esc, 0x61, 0]);
    }
    for (final line in r.lines) {
      b
        ..add(ascii(line))
        ..addByte(_lf);
    }
    b.add([_lf, _lf, _lf, _lf]);
    if (cut) b.add([_gs, 0x56, 0x42, 0x00]); // feed and partial cut
    return b.toBytes();
  }

  /// Pulse pin 2 of the drawer port (where almost every drawer is wired).
  static Uint8List drawerKick() => Uint8List.fromList([_esc, 0x70, 0x00, 0x19, 0xFA]);

  /// Printers have no font for most non-ASCII characters; swap the common
  /// ones and replace the rest so a receipt never prints garbage.
  static List<int> ascii(String s) {
    const swap = {'×': 'x', '–': '-', '—': '-', '‘': "'", '’': "'", '“': '"', '”': '"', '…': '...', '·': '-', 'é': 'e'};
    final out = <int>[];
    for (final ch in s.runes) {
      final c = String.fromCharCode(ch);
      final r = swap[c];
      if (r != null) {
        out.addAll(r.codeUnits);
      } else {
        out.add(ch >= 0x20 && ch < 0x7F ? ch : 0x3F);
      }
    }
    return out;
  }

  /// A logo as a GS v 0 raster image: scaled to fit, black where dark.
  /// Null if the bytes are not an image.
  static Uint8List? raster(List<int> imageBytes, {int maxWidth = 288}) {
    img.Image? image;
    try {
      image = img.decodeImage(Uint8List.fromList(imageBytes));
    } catch (_) {
      return null;
    }
    if (image == null) return null;
    if (image.width > maxWidth) image = img.copyResize(image, width: maxWidth);
    final w = image.width, h = image.height;
    final bytesPerRow = (w + 7) ~/ 8;
    final data = Uint8List(bytesPerRow * h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final p = image.getPixel(x, y);
        final a = p.aNormalized;
        // Transparent counts as white paper.
        final lum = (0.299 * p.rNormalized + 0.587 * p.gNormalized + 0.114 * p.bNormalized) * a + (1 - a);
        if (lum < 0.5) data[y * bytesPerRow + (x >> 3)] |= 0x80 >> (x & 7);
      }
    }
    return Uint8List.fromList([
      _gs, 0x76, 0x30, 0x00,
      bytesPerRow & 0xFF, bytesPerRow >> 8,
      h & 0xFF, h >> 8,
      ...data,
    ]);
  }
}
