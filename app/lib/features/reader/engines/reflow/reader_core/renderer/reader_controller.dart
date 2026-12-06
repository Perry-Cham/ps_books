import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../models/reader_book.dart';
import '../models/reader_theme.dart';
import '../models/reader_toc_entry.dart';
import '../models/reading_mode.dart';
import '../models/reading_position.dart';

/// Called whenever the reader reports a new reading position.
/// [progress] is a 0..1 estimate across the whole book.
typedef ReaderPositionCallback = void Function(
    ReadingPosition position, double progress);

/// Called when the user taps a link that leaves the book.
typedef ReaderExternalLinkCallback = void Function(Uri uri);

/// Called when the TOC has been formed by the parser.
typedef ReaderTocChangedCallback = void Function(List<ReaderTocEntry> toc);

/// The controller owns every reader command exposed to the host app.
///
/// Create one and pass it to [BookReaderView], or let the widget create one
/// internally. The methods are safe to call at any time — while the WebView
/// is still booting, commands are queued and flushed once the JS bridge
/// reports `ready`.
///
/// Commands:
/// * [changeTheme] — applies one of the katbook palettes inside the page.
/// * [setReadingMode] — continuous scroll vs. paginated (CSS multi-column).
/// * [setFontSize] — base font size in px.
/// * [getCurrentReadingPosition] — asks the JS side for its current
///   `(chapter, element)` state and returns it as a string the reader can
///   interpret, e.g. `{"chapter":3,"element":42}`.
/// * [goto] — jumps to a location: a position string, a TOC locator, or a
///   raw `{"chapter":n,"anchor":"..."}` object.
/// * [getToc] — the table of contents, updated as soon as the parser forms
///   it (also delivered through [onTocChanged]).
class ReaderController {
  InAppWebViewController? _web;
  ReaderBook? _book;
  ReaderTheme _theme = ReaderTheme.light;
  ReadingMode _mode = ReadingMode.scroll;

  final List<String> _queuedSources = <String>[];
  bool _jsReady = false;

  ReaderPositionCallback? onPositionChanged;
  ReaderExternalLinkCallback? onExternalLink;
  ReaderTocChangedCallback? onTocChanged;

  ReaderTheme get theme => _theme;
  ReadingMode get readingMode => _mode;
  ReaderBook? get book => _book;
  bool get isReady => _jsReady;

  /// Syncs the controller's idea of the current theme/mode with what the
  /// skeleton was booted with — no JS is evaluated.
  void syncInitialState({
    ReaderTheme? theme,
    ReadingMode? mode,
  }) {
    if (theme != null) _theme = theme;
    if (mode != null) _mode = mode;
  }

  List<ReaderTocEntry> _toc = const <ReaderTocEntry>[];

  /// The book's table of contents. Updated when the parser forms it; also
  /// delivered through [onTocChanged].
  List<ReaderTocEntry> getToc() => _toc;

  // -------------------------------------------------------------------------
  // Lifecycle (used by BookReaderView)
  // -------------------------------------------------------------------------

  /// Publishes the parsed book and its TOC to the controller.
  void attachSession({required ReaderBook book}) {
    _book = book;
    _toc = book.toc;
    onTocChanged?.call(_toc);
  }

  /// Connects the WebView controller once [InAppWebView.onWebViewCreated]
  /// fires.
  void attachWeb(InAppWebViewController web) {
    _web = web;
  }

  void detachWeb() {
    _web = null;
    _jsReady = false;
  }

  // -------------------------------------------------------------------------
  // JS bridge (JS → Dart)
  // -------------------------------------------------------------------------

  /// Entry point for the `readerHost` JavaScript handler.
  void handleJsMessage(List<dynamic> args) {
    if (args.isEmpty) return;
    final type = args[0]?.toString() ?? '';
    final payload = args.length > 1 ? args[1]?.toString() : null;
    switch (type) {
      case 'ready':
        _jsReady = true;
        _flushQueue();
        if (payload != null) _absorbPosition(payload);
        break;
      case 'position':
        if (payload != null) _absorbPosition(payload);
        break;
      case 'internalLink':
        _handleInternalLink(payload);
        break;
      case 'externalLink':
        if (payload != null && payload.isNotEmpty) {
          final uri = Uri.tryParse(payload);
          if (uri != null) onExternalLink?.call(uri);
        }
        break;
      case 'error':
        debugPrint('ReaderCore JS error: $payload');
        break;
      default:
        break;
    }
  }

  void _absorbPosition(String payload) {
    try {
      final map = jsonDecode(payload);
      if (map is! Map<String, dynamic>) return;
      final pos = ReadingPosition.decode(payload);
      if (pos == null) return;
      _lastPosition = pos;
      final progress = (map['progress'] as num?)?.toDouble() ?? 0.0;
      onPositionChanged?.call(pos, progress.clamp(0.0, 1.0));
    } catch (_) {}
  }

  ReadingPosition? _lastPosition;

