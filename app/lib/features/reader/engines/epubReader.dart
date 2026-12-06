import 'dart:typed_data';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:katbook_epub_reader/katbook_epub_reader.dart';
import 'package:ps_books/features/reader/models/reader_destination.dart';
import 'package:ps_books/core/settings/reader-preferences.dart';

class EpubReaderScreen extends ConsumerStatefulWidget {
  /// EPUB bytes to load (priority 1)
  final Uint8List? epubBytes;

  /// URL of the EPUB to download (priority 2)
  final String? url;

  /// Path of the EPUB asset to load (priority 3)
  final String? assetPath;

  /// Callback called when the user closes the reader
  final VoidCallback? onClose;

  /// Initial reader theme
  final ReaderTheme initialTheme;

  /// Initial font size
  final double initialFontSize;

  /// Width percentage of the screen for content
  final double contentWidthPercent;

  /// Callback when the position changes
  final void Function(ReadingPosition position)? onPositionChanged;

  /// Callback when progress changes
  final void Function(double progress)? onProgressChanged;

  /// Callback when the chapter changes
  final void Function(ChapterNode chapter)? onChapterChanged;

  /// Initial locale of the reader
  final Locale? locale;

  /// Callback when the language changes
  final void Function(Locale locale)? onLocaleChanged;

  /// Show the language selection button
  final bool showLanguageButton;

  /// Show the theme selection button
  final bool showThemeButton;

  //Initial Reader Position
  final ReadingPosition? initialPosition;

  /// Called when the reading mode changes.
  final void Function(ReadingMode mode)? onReadingModeChanged;

  const EpubReaderScreen({
    super.key,
    this.epubBytes,
    this.url,
    this.assetPath,
    this.onClose,
    this.initialTheme = ReaderTheme.light,
    this.initialPosition,
    this.initialFontSize = 16.0,
    this.contentWidthPercent = 0.70,
    this.onPositionChanged,
    this.onReadingModeChanged,
    this.onProgressChanged,
    this.onChapterChanged,
    this.locale,
    this.onLocaleChanged,
    this.showLanguageButton = true,
    this.showThemeButton = true,
  }) : assert(
         epubBytes != null || url != null || assetPath != null,
         'At least one of epubBytes, url, or assetPath must be provided',
       );

  @override
  ConsumerState<EpubReaderScreen> createState() => EpubReaderScreenState();
}

