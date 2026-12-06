/// The unified layered reader engine for ps_books.
///
/// Layout ( Foliate-style: each layer has its own parser, but presents the
/// book in a format the renderer inherently understands ):
///
/// * `models/`   — the normalized, format-agnostic book model.
/// * `parsers/`  — one parser per format (mobi/azw3, epub, fb2) plus the
///   normalization passes (URL rewriting, CSS rewriting, default styles).
/// * `server/`   — the in-memory shelf/shelf_router book server.
/// * `renderer/` — the skeleton page, the JS bridge, the InAppWebView widget
///   and the reader controller.
library;

export 'models/book_type.dart';
export 'models/reader_book.dart';
export 'models/reader_resource.dart';
export 'models/reader_section.dart';
export 'models/reader_theme.dart';
export 'models/reader_toc_entry.dart';
export 'models/reading_mode.dart';
export 'models/reading_position.dart';

export 'parsers/book_parser.dart';

export 'renderer/book_reader_view.dart';
export 'renderer/reader_controller.dart';
export 'renderer/skeleton.dart' show buildSkeletonHtml;

export 'server/book_server.dart';
