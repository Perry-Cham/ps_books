import 'dart:convert';

/// A self-contained, serializable reading position.
///
/// The position is (chapter index, element index): the renderer indexes every
/// block-level element of every chapter with a `data-elem-index` attribute,
/// and an `IntersectionObserver` keeps track of which element sits at the top
/// of the viewport. Restoring a position therefore never depends on pixel
/// offsets or scroll fractions, which makes it robust across reflow, font
/// changes and theme switches.
///
/// The wire format is a small JSON string, e.g. `{"chapter":3,"element":42}`.
/// [decode] is deliberately lenient so it also understands aliases
/// (`section`, `chapterIndex`, `paragraph`, `paragraphIndex`, `elementIndex`)
/// and legacy positions written by older engines of this app.
class ReadingPosition {
  const ReadingPosition({required this.chapter, this.element = 0});

  /// Zero-based index of the chapter/section within the book's reading order.
  final int chapter;

  /// Zero-based index of the block-level element within the chapter.
  final int element;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'chapter': chapter,
        'element': element,
      };

  /// Encodes the position to the canonical wire string.
  String encode() => jsonEncode(toJson());

  /// Parses a position string produced by [encode], a TOC locator, or one of
  /// the legacy formats used previously by this app.
  ///
  /// Returns `null` when [raw] is empty, not JSON, or carries no usable keys.
  static ReadingPosition? decode(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    Map<String, dynamic>? map;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map<String, dynamic>) map = decoded;
    } catch (_) {
      map = null;
    }
    // Tolerate a doubly-JSON-encoded string (JS engines occasionally hand
    // back `"\"{...}\""`), and the legacy `chapter:x;element:y` form.
    if (map == null && trimmed.startsWith('"')) {
      try {
        final inner = jsonDecode(trimmed);
        if (inner is String) return _fromLoose(inner);
      } catch (_) {}
    }
    if (map == null) return _fromLoose(trimmed);

    final chapter = _firstInt(map, const [
      'chapter', 'chapterIndex', 'section', 'sectionIndex', 'index',
    ]);
    if (chapter == null) return null;
    final element = _firstInt(map, const [
      'element', 'elementIndex', 'paragraph', 'paragraphIndex', 'para',
    ]);
    return ReadingPosition(chapter: chapter, element: element ?? 0);
  }

  static ReadingPosition? _fromLoose(String raw) {
    final chapter = RegExp(r'chapter\s*[:=]\s*(\d+)', caseSensitive: false)
        .firstMatch(raw)
        ?.group(1);
    final element = RegExp(r'(?:element|paragraph|para)\s*[:=]\s*(\d+)',
            caseSensitive: false)
        .firstMatch(raw)
        ?.group(1);
    if (chapter == null) return null;
    return ReadingPosition(
      chapter: int.parse(chapter),
      element: element == null ? 0 : int.parse(element),
    );
  }

  static int? _firstInt(Map<String, dynamic> map, List<String> keys) {
    for (final k in keys) {
      final v = map[k];
      if (v is int) return v;
      if (v is num) return v.round();
      if (v is String) {
        final p = int.tryParse(v.trim());
        if (p != null) return p;
      }
    }
    return null;
  }

  @override
  String toString() => 'ReadingPosition(${encode()})';

  @override
  bool operator ==(Object other) =>
      other is ReadingPosition &&
      other.chapter == chapter &&
      other.element == element;

  @override
  int get hashCode => Object.hash(chapter, element);
}
