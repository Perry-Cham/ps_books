import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdfrx/pdfrx.dart';
import './reflow/reader_core/models/reader_theme.dart' as core;
import './reflow/reader_core/reader_core.dart'
    hide ReaderTheme, ReaderThemeData;
import 'package:url_launcher/url_launcher.dart';

import './comic_reader.dart';
import './docxReader.dart';
import './pdfReader.dart';
import './pptReader.dart';
import '../models/reader_destination.dart';
import '../services/reader_utils.dart' as progress;
import 'package:ps_books/core/settings/theme.dart';

/// The type-dispatching reader widget.
///
/// The reflowable formats (EPUB, FB2, MOBI/AZW3) are rendered by the unified
/// layered engine in `lib/reader_core/` (parsers → models → shelf server →
/// skeleton renderer). PDF, DOCX, comics and slideshows keep their dedicated
/// engines.
class Reader extends ConsumerStatefulWidget {
  const Reader({
    super.key,
    required this.type,
    required this.path,
    required this.id,
    this.page,
    this.position,
    this.isSecondary = false,
    this.immersiveController,
    this.onCloseSecondary,
    this.onThemeChanged,
  });

  final String path;
  final String type;
  final int id;
  final int? page;
  final String? position;
  final bool isSecondary;
  final ValueListenable<bool>? immersiveController;
  final VoidCallback? onCloseSecondary;
  final void Function(ReaderTheme theme)? onThemeChanged;

  @override
  ConsumerState<Reader> createState() => ReaderWidgetState();
}

