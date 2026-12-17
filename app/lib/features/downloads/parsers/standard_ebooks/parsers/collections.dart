import 'package:dio/dio.dart';
import 'package:html/parser.dart' as html_parser;

/// A collection from standardebooks.org/collections
class StebCollection {
  final String title;
  final String url;

  const StebCollection({required this.title, required this.url});

  @override
  String toString() => title;
}

/// The pager scraped from a Standard Ebooks results page.
///
/// Standard Ebooks renders:
/// ```html
/// <nav class="pagination" aria-label="Pagination">
///   <a aria-disabled="true">Back</a>                     <!-- no prev on page 1 -->
///   <ol><li><a aria-current="page" href="#">1</a></li>
///       <li><a href="/ebooks?page=2&amp;query=x">2</a></li></ol>
///   <a href="/ebooks?page=2&amp;query=x" rel="next">Next</a>
/// </nav>
/// ```
/// so "has next / has previous" is derived from the `rel` links the site
/// itself renders — this is the parser-specific detection required by
/// `PaginationCapable`.
class StebPageContext {
  final int currentPage;
  final String? nextUrl;
  final String? prevUrl;

  const StebPageContext({
    required this.currentPage,
    this.nextUrl,
    this.prevUrl,
  });

  bool get hasNext => nextUrl != null;
  bool get hasPrevious => prevUrl != null;
}

// ─────────────────────────────────────────────────────────────
// Parser — pure functions, exported for testing
// ─────────────────────────────────────────────────────────────

/// Parse the pager on a Standard Ebooks list page. Returns null when the
/// page carries no pagination nav (single page of results).
StebPageContext? parsePager(String htmlContent) {
  final document = html_parser.parse(htmlContent);
  final nav = document.querySelector('nav.pagination');
  if (nav == null) return null;

  // Current page: the <a aria-current="page"> inside the ordered list.
  int current = 1;
  final currentEl = nav.querySelector('ol a[aria-current="page"]');
  final currentText = currentEl?.text.trim() ?? '';
  if (currentText.isNotEmpty) {
    current = int.tryParse(currentText) ?? 1;
  }

  // rel=next / rel=prev anchors — the site only renders them when the
  // neighbouring page exists.
  final nextEl = nav.querySelector('a[rel="next"]');
  final prevEl = nav.querySelector('a[rel="prev"]');

  return StebPageContext(
    currentPage: current,
    nextUrl: nextEl?.attributes['href'],
    prevUrl: prevEl?.attributes['href'],
  );
}

/// Parse the /collections page to get all available collections.
List<StebCollection> parseCollectionsPage(String htmlContent) {
  final document = html_parser.parse(htmlContent);
  final collections = <StebCollection>[];

  // Collection links are in <a href="/collections/...">
  for (final a in document.querySelectorAll('a[href^="/collections/"]')) {
    final href = a.attributes['href'] ?? '';
    final title = a.text.trim();
    if (href.isEmpty || title.isEmpty) continue;

    collections.add(StebCollection(
      title: title,
      url: href.startsWith('http') ? href : 'https://standardebooks.org$href',
    ));
  }

  return collections;
}

/// Shared li → entry conversion for the ebooks list / collection pages.
StebBookEntry? _parseBookListItem(dynamic el) {
  final titleEl = el.querySelector("p a span[property='schema:name']");
  final authorEl = el.querySelector("p.author a span[property='schema:name']");

  String title = titleEl?.text.trim() ?? 'Unknown Title';
  String author = '';
  if (authorEl != null) {
    author = authorEl.text.trim();
    title = '$title - $author';
  }

  final linkEl = el.querySelector("a[property='schema:url']");
  final detailPath = linkEl?.attributes['href'];
  if (detailPath == null) return null;
  final detailUrl = detailPath.startsWith('http')
      ? detailPath
      : 'https://standardebooks.org$detailPath';

  final imageEl = el.querySelector("img[property='schema:image']");
  final imagePath = imageEl?.attributes['src'];
  final imageUrl = imagePath != null
      ? (imagePath.startsWith('http') ? imagePath : 'https://standardebooks.org$imagePath')
      : null;

  return StebBookEntry(
    title: title,
    author: author,
    detailUrl: detailUrl,
    coverUrl: imageUrl,
  );
}

/// Parse the /collections/<name> page to get books in that collection.
/// The page uses the same structure as the main ebooks page:
/// ol.ebooks-list li[typeof='schema:Book']
List<StebBookEntry> parseCollectionBooks(String htmlContent) {
  final document = html_parser.parse(htmlContent);
  final books = <StebBookEntry>[];

  for (final el in document.querySelectorAll(
    "ol.ebooks-list li[typeof='schema:Book']",
  )) {
    final entry = _parseBookListItem(el);
    if (entry != null) books.add(entry);
  }

  return books;
}

/// Parse the /ebooks search page (normal mode), including pagination.
class StebSearchPage {
  final List<StebBookEntry> books;
  final StebPageContext? pager;

  const StebSearchPage({required this.books, this.pager});
}

