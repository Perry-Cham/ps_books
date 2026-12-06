import 'dart:async';
import 'dart:io';

import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart' as sr;

import '../models/reader_book.dart';

/// The in-memory serving bridge between the Dart layers (parsers, theme,
/// commands) and the WebView's ordinary HTTP machinery.
///
/// There is no temp folder and no disk: the whole "filesystem" is the
/// [ReaderBook.resources] map in RAM, and this shelf app exposes it as a
/// URL namespace:
///
/// * `GET /skeleton.html`                      — the reader skeleton page
/// * `GET /get_chapter/<n>`                    — fragment of section n
/// * `GET /get_next_chapter/<n>`               — fragment of section n+1 (204 at the end)
/// * `GET /get_previous_chapter/<n>`           — fragment of section n-1 (204 at the start)
/// * `GET /<resource path>`                    — any resource (html/css/image/font)
///
/// Bound to loopback with an ephemeral port; never `0.0.0.0`.
class BookServer {
  HttpServer? _server;
  ReaderBook? _book;
  String? _skeletonHtml;

  /// Starts the HTTP server. Call once per reader instance.
  Future<void> start() async {
    if (_server != null) return;
    final router = sr.Router()
      ..get('/skeleton.html', _skeletonHandler)
      ..get('/get_chapter/<index|[0-9]+>', _chapterHandler)
      ..get('/get_next_chapter/<index|[0-9]+>', _nextChapterHandler)
      ..get('/get_previous_chapter/<index|[0-9]+>', _previousChapterHandler)
      ..get('/favicon.ico', _faviconHandler)
      ..get('/<path|.*>', _resourceHandler);

    final handler = const shelf.Pipeline().addHandler(router.call);
    _server = await shelf_io.serve(
      handler,
      InternetAddress.loopbackIPv4,
      8000,
      poweredByHeader: null,
    );
  }

  /// Wires a parsed book and the generated skeleton into the server.
  void mount(ReaderBook book, {required String skeletonHtml}) {
    _book = book;
    _skeletonHtml = skeletonHtml;
  }

  Uri get base {
    final s = _server;
    if (s == null) {
      throw StateError('BookServer.start() has not completed');
    }
    return Uri(scheme: 'http', host: '127.0.0.1', port: s.port);
  }

  int get port => _server?.port ?? 0;

  bool get isRunning => _server != null;

  Future<void> close() async {
    final s = _server;
    _server = null;
    _book = null;
    _skeletonHtml = null;
    await s?.close(force: true);
  }

  // ---------------------------------------------------------------------------
  // Handlers
  // ---------------------------------------------------------------------------

  Future<shelf.Response> _skeletonHandler(shelf.Request request) async {
    final html = _skeletonHtml;
    if (html == null) {
      return shelf.Response.internalServerError(body: 'no book mounted');
    }
    return shelf.Response.ok(
      html,
      headers: {
        'content-type': 'text/html; charset=utf-8',
        'cache-control': 'no-store',
      },
    );
  }

  Future<shelf.Response> _chapterHandler(shelf.Request request, String index) async {
    final fragment = _fragmentFor(int.parse(index));
    if (fragment == null) return _noContent();
    return _fragmentResponse(fragment);
  }

  /// `/get_next_chapter/<n>` — the sentinel JS asks for the next section
  /// here; Dart owns the reading order, so this is the entire "next chapter"
  /// pipeline: resolve n+1, return its fragment.
  Future<shelf.Response> _nextChapterHandler(shelf.Request request, String index) async {
    final n = int.parse(index);
    final fragment = _fragmentFor(n + 1);
    if (fragment == null) return _noContent();
    return _fragmentResponse(fragment);
  }

  /// `/get_previous_chapter/<n>` — symmetric to next; returns 204 when n is
  /// the first section, which deactivates the previous behaviour in JS.
  Future<shelf.Response> _previousChapterHandler(shelf.Request request, String index) async {
    final n = int.parse(index);
    final fragment = _fragmentFor(n - 1);
    if (fragment == null) return _noContent();
    return _fragmentResponse(fragment);
  }

  Future<shelf.Response> _faviconHandler(shelf.Request request) async =>
      shelf.Response(204, body: null);

  Future<shelf.Response> _resourceHandler(shelf.Request request) async {
    final book = _book;
    if (book == null) {
      return shelf.Response.notFound('no book mounted');
    }
    final path = request.url.pathSegments.join('/');
    final resource = book.findResource(path);
    if (resource == null) {
      return shelf.Response.notFound('not in book: $path');
    }
    return shelf.Response.ok(
      resource.bytes,
      headers: {
        'content-type': resource.mimeType,
        'cache-control': 'no-store',
      },
    );
  }

  // ---------------------------------------------------------------------------

  String? _fragmentFor(int index) {
    final book = _book;
    if (book == null) return null;
    if (index < 0 || index >= book.sections.length) return null;
    return book.sections[index].fragment;
  }

  shelf.Response _noContent() => shelf.Response(204, body: null);

  shelf.Response _fragmentResponse(String fragment) => shelf.Response.ok(
        fragment,
        headers: {
          'content-type': 'text/html; charset=utf-8',
          'cache-control': 'no-store',
        },
      );
}
