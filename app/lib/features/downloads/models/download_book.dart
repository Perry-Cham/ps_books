/// A single downloadable file entry as returned by a site search.
///
/// This used to live in `models/book_data.dart` next to [BookData] (the
/// metadata model produced by `helpers/book_processor.dart`). It now lives
/// inside the download feature because it is download-specific.
class DownloadBook {
  final String title;
  final String? year;
  final String extension;
  final String href;
  final String size;
  List<String>? isbn;
  final String language;
  final String? image;

  DownloadBook({
    required this.title,
    required this.year,
    required this.extension,
    required this.href,
    required this.size,
    required this.language,
    required this.isbn,
    this.image,
  });

  static DownloadBook? fromMap(Map<String, dynamic> book) {
    String ext = (book['extension'] ?? "").toString().toLowerCase();
    if ((ext != "pdf" &&
            ext != "epub" &&
            ext != "fb2" &&
            ext != "mobi" &&
            ext != "cbz" &&
            ext != "cbt" &&
            ext != "cbw" &&
            ext != 'azw3' &&
            ext != 'cbr') ||
        book['href'] == null) {
      return null;
    } else {
      return DownloadBook(
        extension: book['extension'],
        year: book['year'],
        title: book['title'],
        href: book['href'],
        size: book['size'],
        isbn: book['isbn'],
        language: book['language'],
        image: book['image'],
      );
    }
  }
}