/// Parse a /ebooks page (search results or the plain list).
StebSearchPage parseSearchPage(String htmlContent) {
  final document = html_parser.parse(htmlContent);
  final books = <StebBookEntry>[];

  for (final el in document.querySelectorAll(
    "ol.ebooks-list li[typeof='schema:Book']",
  )) {
    final entry = _parseBookListItem(el);
    if (entry != null) books.add(entry);
  }

  return StebSearchPage(books: books, pager: parsePager(htmlContent));
}

/// Backwards-compatible helper: just the books of a search page.
List<StebBookEntry> parseSearchResults(String htmlContent) =>
    parseSearchPage(htmlContent).books;

class StebBookEntry {
  final String title;
  final String author;
  final String detailUrl;
  final String? coverUrl;

  const StebBookEntry({
    required this.title,
    required this.author,
    required this.detailUrl,
    this.coverUrl,
  });
}

// ─────────────────────────────────────────────────────────────
// Scraper
// ─────────────────────────────────────────────────────────────

class StebCollectionsScraper {
  final Dio _dio;

  StebCollectionsScraper({Dio? dio}) : _dio = dio ?? Dio();

  static const String baseUrl = 'https://standardebooks.org';

  /// Pager of the most recent [searchBooks] call — the provider class reads
  /// this to implement [PaginationCapable].
  StebPageContext? lastSearchPager;

  /// Search for books matching [query] (normal mode). [page] is 1-based and
  /// is forwarded to the site's `page` query parameter.
  Future<List<StebBookEntry>> searchBooks({
    required String query,
    int page = 1,
  }) async {
    try {
      final response = await _dio.get(
        '$baseUrl/ebooks',
        queryParameters: {
          'query': query,
          if (page > 1) 'page': page,
        },
      );
      final result = parseSearchPage(response.data);
      lastSearchPager = result.pager;
      return result.books;
    } catch (e) {
      print('Error searching Standard Ebooks: $e');
      return [];
    }
  }

  /// Fetch an arbitrary result URL (used by next/previous page navigation —
  /// the URL comes straight from the site's own pager links).
  Future<List<StebBookEntry>> fetchPage({required String url}) async {
    try {
      final target = url.startsWith('http') ? url : '$baseUrl$url';
      final response = await _dio.get(target);
      final result = parseSearchPage(response.data);
      lastSearchPager = result.pager;
      return result.books;
    } catch (e) {
      print('Error fetching Standard Ebooks page $url: $e');
      return [];
    }
  }

  /// Get all collections from /collections.
  Future<List<StebCollection>> getCollections() async {
    try {
      final response = await _dio.get('$baseUrl/collections');
      return parseCollectionsPage(response.data);
    } catch (e) {
      print('Error fetching Standard Ebooks collections: $e');
      return [];
    }
  }

  /// Get all books in a collection.
  Future<List<StebBookEntry>> getCollectionBooks({
    required String collectionUrl,
  }) async {
    try {
      final url = collectionUrl.startsWith('http')
          ? collectionUrl
          : '$baseUrl$collectionUrl';
      final response = await _dio.get(url);
      return parseCollectionBooks(response.data);
    } catch (e) {
      print('Error fetching Standard Ebooks collection: $e');
      return [];
    }
  }

  /// Get the download link for a specific book from its detail page.
  Future<String?> getDownloadLink(String detailUrl) async {
    try {
      final response = await _dio.get(detailUrl);
      final document = html_parser.parse(response.data);
      final link = document.querySelector(
        "a.epub[property='schema:contentUrl']",
      );
      if (link != null) {
        final href = link.attributes['href'];
        return href!.startsWith('http')
            ? href
            : '$baseUrl$href?source=download';
      }
    } catch (e) {
      print('Error fetching detail page $detailUrl: $e');
    }
    return null;
  }

  /// Standard Ebooks gates file downloads behind an interstitial: the
  /// `/downloads/<book>.epub` URL returns an HTML page ("Your Download Has
  /// Started!") whose meta-refresh carries the REAL file URL with a one-time
  /// `download-token`:
  ///
  /// ```html
  /// <meta http-equiv="refresh" content="0; url=/ebooks/.../book.epub?download-token=...">
  /// ```
  ///
  /// Fetching the plain `/downloads/` link with a downloader would store an
  /// HTML page, so the resolver follows this hop exactly once per download
  /// (the site warns that hammering the tokenized link bans the IP for 24h —
  /// one token request per real download matches what a browser does).
  Future<String?> resolveDownloadToken(String downloadUrl) async {
    try {
      final response = await _dio.get(downloadUrl);
      final contentType = response.headers.value('content-type') ?? '';
      if (!contentType.contains('html')) {
        // Already the file itself (e.g. cached/CDN behaviour) — use as-is.
        return downloadUrl;
      }
      final document = html_parser.parse(response.data);
      final meta = document.querySelector('meta[http-equiv="refresh"]');
      final content = meta?.attributes['content'] ?? '';
      final match =
          RegExp(r'url=(.+)$', caseSensitive: false).firstMatch(content);
      if (match == null) return null;
      final target =
          match.group(1)!.trim().replaceAll("'", '').replaceAll('"', '');
      return target.startsWith('http') ? target : '$baseUrl$target';
    } catch (e) {
      print('Error resolving download token for $downloadUrl: $e');
      return null;
    }
  }

  void dispose() {
    _dio.close(force: true);
  }
}
