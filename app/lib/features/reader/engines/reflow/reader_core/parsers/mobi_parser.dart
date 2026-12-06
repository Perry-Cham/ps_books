import 'dart:convert';
import 'dart:typed_data';

import 'package:kindle_unpack/kindle_unpack.dart' as ku;

import '../models/reader_book.dart';
import '../models/reader_resource.dart';
import '../models/reader_section.dart';
import '../models/reader_toc_entry.dart';
import 'css_url_rewriter.dart';
import 'html_url_rewriter.dart';
import 'mime_lookup.dart';
import 'text_decoder.dart';

/// MOBI / AZW3 adapter built on the workspace's local `kindle_unpack`
/// package.
///
/// `KindleBook.fromBytes` hands us KF8 chapters as reconstructed XHTML parts
/// and classic MOBI7 as one monolithic part. This parser:
///
/// * rewrites Kindle's `recindex="N"` image references to resource paths
///   (`recindex` is 1-based within the image block, the extracted names are
///   0-based — the off-by-one convention KindleUnpack itself uses),
/// * attaches the book's CSS flows as served stylesheets,
/// * transcodes CP1252 parts to UTF-8 once, at open time,
/// * splits the MOBI7 monolith at every `<mbp:pagebreak/>` into virtual
///   chapters, so the TOC and progress behave like a KF8 book,
/// * registers images, fonts and CSS in the unified resource store.
class MobiParser {
  const MobiParser();

  Future<ReaderBook> parse(Uint8List bytes) async {
    final book = ku.KindleBook.fromBytes(bytes);
    final resources = <String, ReaderResource>{};
    final knownPaths = <String>{};

    // ------------------------------------------------------------------
    // Images — `resources/imageNNNNN.ext`; build the blockIndex→name map
    // used by the recindex rewrite.
    // ------------------------------------------------------------------
    final blockIndexByName = <int, String>{};
    for (final img in book.images.all) {
      blockIndexByName[img.blockIndex] = img.name;
      final path = 'resources/${img.name}';
      knownPaths.add(path);
      resources[path] = ReaderResource(
        path: path,
        mimeType: mimeForPath(path),
        bytes: img.data,
      );
    }

    // ------------------------------------------------------------------
    // CSS flows — served, never inlined (keeps url() refs working).
    // ------------------------------------------------------------------
    final cssPaths = <String>[];
    final cssFlows = book.flows?.ofKind(ku.FlowKind.css) ?? const <ku.FlowSection>[];
    for (var i = 0; i < cssFlows.length; i++) {
      final flow = cssFlows[i];
      final path = 'styles/style${(i + 1).toString().padLeft(4, '0')}.css';
      var css = _decodeText(flow.bytes, book.mobi.textEncoding);
      css = CssUrlRewriter.rewrite(
        css,
        cssPath: path,
        knownPaths: knownPaths,
        resolve: (p) => _resolveKindlePath(p, knownPaths),
      );
      knownPaths.add(path);
      resources[path] = ReaderResource(
        path: path,
        mimeType: 'text/css; charset=utf-8',
        bytes: Uint8List.fromList(utf8.encode(css)),
      );
      cssPaths.add(path);
    }

    // ------------------------------------------------------------------
    // Fonts (already deobfuscated by kindle_unpack).
    // ------------------------------------------------------------------
    for (var i = 0; i < book.fonts.length; i++) {
      final f = book.fonts[i];
      final path = 'fonts/font${i.toString().padLeft(4, '0')}.${f.format.extension}';
      knownPaths.add(path);
      resources[path] = ReaderResource(
        path: path,
        mimeType: mimeForPath(path),
        bytes: Uint8List.fromList(f.payload),
      );
    }

    // ------------------------------------------------------------------
    // Sections. KF8: one per part. MOBI7: split the monolith at
    // <mbp:pagebreak/>.
    // ------------------------------------------------------------------
    final sections = <ReaderSection>[];
    final docs = <_MobiDoc>[];
    var index = 0;

    final isMobi7 = book.parts.length <= 1 && book.flows == null;
    for (final part in book.parts) {
      final html = _decodeText(part.bytes, book.mobi.textEncoding);
      final chunks =
          isMobi7 ? _splitAtPagebreaks(html) : <String>[html];
      for (final chunk in chunks) {
        final normalized = HtmlNormalizer.normalize(
          rawHtml: chunk,
          sourcePath: 'part${part.fileNumber.toString().padLeft(4, '0')}.xhtml',
          knownPaths: knownPaths,
          blockIndexByName: blockIndexByName,
        );
        if (normalized.fragment.trim().isEmpty) continue;
        final padded = index.toString().padLeft(4, '0');
        final path = 'section$padded.html';
        final title = HtmlNormalizer.firstHeadingText(chunk) ??
            _titleTag(chunk) ??
            'Section ${index + 1}';
        docs.add(_MobiDoc(path: path, document: _wrapDocument(normalized.document, cssPaths)));
        sections.add(ReaderSection(
          index: index,
          path: path,
          fragment: normalized.fragment,
          title: title,
        ));
        index++;
      }
    }
    if (sections.isEmpty) {
      // Extremely defensive: never hand back a book that cannot open.
      final normalized = HtmlNormalizer.normalize(
        rawHtml: '<p></p>',
        sourcePath: 'part0000.xhtml',
        knownPaths: knownPaths,
      );
      resources['section0000.html'] = ReaderResource(
        path: 'section0000.html',
        mimeType: 'text/html; charset=utf-8',
        bytes: Uint8List.fromList(utf8.encode(_wrapDocument(normalized.document, cssPaths))),
      );
      sections.add(const ReaderSection(
        index: 0,
        path: 'section0000.html',
        fragment: '<p></p>',
        title: 'Empty book',
      ));
    }
    for (final d in docs) {
      resources[d.path] = ReaderResource(
        path: d.path,
        mimeType: 'text/html; charset=utf-8',
        bytes: Uint8List.fromList(utf8.encode(d.document)),
      );
    }

    // ------------------------------------------------------------------
    // TOC — one entry per section, titled by its first heading.
    // ------------------------------------------------------------------
    final toc = [
      for (final s in sections)
        ReaderTocEntry(title: s.title ?? 'Section ${s.index + 1}', sectionIndex: s.index),
    ];

    final cover = book.images.cover;
    final authors = book.exth?.authors ?? const <String>[];

    return ReaderBook(
      title: book.title,
      author: authors.isEmpty ? null : authors.join(', '),
      sections: sections,
      resources: resources,
      toc: toc,
      coverPath: cover == null ? null : 'resources/${cover.name}',
      cssPaths: cssPaths,
    );
  }

