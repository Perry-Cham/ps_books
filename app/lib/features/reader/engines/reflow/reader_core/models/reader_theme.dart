import 'package:flutter/material.dart';

/// Theme options for the unified reader.
///
/// The color values mirror the ones shipped with the `katbook_epub_reader`
/// package under `packages/` (`ReaderThemeData.fromTheme`), so every reader
/// engine in the app paints with the same palette.
enum ReaderTheme {
  /// Light theme - clean white background
  light,

  /// Sepia theme - warm, paper-like appearance
  sepia,

  /// Dark theme - easy on the eyes in low light
  dark,
}

/// Configuration for a reader theme.
class ReaderThemeData {
  const ReaderThemeData({
    required this.backgroundColor,
    required this.textColor,
    required this.accentColor,
    required this.secondaryTextColor,
    required this.linkColor,
    required this.appBarColor,
    required this.displayName,
  });

  /// Background color of the reader
  final Color backgroundColor;

  /// Primary text color
  final Color textColor;

  /// Accent color for highlights and UI elements
  final Color accentColor;

  /// Secondary text color (for subtitles, hints)
  final Color secondaryTextColor;

  /// Color for links
  final Color linkColor;

  /// Color for the app bar
  final Color appBarColor;

  /// Display name for the theme
  final String displayName;

  /// Whether this is a dark theme
  bool get isDark => backgroundColor.computeLuminance() < 0.5;

  /// Get the theme data for a given theme type.
  ///
  /// Values identical to `katbook_epub_reader`'s `ReaderThemeData.fromTheme`.
  static ReaderThemeData fromTheme(ReaderTheme theme) {
    switch (theme) {
      case ReaderTheme.light:
        return const ReaderThemeData(
          backgroundColor: Color(0xFFFFFFF8),
          textColor: Color(0xFF1A1A1A),
          accentColor: Color(0xFF2563EB),
          secondaryTextColor: Color(0xFF6B7280),
          linkColor: Color(0xFF2563EB),
          appBarColor: Color(0xFFFFFFF8),
          displayName: 'Clair',
        );
      case ReaderTheme.sepia:
        return const ReaderThemeData(
          backgroundColor: Color(0xFFD4C4A8), // Warmer, darker sepia
          textColor: Color(0xFF1A1A1A), // Black text for better readability
          accentColor: Color(0xFF8B5A2B), // Warm brown accent
          secondaryTextColor: Color(0xFF5C4B37), // Muted brown
          linkColor: Color(0xFF8B5A2B),
          appBarColor: Color(0xFFC4B494), // Slightly darker app bar
          displayName: 'Sépia',
        );
      case ReaderTheme.dark:
        return const ReaderThemeData(
          backgroundColor: Color(0xFF04060F),
          textColor: Color(0xFFE8DCC8),
          accentColor: Color(0xFFD4A574),
          secondaryTextColor: Color(0xFF9CA3AF),
          linkColor: Color(0xFFD4A574),
          appBarColor: Color(0xFF1A1A2E),
          displayName: 'Sombre',
        );
    }
  }

  /// All available themes as a list.
  static List<ReaderTheme> get allThemes => ReaderTheme.values;

  /// CSS custom property values (name → value) this theme maps to inside the
  /// reader skeleton. Applied by [ReaderController.changeTheme] through the
  /// JS bridge, and embedded as defaults when the skeleton is first built.
  Map<String, String> cssVariables() {
    final bg = _hex(backgroundColor);
    final fg = _hex(textColor);
    return <String, String>{
      '--reader-bg': bg,
      '--reader-fg': fg,
      '--reader-secondary': _hex(secondaryTextColor),
      '--reader-link': _hex(linkColor),
      '--reader-accent': _hex(accentColor),
      // Soft translucent foreground used for horizontal rules / borders.
      '--reader-rule': isDark ? 'rgba(255,255,255,0.16)' : 'rgba(0,0,0,0.14)',
      // Selection highlight.
      '--reader-selection': isDark ? 'rgba(212,165,116,0.35)' : 'rgba(37,99,235,0.22)',
      // Chrome (status bar / app bar) color for the platform webview.
      '--reader-chrome': _hex(appBarColor),
    };
  }

  static String _hex(Color c) {
    final r = c.r, g = c.g, b = c.b;
    // Flutter 3.27+ exposes channel components; compute from double channels.
    String h(double v) =>
        ((v * 255).round().clamp(0, 255)).toRadixString(16).padLeft(2, '0');
    return '#${h(r)}${h(g)}${h(b)}';
  }
}
