# reader_core — the unified book reader engine

A layered, Foliate-style reader: **each format has its own parser, but every
parser presents the book in a shape the renderer inherently understands.**

```
file bytes + book type
        │
        ▼
┌─ parsers/ ─────────────────────────────────────────────────────┐
│  MobiParser  (.mobi/.azw3 — kindle_unpack + recindex/css/       │
│               pagebreak-split normalization)                    │
│  EpubParser  (epub_pro + root-absolute URL rewriting)           │
│  Fb2Parser   (base64 binaries → resources, FB2 tags → HTML,     │
│               default CSS, 4-padded chapter split)              │
└──────────────┬──────────────────────────────────────────────────┘
               ▼
┌─ models/ ──────────────────────────────────────────────────────┐
│  ReaderBook { title, author, sections[], resources{path→bytes},│
│               toc[], coverPath, cssPaths, sectionAliases }      │
│  ReaderSection (fragment = normalized body HTML)                │
│  ReaderResource / ReaderTocEntry / ReadingPosition / themes     │
└──────────────┬──────────────────────────────────────────────────┘
               ▼
┌─ server/ ──────────────────────────────────────────────────────┐
│  BookServer — shelf + shelf_router, loopback-only, ephemeral    │
│    GET /skeleton.html                  (generated shell)        │
│    GET /get_chapter/<n>                (fragment)               │
│    GET /get_next_chapter/<n>           (204 at end of book)     │
│    GET /get_previous_chapter/<n>       (204 at chapter 0)       │
│    GET /<resource path>                (html/css/image/font)    │
└──────────────┬──────────────────────────────────────────────────┘
               ▼
┌─ renderer/ ────────────────────────────────────────────────────┐
│  skeleton.dart    — the epub.js-style shell page + reader JS    │
│  BookReaderView   — flutter_inappwebview widget                 │
│  ReaderController — the command API (below)                     │
└─────────────────────────────────────────────────────────────────┘
```

## Usage

```dart
final controller = ReaderController()
  ..onPositionChanged = (pos, progress) { /* persist */ }
  ..onTocChanged = (toc) { /* rebuild drawer */ }
  ..onExternalLink = (uri) { launchUrl(uri); };

BookReaderView(
  fileBytes: bytes,               // mandatory
  bookType: BookType.mobi,        // mandatory ('mobi' covers azw3/kf8)
  controller: controller,         // optional
  initialPosition: savedPosition, // optional position string
  initialTheme: ReaderTheme.sepia,
  initialMode: ReadingMode.scroll,
);
```

## ReaderController API

| Method | What it does |
|---|---|
| `changeTheme(ReaderTheme)` | Applies the katbook palette (light/sepia/dark) as CSS variables |
| `setReadingMode(ReadingMode)` | Continuous scroll vs. paginated (CSS multi-column, horizontal overflow, `scroll-snap-type: x mandatory`) |
| `setFontSize(double)` | Base font size, 8–40 px |
| `getCurrentReadingPosition()` | Asks the JS state for `(chapter, element)`; returns a string like `{"chapter":3,"element":42,"mode":"scroll","progress":0.42}` |
| `goto(String location)` | Jumps to any position string, TOC locator, or `{"chapter":n,"anchor":"id"}` |
| `getToc()` | TOC, updated as soon as the parser forms it (plus `onTocChanged`) |

All commands are safe to call before the WebView finishes booting — they are
queued and flushed once the JS bridge reports `ready`.

## The skeleton's contract (renderer JS)

* Carries the current reader position in state: `(chapter, element)`.
* Indexes every block element of every injected chapter with
  `data-elem-index` and tracks visibility with `IntersectionObserver`s.
* **Scroll mode**: dummy sentinel elements sit ~20 paragraphs from each
  chapter edge; the bottom sentinel fetches `/get_next_chapter/<n>` and
  appends content for continuous scrolling, the top sentinel fetches
  `/get_previous_chapter/<n>` and prepends (inactive on section 0). The
  previous chapter is deleted once it scrolls out of view ~20 paragraphs
  into the new one.
* **Page mode**: exactly one chapter in the DOM at a time; CSS multi-column
  with horizontal overflow and mandatory scroll snap; tap zones and boundary
  swipes turn chapters.
* JS → Dart: `flutter_inappwebview.callHandler('readerHost', type, payload)`
  with `ready`, `position`, `chapterChanged`, `internalLink`,
  `externalLink`, `error`.

## Position format

`ReadingPosition.encode()` → `{"chapter":n,"element":m}`. It decodes back
leniently (aliases `chapterIndex`/`paragraphIndex`/`section`, the legacy
`chapter:x;element:y` shape, and doubly-JSON-encoded strings), so positions
saved by the old engines still restore at chapter level.

## Known limitations

* MOBI7 `filepos` links stay inert (the Okular-style anchor insertion pass
  is a follow-up); KF8 cross-part `aid` footnote links may dead-end.
* `flutter_inappwebview` ships engines for Android, iOS, macOS and Web —
  the Windows/Linux desktop runners show a fallback message.
* FB2 restore of *legacy* stored ints treats them as chapter indices
  (legacy values were flat paragraph indices); after the first save the new
  `(chapter, element)` semantics take over.
