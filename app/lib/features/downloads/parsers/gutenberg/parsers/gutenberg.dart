import 'package:dio/dio.dart';
import 'package:html/parser.dart' as html_parser;

/// A single book found on Project Gutenberg.
class GutenbergBook {
  final String id;
  final String title;
  final String? author;
  final String? coverUrl;
  final String detailUrl;
  final String? downloadUrl;

  const GutenbergBook({
    required this.id,
    required this.title,
    this.author,
    this.coverUrl,
    required this.detailUrl,
    this.downloadUrl,
  });

  @override
  String toString() => '[$id] $title${author != null ? ' by $author' : ''}';
}

/// A collection (bookshelf) on Project Gutenberg.
class GutenbergCollection {
  final String id;
  final String title;
  final String url;

  const GutenbergCollection({
    required this.id,
    required this.title,
    required this.url,
  });

  @override
  String toString() => '[$id] $title';
}

/// The pager scraped from a Gutenberg search / bookshelf page.
///
/// Gutenberg's pager markup has changed shape over the years; rather than
/// hard-coding one selector, detection accepts any of the patterns the site
/// has used:
///
///  1. standard `a[rel="next"]` / `a[rel="prev"]` anchors,
///  2. anchors whose visible text is "Next" / "Previous" (optionally with
///     the → / ← arrows Gutenberg appends), pointing at a `page=` href.
///
/// When neither anchor exists the page is treated as the last one.
class GutenbergPageContext {
  final int currentPage;
  final String? nextUrl;
  final String? prevUrl;

  const GutenbergPageContext({
    required this.currentPage,
    this.nextUrl,
    this.prevUrl,
  });

  bool get hasNext => nextUrl != null;
  bool get hasPrevious => prevUrl != null;
}

/// Thrown when Gutenberg returns an unexpected response.
class GutenbergException implements Exception {
  final String message;
  final int? statusCode;
  const GutenbergException(this.message, {this.statusCode});

  @override
  String toString() =>
      'GutenbergException: $message${statusCode != null ? ' (Status: $statusCode)' : ''}';
}

// ─────────────────────────────────────────────────────────────
// HTTP Client
// ─────────────────────────────────────────────────────────────

Dio _createHttpClient({int timeoutSeconds = 30}) {
  return Dio(BaseOptions(
    connectTimeout: Duration(seconds: timeoutSeconds),
    receiveTimeout: Duration(seconds: timeoutSeconds),
    sendTimeout: Duration(seconds: timeoutSeconds),
    headers: {
      'User-Agent':
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36',
      'Accept':
          'text/html,application/xhtml+xml,application/xml;q=0.9,image/webp,*/*;q=0.8',
      'Accept-Language': 'en-US,en;q=0.9',
    },
    validateStatus: (status) => status != null && status < 500,
  ));
}

// ─────────────────────────────────────────────────────────────
// Parser — pure functions, exported for testing
// ─────────────────────────────────────────────────────────────

