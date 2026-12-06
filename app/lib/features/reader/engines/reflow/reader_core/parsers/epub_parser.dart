import 'dart:convert';
import 'dart:typed_data';

import 'package:epub_pro/epub_pro.dart' as epub;

import '../models/reader_book.dart';
import '../models/reader_resource.dart';
import '../models/reader_section.dart';
import '../models/reader_toc_entry.dart';
import 'css_url_rewriter.dart';
import 'html_url_rewriter.dart';
import 'mime_lookup.dart';

/// EPUB adapter built on the workspace's local `epub_pro` package.
///
/// Because the renderer serves chapters as fragments inside one skeleton
/// document, every section's internal URLs are rewritten to root-absolute
/// resource-store paths at parse time; the book's own relative links are
/// resolved against the section's manifest href, so nothing needs to be
/// scanned again at render time.
class EpubParser {
  const EpubParser();

  Future<ReaderBook> parse(Uint8List bytes) async {
    final ref = await epub.EpubReader.openBook(bytes);
    final schema = ref.schema;
    final pkg = schema?.package;
    final manifestItems = pkg?.manifest?.items ?? const <epub.EpubManifestItem>[];
    final spineItems = pkg?.spine?.items ?? const <epub.EpubSpineItemRef>[];

    // ------------------------------------------------------------------
    // 1) Resource store keyed by manifest href.
    // ------------------------------------------------------------------
    final resources = <String, ReaderResource>{};
    final knownPaths = <String>{};
    for (final item in manifestItems) {
      final href = item.href;
      if (href == null || href.isEmpty) continue;
      knownPaths.add(href);
    }

    // CSS first — sections need the list of stylesheets for the skeleton.
    final cssPaths = <String>[];
    for (final item in manifestItems) {
      final href = item.href;
      if (href == null || href.isEmpty) continue;
      final mime = (item.mediaType ?? '').toLowerCase();
      final isCss = mime.contains('css') || href.toLowerCase().endsWith('.css');
      if (!isCss) continue;
      try {
        final file = ref.content?.allFiles[href];
        if (file == null) continue;
        final raw = Uint8List.fromList(await file.readContentAsBytes());
        final text = utf8.decode(raw, allowMalformed: true);
        final rewritten = CssUrlRewriter.rewrite(
          text,
          cssPath: href,
          knownPaths: knownPaths,
          resolve: (p) => _resolveKey(p, knownPaths),
        );
        final bytes = Uint8List.fromList(utf8.encode(rewritten));
        resources[href] = ReaderResource(
          path: href,
          mimeType: 'text/css; charset=utf-8',
          bytes: bytes,
        );
        cssPaths.add(href);
      } catch (_) {
        // Skip broken stylesheets rather than failing the whole book.
      }
    }

    // ------------------------------------------------------------------
    // 2) Spine → sections; normalize each content document.
    // ------------------------------------------------------------------
    final manifestById = <String, epub.EpubManifestItem>{
      for (final it in manifestItems)
        if (it.id != null) it.id!: it,
    };

    final sections = <ReaderSection>[];
    final sectionDocs = <_EpubDoc>[];
    var index = 0;
    for (final spineItem in spineItems) {
      final idRef = spineItem.idRef;
      final item = idRef == null ? null : manifestById[idRef];
      final href = item?.href;
      if (href == null || href.isEmpty) continue;
      final file = ref.content?.allFiles[href];
      if (file == null) continue;

      String rawHtml;
      try {
        final raw = Uint8List.fromList(await file.readContentAsBytes());
        rawHtml = utf8.decode(raw, allowMalformed: true);
      } catch (_) {
        continue;
      }

      final normalized = HtmlNormalizer.normalize(
        rawHtml: rawHtml,
        sourcePath: href,
        knownPaths: knownPaths,
      );
      final padded = index.toString().padLeft(4, '0');
      final canonicalPath = 'section$padded.html';

      sectionDocs.add(_EpubDoc(
        originalHref: href,
        canonicalPath: canonicalPath,
        fragment: normalized.fragment,
        document: _wrapDocument(normalized.document, cssPaths),
      ));
      sections.add(ReaderSection(
        index: index,
        path: canonicalPath,
        fragment: normalized.fragment,
        title: _titleFromHtml(rawHtml),
      ));
      index++;
    }

    // Register the normalized sections under their canonical names, and keep
    // aliases under the original manifest hrefs so internal links and the
    // TOC's `contentFileName` resolve against either name.
    for (final doc in sectionDocs) {
      resources[doc.canonicalPath] = ReaderResource(
        path: doc.canonicalPath,
        mimeType: 'text/html; charset=utf-8',
        bytes: Uint8List.fromList(utf8.encode(doc.document)),
      );
      resources[doc.originalHref] = ReaderResource(
        path: doc.originalHref,
        mimeType: 'text/html; charset=utf-8',
        bytes: Uint8List.fromList(utf8.encode(doc.document)),
      );
    }

    // ------------------------------------------------------------------
    // 3) Images / fonts / everything else.
    // ------------------------------------------------------------------
    final allFiles = ref.content?.allFiles;
    if (allFiles != null) {
      for (final entry in allFiles.entries) {
        final href = entry.key;
        if (resources.containsKey(href)) continue;
        final mime = (entry.value.contentMimeType ?? '').toLowerCase();
        final isText = mime.contains('html') ||
            mime.contains('xhtml') ||
            mime.contains('css') ||
            mime.contains('xml') ||
            mime.contains('ncx') ||
            mime.contains('dtbook');
        if (isText) continue; // non-spine text files are not rendered
        try {
          final raw = Uint8List.fromList(await entry.value.readContentAsBytes());
          var path = href;
          var bytes = raw;
          final lower = href.toLowerCase();
          final isFont = lower.endsWith('.ttf') ||
              lower.endsWith('.otf') ||
              lower.endsWith('.ttc') ||
              lower.endsWith('.woff') ||
              lower.endsWith('.woff2');
          final isCssFile = mime.contains('css') || lower.endsWith('.css');
          if (isCssFile) {
            final text = utf8.decode(raw, allowMalformed: true);
            final rewritten = CssUrlRewriter.rewrite(
              text,
              cssPath: href,
              knownPaths: knownPaths,
              resolve: (p) => _resolveKey(p, knownPaths),
            );
            bytes = Uint8List.fromList(utf8.encode(rewritten));
            if (!cssPaths.contains(href)) cssPaths.add(href);
          }
          if (isFont && !knownPaths.contains(path)) {
            knownPaths.add(path);
          }
          if (!knownPaths.contains(path)) knownPaths.add(path);
          resources[path] = ReaderResource(
            path: path,
            mimeType: mimeForPath(path),
            bytes: bytes,
          );
          // Alias for URL-encoded hrefs, so incoming request paths resolve.
          final decoded = Uri.decodeFull(href);
          if (decoded != href && !resources.containsKey(decoded)) {
            resources[decoded] = resources[path]!;
          }
        } catch (_) {
          // Ignore unreadable auxiliary files.
        }
      }
    }

    // ------------------------------------------------------------------
    // 4) TOC from the NCX/nav hierarchy.
    // ------------------------------------------------------------------
    // `epub_pro` hands TOC entries a URI-decoded contentFileName; manifest
    // hrefs may be URL-encoded. Map every spelling to the spine index.
    final hrefToSection = <String, int>{};
    void addHrefMapping(String href, int idx) {
      hrefToSection[href] = idx;
      try {
        final decoded = Uri.decodeFull(href);
        hrefToSection.putIfAbsent(decoded, () => idx);
      } catch (_) {}
    }

    // Canonical section names…
    for (final s in sections) {
      addHrefMapping(s.path, s.index);
    }
    // …and the original manifest hrefs the TOC entries point at.
    for (var i = 0; i < sectionDocs.length && i < sections.length; i++) {
      addHrefMapping(sectionDocs[i].originalHref, sections[i].index);
    }
    // Every spelling also acts as a request-path alias for internal links.
    final aliases = Map<String, int>.from(hrefToSection);
    final toc = _tocTree(
      ref.getChapters(),
      hrefToSection,
      knownPaths,
    );
    // ------------------------------------------------------------------
    // 5) Cover.
    // ------------------------------------------------------------------
    String? coverPath;
    for (final item in manifestItems) {
      final props = (item.properties ?? '').split(RegExp(r'\s+'));
      if (props.contains('cover-image')) {
        final href = item.href;
        if (href != null && resources.containsKey(href)) {
          coverPath = href;
          break;
        }
      }
    }
    coverPath ??= _coverFromMeta(manifestItems, resources);

    return ReaderBook(
      title: ref.title ?? 'Untitled',
      author: ref.author,
      sections: sections,
      resources: resources,
      toc: toc,
      coverPath: coverPath,
      cssPaths: cssPaths,
      sectionAliases: aliases,
    );
  }

