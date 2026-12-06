import 'reader_resource.dart';
import 'reader_section.dart';
import 'reader_toc_entry.dart';

/// The normalized, format-agnostic book model every parser produces and the
/// renderer consumes.
///
/// This is the "format a renderer inherently understands": an ordered spine
/// of HTML sections plus one flat resource store addressed by path.
class ReaderBook {
  const ReaderBook({
    required this.title,
    required this.author,
    required this.sections,
    required this.resources,
    required this.toc,
    this.coverPath,
    this.cssPaths = const [],
    this.sectionAliases = const {},
  });

  final String title;
  final String? author;

  /// Reading order. Each section is a standalone, normalized HTML document
  /// split at chapter boundaries and named by 4-padded index.
  final List<ReaderSection> sections;

  /// Unified resource store: sections, images, stylesheets, fonts —
  /// everything addressable by path.
  final Map<String, ReaderResource> resources;

  /// Table of contents (possibly empty), hierarchy preserved.
  final List<ReaderTocEntry> toc;

  /// Path of the cover image inside [resources], when known.
  final String? coverPath;

  /// Stylesheet paths that the reader skeleton should `<link>` in its head.
  /// Sections carry body content only, so book stylesheets must be attached
  /// at skeleton level for fragments to be styled.
  final List<String> cssPaths;

  /// Additional request paths that resolve to a section index — e.g. an
  /// EPUB's original manifest hrefs (and their URL-decoded spellings), which
  /// internal `<a href>` links still point at after normalization.
  final Map<String, int> sectionAliases;

  /// Returns the section index for a document path (as requested by the
  /// browser), or -1 when the path is not a section.
  int sectionIndexFor(String path) {
    final p = _normalize(path);
    for (final s in sections) {
      if (_normalize(s.path) == p) return s.index;
    }
    final alias = sectionAliases[p];
    if (alias != null) return alias;
    try {
      final decoded = Uri.decodeFull(p);
      final decodedAlias = sectionAliases[decoded];
      if (decodedAlias != null) return decodedAlias;
    } catch (_) {}
    final lower = p.toLowerCase();
    for (final s in sections) {
      if (s.path.toLowerCase() == lower) return s.index;
    }
    for (final e in sectionAliases.entries) {
      if (e.key.toLowerCase() == lower) return e.value;
    }
    return -1;
  }

  /// Looks a resource up by request path, tolerant of leading slashes,
  /// URL-encoding and case differences.
  ReaderResource? findResource(String path) {
    final p = _normalize(path);
    final direct = resources[p] ?? resources[_stripLeadingSlash(p)];
    if (direct != null) return direct;
    final decoded = _normalize(Uri.decodeFull(p));
    final byDecoded = resources[decoded] ?? resources[_stripLeadingSlash(decoded)];
    if (byDecoded != null) return byDecoded;
    final lower = p.toLowerCase();
    for (final e in resources.entries) {
      if (e.key.toLowerCase() == lower) return e.value;
    }
    return null;
  }

  static String _normalize(String path) =>
      Uri.decodeFull(path.replaceAll('\\', '/')).replaceFirst(RegExp('^/+'), '');

  static String _stripLeadingSlash(String path) =>
      path.startsWith('/') ? path.substring(1) : path;
}
