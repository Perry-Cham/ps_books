/// Rewrites relative `url(...)` references inside CSS text to
/// root-absolute resource store paths, so stylesheets served from
/// `/styles/…` or `/OEBPS/Styles/…` keep resolving their fonts and images
/// against the book server's single flat namespace.
class CssUrlRewriter {
  CssUrlRewriter._();

  static final RegExp _urlPattern =
      RegExp(r'''url\(\s*(['"]?)([^'")]+)\1\s*\)''', caseSensitive: false);

  /// Rewrites every resolvable `url()` in [css] relative to the stylesheet's
  /// own [cssPath] inside the store. Unresolvable references are left as-is.
  static String rewrite(
    String css, {
    required String cssPath,
    required Set<String> knownPaths,
    required String? Function(String resolved) resolve,
  }) {
    return css.replaceAllMapped(_urlPattern, (m) {
      final quote = m.group(1) ?? '';
      final value = (m.group(2) ?? '').trim();
      if (value.isEmpty) return m.group(0)!;
      if (value.startsWith('#')) return m.group(0)!;
      final scheme = Uri.tryParse(value)?.scheme ?? '';
      if (scheme.isNotEmpty && scheme.length > 1) return m.group(0)!;

      var path = value;
      if (!path.startsWith('/') && cssPath.contains('/')) {
        final dir = cssPath.substring(0, cssPath.lastIndexOf('/'));
        path = _join(dir, path);
      }
      final key = resolve(path);
      if (key == null) return m.group(0)!;
      return 'url($quote/$key$quote)';
    });
  }

  static String _join(String dir, String rel) {
    final segments = dir.split('/')..addAll(rel.split('/'));
    final out = <String>[];
    for (final s in segments) {
      if (s.isEmpty || s == '.') continue;
      if (s == '..') {
        if (out.isNotEmpty) out.removeLast();
        continue;
      }
      out.add(s);
    }
    return out.join('/');
  }
}