class EpubReaderScreenState extends ConsumerState<EpubReaderScreen>
    implements DestinationCapable {
  final KatbookEpubController _controller = KatbookEpubController();
  final GlobalKey<KatbookEpubReaderState> readerKey =
      GlobalKey<KatbookEpubReaderState>();
  bool _isLoading = true;
  String? _error;

  /// Accès public au controller pour des opérations avancées
  KatbookEpubController get controller => _controller;

  @override
  void initState() {
    super.initState();
    _loadEpub();
    print(widget.initialPosition);
  }

  Future<void> _loadEpub() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      Uint8List? bytes;

      // Priorité 1: bytes directs
      if (widget.epubBytes != null) {
        bytes = widget.epubBytes;
        debugPrint('📂 Loading EPUB from bytes (${bytes!.length} bytes)');
      }
      // Priorité 2: URL
      else if (widget.url != null) {
        debugPrint('📥 Downloading EPUB from: ${widget.url}');
        final response = await http.get(Uri.parse(widget.url!));

        if (response.statusCode != 200) {
          throw Exception('Failed to download: HTTP ${response.statusCode}');
        }

        bytes = response.bodyBytes;
        if (bytes.isEmpty) {
          throw Exception('Downloaded file is empty');
        }
        debugPrint('✅ Downloaded ${bytes.length} bytes');
      }
      // Priorité 3: asset
      else if (widget.assetPath != null) {
        debugPrint('📂 Loading EPUB from assets: ${widget.assetPath}');
        final byteData = await rootBundle.load(widget.assetPath!);
        bytes = byteData.buffer.asUint8List();
      }

      if (bytes == null) {
        throw Exception('No EPUB source provided');
      }

      final success = await _controller.openBook(bytes);
      if (!success) {
        throw Exception(_controller.loadingError ?? 'Failed to parse EPUB');
      }

      debugPrint('✅ EPUB loaded: ${_controller.title}');
    } catch (e) {
      debugPrint('❌ Error: $e');
      _error = e.toString();
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  /// Recharger l'EPUB
  Future<void> reload() => _loadEpub();

  // ---------------------------------------------------------------------------
  // DestinationCapable — lingua franca for the reader shell
  // ---------------------------------------------------------------------------

  /// Maps the katbook `ChapterNode` tree to [ReaderDestination]s.
  ///
  /// The locator is `chapter.startIndex.toString()` — the same int
  /// `KatbookEpubController.jumpToIndex` accepts. This lets the shell's
  /// destinations sheet navigate without knowing anything about EPUBs.
  @override
  Future<List<ReaderDestination>> getDestinations() async {
    return _controller.tableOfContents.map(_chapterToDestination).toList();
  }

  static ReaderDestination _chapterToDestination(ChapterNode chapter) {
    return ReaderDestination(
      label: chapter.title,
      locator: jsonEncode(chapter.toJson()),
      level: chapter.depth,
      children: chapter.children.map(_chapterToDestination).toList(),
    );
  }

  @override
  Future<void> goToDestination(ReaderDestination destination) async {
final decoded = jsonDecode(destination.locator);
  final node = ChapterNode(title: decoded['title'], startIndex: decoded['startIndex']);

  //  if (index == null) return;
    readerKey.currentState?.jumpToChapter(node);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final preferences = ref.watch(epubPrefsProvider);

   return preferences.when(
      data: (prefs) {
        if (_isLoading) {
          return const Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                CircularProgressIndicator(),
                SizedBox(height: 16),
                Text('Loading EPUB...'),
              ],
            ),
          );
        }

        // Show error state
        if (_error != null) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24.0),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(
                    Icons.error_outline,
                    size: 64,
                    color: Colors.red,
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'Error loading EPUB',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(_error!, textAlign: TextAlign.center),
                  const SizedBox(height: 24),
                  ElevatedButton(
                    onPressed: _loadEpub,
                    child: const Text('Try Again'),
                  ),
                  if (widget.onClose != null) ...[
                    const SizedBox(height: 12),
                    TextButton(
                      onPressed: widget.onClose,
                      child: const Text('Go Back'),
                    ),
                  ],
                ],
              ),
            ),
          );
        }
        // Show the EPUB reader
        return KatbookEpubReader(
          key: readerKey,
          controller: _controller,
          initialPosition: widget.initialPosition,

          // Theme and font settings
          initialTheme: widget.initialTheme,
          initialFontSize: widget.initialFontSize,
          initialReadingMode: prefs.getReadingMode(),

          // Layout settings
          contentWidthPercent: widget.contentWidthPercent,
          showAppBar: false,

          // Language settings
          locale: widget.locale,
          showLanguageButton: widget.showLanguageButton,
          showThemeButton: widget.showThemeButton,

          // Callbacks for tracking
          onPositionChanged:
              widget.onPositionChanged ??
              (position) {
                debugPrint(
                  '📖 Position: Chapter ${position.chapterIndex}, '
                  'Paragraph ${position.paragraphIndex}/${position.totalParagraphs}, '
                  'Progress: ${position.progressPercent.toStringAsFixed(1)}%',
                );
              },
          onProgressChanged:
              widget.onProgressChanged ??
              (progress) {
                debugPrint(
                  '📊 Progress: ${(progress * 100).toStringAsFixed(1)}%',
                );
              },
          onChapterChanged:
              widget.onChapterChanged ??
              (chapter) {
                debugPrint(
                  '📑 Chapter: ${chapter.title} (Depth: ${chapter.depth})',
                );
              },
              onReadingModeChanged: (mode) {
                prefs.setReadingMode(mode);
                print(mode);
              },
          onLocaleChanged:
              widget.onLocaleChanged ??
              (locale) {
                debugPrint('🌐 Language changed to: ${locale.languageCode}');
              },
        );
      },

      error: (error, stackTrace) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24.0),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.error_outline, size: 64, color: Colors.red),
                const SizedBox(height: 16),
                const Text(
                  'Error loading EPUB',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Text(_error!, textAlign: TextAlign.center),
                const SizedBox(height: 24),
                ElevatedButton(
                  onPressed: _loadEpub,
                  child: const Text('Try Again'),
                ),
                if (widget.onClose != null) ...[
                  const SizedBox(height: 12),
                  TextButton(
                    onPressed: widget.onClose,
                    child: const Text('Go Back'),
                  ),
                ],
              ],
            ),
          ),
        );
      },
      loading: () {
        return const Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 16),
              Text('Loading EPUB...'),
            ],
          ),
        );
      },
    );
  }
}


