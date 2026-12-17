import 'dart:io';

import 'package:dio/dio.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:ps_books/features/downloads/models/download_book.dart';

// NOTE: this parser used to import `package:flutter/cupertino.dart` (for
// debugPrint) and pull in kindle_unpack + database code through
// handleMobiDownload. Both are gone: the parser layer is pure Dart and the
// MOBI→EPUB conversion concern lives in the app's download services. That is
// what allows this file to be executed and tested with the plain Dart SDK.

final String url = "https://libgen.li";
final List<String> mirrors = [
  "https://libgen.gs",
  "https://libgen.la",
  "https://libgen.vg",
  "https://libgen.bz",
];

final _dio = Dio();

/// One page of libgen "files" search results plus the parser's own
/// pagination verdict.
///
/// Libgen renders **no pager markup** — it paginates purely with the
/// `page=N` query parameter. Detection is therefore parser specific: when a
/// result page comes back completely full (rows == requested result size)
/// the parser concludes that a following page exists.
class LibgenSearchPage {
  final List<DownloadBook> books;
  final int page;
  final int requestedResultSize;
  final int rowCount;

  const LibgenSearchPage({
    required this.books,
    required this.page,
    required this.requestedResultSize,
    required this.rowCount,
  });

  bool get likelyHasNextPage => rowCount >= requestedResultSize;
}

class LibgenFilesScraper {
  /// The mirror that actually served the last successful search. Download
  /// pages (ads.php / get.php) must be fetched from the same mirror, so the
  /// resolver reuses this instead of always hitting libgen.li.
  static String? _activeMirror;

  static Future<Dio> get dio async => _dio;

  /// Search the libgen files section. [page] is 1-based; [resultsPerPage]
  /// maps to libgen's `res` parameter. NOTE: the mirrors cap anonymous result
  /// pages at 25 rows regardless of `res`, so 25 is the effective page size
  /// the pagination heuristic aligns with.
  static Future<LibgenSearchPage?> searchPage(
    String query, {
    int page = 1,
    int resultsPerPage = 25,
  }) async {
    final htmlDoc = await _fetchSearchHtml(query, page: page, res: resultsPerPage);
    if (htmlDoc == null) return null;

    final results = htmlDoc.querySelectorAll("#tablelibgen tbody tr");
    // Fall back to all rows when the table has no explicit tbody.
    final rawRows = results.isNotEmpty
        ? results
        : htmlDoc.querySelectorAll("#tablelibgen tr");
    if (rawRows.isEmpty) return null;

    final List<Map<String, dynamic>> bookMaps = [];
    for (var el in rawRows) {
      final book = _convertToMap(el);
      if (book != null) {
        bookMaps.add(book);
      }
    }

    // Heuristic input: raw result rows (the site's actual page fill), not
    // the shape-filtered book count.
    final rowCount = rawRows.length;

    // Fetch download links in BATCHES to avoid rate limits and IP bans.
    const int batchSize = 5;
    final List<DownloadBook> books = [];

    for (int i = 0; i < bookMaps.length; i += batchSize) {
      final end = (i + batchSize).clamp(0, bookMaps.length);
      final batch = bookMaps.sublist(i, end);

      final batchResults = await Future.wait(
        batch.map((book) async {
          String? href = book['href'];
          String? downloadLink;
          try {
            if (href != null && href.startsWith('/ads.php?')) {
              downloadLink = await resolveAdsLink(href);
            } else if (href != null && href.isNotEmpty) {
              downloadLink = "$_base$href";
            }
          } catch (e) {
            _log("Failed to fetch download link for ${book['title']}: $e");
          }
          book['href'] = downloadLink;
          return DownloadBook.fromMap(book);
        }),
      );

      books.addAll(batchResults.whereType<DownloadBook>());

      // Small delay between batches to further avoid rate limits.
      if (i + batchSize < bookMaps.length) {
        await Future.delayed(const Duration(milliseconds: 500));
      }
    }

    return LibgenSearchPage(
      books: books,
      page: page,
      requestedResultSize: resultsPerPage,
      rowCount: rowCount,
    );
  }

  /// Legacy entry point kept so existing callers get plain results.
  static Future<List<DownloadBook>?> search(String query) async =>
      (await searchPage(query))?.books;

  /// Fetch the search page, trying the base URL first and then every mirror.
  /// A mirror is also rejected when it serves an unrelated page (e.g. a bare
  /// nginx placeholder) — that page parses but has no results table.
  static Future<dynamic> _fetchSearchHtml(
    String query, {
    required int page,
    required int res,
  }) async {
    final candidates = <String>[url, ...mirrors];
    for (final base in candidates) {
      try {
        final response = await _dio.get(
          base,
          queryParameters: {
            'req': query,
            'columns[]': ['t', 'a', 's', 'y', 'p', 'i'],
            'objects[]': ['f', 'e', 's', 'a', 'p', 'w'],
            'topics[]': ['l', 'c', 'f', 'r', 's'],
            'res': res,
            'filesuns': 'all',
            if (page > 1) 'page': page,
          },
        );
        final document = html.parse(response.data);
        if (document.querySelector("#tablelibgen") != null) {
          _activeMirror = base;
          return document;
        }
        _log("Mirror $base returned a page without a results table");
      } catch (e) {
        _log("Failed on mirror $base: $e");
        continue;
      }
    }
    return null;
  }

  static String get _base => _activeMirror ?? url;

  /// Absolute-ify any link the site hands out. Handles three shapes:
  ///  * already absolute (https://...)
  ///  * rooted ("/ads.php?...")
  ///  * relative without slash ("ads.php?md5=..." — libgen.la edition pages)
  static String _absolute(String href) {
    if (href.startsWith('http')) return href;
    if (href.startsWith('/')) return '$_base$href';
    return '$_base/$href';
  }

