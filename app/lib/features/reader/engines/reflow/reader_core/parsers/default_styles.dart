/// Stylesheets the reader engine itself provides.
///
/// `readerBaseCss` is linked into every book's skeleton: it owns the CSS
/// custom properties used for theming, the scroll-mode and page-mode layout
/// (CSS multi-column with horizontal overflow and mandatory scroll snap),
/// sentinels and typography. `fb2DefaultCss` is the per-book default styling
/// that the FB2 parser registers as a resource, giving converted FB2 markup
/// its look without any author stylesheet.
library;

const String readerBaseCss = r'''
:root {
  --reader-bg: #ffffff;
  --reader-fg: #1a1a1a;
  --reader-secondary: #6b7280;
  --reader-link: #2563eb;
  --reader-accent: #2563eb;
  --reader-rule: rgba(0, 0, 0, 0.14);
  --reader-selection: rgba(37, 99, 235, 0.22);
  --reader-font-size: 17px;
  --reader-line-height: 1.65;
  --page-pad: 24px;
}

html, body {
  margin: 0;
  padding: 0;
  height: 100%;
}

body {
  background: var(--reader-bg);
  color: var(--reader-fg);
  font-family: Georgia, 'Times New Roman', 'Noto Serif', serif;
  font-size: var(--reader-font-size);
  line-height: var(--reader-line-height);
  overscroll-behavior: none;
  -webkit-text-size-adjust: 100%;
}

::selection {
  background: var(--reader-selection);
}

#reader-viewport {
  height: 100%;
  overflow-y: auto;
  overflow-x: hidden;
}

#reader-content {
  max-width: 720px;
  margin: 0 auto;
  padding: 20px var(--page-pad) 64px;
  box-sizing: border-box;
}

/* ----------------------------- scroll mode ----------------------------- */
.reader-sentinel {
  height: 2px;
  margin: 0;
  pointer-events: none;
}

.reader-chapter {
  /* chapter wrappers are transparent containers */
}

/* ------------------------------ page mode ------------------------------ */
body.mode-page {
  overflow: hidden;
}

body.mode-page #reader-viewport {
  overflow-x: auto;
  overflow-y: hidden;
  scroll-snap-type: x mandatory;
  -webkit-overflow-scrolling: touch;
}

body.mode-page #reader-content {
  max-width: none;
  width: auto;
  height: calc(100% - 24px);
  margin: 0;
  padding: 12px var(--page-pad);
  column-width: calc(100vw - 2 * var(--page-pad));
  column-gap: calc(2 * var(--page-pad));
  column-fill: auto;
  position: relative;
}

body.mode-page img,
body.mode-page svg,
body.mode-page video {
  max-height: calc(100vh - 48px);
  object-fit: contain;
  break-inside: avoid;
}

body.mode-page .reader-chapter,
body.mode-page blockquote,
body.mode-page figure,
body.mode-page table,
body.mode-page pre {
  break-inside: auto;
}

body.mode-page h1,
body.mode-page h2,
body.mode-page h3,
body.mode-page h4,
body.mode-page .fb2-poem,
body.mode-page blockquote {
  break-inside: avoid;
}

/* ------------------------------ typography ----------------------------- */
h1, h2, h3, h4, h5, h6 {
  line-height: 1.3;
  color: var(--reader-fg);
}

h1 { font-size: 1.6em; }
h2 { font-size: 1.35em; }
h3 { font-size: 1.15em; }

p { margin: 0 0 0.9em 0; }

a {
  color: var(--reader-link);
  text-decoration: none;
}

img {
  max-width: 100%;
  height: auto;
}

hr {
  border: none;
  border-top: 1px solid var(--reader-rule);
  margin: 1.6em 20%;
}

blockquote {
  margin: 1em 1.2em;
  padding-left: 0.9em;
  border-left: 3px solid var(--reader-rule);
  color: var(--reader-secondary);
}

table {
  border-collapse: collapse;
  max-width: 100%;
}

td, th {
  padding: 4px 8px;
  border: 1px solid var(--reader-rule);
}

pre, code {
  font-family: 'Menlo', 'Consolas', monospace;
  font-size: 0.9em;
}

pre {
  overflow-x: auto;
  white-space: pre-wrap;
}
''';

const String fb2DefaultCss = r'''
/* Default styling for FB2 content converted to HTML by the FB2 parser. */

.fb2-title {
  margin: 1.4em 0 1em;
  text-align: center;
}

.fb2-title-line {
  font-size: 1.35em;
  font-weight: 600;
  margin: 0 0 0.3em;
}

.fb2-subtitle {
  text-align: center;
  font-weight: 600;
  font-size: 1.1em;
  margin: 1em 0;
}

.fb2-epigraph {
  margin: 1.4em 2em;
  border-left: none;
  padding-left: 0;
  font-style: italic;
  color: var(--reader-secondary);
  text-align: right;
}

.fb2-cite {
  margin: 1.2em 1.6em;
}

.fb2-poem {
  margin: 1.4em auto;
  max-width: 34em;
}

.fb2-poem-title {
  text-align: center;
  font-weight: 600;
  margin: 0 0 0.6em;
}

.fb2-stanza {
  margin: 0 0 1em;
}

.fb2-verse {
  margin: 0;
  text-align: left;
  padding-left: 3em;
  font-style: italic;
}

.fb2-text-author {
  text-align: right;
  font-style: italic;
  color: var(--reader-secondary);
  margin: 0.4em 1em 1em;
}

.fb2-date {
  text-align: right;
  color: var(--reader-secondary);
  margin: 0.2em 0 0.8em;
}

.fb2-empty-line {
  height: 1.2em;
}

.fb2-annotation {
  margin: 1em 1.5em;
  padding: 0.8em 1em;
  border: 1px solid var(--reader-rule);
  font-size: 0.95em;
}

.fb2-body-title {
  text-align: center;
  font-size: 1.5em;
  font-weight: 700;
  margin: 1.5em 0 1em;
}

strong { font-weight: 700; }
em { font-style: italic; }
s, strike { text-decoration: line-through; }
''';