  void _handleInternalLink(String? payload) {
    final book = _book;
    if (payload == null || book == null) return;
    try {
      final map = jsonDecode(payload);
      if (map is! Map<String, dynamic>) return;
      final path = map['path']?.toString() ?? '';
      final anchor = map['anchor']?.toString();
      final idx = book.sectionIndexFor(path);
      if (idx < 0) return;
      final loc = jsonEncode(<String, dynamic>{
        'chapter': idx,
        if (anchor != null && anchor.isNotEmpty) 'anchor': anchor,
      });
      goto(loc);
    } catch (_) {}
  }

  // -------------------------------------------------------------------------
  // Commands (Dart → JS)
  // -------------------------------------------------------------------------

  /// Applies a reader theme. The palettes are the ones defined by the
  /// `katbook_epub_reader` package under `packages/`.
  Future<void> changeTheme(ReaderTheme theme) async {
    _theme = theme;
    final vars = ReaderThemeData.fromTheme(theme).cssVariables();
    await _eval('window.readerApi.setTheme(${jsonEncode(vars)})');
  }

  /// Switches between continuous scrolling and CSS multi-column pagination.
  Future<void> setReadingMode(ReadingMode mode) async {
    _mode = mode;
    await _eval("window.readerApi.setMode('${mode.value}')");
  }

  /// Sets the base font size in logical pixels (8–40).
  Future<void> setFontSize(double px) async {
    final v = px.clamp(8.0, 40.0);
    await _eval('window.readerApi.setFontSize($v)');
  }

  /// Asks the JS side for the current reading position and returns it as a
  /// string: `{"chapter":n,"element":m,"mode":"scroll","progress":0.42}`.
  ///
  /// Falls back to the last reported position when the bridge is not ready.
  Future<String?> getCurrentReadingPosition() async {
    final web = _web;
    if (web == null || !_jsReady) {
      return _lastPosition?.encode();
    }
    try {
      final result = await web.evaluateJavascript(
          source: 'window.readerApi.getPosition()');
      final s = _stringResult(result);
      if (s == null || s.isEmpty) return _lastPosition?.encode();
      final decoded = ReadingPosition.decode(s);
      if (decoded != null) _lastPosition = decoded;
      return s;
    } catch (e) {
      debugPrint('ReaderCore getPosition failed: $e');
      return _lastPosition?.encode();
    }
  }

  /// Jumps to a location in the book.
  ///
  /// [location] accepts anything [ReadingPosition.decode] understands, plus
  /// an optional `"anchor"` key for `#fragment` targets, and the TOC
  /// locators produced by [ReaderTocEntry.locator].
  Future<void> goto(String location) async {
    final parsed = _parseLocation(location);
    if (parsed == null) {
      debugPrint('ReaderCore.goto: cannot interpret "$location"');
      return;
    }
    final (chapter, element, anchor) = parsed;
    final anchorArg =
        anchor == null || anchor.isEmpty ? 'null' : jsonEncode(anchor);
    await _eval(
        'window.readerApi.goto($chapter, $element, $anchorArg)');
  }

  /// Convenience overload for programmatic jumps.
  Future<void> gotoPosition(ReadingPosition position, {String? anchor}) async {
    final loc = jsonEncode(<String, dynamic>{
      'chapter': position.chapter,
      'element': position.element,
      if (anchor != null && anchor.isNotEmpty) 'anchor': anchor,
    });
    await goto(loc);
  }

  // -------------------------------------------------------------------------

  (int, int, String?)? _parseLocation(String location) {
    final pos = ReadingPosition.decode(location);
    if (pos == null) return null;
    String? anchor;
    try {
      final decoded = jsonDecode(location);
      if (decoded is Map<String, dynamic>) {
        final a = decoded['anchor'];
        if (a is String && a.isNotEmpty) anchor = a;
      }
    } catch (_) {}
    return (pos.chapter, pos.element, anchor);
  }

  Future<void> _eval(String source) async {
    if (_web == null || !_jsReady) {
      _queuedSources.add(source);
      return;
    }
    await _rawEval(source);
  }

  Future<void> _rawEval(String source) async {
    try {
      await _web?.evaluateJavascript(source: source);
    } catch (e) {
      debugPrint('ReaderCore eval failed: $e');
    }
  }

  Future<void> _flushQueue() async {
    if (_queuedSources.isEmpty) return;
    final queued = List<String>.of(_queuedSources);
    _queuedSources.clear();
    for (final source in queued) {
      await _rawEval(source);
    }
  }

  /// Normalizes JS eval results that may arrive JSON-string-encoded.
  static String? _stringResult(dynamic result) {
    if (result == null) return null;
    if (result is String) {
      var s = result;
      if (s.length >= 2 && s.startsWith('"') && s.endsWith('"')) {
        try {
          final inner = jsonDecode(s);
          if (inner is String) s = inner;
        } catch (_) {}
      }
      return s;
    }
    if (result is Map || result is List) {
      try {
        return jsonEncode(result);
      } catch (_) {
        return null;
      }
    }
    return result.toString();
  }
}