  // ---------------------------------------------------------------------------

  List<ReaderTocEntry> _tocTree(
    List<epub.EpubChapterRef> chapters,
    Map<String, int> hrefToSection,
    Set<String> knownPaths,
  ) {
    final out = <ReaderTocEntry>[];
    for (final c in chapters) {
      final href = c.contentFileName;
      if (href == null || href.isEmpty) continue;
      var idx = hrefToSection[href] ?? -1;
      if (idx < 0) {
        try {
          idx = hrefToSection[Uri.decodeFull(href)] ?? -1;
        } catch (_) {}
      }
      if (idx < 0) {
        final key = _resolveKey(href, knownPaths);
        if (key != null) idx = hrefToSection[key] ?? -1;
      }
      if (idx < 0) continue;
      out.add(ReaderTocEntry(
        title: c.title ?? 'Untitled',
        sectionIndex: idx,
        anchor: (c.anchor == null || c.anchor!.isEmpty) ? null : c.anchor,
        children: _tocTree(c.subChapters, hrefToSection, knownPaths),
      ));
    }
    return out;
  }

  String? _coverFromMeta(
    List<epub.EpubManifestItem> manifestItems,
    Map<String, ReaderResource> resources,
  ) {
    for (final item in manifestItems) {
      if ((item.id ?? '').toLowerCase() == 'cover-image' ||
          (item.id ?? '').toLowerCase() == 'cover') {
        final href = item.href;
        if (href != null && resources.containsKey(href)) return href;
      }
    }
    return null;
  }

