/// The book formats the unified reader engine can parse and render.
///
/// One parser exists per [BookType]; each parser normalizes its format into
/// the shared [ReaderBook] model that the renderer understands.
enum BookType {
  /// Amazon Kindle formats — `.mobi`, `.azw`, `.azw3`, `.kf8`.
  /// `mobi` covers both MOBI7 and KF8/AZW3 parsing.
  mobi,

  /// EPUB 2/3.
  epub,

  /// FictionBook 2 (.fb2).
  fb2;

  /// Parses a user/library-facing string such as the `type` column stored by
  /// the app (`'mobi'`, `'azw3'`, `'epub'`, `'fb2'`).
  ///
  /// Returns `null` when the value does not name a supported type.
  static BookType? tryParse(String value) {
    final v = value.trim().toLowerCase();
    switch (v) {
      case 'mobi':
      case 'azw':
      case 'azw3':
      case 'kf8':
      case 'prc':
        return BookType.mobi;
      case 'epub':
        return BookType.epub;
      case 'fb2':
      case 'fbz':
        return BookType.fb2;
      default:
        return null;
    }
  }
}
