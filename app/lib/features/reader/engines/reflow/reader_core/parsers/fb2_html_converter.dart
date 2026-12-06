import 'dart:convert';
import 'dart:typed_data';

import 'package:xml/xml.dart' as xml;

import '../models/reader_resource.dart';
import 'default_styles.dart';
import 'html_url_rewriter.dart' show HtmlNormalizer;
import 'mime_lookup.dart';
import 'text_decoder.dart' show BookTextDecoder;

/// Converts a FictionBook 2 document into the reader engine's normalized
/// shape, exactly as specified:
///
/// 1. The embedded `<binary>` images are extracted, base64-decoded into
///    bytes and registered as image resources on the book.
/// 2. The content tree is walked and FB2-specific markup (`strong`,
///    `emphasis`, `strikethrough`, the `poem` family, `epigraph`, `cite`,
///    `subtitle`, `empty-line`, …) is converted to plain HTML paragraphs.
/// 3. A default stylesheet is generated and registered as a resource.
/// 4. The normalized HTML is split at every chapter boundary (top-level
///    `<section>` elements) and each chapter is named with 4-padded index
///    numbering (`section0000.html`, `section0001.html`, …) and added as a
///    resource.
/// 5. The TOC is built from the section titles.
class Fb2Parser {
  Fb2Parser._();

  static const String defaultCssPath = 'styles/fb2-default.css';

  /// Parses [bytes] (a full .fb2 file) into normalized pieces.
  ///
  /// Returns the converted sections (fragment + full document per chapter),
  /// the image resources, the TOC entries and book metadata.
  static Fb2ParseResult parse(Uint8List bytes) {
    final text = BookTextDecoder.decode(bytes);
    final doc = xml.XmlDocument.parse(text);

    final resources = <String, ReaderResource>{};
    final imageIdToPath = <String, String>{};

    // --------------------------------------------------------------
    // Pass 1 — extract <binary> payloads into byte resources.
    // --------------------------------------------------------------
    _collectBinaries(doc, resources, imageIdToPath);

    // --------------------------------------------------------------
    // Pass 2 — metadata (title / author / cover).
    // --------------------------------------------------------------
    final description = _firstByLocalName(doc.rootElement, 'description');
    String? title;
    String? author;
    String? coverPath;
    if (description != null) {
      final titleInfo = _firstByLocalName(description, 'title-info');
      if (titleInfo != null) {
        title = _textOf(_firstByLocalName(titleInfo, 'book-title'));
        final authorEl = _firstByLocalName(titleInfo, 'author');
        if (authorEl != null) {
          final first = _textOf(_childByLocalName(authorEl, 'first-name'));
          final last = _textOf(_childByLocalName(authorEl, 'last-name'));
          final middle = _textOf(_childByLocalName(authorEl, 'middle-name'));
          author = [first, middle, last]
              .where((s) => s != null && s.isNotEmpty)
              .join(' ');
          if (author.isEmpty) author = null;
        }
        final coverpage = _firstByLocalName(titleInfo, 'coverpage');
        if (coverpage != null) {
          final img = _firstByLocalName(coverpage, 'image');
          if (img != null) {
            final href = _hrefOf(img);
            if (href != null && href.startsWith('#')) {
              coverPath = imageIdToPath[href.substring(1)];
            }
          }
        }
      }
    }

    // --------------------------------------------------------------
    // Pass 3 — convert bodies, splitting at chapter boundaries.
    // --------------------------------------------------------------
    final sections = <_Fb2Section>[];
    var bodyIndex = 0;
    for (final body in _allByLocalName(doc.rootElement, 'body')) {
      final bodyName = body.getAttribute('name');
      final isNotes = bodyName != null && bodyName.isNotEmpty;
      final bodyTitleEl = _childByLocalName(body, 'title');
      final bodyChildren = body.children
          .whereType<xml.XmlElement>()
          .where((e) => e.localName != 'title')
          .toList();

      final topLevelSections =
          bodyChildren.where((e) => e.localName == 'section').toList();

      if (topLevelSections.isEmpty) {
        // Whole body is one chapter.
        final fragment = _convertChildren(bodyChildren, imageIdToPath);
        sections.add(_Fb2Section(
          fragment: fragment,
          title: _titleTextOf(bodyTitleEl) ??
              (isNotes ? 'Notes' : 'Section ${sections.length + 1}'),
        ));
        bodyIndex++;
        continue;
      }

      // A body-level <title> (rare) becomes its own leading section.
      if (bodyTitleEl != null && !isNotes && bodyIndex == 0) {
        final t = _titleTextOf(bodyTitleEl);
        if (t != null && t.isNotEmpty) {
          sections.add(_Fb2Section(
            fragment: _convertTitle(bodyTitleEl, imageIdToPath, cls: 'fb2-body-title'),
            title: t,
          ));
        }
      }

      for (final section in topLevelSections) {
        final fragment = _convertChildren(
          section.children.whereType<xml.XmlElement>().toList(),
          imageIdToPath,
        );
        sections.add(_Fb2Section(
          fragment: fragment,
          title: _titleTextOf(_childByLocalName(section, 'title')) ??
              'Section ${sections.length + 1}',
        ));
      }
      bodyIndex++;
    }

    // --------------------------------------------------------------
    // Pass 4 — 4-padded section documents + TOC.
    // --------------------------------------------------------------
    final toc = <Fb2TocItem>[];
    final docs = <Fb2SectionDoc>[];
    for (var i = 0; i < sections.length; i++) {
      final s = sections[i];
      final padded = i.toString().padLeft(4, '0');
      final path = 'section$padded.html';
      docs.add(Fb2SectionDoc(
        path: path,
        fragment: s.fragment,
        document: _wrapDocument(s.fragment, title ?? 'Book'),
        title: s.title,
      ));
      toc.add(Fb2TocItem(title: s.title, sectionIndex: i));
    }

    // --------------------------------------------------------------
    // Pass 5 — default stylesheet as a resource.
    // --------------------------------------------------------------
    resources[defaultCssPath] = ReaderResource(
      path: defaultCssPath,
      mimeType: 'text/css; charset=utf-8',
      bytes: Uint8List.fromList(utf8.encode(fb2DefaultCss)),
    );

    return Fb2ParseResult(
      title: (title != null && title.isNotEmpty) ? title : 'Untitled',
      author: author,
      coverPath: coverPath,
      sections: docs,
      resources: resources,
      toc: toc,
    );
  }

