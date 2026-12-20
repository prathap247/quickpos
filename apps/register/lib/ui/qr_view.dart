import 'package:material_ui/material_ui.dart';

import '../hardware/customer_display.dart';

/// A QR code drawn on screen, black on white with a quiet border.
class QrView extends StatelessWidget {
  const QrView(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => ColoredBox(
        color: Colors.white,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: AspectRatio(aspectRatio: 1, child: CustomPaint(painter: _QrPainter(qrModules(text)))),
        ),
      );
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.modules);
  final List<List<bool>> modules;

  @override
  void paint(Canvas canvas, Size size) {
    final n = modules.length;
    final cell = size.shortestSide / n;
    final paint = Paint()..color = Colors.black;
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        if (modules[y][x]) canvas.drawRect(Rect.fromLTWH(x * cell, y * cell, cell + 0.5, cell + 0.5), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.modules != modules;
}
