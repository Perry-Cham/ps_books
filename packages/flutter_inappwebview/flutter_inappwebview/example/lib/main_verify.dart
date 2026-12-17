import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// Minimal entrypoint used to verify a page loads AND renders on Linux.
/// Prints machine-greppable [VERIFY] markers to stdout.
Future main() async {
  WidgetsFlutterBinding.ensureInitialized();
  print('VERIFY: main() started');

  runApp(
    MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('VERIFY Linux WebView')),
        body: Builder(builder: (context) {
          return InAppWebView(
            initialUrlRequest: URLRequest(url: WebUri('https://example.com/')),
            initialSettings: InAppWebViewSettings(javaScriptEnabled: true),
            onWebViewCreated: (c) {
              print('VERIFY: onWebViewCreated');
            },
            onLoadStart: (c, url) {
              print('VERIFY: onLoadStart url=$url');
            },
            onLoadStop: (c, url) async {
              print('VERIFY: onLoadStop url=$url');
              // Set up a synchronous rAF frame counter in the page.
              await c.evaluateJavascript(source: r'''
window.__verifyFrames = 0;
(function loop() {
  window.__verifyFrames++;
  requestAnimationFrame(loop);
})();''');
              await Future.delayed(const Duration(seconds: 2));
              final title = await c.getTitle();
              final body = await c.evaluateJavascript(
                  source: r'document.body ? document.body.innerText : null');
              final rafCount = await c.evaluateJavascript(
                  source: r'"" + window.__verifyFrames');
              print('VERIFY: title=$title');
              print('VERIFY: body=${body?.toString().replaceAll('\n', ' ')}');
              print('VERIFY: rafFrames=$rafCount');
              final rafRaw = rafCount?.toString() ?? '';
              final rafInt = int.tryParse(rafRaw.replaceAll('"', '').trim()) ?? 0;
              print('VERIFY: rafFramesRaw=$rafRaw');
              if (title != null && title.contains('Example Domain') &&
                  body != null &&
                  (body.toString().contains('use in documentation examples')) &&
                  rafInt > 0) {
                print('VERIFY: SUCCESS - page loaded and rendering');
              } else {
                print('VERIFY: FAILED - page did not load/render');
              }
            },
            onLoadError: (c, url, code, message) {
              print('VERIFY: onLoadError url=$url code=$code message=$message');
            },
            onReceivedError: (c, req, err) {
              print('VERIFY: onReceivedError url=${req.url} error=${err.description}');
            },
            onConsoleMessage: (c, msg) {
              print('VERIFY: console [${msg.messageLevel}] ${msg.message}');
            },
          );
        }),
      ),
    ),
  );

  // Safety: exit after 60s so this never hangs a build agent.
  Timer(const Duration(seconds: 60), () {
    print('VERIFY: TIMEOUT');
    exit(2);
  });
}
