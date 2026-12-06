/// How the renderer lays out the book inside the WebView.
enum ReadingMode {
  /// Continuous vertical scrolling. Chapters are appended/prepended around
  /// the viewport on demand so scrolling never "ends" at a chapter seam.
  scroll,

  /// Horizontal pagination implemented with CSS multi-column layout,
  /// `overflow-x: auto` and `scroll-snap-type: x mandatory`.
  page;

  /// Serializes to the string used inside the skeleton config and the
  /// reading-position payload (`'scroll'` / `'page'`).
  String get value => this == ReadingMode.page ? 'page' : 'scroll';

  static ReadingMode fromValue(String? value) =>
      value == 'page' ? ReadingMode.page : ReadingMode.scroll;
}