/// Detect the pager on a Gutenberg results/bookshelf page.
/// Pure function so it can be tested against fixtures.
GutenbergPageContext? parseGutenbergPager(String htmlContent) {
  final document = html_parser.parse(htmlContent);
  final anchors = document.querySelectorAll('a');

  String? nextUrl;
  String? prevUrl;

  // Pattern 1: rel="next" / rel="prev".
  for (final a in anchors) {
    final rel = (a.attributes['rel'] ?? '').toLowerCase();
    if (rel == 'next') nextUrl ??= a.attributes['href'];
    if (rel == 'prev') prevUrl ??= a.attributes['href'];
  }

  // Pattern 2: text-based next/previous anchors. Gutenberg labels its pager
  // links "Next →" / "← Previous"; the href may or may not carry an explicit
  // `page=` parameter (bookshelf pagers often link the base URL for "first").
  bool looksLike(String text, RegExp pattern) => pattern.hasMatch(text.trim());

  final nextText = RegExp(r'^(next\b|→|»)', caseSensitive: false);
  final prevText = RegExp(r'^(prev(ious)?\b|←|«|back\b)', caseSensitive: false);

  for (final a in anchors) {
    final href = a.attributes['href'] ?? '';
    if (href.isEmpty) continue;
    final text = a.text.trim();

    if (nextUrl == null && looksLike(text, nextText)) {
      nextUrl = href;
    } else if (prevUrl == null && looksLike(text, prevText)) {
      prevUrl = href;
    }
  }

  // Current page: prefer an aria-current / active anchor; otherwise infer
  // from the neighbouring page links (a prev link to page N means we are on
  // page N+1, a next link to page N means we are on page N-1). When nothing
  // can be inferred the parser's own page counter is used instead (the
  // provider class tracks it).
  int current = 1;
  final currentEl =
      document.querySelector('a[aria-current="page"], .pagination .active a');
  final currentText = currentEl?.text.trim() ?? '';
  final parsed = int.tryParse(currentText);
  if (parsed != null) {
    current = parsed;
  } else {
    // Fall back to the page= number inside the prev/next hrefs: a prev link
    // to page N means we are on page N+1.
    final prevHref = prevUrl ?? nextUrl;
    final match = RegExp(r'[?&]page=(\d+)').firstMatch(prevHref ?? '');
    if (prevUrl != null && match != null) {
      current = (int.tryParse(match.group(1)!) ?? 0) + 1;
    } else if (nextUrl != null) {
      final m2 = RegExp(r'[?&]page=(\d+)').firstMatch(nextUrl);
      if (m2 != null) current = (int.tryParse(m2.group(1)!) ?? 2) - 1;
    }
  }

  if (nextUrl == null && prevUrl == null) return null;

  return GutenbergPageContext(
    currentPage: current,
    nextUrl: nextUrl,
    prevUrl: prevUrl,
  );
}

/// Parse the bookshelf index page at /ebooks/bookshelf/
/// Returns a list of all collections found in the "All Reading Lists" section.
List<GutenbergCollection> parseCollectionsPage(String htmlContent) {
  final document = html_parser.parse(htmlContent);
  final collections = <GutenbergCollection>[];

  // The "All Reading Lists" section has links like /ebooks/bookshelf/82
  final bookshelfLinks = document.querySelectorAll(
    'div.bookshelves a[href*="/ebooks/bookshelf/"]',
  );

  for (final link in bookshelfLinks) {
    final href = link.attributes['href'] ?? '';
    final title = link.attributes['title'] ?? link.text.trim();
    if (href.isEmpty || title.isEmpty) continue;

    // Extract the numeric ID from /ebooks/bookshelf/82
    final idMatch = RegExp(r'/ebooks/bookshelf/(\d+)').firstMatch(href);
    if (idMatch == null) continue;

    collections.add(GutenbergCollection(
      id: idMatch.group(1)!,
      title: title,
      url: href.startsWith('http')
          ? href
          : 'https://www.gutenberg.org$href',
    ));
  }

  return collections;
}

/// Parse a bookshelf page (e.g. /ebooks/bookshelf/82) or search results page.
/// Both use the same `<li class="booklink">` structure.
List<GutenbergBook> parseBookList(String htmlContent) {
  final document = html_parser.parse(htmlContent);
  final books = <GutenbergBook>[];

  for (final li in document.querySelectorAll('li.booklink')) {
    try {
      final link = li.querySelector('a.link');
      if (link == null) continue;

      final href = link.attributes['href'] ?? '';
      if (href.isEmpty) continue;

      // Extract book ID from /ebooks/1342
      final idMatch = RegExp(r'/ebooks/(\d+)').firstMatch(href);
      if (idMatch == null) continue;
      final id = idMatch.group(1)!;

      final titleSpan = link.querySelector('span.title');
      final subtitleSpan = link.querySelector('span.subtitle');
      final coverImg = link.querySelector('img.cover-thumb');

      final title = titleSpan?.text.trim() ?? '';
      if (title.isEmpty) continue;

      final author = subtitleSpan?.text.trim();
      final coverSrc = coverImg?.attributes['src'];
      final coverUrl = coverSrc != null
          ? (coverSrc.startsWith('http')
              ? coverSrc
              : 'https://www.gutenberg.org$coverSrc')
          : null;

      final detailUrl = href.startsWith('http')
          ? href
          : 'https://www.gutenberg.org$href';

      // Construct the direct epub download URL from the book ID.
      // Gutenberg provides: /ebooks/{id}.epub3.images (with images)
      // and /ebooks/{id}.epub.images (older format)
      final downloadUrl = 'https://www.gutenberg.org/ebooks/$id.epub3.images';

      books.add(GutenbergBook(
        id: id,
        title: title,
        author: author,
        coverUrl: coverUrl,
        detailUrl: detailUrl,
        downloadUrl: downloadUrl,
      ));
    } catch (e) {
      continue;
    }
  }

  return books;
}

