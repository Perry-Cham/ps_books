import 'dart:async';
import 'dart:convert';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart' as sr;

import 'package:ps_books/features/reader/models/reader_destination.dart';
import 'package:ps_books/features/reader/services/reader_utils.dart';
import 'package:ps_books/core/settings/theme.dart';
import 'package:ps_books/features/library/services/bookToDb.dart';

final _database = BookToDb();

/// Injected at document start so the foliate JS assets can keep using the
/// webview_flutter-style `window.flutterChannel.postMessage(...)` API while
/// the underlying webview is flutter_inappwebview, whose JS->Dart bridge is
/// `window.flutter_inappwebview.callHandler(...)` instead.
const String _flutterChannelShim = '''
window.flutterChannel = {
  postMessage: function (msg) {
    if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
      window.flutter_inappwebview.callHandler('flutterChannel', msg);
    }
  }
};
''';

sr.Router _createRouter(Uint8List fileBytes, String? position) {
  sr.Router router = sr.Router();

  router.get('/get_file', (Request request) {
    return Response.ok(
      fileBytes,
      headers: {'content-type': 'application/octet-stream'},
    );
  });

  router.get('/get_position', (Request request) {
    return Response.ok(
      jsonEncode({'cfi': position}),
      headers: {'content-type': 'application/json'},
    );
  });

  router.get('/<path|.*>', (Request request) async {
    final path = request.url.path;
    final assetPath = path.isEmpty ? 'mobi.html' : path;
    try {
      final data = await rootBundle.load('assets/foliate/$assetPath');
      final bytes = data.buffer.asUint8List();
      return Response.ok(
        bytes,
        headers: {'content-type': _mimeType(assetPath)},
      );
    } catch (e) {
      return Response.notFound('Asset not found: $assetPath');
    }
  });

  return router;
}

String _mimeType(String path) {
  if (path.endsWith('.html')) return 'text/html';
  if (path.endsWith('.js')) return 'application/javascript';
  if (path.endsWith('.css')) return 'text/css';
  if (path.endsWith('.png')) return 'image/png';
  if (path.endsWith('.jpg')) return 'image/jpeg';
  return 'application/octet-stream';
}

Future<HttpServer> _startAssetServer(Uint8List bytes, String? position) async {
  final handler = const Pipeline()
      .addMiddleware(logRequests())
      .addHandler(_createRouter(bytes, position).call);

  final server = await shelf_io.serve(handler, 'localhost', 0);
  debugPrint('Asset server running on http://localhost:${server.port}');
  return server;
}

class MobireaderPage extends StatefulWidget {
  const MobireaderPage({
    super.key,
    required this.bytes,
    required this.id,
    this.position,
  });

  final Uint8List bytes;
  final int id;
  final String? position;

  @override
  State<MobireaderPage> createState() => MobireaderPageState();
}