  String? _resolveKey(String path, Set<String> knownPaths) {
    if (path.isEmpty) return null;
    var p = path.replaceAll('\\', '/');
    if (knownPaths.contains(p)) return p;
    try {
      final decoded = Uri.decodeFull(p);
      if (knownPaths.contains(decoded)) return decoded;
      final encoded = Uri.encodeFull(p);
      if (knownPaths.contains(encoded)) return encoded;
    } catch (_) {}
    final lower = p.toLowerCase();
    for (final k in knownPaths) {
      if (k.toLowerCase() == lower) return k;
    }
    return null;
  }

  String? _titleFromHtml(String html) {
    final m = RegExp(
      r'<title[^>]*>(.*?)</title>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(html);
    if (m != null) {
      final t = _stripTags(m.group(1) ?? '').trim();
      if (t.isNotEmpty) return t;
    }
    return null;
  }

  static String _stripTags(String s) => s.replaceAll(RegExp(r'<[^>]+>'), '');

  String _wrapDocument(String bodyHtml, List<String> cssPaths) {
    final links = [
      '<link rel="stylesheet" href="/styles/reader-base.css" />',
      for (final p in cssPaths) '<link rel="stylesheet" href="/$p" />',
    ].join('\n');
    return '<!DOCTYPE html>\n<html>\n<head>\n<meta charset="utf-8" />\n'
        '$links\n</head>\n<body>\n'
        '<div id="reader-content">\n$bodyHtml</div>\n</body>\n</html>\n';
  }
}

class _EpubDoc {
  const _EpubDoc({
    required this.originalHref,
    required this.canonicalPath,
    required this.fragment,
    required this.document,
  });
  final String originalHref;
  final String canonicalPath;
  final String fragment;
  final String document;
}
