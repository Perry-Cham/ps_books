import 'package:html/dom.dart' as dom;
import 'package:html/html_escape.dart' show htmlSerializeEscape;
import 'package:html/parser.dart' as html_parser;

/// Normalizes section HTML for the skeleton renderer.
///
/// Because chapters are fetched as fragments and injected into one skeleton
/// document, every internal URL inside them must be *root-absolute* (e.g.
/// `/OEBPS/Images/pic.jpg`) — relative URLs would otherwise resolve against
/// the skeleton's location instead of the section's original folder. All
/// paths point into the book's unified resource store, so the browser's
/// normal relative-URL machinery ends at a plain map lookup.
class HtmlNormalizer {
  HtmlNormalizer._();

  /// Parses [rawHtml], rewrites internal URLs to root-absolute resource
  /// paths, strips scripts, and returns both the normalized document and its
  /// body fragment.
  static NormalizedSection normalize({
    required String rawHtml,
    required String sourcePath,
    required Set<String> knownPaths,
    bool stripScripts = true,
    Map<int, String>? blockIndexByName,
  }) {
    final doc = html_parser.parse(rawHtml);
    if (stripScripts) {
      doc.querySelectorAll('script').forEach((e) => e.remove());
    }
    if (blockIndexByName != null) {
      rewriteRecindex(doc, blockIndexByName);
    }
    rewriteLinks(doc, sourcePath: sourcePath, knownPaths: knownPaths);
    return NormalizedSection(
      document: doc.outerHtml,
      fragment: serializeChildren(doc.body?.nodes ?? const []),
    );
  }

  /// Rewrites every `src`/`href`/`poster`/`xlink:href` that points inside the
  /// book to a root-absolute resource path.
  static void rewriteLinks(
    dom.Document doc, {
    required String sourcePath,
    required Set<String> knownPaths,
  }) {
    for (final el in doc.querySelectorAll('[src], [href], [poster], image')) {
      for (final attr in const ['src', 'href', 'poster']) {
        final value = attributeValue(el, attr);
        if (value == null || value.isEmpty) continue;
        final rewritten =
            rewriteUrl(value, sourcePath: sourcePath, knownPaths: knownPaths);
        if (rewritten != null) setAttributeValue(el, attr, rewritten);
      }
      // SVG <image xlink:href="…"> — foreign attributes are keyed by an
      // AttributeName object, not a plain string.
      final xlink = attributeValue(el, 'xlink:href');
      if (xlink != null && xlink.isNotEmpty) {
        final rewritten =
            rewriteUrl(xlink, sourcePath: sourcePath, knownPaths: knownPaths);
        if (rewritten != null) setAttributeValue(el, 'xlink:href', rewritten);
      }
    }
    // <base> tags inside section content would fight the skeleton's own base.
    doc.querySelectorAll('base').forEach((e) => e.remove());
  }

  /// Reads an attribute by qualified name, tolerating package:html's
  /// `AttributeName` keys for foreign (namespaced) attributes.
  static String? attributeValue(dom.Element el, String name) {
    for (final key in el.attributes.keys) {
      if (key is String && key == name) return el.attributes[key];
      if (key is! String && key.toString() == name) return el.attributes[key];
    }
    return null;
  }

  /// Writes an attribute by qualified name, preserving the original map key.
  static void setAttributeValue(dom.Element el, String name, String value) {
    for (final key in el.attributes.keys.toList()) {
      final matches = (key is String && key == name) ||
          (key is! String && key.toString() == name);
      if (matches) {
        el.attributes[key] = value;
        return;
      }
    }
    el.attributes[name] = value;
  }