  // ---------------------------------------------------------------------------

  static String _decodeText(Uint8List bytes, int textEncoding) =>
      textEncoding == 65001
          ? utf8.decode(bytes, allowMalformed: true)
          : BookTextDecoder.decodeCp1252(bytes);

  static final RegExp _pagebreak =
      RegExp(r'<mbp:pagebreak\s*/?>', caseSensitive: false);

  /// Splits the MOBI7 monolith into virtual chapters. Each chunk is parsed
  /// (and thereby seam-repaired) individually by the normalizer.
  static List<String> _splitAtPagebreaks(String html) => html.split(_pagebreak);

  static String? _titleTag(String html) {
    final m = RegExp(
      r'<title[^>]*>(.*?)</title>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(html);
    if (m == null) return null;
    final t = (m.group(1) ?? '').replaceAll(RegExp(r'<[^>]+>'), '').trim();
    return t.isEmpty ? null : t;
  }

  static String? _resolveKindlePath(String path, Set<String> knownPaths) {
    if (path.isEmpty) return null;
    var p = path.replaceAll('\\', '/');
    if (p.startsWith('/')) p = p.substring(1);
    if (knownPaths.contains(p)) return p;
    final base = p.split('/').last.toLowerCase();
    for (final k in knownPaths) {
      if (k.toLowerCase() == base) return k;
    }
    final lower = p.toLowerCase();
    for (final k in knownPaths) {
      if (k.toLowerCase() == lower) return k;
    }
    return null;
  }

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

class _MobiDoc {
  const _MobiDoc({required this.path, required this.document});
  final String path;
  final String document;
}
