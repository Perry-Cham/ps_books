import 'package:ps_books/features/library/services/bookToDb.dart';

/// Files a downloaded volume under a `Series` row so the library can display
/// it as a tidy "series book" instead of a loose entry.
///
/// Used for downloads from:
///  * libgen book/comic series (each issue becomes a series book),
///  * manga chapters (each chapter becomes a series book),
///  * Standard Ebooks / Gutenberg catalogue collections (the collection acts
///    as the series — "for the sake of simplicity on the display, books
///    downloaded from a series or a catalogue are still saved as Series
///    Books for display purposes").
///
/// The Series row is upserted by name; the cover is set once.
final _db = BookToDb();

Future<int> registerSeriesBook({
  required String seriesTitle,
  String? coverUrl,
}) async {
  final existing = await _db.getSeriesByName(seriesTitle);
  if (existing != null) {
    if (existing.cover == null && coverUrl != null) {
      await _db.updateSeriesCover(existing.id, coverUrl);
    }
    return existing.id;
  }
  return _db.addSeries(
    seriesTitle,
    cover: coverUrl,
    dateAdded: DateTime.now(),
  );
}