  // ---------------------------------------------------------------------------
  // Binary extraction
  // ---------------------------------------------------------------------------

  static void _collectBinaries(
    xml.XmlDocument doc,
    Map<String, ReaderResource> resources,
    Map<String, String> imageIdToPath,
  ) {
    for (final bin in _allByLocalName(doc.rootElement, 'binary')) {
      final id = bin.getAttribute('id') ?? '';
      if (id.isEmpty) continue;
      final contentType = bin.getAttribute('content-type') ?? 'image/jpeg';
      final raw = bin.innerText.replaceAll(RegExp(r'\s+'), '');
      if (raw.isEmpty) continue;
      Uint8List data;
      try {
        data = base64Decode(raw);
      } on FormatException {
        continue;
      }
      if (data.isEmpty) continue;
      final path = 'images/${_sanitizeFileName(id, contentType)}';
      imageIdToPath[id] = path;
      resources[path] = ReaderResource(
        path: path,
        mimeType: mimeForPath(path),
        bytes: data,
      );
    }
  }

  static String _sanitizeFileName(String id, String contentType) {
    var name = id;
    // Strip any leading anchor noise and path separators.
    name = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    if (!RegExp(r'\.[A-Za-z0-9]{2,5}$').hasMatch(name)) {
      final ext = _extensionForContentType(contentType);
      name = '$name$ext';
    }
    return name;
  }

