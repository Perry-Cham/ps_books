import 'dart:convert';

/// A node of the book's table of contents.
///
/// [sectionIndex] pins the entry to a position in the reading order at parse
/// time, so no path matching is needed when the user taps an entry. The
/// controller exposes TOC locators as position strings
/// (`{"chapter":n}`) so `ReaderController.goto` can jump straight to them.
class ReaderTocEntry {
  const ReaderTocEntry({
    required this.title,
    required this.sectionIndex,
    this.anchor,
    this.children = const [],
  });

  final String title;

  /// Index into [ReaderBook.sections] this entry jumps to.
  final int sectionIndex;

  /// Optional `#fragment` inside the section document.
  final String? anchor;

  final List<ReaderTocEntry> children;

  /// The position string a controller's `goto` method accepts for this entry.
  String get locator {
    final map = <String, dynamic>{'chapter': sectionIndex};
    if (anchor != null && anchor!.isNotEmpty) {
      map['anchor'] = anchor;
    }
    return jsonEncode(map);
  }

  /// Depth-first flattening used by UI widgets that render a flat list.
  List<(ReaderTocEntry, int)> flatten([int depth = 0]) => <(ReaderTocEntry, int)>[
        (this, depth),
        for (final c in children) ...c.flatten(depth + 1),
      ];

  static List<(ReaderTocEntry, int)> flattenAll(List<ReaderTocEntry> entries,
          [int depth = 0]) =>
      <(ReaderTocEntry, int)>[
        for (final e in entries) ...e.flatten(depth),
      ];

  @override
  String toString() => 'ReaderTocEntry($title -> section $sectionIndex)';
}