class MobireaderPageState extends State<MobireaderPage>
    implements DestinationCapable {
  InAppWebViewController? _controller;
  HttpServer? _server;
  int _progress = 0;
  bool _serverReady = false;
  String? _initialUrl;

  String? _lastCfi;
  double _lastProgress = 0.0;

  @override
  void initState() {
    super.initState();
    _startServerAndLoad();
  }

  Future<void> _startServerAndLoad() async {
    if (kIsWeb) {
      setState(() {
        _initialUrl = Uri.base
            .resolve('assets/foliate/mobi.html')
            .toString();
        _serverReady = true;
      });
      return;
    }

    _server = await _startAssetServer(widget.bytes, widget.position);
    final url = 'http://localhost:${_server!.port}/mobi.html';

    if (!mounted) return;
    setState(() {
      _initialUrl = url;
      _serverReady = true;
    });
  }

  void _handleFlutterChannelMessage(String raw) {
    Map<String, dynamic>? data;
    try {
      data = jsonDecode(raw) as Map<String, dynamic>;
    } catch (e) {
      debugPrint('MOBI: failed to decode flutterChannel message: $e');
      return;
    }
    final type = data['type'] as String?;
    switch (type) {
      case 'relocate':
        final cfi = data['cfi'] as String?;
        final fraction = (data['fraction'] as num?)?.toDouble() ?? 0.0;
        _lastCfi = cfi;
        _lastProgress = fraction;
        unawaited(
          saveMobiProgress(
            bookId: widget.id,
            cfi: cfi,
            progress: fraction,
          ).catchError((e) {
            debugPrint('MOBI saveMobiProgress failed: $e');
          }),
        );
        break;
      default:
        debugPrint('MOBI: unknown flutterChannel message type=$type');
    }
  }

  void _onWebViewCreated(InAppWebViewController controller) {
    _controller = controller;
    controller.addJavaScriptHandler(
      handlerName: 'flutterChannel',
      callback: (args) {
        if (args.isNotEmpty && args.first is String) {
          _handleFlutterChannelMessage(args.first as String);
        }
        return null;
      },
    );
  }

  void setTheme(ReaderTheme theme) {
    if (!_serverReady) return;
    final themeName = theme == ReaderTheme.dark
        ? 'dark'
        : theme == ReaderTheme.sepia
        ? 'sepia'
        : 'light';
    unawaited(
      _controller?.evaluateJavascript(
        source: 'window.mobiReader.setTheme("$themeName")',
      ),
    );
  }

  @override
  Future<List<ReaderDestination>> getDestinations() async {
    if (!_serverReady || kIsWeb) return const [];
    try {
      final result = await _controller?.evaluateJavascript(
        source: 'window.mobiReader.getDestinationsJSON()',
      );
      String jsonStr;
      if (result is String) {
        if (result.trim().startsWith('"')) {
          jsonStr = jsonDecode(result) as String;
        } else {
          jsonStr = result;
        }
      } else if (result is List) {
        jsonStr = jsonEncode(result);
      } else {
        debugPrint(
          'MOBI getDestinations: unexpected result type ${result?.runtimeType}',
        );
        return const [];
      }
      final list = jsonDecode(jsonStr) as List<dynamic>;
      return list
          .map((e) => _destinationFromJson(e as Map<String, dynamic>))
          .toList();
    } catch (e) {
      debugPrint('MOBI getDestinations failed: $e');
      return const [];
    }
  }

  static ReaderDestination _destinationFromJson(Map<String, dynamic> json) {
    return ReaderDestination(
      label: (json['label'] as String?) ?? '(untitled)',
      locator: (json['locator'] as String?) ?? '',
      level: (json['level'] as int?) ?? 0,
      children:
          (json['children'] as List<dynamic>?)
              ?.map((c) => _destinationFromJson(c as Map<String, dynamic>))
              .toList() ??
          const [],
    );
  }

  @override
  Future<void> goToDestination(ReaderDestination destination) async {
    if (!_serverReady || kIsWeb) return;
    try {
      await _controller?.evaluateJavascript(
        source:
            'window.mobiReader.goToDestinationByLocator(${jsonEncode(destination.locator)})',
      );
    } catch (e) {
      debugPrint('MOBI goToDestination failed: $e');
    }
  }

  @override
  void dispose() {
    if (_lastCfi != null && _lastCfi!.isNotEmpty) {
      unawaited(
        saveMobiProgress(
          bookId: widget.id,
          cfi: _lastCfi,
          progress: _lastProgress,
        ).catchError((_) {}),
      );
    }
    _controller = null;
    _server?.close(force: true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_serverReady) return const Center(child: CircularProgressIndicator());
    return InAppWebView(
      initialUrlRequest: URLRequest(
        url: WebUri(_initialUrl!),
      ),
      initialSettings: InAppWebViewSettings(javaScriptEnabled: true),
      initialUserScripts: UnmodifiableListView<UserScript>([
        UserScript(
          source: _flutterChannelShim,
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
        ),
      ]),
      onWebViewCreated: _onWebViewCreated,
      onConsoleMessage: (controller, message) {
        debugPrint('[MOBI JS ${message.messageLevel.name()}] ${message.message}');
      },
      onProgressChanged: (controller, progress) {
        if (mounted) setState(() => _progress = progress);
      },
      onLoadStart: (controller, url) {
        debugPrint('Loading $url');
      },
      onLoadStop: (controller, url) {
        debugPrint('Finished $url');
        if (mounted) setState(() => _progress = 100);
      },
      onReceivedError: (controller, request, error) {
        debugPrint('Error ${error.type.name()}: ${error.description}');
      },
    );
  }
}
