/// One entry of the reading order ("spine") of a [ReaderBook].
class ReaderSection {
  const ReaderSection({
    required this.index,
    required this.path,
    required this.fragment,
    this.title,
  });

  /// Position within the reading order; equals the position in
  /// [ReaderBook.sections].
  final int index;

  /// Path of the full HTML document resource inside the book's resource
  /// store. Sections use 4-padded index numbering, e.g. `section0000.html`.
  final String path;

  /// The HTML *fragment* (the body content) of this section, with all
  /// internal URLs already normalized to root-absolute server paths and
  /// scripts removed. Served verbatim by the `/get_chapter/<index>` family
  /// of routes and injected into the skeleton by the reader JS.
  final String fragment;

  /// Human readable title (chapter heading), or `null` when the format did
  /// not provide one.
  final String? title;
}
