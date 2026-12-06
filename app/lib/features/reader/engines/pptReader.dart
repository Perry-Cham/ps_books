import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart' as sr;
import 'package:shelf/shelf_io.dart' as shelf_io;

sr.Router createRouter(Uint8List fileBytes) {
  sr.Router router = sr.Router();
  router.get('/pptx/<path|.*>', (Request request) async {
    final segments = request.url.path.split('/');
    segments.remove('pptx');
    final relativePath = segments.join('/');
    final assetPath = relativePath.isEmpty ? 'index.html' : relativePath;

    try {
      final data = await rootBundle.load('assets/pptx/$assetPath');
      final bytes = data.buffer.asUint8List();
      return Response.ok(
        bytes,
        headers: {'content-type': _mimeType(assetPath)},
      );
    } catch (e) {
      return Response.notFound('Asset not found: $assetPath');
    }
  });
  router.get("/get_file", (Request request) {
    return Response.ok(
      fileBytes,
      headers: {'content-type': 'application/octet-stream'},
    );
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

Future<HttpServer> startAssetServer(Uint8List bytes) async {
  final handler = const Pipeline()
      .addMiddleware(logRequests())
      .addHandler(createRouter(bytes).call);

  final server = await shelf_io.serve(handler, 'localhost', 8080);
  debugPrint('Asset server running on http://localhost:${server.port}');
  return server;
}

class PptReaderPage extends StatelessWidget {
  const PptReaderPage({super.key, required this.fileBytes});
  final Uint8List fileBytes;

  @override
  Widget build(BuildContext context) {
    return PptReader(bytes: fileBytes);
  }
}

class PptReader extends StatefulWidget {
  const PptReader({super.key, required this.bytes});
  final Uint8List bytes;

  @override
  State<PptReader> createState() => _PptReaderState();
}

class _PptReaderState extends State<PptReader> {
  HttpServer? _server;
  int _progress = 0;
  bool _serverReady = false;
  String? _initialUrl;

  @override
  void initState() {
    super.initState();
    _startServerAndLoad();
  }

  Future<void> _startServerAndLoad() async {
    _server = await startAssetServer(widget.bytes);
    final url = 'http://localhost:${_server!.port}/pptx/index.html';

    if (!mounted) return;
    setState(() {
      _initialUrl = url;
      _serverReady = true;
    });
  }

  @override
  void dispose() {
    _server?.close(force: true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_serverReady) return const Center(child: CircularProgressIndicator());
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1300),
        child: InAppWebView(
          initialUrlRequest: URLRequest(url: WebUri(_initialUrl!)),
          initialSettings: InAppWebViewSettings(javaScriptEnabled: true),
          onWebViewCreated: (controller) {
            controller.addJavaScriptHandler(
              handlerName: 'PptReader',
              callback: (args) {
                debugPrint('PptReader channel: $args');
                return null;
              },
            );
          },
          onConsoleMessage: (controller, message) {
            debugPrint('[JS ${message.messageLevel.name()}] ${message.message}');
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
        ),
      ),
    );
  }
}
