import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/staff.dart';

/// Checks a PIN. Returns null when accepted, or a message to show.
typedef PinCheck = Future<String?> Function(String pin);

/// Who is at the till: enter a 4 digit PIN on the pad or keyboard. The
/// fourth digit signs in straight away.
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, required this.storeName, required this.onPin, this.notice});
  final String storeName;
  final PinCheck onPin;

  /// Shown under the pad, such as demo PINs or a default PIN warning.
  final String? notice;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  String _pin = '';
  String? _error;
  bool _busy = false;
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _digit(String d) {
    if (_busy || _pin.length >= pinLength) return;
    setState(() {
      _pin += d;
      _error = null;
    });
    if (_pin.length == pinLength) _submit();
  }

  void _back() => setState(() => _pin = _pin.isEmpty ? '' : _pin.substring(0, _pin.length - 1));

  Future<void> _submit() async {
    if (_busy || _pin.length < pinLength) return;
    setState(() => _busy = true);
    String? error;
    try {
      error = await widget.onPin(_pin);
    } catch (e) {
      // Never leave the keypad locked: the cashier must be able to try again.
      error = 'Could not check the PIN on this till ($e). Try again.';
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _pin = '';
      _error = error;
    });
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final c = e.character;
    if (c != null && RegExp(r'^\d$').hasMatch(c)) {
      _digit(c);
    } else if (e.logicalKey == LogicalKeyboardKey.backspace) {
      _back();
    } else if (e.logicalKey == LogicalKeyboardKey.enter || e.logicalKey == LogicalKeyboardKey.numpadEnter) {
      _submit();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    Widget key(String label, VoidCallback? onTap, {Key? k, IconData? icon, bool primary = false}) => Padding(
          padding: const EdgeInsets.all(6),
          child: SizedBox(
            width: 84,
            height: 64,
            child: primary
                ? FilledButton(key: k, onPressed: onTap, child: Icon(icon))
                : FilledButton.tonal(
                    key: k,
                    onPressed: onTap,
                    child: icon != null ? Icon(icon) : Text(label, style: const TextStyle(fontSize: 24)),
                  ),
          ),
        );
    return Scaffold(
      body: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(widget.storeName, style: t.titleMedium),
                const SizedBox(height: 4),
                Text('Enter your PIN', style: t.headlineSmall),
                const SizedBox(height: 20),
                Row(
                  key: const Key('pin-dots'),
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < pinLength; i++)
                      Container(
                        margin: const EdgeInsets.symmetric(horizontal: 6),
                        width: 18,
                        height: 18,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: i < _pin.length ? scheme.primary : null,
                          border: Border.all(color: scheme.outline, width: 1.5),
                        ),
                      ),
                  ],
                ),
                SizedBox(
                  height: 40,
                  child: Center(
                    child: Text(_error ?? '',
                        key: const Key('pin-error'),
                        textAlign: TextAlign.center,
                        style: t.bodyMedium?.copyWith(color: scheme.error)),
                  ),
                ),
                for (final row in const [
                  ['1', '2', '3'],
                  ['4', '5', '6'],
                  ['7', '8', '9'],
                ])
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    for (final d in row) key(d, () => _digit(d), k: Key('pin-$d')),
                  ]),
                Row(mainAxisSize: MainAxisSize.min, children: [
                  key('', _back, k: const Key('pin-back'), icon: Icons.backspace_outlined),
                  key('0', () => _digit('0'), k: const Key('pin-0')),
                  key('', _pin.length >= pinLength && !_busy ? _submit : null,
                      k: const Key('pin-enter'), icon: Icons.arrow_forward, primary: true),
                ]),
                if (widget.notice != null) ...[
                  const SizedBox(height: 20),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 320),
                    child: Text(widget.notice!,
                        key: const Key('login-notice'), textAlign: TextAlign.center, style: t.bodySmall),
                  ),
                ],
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