  /// Resolve an /ads.php?md5=... link into a direct download URL.
  ///
  /// Two mirror layouts exist:
  ///  * libgen.li renders the file link inside `<div id="main">`.
  ///  * libgen.la / several other mirrors link a `get.php?md5=...&key=...`
  ///    URL instead.
  /// Both are handled; the request goes to the mirror that served the search.
  static Future<String?> resolveAdsLink(String adsHref) async {
    final response = await _dio.get(_absolute(adsHref));
    final page = html.parse(response.data);

    final mainLink = page.querySelector("#main a")?.attributes['href'];
    if (mainLink != null) {
      return _absolute(mainLink);
    }

    final getLink = page.querySelector('a[href*="get.php?md5="]')?.attributes['href'];
    if (getLink != null) {
      return getLink.startsWith('http') ? getLink : "$_base/$getLink";
    }

    return null;
  }

  /// Resolve an edition page (edition.php?id=...) into a direct file URL.
  ///
  /// Series/issue results point at edition pages, not files. The strategy:
  ///  1. try the structured file-variant table (libgen.li layout),
  ///  2. fall back to the first `/ads.php?md5=` link on the page (works on
  ///     libgen.la comics editions), then resolve that ads page.
  static Future<String?> resolveEditionLink(String editionHref) async {
    final href = _absolute(editionHref);
    try {
      final response = await _dio.get(href);
      final page = html.parse(response.data);

      final variantRows = page.querySelectorAll('#tablelibgen tbody > tr');
      for (final row in variantRows) {
        final libgenLink =
            row.querySelector('a[data-original-title="libgen"]')?.attributes['href'];
        if (libgenLink != null && libgenLink.isNotEmpty) {
          return _absolute(libgenLink);
        }
      }

      final adsLink =
          page.querySelector('a[href*="ads.php?md5="]')?.attributes['href'];
      if (adsLink != null) {
        return await resolveAdsLink(adsLink);
      }
    } catch (e) {
      _log("Failed to resolve edition $editionHref: $e");
    }
    return null;
  }

  static void _log(String message) {
    // Pure-Dart friendly logging; no flutter imports here.
    stdout.writeln('[libgen] $message');
  }

  static Map<String, dynamic>? _convertToMap(dom.Element el) {
    List<dom.Element> data = el.querySelectorAll("td");
    if (data.isEmpty) return null;

    final bool isFileRow = data[0].attributes['colspan'] != null;

    if (isFileRow) {
      // Shape A: colspan title cell + pages/size/ext/mirrors
      if (data.length < 5) return null;

      final titleSpan = data[0].querySelector('span[data-toggle="tooltip"]');
      final title = titleSpan?.text.trim() ?? '';

      return {
        "title": title,
        "isbn": null,
        "year": "",
        "size": data[2].text.trim(),
        "extension": data[3].text.trim(),
        "href": data[4].querySelector("[title='libgen']")?.attributes['href'],
        "language": "",
      };
    } else {
      // Shape B: full 9-column "book/edition" row
      if (data.length < 9) return null;

      List<dom.Element> titles = data[0].querySelectorAll(
        "a[data-html='true']",
      );
      List<String> candidates = [];
      for (var el in titles) {
        var j = el.text.trim();
        if (j.isNotEmpty) candidates.add(j);
      }

      final String cellText = data[0].text;
      final isbnRegex = RegExp(r'\b\d{13}\b|\b\d{9}[\dXx]\b');
      final foundIsbns = isbnRegex
          .allMatches(cellText)
          .map((m) => m.group(0)!)
          .toList();

      return {
        "title": composeTitle(data[0], data[7]),
        "isbn": foundIsbns.isNotEmpty ? foundIsbns : null,
        "year": data[3].text.trim(),
        "size": data[6].text.trim(),
        "extension": data[7].text.trim(),
        "href": data[8].querySelector("[title='libgen']")?.attributes['href'],
        "language": data[4].text.trim(),
      };
    }
  }
}

String extractTitle(dom.Element titleCell) {
  // The "real" title is the data-html anchor that is NOT inside <b>
  // (the one inside <b> is the issue/volume tag, e.g. "#2 1994-mar").
  final allTitleAnchors = titleCell.querySelectorAll("a[data-html='true']");
  String title = '';
  for (final a in allTitleAnchors) {
    final insideBold = a.parent?.localName == 'b';
    final text = a.text.trim();
    if (!insideBold && text.isNotEmpty) {
      title = text;
      return title;
    }
  }

  // Fallback: if there's no anchor outside <b> (no separate real title),
  // use the series name from the first plain <a> in <b>, or the issue tag.
  if (title.isEmpty) {
    final seriesAnchor = titleCell.querySelector('b > a:not([data-html])');
    title = seriesAnchor?.text.trim() ?? '';
    return title;
  }
  title = allTitleAnchors.first.text.trim();
  return title;
}

String? extractIssue(dom.Element titleCell) {
  final allTitleAnchors = titleCell.querySelectorAll("a[data-html='true']");
  for (var text in allTitleAnchors) {
    if (text.parent?.localName == 'b') return text.text;
  }
  return null;
}

String composeTitle(dom.Element titleCell, dom.Element extensionCell) {
  final title = extractTitle(titleCell);
  String? issue;
  final comicsFormats = ["cbz", "cbr", "cbt"];
  if (comicsFormats.contains(extensionCell.text.trim())) {
    issue = extractIssue(titleCell);
  }
  if (issue == null) {
    return title;
  } else {
    return "$title: $issue";
  }
}
