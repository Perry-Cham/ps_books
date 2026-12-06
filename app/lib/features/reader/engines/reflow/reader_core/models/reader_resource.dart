import 'dart:typed_data';

/// A serve-able blob living in the book's unified resource store.
///
/// Sections (HTML documents), stylesheets, images and fonts are all
/// [ReaderResource]s addressed by path — the reading order is expressed
/// separately by [ReaderBook.sections].
class ReaderResource {
  const ReaderResource({required this.path, required this.mimeType, required this.bytes});

  /// Store key, e.g. `part0003.xhtml`, `OEBPS/Text/ch1.xhtml`,
  /// `images/cover.jpg`, `styles/fb2-default.css`.
  ///
  /// Paths use `/` separators and no leading slash.
  final String path;

  /// MIME type the book server responds with, e.g. `text/html; charset=utf-8`.
  final String mimeType;

  final Uint8List bytes;
}