  /// Rewrites a single URL value.
  ///
  /// Returns the rewritten root-absolute path (`/store/key#fragment`), the
  /// original value when the URL is external or a pure in-document fragment,
  /// or `null` when the URL pointed into the book but could not be resolved
  /// (callers then leave the attribute untouched).
  static String? rewriteUrl(
    String value, {
    required String sourcePath,
    required Set<String> knownPaths,
  }) {
    final v = value.trim();
    if (v.isEmpty) return null;
    if (v.startsWith('#')) return v; // in-document anchor — leave alone
    final scheme = Uri.tryParse(v)?.scheme ?? '';
    if (scheme.isNotEmpty && scheme.length > 1) {
      // http(s):, mailto:, data:, … — external, leave alone.
      return v;
    }

    final hashIdx = v.indexOf('#');
    final rawPath = hashIdx >= 0 ? v.substring(0, hashIdx) : v;
    final fragment = hashIdx >= 0 ? v.substring(hashIdx) : '';

    final resolved = _resolveRelative(_dirOf(sourcePath), rawPath);
    final key = _matchStore(resolved, knownPaths);
    if (key == null) {
      // Basename rescue for books whose internal hrefs are wrong-cased or
      // wrong-foldered.
      final base = rawPath.replaceAll('\\', '/').split('/').last.toLowerCase();
      if (base.isEmpty) return null;
      final lower = <String, String>{
        for (final k in knownPaths) k.toLowerCase(): k,
      };
      return lower[base] == null ? null : '/${lower[base]}$fragment';
    }
    return '/$key$fragment';
  }

  /// Rewrites Kindle `<img recindex="N">` references to resource paths.
  ///
  /// `recindex` is 1-based within the image block; [blockIndexByName] is
  /// keyed by the 0-based block index. Unresolvable records are left
  /// untouched (a broken image beats a crash).
  static void rewriteRecindex(
    dom.Document doc,
    Map<int, String> blockIndexByName,
  ) {
    for (final el in doc.querySelectorAll('[recindex]')) {
      final n = int.tryParse(el.attributes['recindex'] ?? '');
      if (n == null) continue;
      final name = blockIndexByName[n - 1];
      if (name == null) continue;
      el.attributes.remove('recindex');
      el.attributes.remove('lowrecindex');
      el.attributes['src'] = '/resources/$name';
    }
  }

  /// Serializes a node list to an HTML fragment string.
  static String serializeChildren(List<dom.Node> nodes) {
    final buf = StringBuffer();
    for (final node in nodes) {
      if (node is dom.Element) {
        buf.write(node.outerHtml);
      } else if (node is dom.Text) {
        buf.write(htmlSerializeEscape(node.text));
      } else if (node is dom.Comment) {
        buf.write('<!--${node.data ?? ''}-->');
      }
    }
    return buf.toString();
  }

  /// Extracts the text of the first `<h1>`–`<h3>` heading, used to title
  /// TOC-less sections (MOBI parts).
  static String? firstHeadingText(String html) {
    final doc = html_parser.parse(html);
    for (final el in doc.querySelectorAll('h1, h2, h3')) {
      final t = el.text.trim();
      if (t.isNotEmpty) return t;
    }
    return null;
  }

  /// Escapes text for inclusion in generated HTML.
  static String escapeText(String text) => htmlSerializeEscape(text);

  static String _dirOf(String path) {
    final p = path.replaceAll('\\', '/');
    final i = p.lastIndexOf('/');
    return i < 0 ? '' : p.substring(0, i);
  }

  /// Joins [dir] and [rel], normalizing `.`/`..` segments.
  static String _resolveRelative(String dir, String rel) {
    var path = rel.replaceAll('\\', '/');
    if (path.startsWith('/')) {
      dir = '';
      path = path.substring(1);
    }
    final segments = <String>[];
    if (dir.isNotEmpty) segments.addAll(dir.split('/'));
    for (final seg in path.split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (segments.isNotEmpty) segments.removeLast();
        continue;
      }
      segments.add(seg);
    }
    return segments.join('/');
  }

  static String? _matchStore(String resolved, Set<String> knownPaths) {
    if (resolved.isEmpty) return null;
    if (knownPaths.contains(resolved)) return resolved;
    // URL-decoded variant.
    try {
      final decoded = Uri.decodeFull(resolved);
      if (knownPaths.contains(decoded)) return decoded;
      final encoded = Uri.encodeFull(resolved);
      if (knownPaths.contains(encoded)) return encoded;
    } catch (_) {}
    // Case-insensitive.
    final lower = resolved.toLowerCase();
    for (final k in knownPaths) {
      if (k.toLowerCase() == lower) return k;
    }
    return null;
  }
}

/// Result of [HtmlNormalizer.normalize].
class NormalizedSection {
  const NormalizedSection({required this.document, required this.fragment});

  /// The full normalized HTML document.
  final String document;

  /// The body content only — what gets injected into the skeleton.
  final String fragment;
}