/// Parse a search/bookshelf page into books + pager in one shot.
class GutenbergListPage {
  final List<GutenbergBook> books;
  final GutenbergPageContext? pager;

  const GutenbergListPage({required this.books, this.pager});
}

GutenbergListPage parseListPage(String htmlContent) => GutenbergListPage(
      books: parseBookList(htmlContent),
      pager: parseGutenbergPager(htmlContent),
    );

// ─────────────────────────────────────────────────────────────
// Scraper
// ─────────────────────────────────────────────────────────────

class GutenbergScraper {
  late final Dio _dio;

  GutenbergScraper({Dio? dio}) : _dio = dio ?? _createHttpClient();

  /// Pager of the most recent list fetch — the provider class reads this to
  /// implement [PaginationCapable].
  GutenbergPageContext? lastListPager;

  /// Search for books matching [query]. [page] is 1-based.
  Future<List<GutenbergBook>> searchBooks({
    required String query,
    int page = 1,
  }) async {
    try {
      final response = await _dio.get(
        'https://www.gutenberg.org/ebooks/search/',
        queryParameters: {
          'query': query,
          if (page > 1) 'page': page,
        },
      );
      final result = parseListPage(response.data);
      lastListPager = result.pager;
      return result.books;
    } on DioException catch (e) {
      throw GutenbergException(
        'Search request failed: ${e.type.name}',
        statusCode: e.response?.statusCode,
      );
    }
  }

  /// Get all books in a collection (bookshelf). Bookshelves paginate too,
  /// so callers may pass [page].
  Future<List<GutenbergBook>> getCollectionBooks({
    required String collectionUrl,
    int page = 1,
  }) async {
    try {
      final url = collectionUrl.startsWith('http')
          ? collectionUrl
          : 'https://www.gutenberg.org$collectionUrl';
      final response = await _dio.get(
        url,
        queryParameters: {if (page > 1) 'page': page},
      );
      final result = parseListPage(response.data);
      lastListPager = result.pager;
      return result.books;
    } on DioException catch (e) {
      throw GutenbergException(
        'Collection request failed: ${e.type.name}',
        statusCode: e.response?.statusCode,
      );
    }
  }

  /// Fetch an arbitrary results/bookshelf URL (used by next/previous page —
  /// the URL comes straight from the site's own pager links).
  Future<List<GutenbergBook>> fetchPage({required String url}) async {
    try {
      final target = url.startsWith('http') ? url : 'https://www.gutenberg.org$url';
      final response = await _dio.get(target);
      final result = parseListPage(response.data);
      lastListPager = result.pager;
      return result.books;
    } on DioException catch (e) {
      throw GutenbergException(
        'Page request failed: ${e.type.name}',
        statusCode: e.response?.statusCode,
      );
    }
  }

  /// Get all available collections from the bookshelf index.
  Future<List<GutenbergCollection>> getCollections() async {
    try {
      final response = await _dio.get(
        'https://www.gutenberg.org/ebooks/bookshelf/',
      );
      return parseCollectionsPage(response.data);
    } on DioException catch (e) {
      throw GutenbergException(
        'Collections request failed: ${e.type.name}',
        statusCode: e.response?.statusCode,
      );
    }
  }

  void dispose() {
    _dio.close(force: true);
  }
}
