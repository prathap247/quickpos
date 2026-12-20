import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'tyro_terminal.dart';

/// Runs Tyro's iClient in a hidden WebView. [TyroHost] puts the WebView in
/// the app (it must be in the widget tree on Android); the bridge drives it.
class WebViewTyroBridge implements TyroBridge {
  WebViewTyroBridge();

  final _events = StreamController<Map<String, dynamic>>.broadcast();
  WebViewController? _controller;

  /// Tells [TyroHost] to (re)build with a new controller.
  final controller = ValueNotifier<WebViewController?>(null);

  @override
  bool get available =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);

  @override
  Stream<Map<String, dynamic>> get events => _events.stream;

  @override
  Future<void> load(TyroSettings settings) async {
    if (!available) throw const TyroException('Tyro does not run on this device');
    final ready = Completer<void>();
    final c = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel('QuickPos', onMessageReceived: (m) {
        Map<String, dynamic> e;
        try {
          e = (jsonDecode(m.message) as Map).cast<String, dynamic>();
        } catch (_) {
          return;
        }
        if (!ready.isCompleted) {
          if (e['type'] == 'ready') return ready.complete();
          if (e['type'] == 'error') return ready.completeError(TyroException('${e['message']}'));
        }
        _events.add(e);
      });
    _controller = c;
    controller.value = c;
    await c.loadHtmlString(tyroPage(settings), baseUrl: settings.scriptBase);
    await ready.future;
  }

  @override
  Future<void> call(String function, List<Object?> args) async {
    final c = _controller;
    if (c == null) throw const TyroException('Tyro is not loaded');
    await c.runJavaScript('$function(${args.map(jsonEncode).join(',')});');
  }
}

/// Keeps the Tyro WebView alive behind the app, 1 pixel and invisible.
class TyroHost extends StatelessWidget {
  const TyroHost({super.key, required this.bridge, required this.child});
  final WebViewTyroBridge bridge;
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(textDirection: TextDirection.ltr, children: [
        Positioned(
          left: 0,
          top: 0,
          width: 1,
          height: 1,
          child: ValueListenableBuilder<WebViewController?>(
            valueListenable: bridge.controller,
            builder: (_, c, _) => c == null
                ? const SizedBox.shrink()
                : IgnorePointer(child: Opacity(opacity: 0, child: WebViewWidget(controller: c))),
          ),
        ),
        Positioned.fill(child: child),
      ]);
}
