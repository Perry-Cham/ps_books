import 'download_book.dart';

/// A search result / catalogue entry that the download UI can render on a card.
///
/// Everything the Discover page displays — plain book results, libgen series,
/// manga titles — is normalised into a [SeriesModel] so the grid, the series
/// detail view and the database stay uniform. When such a book is actually
/// downloaded from a series or a catalogue it is filed under a `Series` row
/// ("Series Book") purely for display purposes; see
/// `download/services/series_registry.dart`.
class SeriesModel extends DownloadBook {
  final String? id;
  @override
  final String title;
  final String? coverUrl;
  final String detailUrl;

  /// The kind of result this represents. Lets the UI decide which tap
  /// action applies (open chapters/issues vs. direct download) without
  /// string-matching on provider names.
  final SeriesEntryKind kind;

  SeriesModel({
    this.id,
    required this.title,
    this.coverUrl,
    required this.detailUrl,
    this.kind = SeriesEntryKind.singleBook,
  }) : super(
          title: title,
          year: '',
          extension: 'epub',
          href: detailUrl,
          size: '',
          language: 'English',
          isbn: null,
          image: coverUrl,
        );

  @override
  String toString() => '[$id] $title';
}

/// What a [SeriesModel] card actually points at.
enum SeriesEntryKind {
  /// A single downloadable file (direct download on tap).
  singleBook,

  /// A series/collection whose contents must be resolved before downloading
  /// (libgen book series, comic series, manga, catalogues).
  series,
}

/// One volume / issue / chapter inside a series or collection.
class VolumeInfo {
  final String id;
  final String label;
  final String chapterUrl;
  final String? publishedAt;
  final String? parentSeriesId;

  const VolumeInfo({
    required this.id,
    required this.label,
    required this.chapterUrl,
    this.publishedAt,
    this.parentSeriesId,
  });

  @override
  String toString() => label;
}
