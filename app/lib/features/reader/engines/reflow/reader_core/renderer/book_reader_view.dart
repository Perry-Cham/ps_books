import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../models/book_type.dart';
import '../models/reader_book.dart';
import '../models/reader_theme.dart';
import '../models/reading_mode.dart';
import '../models/reading_position.dart';
import '../parsers/book_parser.dart';
import '../server/book_server.dart';
import 'reader_controller.dart';
import 'skeleton.dart';

/// The unified book renderer.
///
/// Takes the raw [fileBytes] and the [bookType] — the only mandatory
/// arguments — and does everything else itself: picks the matching parser,
/// normalizes the book into the shared model, serves it from an in-memory
/// shelf app on `127.0.0.1`, and renders it inside a
/// `flutter_inappwebview` [InAppWebView] through a skeleton page.
///
/// Pass a [controller] to drive the reader from the outside (theme, mode,
/// reading position, TOC, goto). Without one, the widget manages its own.
class BookReaderView extends StatefulWidget {
  const BookReaderView({
    super.key,
    required this.fileBytes,
    required this.bookType,
    this.controller,
    this.initialPosition,
    this.initialTheme = ReaderTheme.light,
    this.initialMode = ReadingMode.scroll,
    this.fontSize,
    this.onExternalLink,
  });

  /// Raw bytes of the book file.
  final Uint8List fileBytes;

  /// Which parser to run: `mobi` (covers MOBI7/AZW3/KF8), `epub` or `fb2`.
  final BookType bookType;

  /// Externally owned controller. When null, the widget creates and manages
  /// one internally.
  final ReaderController? controller;

  /// A location string previously produced by
  /// [ReaderController.getCurrentReadingPosition]; restored after the book
  /// is parsed.
  final String? initialPosition;

  final ReaderTheme initialTheme;

  final ReadingMode initialMode;

  /// Base font size in logical pixels (8–40), or null for the default.
  final double? fontSize;

  /// Convenience pass-through for [ReaderController.onExternalLink].
  final void Function(Uri uri)? onExternalLink;

  @override
  State<BookReaderView> createState() => _BookReaderViewState();
}

class _BookReaderViewState extends State<BookReaderView> {
  ReaderController? _ownController;
  BookServer? _server;
  ReaderBook? _book;
  bool _parsing = true;
  String? _error;
  bool _disposed = false;

  ReaderController get _controller => widget.controller ?? _ownController!;

  @override
  void initState() {
    super.initState();
    if (widget.controller == null) {
      _ownController = ReaderController()
        ..onExternalLink = widget.onExternalLink;
    }
    _controller.syncInitialState(
      theme: widget.initialTheme,
      mode: widget.initialMode,
    );
    _openBook();
  }

  @override
  void didUpdateWidget(covariant BookReaderView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bookChanged = !identical(widget.fileBytes, oldWidget.fileBytes) ||
        widget.bookType != oldWidget.bookType;
    if (bookChanged) {
      _closeServer();
      _parsing = true;
      _error = null;
      _book = null;
      _openBook();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _closeServer();
    _controller.detachWeb();
    super.dispose();
  }

  void _closeServer() {
    final s = _server;
    _server = null;
    unawaited(s?.close());
  }

  Future<void> _openBook() async {
    try {
      final book =
          await BookParser.parse(widget.fileBytes, widget.bookType);
      final normalized = BookParser.withBaseStylesheet(book);
      if (_disposed) return;

      final server = BookServer();
      await server.start();
      if (_disposed) {
        await server.close();
        return;
      }

      final total = normalized.sections.length;
      final requested = ReadingPosition.decode(widget.initialPosition) ??
          const ReadingPosition(chapter: 0);
      final start = ReadingPosition(
        chapter: requested.chapter.clamp(0, total - 1),
        element: requested.element < 0 ? 0 : requested.element,
      );

      final skeleton = buildSkeletonHtml(
        baseUrl: server.base,
        cssPaths: normalized.cssPaths,
        themeVariables:
            ReaderThemeData.fromTheme(widget.initialTheme).cssVariables(),
        startChapter: start.chapter,
        startElement: start.element,
        mode: widget.initialMode,
        totalChapters: total,
        fontSize: widget.fontSize,
      );

      server.mount(normalized, skeletonHtml: skeleton);

      setState(() {
        _server = server;
        _book = normalized;
        _parsing = false;
      });
      _controller.attachSession(book: normalized);
    } catch (e, stack) {
      if (_disposed) return;
      debugPrint('BookReaderView: failed to open book: $e\n$stack');
      if (mounted) {
        setState(() {
          _error = e.toString();
          _parsing = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_parsing) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('Could not open this book.\n\n$_error',
              textAlign: TextAlign.center),
        ),
      );
    }
    final server = _server;
    if (server == null || _book == null) {
      return const SizedBox.shrink();
    }

    return InAppWebView(
      key: ValueKey('book-reader-${server.port}'),
      initialUrlRequest: URLRequest(
          url: WebUri('${server.base}/skeleton.html'),
      ),
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
      // useShouldOverrideUrlLoading: false,
        supportZoom: false,
        disableContextMenu: true,
        transparentBackground: false,
        cacheEnabled: false,
      ),
      onWebViewCreated: (webController) {
        _controller.attachWeb(webController);
        webController.addJavaScriptHandler(
          handlerName: 'readerHost',
          callback: (args) {
            _controller.handleJsMessage(args);
            return null;
          },
        );
      },
 /*      shouldOverrideUrlLoading: (webController, action) async {
        // All content is fetched through the bridge; top-frame navigations
        // are either internal (handled in JS) or external (handed to the
        // host app). Either way the WebView itself never navigates.
        final url = action.request.url;
        if (url != null) {
          final scheme = url.scheme.toLowerCase();
          if (scheme == 'http' || scheme == 'https') {
            final sameOrigin =
                url.host == '127.0.0.1' && url.port == server.port;
            if (!sameOrigin) {
              _controller.onExternalLink?.call(url);
            }
          }
        }
        return NavigationActionPolicy.CANCEL;
      }, */
      onConsoleMessage: (webController, consoleMessage) {
        if (kDebugMode) {
          debugPrint('[reader] ${consoleMessage.message}');
        }
      },
    );
  }
}