  static String _extensionForContentType(String ct) {
    final c = ct.toLowerCase();
    if (c.contains('png')) return '.png';
    if (c.contains('gif')) return '.gif';
    if (c.contains('bmp')) return '.bmp';
    if (c.contains('svg')) return '.svg';
    if (c.contains('webp')) return '.webp';
    return '.jpg';
  }

  // ---------------------------------------------------------------------------
  // FB2 → HTML conversion
  // ---------------------------------------------------------------------------

  static String _convertChildren(
    List<xml.XmlElement> children,
    Map<String, String> imageIdToPath,
  ) {
    final buf = StringBuffer();
    for (final child in children) {
      buf.write(_convertNode(child, imageIdToPath));
    }
    return buf.toString();
  }

  static String _convertNode(
    xml.XmlElement el,
    Map<String, String> imageIdToPath,
  ) {
    switch (el.localName) {
      case 'p':
        return '<p>${_convertInline(el, imageIdToPath)}</p>\n';
      case 'empty-line':
        return '<p class="fb2-empty-line"></p>\n';
      case 'strong':
        return '<strong>${_convertInline(el, imageIdToPath)}</strong>';
      case 'emphasis':
        return '<em>${_convertInline(el, imageIdToPath)}</em>';
      case 'strikethrough':
        return '<s>${_convertInline(el, imageIdToPath)}</s>';
      case 'sub':
        return '<sub>${_convertInline(el, imageIdToPath)}</sub>';
      case 'sup':
        return '<sup>${_convertInline(el, imageIdToPath)}</sup>';
      case 'code':
        return '<code>${_convertInline(el, imageIdToPath)}</code>';
      case 'style':
        final name = el.getAttribute('name');
        final cls =
            name == null || name.isEmpty ? '' : ' class="fb2-style-$name"';
        return '<span$cls>${_convertInline(el, imageIdToPath)}</span>';
      case 'a':
        final href = _hrefOf(el) ?? '';
        final external =
            href.startsWith('http://') || href.startsWith('https://');
        return '<a href="${HtmlNormalizer.escapeText(
            external ? href : (href.startsWith('#') ? href : '#$href'))}">'
            '${_convertInline(el, imageIdToPath)}</a>';
      case 'image':
        final href = _hrefOf(el);
        if (href == null) return '';
        final id = href.startsWith('#') ? href.substring(1) : href;
        final path = imageIdToPath[id];
        if (path == null) return '';
        return '<img src="/$path" alt="" />\n';
      case 'poem':
        return _convertPoem(el, imageIdToPath);
      case 'stanza':
        return _convertStanza(el, imageIdToPath);
      case 'v':
        return '<p class="fb2-verse">${_convertInline(el, imageIdToPath)}</p>\n';
      case 'text-author':
        return '<p class="fb2-text-author">${_convertInline(el, imageIdToPath)}</p>\n';
      case 'cite':
        return '<blockquote class="fb2-cite">'
            '${_convertChildren(_contentChildren(el), imageIdToPath)}'
            '</blockquote>\n';
      case 'epigraph':
        return '<blockquote class="fb2-epigraph">'
            '${_convertChildren(_contentChildren(el), imageIdToPath)}'
            '</blockquote>\n';
      case 'subtitle':
        return '<p class="fb2-subtitle">${_convertInline(el, imageIdToPath)}</p>\n';
      case 'date':
        return '<p class="fb2-date">${_convertInline(el, imageIdToPath)}</p>\n';
      case 'title':
        return _convertTitle(el, imageIdToPath);
      case 'annotation':
        return '<div class="fb2-annotation">'
            '${_convertChildren(_contentChildren(el), imageIdToPath)}'
            '</div>\n';
      case 'table':
        return _convertTable(el, imageIdToPath);
      case 'section':
        // Nested sections are rendered inline as subsections; only
        // top-level sections become separate chapter files.
        return '<section class="fb2-subsection">'
            '${_convertChildren(_contentChildren(el), imageIdToPath)}'
            '</section>\n';
      default:
        // Unknown containers: recurse so no text is lost.
        return _convertChildren(_contentChildren(el), imageIdToPath);
    }
  }

  static String _convertPoem(
    xml.XmlElement poem,
    Map<String, String> imageIdToPath,
  ) {
    final buf = StringBuffer('<div class="fb2-poem">\n');
    for (final child in poem.children.whereType<xml.XmlElement>()) {
      switch (child.localName) {
        case 'title':
          buf.write(_convertTitle(child, imageIdToPath, cls: 'fb2-poem-title'));
          break;
        case 'stanza':
          buf.write(_convertStanza(child, imageIdToPath));
          break;
        case 'epigraph':
          buf.write(_convertNode(child, imageIdToPath));
          break;
        case 'text-author':
          buf.write(_convertNode(child, imageIdToPath));
          break;
        case 'date':
          buf.write(_convertNode(child, imageIdToPath));
          break;
        default:
          break;
      }
    }
    buf.write('</div>\n');
    return buf.toString();
  }

  static String _convertStanza(
    xml.XmlElement stanza,
    Map<String, String> imageIdToPath,
  ) {
    final buf = StringBuffer('<div class="fb2-stanza">\n');
    for (final v in stanza.children
        .whereType<xml.XmlElement>()
        .where((e) => e.localName == 'v')) {
      buf.write(_convertNode(v, imageIdToPath));
    }
    buf.write('</div>\n');
    return buf.toString();
  }

  static String _convertTitle(
    xml.XmlElement title,
    Map<String, String> imageIdToPath, {
    String cls = 'fb2-title',
  }) {
    final lines = title.children
        .whereType<xml.XmlElement>()
        .where((e) => e.localName == 'p')
        .map((p) => '<p class="fb2-title-line">'
            '${_convertInline(p, imageIdToPath)}</p>\n')
        .join();
    if (lines.isEmpty) return '';
    return '<header class="$cls">\n$lines</header>\n';
  }

  static String _convertTable(
    xml.XmlElement table,
    Map<String, String> imageIdToPath,
  ) {
    final buf = StringBuffer('<table>\n');
    for (final tr in table.children
        .whereType<xml.XmlElement>()
        .where((e) => e.localName == 'tr')) {
      buf.write('<tr>');
      for (final cell in tr.children.whereType<xml.XmlElement>()) {
        final tag = cell.localName == 'th' ? 'th' : 'td';
        final colspan = cell.getAttribute('colspan');
        final rowspan = cell.getAttribute('rowspan');
        final attrs = <String>[
          if (colspan != null && colspan.isNotEmpty) 'colspan="$colspan"',
          if (rowspan != null && rowspan.isNotEmpty) 'rowspan="$rowspan"',
        ].join(' ');
        buf.write('<$tag${attrs.isEmpty ? '' : ' $attrs'}>'
            '${_convertInline(cell, imageIdToPath)}</$tag>');
      }
      buf.write('</tr>\n');
    }
    buf.write('</table>\n');
    return buf.toString();
  }

  /// Inline content: text plus formatting elements (p-level containers are
  /// recursed into as blocks when they appear inside table cells etc.).
  static String _convertInline(
    xml.XmlElement el,
    Map<String, String> imageIdToPath,
  ) {
    final buf = StringBuffer();
    for (final node in el.children) {
      if (node is xml.XmlText) {
        buf.write(HtmlNormalizer.escapeText(node.value));
      } else if (node is xml.XmlElement) {
        final name = node.localName;
        if (name == 'strong' ||
            name == 'emphasis' ||
            name == 'strikethrough' ||
            name == 'sub' ||
            name == 'sup' ||
            name == 'code' ||
            name == 'style') {
          buf.write(_convertNode(node, imageIdToPath));
        } else if (name == 'a') {
          buf.write(_convertNode(node, imageIdToPath));
        } else if (name == 'image') {
          buf.write(_convertNode(node, imageIdToPath));
        } else if (name == 'p') {
          // <p> inside table cells / titles: inline as a span to keep the
          // surrounding paragraph valid.
          buf.write('<span>${_convertInline(node, imageIdToPath)}</span>');
        } else {
          buf.write(_convertInline(node, imageIdToPath));
        }
      }
    }
    return buf.toString();
  }

  /// Children of container elements, minus FB2's inner `<title>` which is
  /// rendered by the container-specific conversion (poem/cite/epigraph use
  /// dedicated classes).
  static List<xml.XmlElement> _contentChildren(xml.XmlElement el) {
    return el.children
        .whereType<xml.XmlElement>()
        .where((e) => e.localName != 'title')
        .toList();
  }

  // ---------------------------------------------------------------------------
  // Small XML helpers (local-name based: FB2 files may or may not use
  // namespace prefixes).
  // ---------------------------------------------------------------------------

  static String? _hrefOf(xml.XmlElement el) {
    for (final attr in el.attributes) {
      final name = attr.name;
      final qualified = name.qualified.toLowerCase();
      if (qualified == 'l:href' ||
          qualified == 'xlink:href' ||
          qualified == 'href') {
        return attr.value;
      }
    }
    return null;
  }

  static xml.XmlElement? _firstByLocalName(xml.XmlNode? root, String name) {
    if (root == null) return null;
    for (final child in root.children.whereType<xml.XmlElement>()) {
      if (child.localName == name) return child;
    }
    return null;
  }

  static xml.XmlElement? _childByLocalName(xml.XmlElement el, String name) =>
      _firstByLocalName(el, name);

  /// All descendants (document order) whose local name matches — FB2 files
  /// may or may not use namespace prefixes, so matching is by local name.
  static Iterable<xml.XmlElement> _allByLocalName(
    xml.XmlNode? root,
    String name,
  ) sync* {
    if (root == null) return;
    for (final child in root.children.whereType<xml.XmlElement>()) {
      if (child.localName == name) yield child;
      yield* _allByLocalName(child, name);
    }
  }

  static String? _textOf(xml.XmlElement? el) {
    if (el == null) return null;
    final t = el.innerText.trim();
    return t.isEmpty ? null : t;
  }

  static String? _titleTextOf(xml.XmlElement? titleEl) {
    if (titleEl == null) return null;
    for (final p in titleEl.children
        .whereType<xml.XmlElement>()
        .where((e) => e.localName == 'p')) {
      final t = p.innerText.trim();
      if (t.isNotEmpty) return t;
    }
    final direct = titleEl.innerText.trim();
    return direct.isEmpty ? null : direct;
  }

  static String _wrapDocument(String fragment, String title) =>
      '<!DOCTYPE html>\n<html>\n<head>\n'
      '<meta charset="utf-8" />\n'
      '<title>${HtmlNormalizer.escapeText(title)}</title>\n'
      '<link rel="stylesheet" href="/styles/reader-base.css" />\n'
      '<link rel="stylesheet" href="/$defaultCssPath" />\n'
      '</head>\n<body>\n<div id="reader-content">\n$fragment</div>\n'
      '</body>\n</html>\n';
}

/// One converted chapter of an FB2 book.
class Fb2SectionDoc {
  const Fb2SectionDoc({
    required this.path,
    required this.fragment,
    required this.document,
    required this.title,
  });
  /// Resource path with 4-padded index numbering, e.g. `section0003.html`.
  final String path;

  /// Body fragment injected into the reader skeleton.
  final String fragment;

  /// Standalone HTML document (the section resource).
  final String document;

  final String title;
}

class Fb2TocItem {
  const Fb2TocItem({required this.title, required this.sectionIndex});
  final String title;
  final int sectionIndex;
}

/// Internal per-chapter accumulator used while converting bodies.
class _Fb2Section {
  const _Fb2Section({required this.fragment, required this.title});
  final String fragment;
  final String title;
}

class Fb2ParseResult {
  const Fb2ParseResult({
    required this.title,
    required this.author,
    required this.coverPath,
    required this.sections,
    required this.resources,
    required this.toc,
  });

  final String title;
  final String? author;
  final String? coverPath;
  final List<Fb2SectionDoc> sections;
  final Map<String, ReaderResource> resources;
  final List<Fb2TocItem> toc;
}