class ReaderWidgetState extends ConsumerState<Reader>
    implements DestinationCapable {
  final PdfViewerController controller = PdfViewerController();

  final GlobalKey<State<StatefulWidget>> _pdfKey = GlobalKey();

  /// Controller for the unified reader engine (epub / fb2 / mobi).
  final ReaderController _readerController = ReaderController();

  double _fontSize = 16;
  ReadingMode _readingMode = ReadingMode.scroll;

  /// Cached file-bytes future so rebuilds (hover, theme changes) never
  /// re-read the file or remount the reader.
  Future<Uint8List>? _bytesFuture;

  @override
  void initState() {
    super.initState();
    _readerController
      ..onPositionChanged = saveCorePosition
      ..onExternalLink = _openExternalLink;
  }

  Future<void> _openExternalLink(Uri uri) async {
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e) {
      debugPrint('Reader: could not open external link $uri: $e');
    }
  }

  ReaderTheme _currentReaderTheme = ReaderTheme.light;

  bool _isHovering = false;

  bool get _usesCoreEngine =>
      widget.type == 'epub' ||
      widget.type == 'fb2' ||
      widget.type == 'mobi' ||
      widget.type == 'azw3';

  bool get _isReflowable => _usesCoreEngine;

  @override
  void dispose() {
    super.dispose();
  }

  Future<void> savePDFProgress() async {
    await progress.savePdfProgress(
      bookId: widget.id,
      page: controller.pageNumber,
      totalPages: controller.pageCount,
    );
  }

  void saveComicPage(double page) {
    progress.saveComicPage(bookId: widget.id, page: page);
  }

  void saveComicProgress(double progressFraction) {
    progress.saveComicProgress(bookId: widget.id, progress: progressFraction);
  }

  /// Persists the unified engine's `(chapter, element)` position for every
  /// reflowable format.
  void saveCorePosition(ReadingPosition position, double progressFraction) {
    switch (widget.type) {
      case 'epub':
        progress.saveEpubPosition(
          bookId: widget.id,
          positionJson: position.encode(),
        );
        progress.saveEpubProgress(bookId: widget.id, progress: progressFraction);
        break;
      case 'fb2':
        progress.saveFb2Progress(
          bookId: widget.id,
          position: position.chapter,
          progress: progressFraction,
        );
        break;
      case 'mobi':
      case 'azw3':
        progress.saveMobiProgress(
          bookId: widget.id,
          cfi: position.encode(),
          progress: progressFraction,
        );
        break;
      default:
        break;
    }
  }

  Future<void> saveProgress() async {
    if (widget.type == 'pdf') {
      await savePDFProgress();
    }
  }

  /// The initial position string handed to the unified engine.
  ///
  /// * EPUB/MOBI: whatever is stored in the `cfi` column — the engine's
  ///   [ReadingPosition.decode] also understands the legacy
  ///   `{chapterIndex, paragraphIndex}` shapes.
  /// * FB2: the stored int becomes `{"chapter":n}` (legacy values were flat
  ///   list indices; after the first save the chapter semantics take over).
  String? get _initialCorePosition {
    final raw = widget.position;
    if (raw == null || raw.isEmpty) return null;
    if (widget.type == 'fb2') {
      final n = int.tryParse(raw.trim());
      if (n == null) return null;
      return '{"chapter":$n}';
    }
    return raw;
  }

  @override
  Future<List<ReaderDestination>> getDestinations() async {
    if (!_usesCoreEngine) return const <ReaderDestination>[];
    List<ReaderDestination> map(List<ReaderTocEntry> entries, int depth) {
      return [
        for (final e in entries)
          ReaderDestination(
            label: e.title,
            locator: e.locator,
            level: depth,
            children: map(e.children, depth + 1),
          ),
      ];
    }

    return map(_readerController.getToc(), 0);
  }

  @override
  Future<void> goToDestination(ReaderDestination destination) async {
    if (!_usesCoreEngine) return;
    await _readerController.goto(destination.locator);
  }

  Widget _coreBookReader(BookType type) {
    return BookReaderView(
      fileBytes: _cachedBytes!,
      bookType: type,
      controller: _readerController,
      initialPosition: _initialCorePosition,
      initialTheme: _toCoreTheme(_currentReaderTheme),
      initialMode: _readingMode,
      fontSize: _fontSize,
    );
  }

  Uint8List? _cachedBytes;

  Widget checkWidget() {
    if (widget.type == 'pdf') {
      return PDF(
        key: _pdfKey,
        path: widget.path,
        controller: controller,
        page: widget.page ?? 1,
        immersiveController: widget.immersiveController,
      );
    } else if (_usesCoreEngine) {
      final type = BookType.tryParse(widget.type);
      if (type == null) {
        return Center(child: Text('Unsupported file: ${widget.type}'));
      }
      _bytesFuture ??= File(widget.path).readAsBytes();
      return FutureBuilder<Uint8List>(
        future: _bytesFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          } else if (snapshot.hasData) {
            _cachedBytes = snapshot.data!;
            return _coreBookReader(type);
          } else {
            return Center(
                child: Text(snapshot.error?.toString() ?? 'An error occurred'));
          }
        },
      );
    } else if (widget.type == 'docx') {
      return FutureBuilder<Uint8List>(
        future: File(widget.path).readAsBytes(),
        builder: (context, snapshot) {
          if (snapshot.hasData) {
            return DocxReader(bytes: snapshot.data!);
          } else if (snapshot.connectionState == ConnectionState.waiting) {
            return const Text("Loading...");
          } else {
            return const Text("An Error has occured");
          }
        },
      );
    } else if (widget.type == 'cbz' ||
        widget.type == 'cbt' ||
        widget.type == 'cbw' ||
        widget.type == 'cbr') {
      return FutureBuilder<Uint8List>(
        future: File(widget.path).readAsBytes(),
        builder: (context, snapshot) {
          if (snapshot.hasData) {
            return ComicReaderPage(
              fileBytes: snapshot.data!,
              filename: widget.path.split(Platform.pathSeparator).last,
              onPageChanged: saveComicPage,
              onProgressChanged: saveComicProgress,
              initialPage: (widget.page ?? 1) - 1,
            );
          } else if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          } else {
            return const Center(child: Text("An Error has occured"));
          }
        },
      );
    } else if (widget.type == 'pptx') {
      return FutureBuilder<Uint8List>(
        future: File(widget.path).readAsBytes(),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          } else if (snapshot.hasData) {
            return PptReader(bytes: snapshot.data!);
          } else {
            return const Center(child: Text('An error occurred'));
          }
        },
      );
    } else {
      debugPrint('Unsupported file type: ${widget.type}');
      return Center(child: Text('Unsupported file: ${widget.type}'));
    }
  }

  void showSettings() => _showSettings();

  void _showSettings() {
    String currentTheme = _currentReaderTheme == ReaderTheme.dark
        ? 'dark'
        : _currentReaderTheme == ReaderTheme.sepia
            ? 'sepia'
            : 'light';
    double currentFontSize = _fontSize;
    String currentScrollMode =
        _readingMode == ReadingMode.page ? 'page' : 'scroll';

    showModalBottomSheet(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            return Container(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Reader Settings',
                    style: Theme.of(ctx).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 24),
                  Opacity(
                    opacity: _isReflowable ? 1.0 : 0.4,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Font Size'),
                        Row(
                          children: [
                            IconButton(
                              icon: const Icon(Icons.remove),
                              onPressed: _isReflowable
                                  ? () {
                                      _changeFontSize(-2);
                                      currentFontSize = _fontSize;
                                      setModalState(() {});
                                    }
                                  : null,
                            ),
                            Text('${currentFontSize.round()}'),
                            IconButton(
                              icon: const Icon(Icons.add),
                              onPressed: _isReflowable
                                  ? () {
                                      _changeFontSize(2);
                                      currentFontSize = _fontSize;
                                      setModalState(() {});
                                    }
                                  : null,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Opacity(
                    opacity: _isReflowable ? 1.0 : 0.4,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Scroll Mode'),
                        DropdownButton<String>(
                          value: currentScrollMode,
                          items: const [
                            DropdownMenuItem(
                              value: 'scroll',
                              child: Text('Scroll'),
                            ),
                            DropdownMenuItem(
                              value: 'page',
                              child: Text('Page'),
                            ),
                          ],
                          onChanged: _isReflowable
                              ? (val) {
                                  if (val != null) {
                                    _setScrollMode(val);
                                    currentScrollMode = val;
                                    setModalState(() {});
                                  }
                                }
                              : null,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Theme'),
                      DropdownButton<String>(
                        value: currentTheme,
                        items: const [
                          DropdownMenuItem(
                            value: 'light',
                            child: Text('Light'),
                          ),
                          DropdownMenuItem(value: 'dark', child: Text('Dark')),
                          DropdownMenuItem(
                            value: 'sepia',
                            child: Text('Sepia'),
                          ),
                        ],
                        onChanged: (val) {
                          if (val != null) {
                            _setTheme(val);
                            currentTheme = val;
                            setModalState(() {});
                          }
                        },
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  void _changeFontSize(double delta) {
    if (!_usesCoreEngine) return;
    _fontSize = (_fontSize + delta).clamp(10.0, 32.0);
    _readerController.setFontSize(_fontSize);
  }

  void _setScrollMode(String mode) {
    if (!_usesCoreEngine) return;
    _readingMode =
        mode == 'page' ? ReadingMode.page : ReadingMode.scroll;
    _readerController.setReadingMode(_readingMode);
  }

  void _setTheme(String theme) {
    final readerTheme = theme == 'dark'
        ? ReaderTheme.dark
        : theme == 'sepia'
            ? ReaderTheme.sepia
            : ReaderTheme.light;

    _currentReaderTheme = readerTheme;
    widget.onThemeChanged?.call(readerTheme);

    if (_usesCoreEngine) {
      _readerController.changeTheme(_toCoreTheme(readerTheme));
    }
  }

  core.ReaderTheme _toCoreTheme(ReaderTheme theme) {
    switch (theme) {
      case ReaderTheme.sepia:
        return core.ReaderTheme.sepia;
      case ReaderTheme.dark:
        return core.ReaderTheme.dark;
      case ReaderTheme.light:
        return core.ReaderTheme.light;
    }
  }

  @override
  Widget build(BuildContext context) {
    final content = checkWidget();
    if (!widget.isSecondary) return content;

    return MouseRegion(
      onEnter: (_) => setState(() => _isHovering = true),
      onExit: (_) => setState(() => _isHovering = false),
      child: Stack(
        children: [
          content,
          Positioned(
            top: 8,
            right: 8,
            child: AnimatedOpacity(
              opacity: _isHovering ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 200),
              child: Material(
                elevation: _isHovering ? 4 : 0,
                borderRadius: BorderRadius.circular(20),
                color: Theme.of(
                  context,
                ).colorScheme.surface.withValues(alpha: 0.9),
                child: IconButton(
                  icon: const Icon(Icons.close, size: 20),
                  onPressed: _closeSecondary,
                  tooltip: 'Close reader',
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _closeSecondary() async {
    await saveProgress();
    widget.onCloseSecondary?.call();
  }
}
