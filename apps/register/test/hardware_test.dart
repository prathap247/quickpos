import 'package:flutter_test/flutter_test.dart';
import 'package:quickpos_register/hardware/hardware.dart';

void main() {
  test('fast keystrokes + Enter become a scan; slow typing does not', () async {
    final s = KeyboardWedgeScanner();
    final got = <String>[];
    s.scans.listen(got.add);
    var t = DateTime(2026);
    for (final ch in '9300633603000'.split('')) {
      s.addChar(ch, at: t = t.add(const Duration(milliseconds: 10)));
    }
    expect(s.enter(at: t.add(const Duration(milliseconds: 10))), isTrue);
    for (final ch in 'milk'.split('')) {
      s.addChar(ch, at: t = t.add(const Duration(milliseconds: 300)));
    }
    expect(s.enter(at: t.add(const Duration(milliseconds: 300))), isFalse);
    await Future<void>.delayed(Duration.zero);
    expect(got, ['9300633603000']);
  });
}
