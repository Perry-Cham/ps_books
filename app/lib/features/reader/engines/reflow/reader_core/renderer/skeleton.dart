import 'dart:convert';

import '../models/reading_mode.dart';

/// Builds the skeleton `index.html` the InAppWebView loads once per book.
///
/// The skeleton is the epub.js-style shell: it owns the reader state (current
/// chapter + element), gives every block element of every injected chapter a
/// `data-elem-index`, tracks visibility with `IntersectionObserver`s, and
/// talks to Dart over two channels:
///
/// * JS → Dart: `window.flutter_inappwebview.callHandler('readerHost', type, payload)`
///   with types `ready`, `position`, `internalLink`, `externalLink`, `error`.
/// * Dart → JS: `window.readerApi.setTheme/setMode/setFontSize/goto/getPosition`
///   invoked via `evaluateJavascript` from the [ReaderController].
///
/// The section fragments themselves are fetched from the book server's
/// `/get_chapter/<n>`, `/get_next_chapter/<n>` and `/get_previous_chapter/<n>`
/// routes, so chapter flow never marshals HTML strings over the bridge.
String buildSkeletonHtml({
  required Uri baseUrl,
  required List<String> cssPaths,
  required Map<String, String> themeVariables,
  required int startChapter,
  required int startElement,
  required ReadingMode mode,
  required int totalChapters,
  double? fontSize,
}) {
  final links = [
    for (final p in cssPaths) '<link rel="stylesheet" href="/$p" />',
  ].join('\n      ');

  final vars = [
    for (final e in themeVariables.entries)
      '${e.key}: ${e.value};',
  ].join(' ');

  final config = jsonEncode(<String, dynamic>{
    'startChapter': startChapter,
    'startElement': startElement,
    'mode': mode.value,
    'totalChapters': totalChapters,
    'fontSize': fontSize,
  });

  final base = baseUrl.toString().endsWith('/')
      ? baseUrl.toString()
      : '${baseUrl.toString()}/';

  return _skeletonTemplate
      .replaceAll('__READER_BASE__', base)
      .replaceAll('__READER_CSS_LINKS__', links)
      .replaceAll('__READER_THEME_VARS__', vars)
      .replaceAll('__READER_BOOT_JSON__', config);
}

const String _skeletonTemplate = r'''
<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8" />
  <meta name="viewport"
        content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no, viewport-fit=cover" />
  <meta name="theme-color" content="#ffffff" />
  <base href="__READER_BASE__" />
  __READER_CSS_LINKS__
  <style id="reader-theme">:root { __READER_THEME_VARS__ }</style>
</head>
<body>
  <div id="reader-viewport">
    <div id="reader-content"></div>
  </div>
  <script>window.__READER_CONFIG__ = __READER_BOOT_JSON__;</script>
  <script>
(function () {
  'use strict';

  var cfg = window.__READER_CONFIG__ || {};
  var PARA_MARGIN = 20;              // the "about 20 paragraphs" margin
  var BLOCK_SEL = 'p,h1,h2,h3,h4,h5,h6,li,blockquote,pre,img,figure,table,hr,div,section,article,aside,header,footer';

  var viewport = document.getElementById('reader-viewport');
  var content = document.getElementById('reader-content');

  var state = {
    chapter: cfg.startChapter || 0,
    chapterElement: cfg.startElement || 0,
    mode: cfg.mode === 'page' ? 'page' : 'scroll',
    total: cfg.totalChapters || 0,
    loaded: {},          // chapter idx -> true (wrapper present in DOM)
    fetching: {},        // guard key -> true
    noNext: false,       // end of book reached
    noPrev: false,       // start of book reached (previous inactive)
    counts: {},          // chapter idx -> leaf element count
    elements: {},        // chapter idx -> [leaf elements]
    visibleFlags: {},    // chapter idx -> { elementIdx -> bool }
    pendingJump: null,
    gen: 0               // fetch generation; bumped by jumps to drop stale fetches
  };

  // -------------------------------------------------------------------------
  // Bridge
  // -------------------------------------------------------------------------

  function report(type, payload) {
    try {
      var f = window.flutter_inappwebview;
      if (f && typeof f.callHandler === 'function') {
        f.callHandler('readerHost', type, payload);
      }
    } catch (e) { /* bridge not ready yet */ }
  }

  // -------------------------------------------------------------------------
  // Position reporting
  // -------------------------------------------------------------------------

  var lastReported = '';

  function currentProgress() {
    if (!state.total) return 0;
    var count = state.counts[state.chapter] || 1;
    var frac = state.chapterElement / Math.max(1, count);
    var p = (state.chapter + frac) / state.total;
    return Math.max(0, Math.min(1, p));
  }

  function positionPayload() {
    return JSON.stringify({
      chapter: state.chapter,
      element: state.chapterElement,
      mode: state.mode,
      progress: Math.round(currentProgress() * 10000) / 10000
    });
  }

  function postPosition(force) {
    var payload = positionPayload();
    if (!force && payload === lastReported) return;
    lastReported = payload;
    report('position', payload);
  }

  function reportChapter() {
    report('chapterChanged', JSON.stringify({ chapter: state.chapter }));
  }

  // -------------------------------------------------------------------------
  // Element indexing + visibility (IntersectionObserver)
  // -------------------------------------------------------------------------

  function leafBlocks(root) {
    var all = root.querySelectorAll(BLOCK_SEL);
    var out = [];
    for (var i = 0; i < all.length; i++) {
      if (!all[i].querySelector(BLOCK_SEL)) out.push(all[i]);
    }
    return out;
  }

  function elementByIndex(chapterIdx, elIdx) {
    var els = state.elements[chapterIdx];
    if (!els || elIdx === null || elIdx === undefined || elIdx < 0 || elIdx >= els.length) return null;
    return els[elIdx];
  }

  function elementIndexIn(chapterIdx, el) {
    var els = state.elements[chapterIdx] || [];
    for (var i = 0; i < els.length; i++) {
      if (els[i] === el) return i;
    }
    return 0;
  }

  function onElements(entries) {
    for (var i = 0; i < entries.length; i++) {
      var e = entries[i];
      var el = e.target;
      var w = el.closest ? el.closest('.reader-chapter') : null;
      if (!w) continue;
      var idx = parseInt(w.dataset.chapterIndex, 10);
      var elIdx = parseInt(el.dataset.elemIndex || '0', 10);
      if (!state.visibleFlags[idx]) state.visibleFlags[idx] = {};
      state.visibleFlags[idx][elIdx] = !!e.isIntersecting;
    }
    recomputeFocus();
  }

  function visibilityRange(idx) {
    var flags = state.visibleFlags[idx] || {};
    var min = -1, max = -1;
    for (var k in flags) {
      if (!flags[k]) continue;
      var elIdx = parseInt(k, 10);
      if (min === -1 || elIdx < min) min = elIdx;
      if (elIdx > max) max = elIdx;
    }
    return { min: min, max: max };
  }

  // The reader position lives in state: (chapter, element) of the topmost
  // visible block element in document order.
  function recomputeFocus() {
    var best = null;
    var idxs = Object.keys(state.visibleFlags);
    for (var i = 0; i < idxs.length; i++) {
      var ch = parseInt(idxs[i], 10);
      var flags = state.visibleFlags[idxs[i]];
      for (var k in flags) {
        if (!flags[k]) continue;
        var elIdx = parseInt(k, 10);
        if (best === null || ch < best[0] || (ch === best[0] && elIdx < best[1])) {
          best = [ch, elIdx];
        }
      }
    }
    if (best === null) return;
    var changed = best[0] !== state.chapter || best[1] !== state.chapterElement;
    state.chapter = best[0];
    state.chapterElement = best[1];
    if (changed) postPosition(false);
  }

  var elementObserver = new IntersectionObserver(onElements, {
    root: viewport,
    rootMargin: '160px 0px',
    threshold: 0
  });

  // -------------------------------------------------------------------------
  // Sentinels — the dummy elements ~20 paragraphs from each chapter edge
  // -------------------------------------------------------------------------

  function addSentinels(wrapper, els, idx) {
    var prev = document.createElement('div');
    prev.className = 'reader-sentinel';
    prev.dataset.sentinel = 'prev';
    prev.dataset.chapter = String(idx);
    var next = document.createElement('div');
    next.className = 'reader-sentinel';
    next.dataset.sentinel = 'next';
    next.dataset.chapter = String(idx);

    if (els.length > PARA_MARGIN) {
      // 20 paragraphs away from the start of the chapter.
      els[PARA_MARGIN].parentNode.insertBefore(prev, els[PARA_MARGIN].nextSibling);
    } else if (els.length > 0) {
      els[els.length - 1].parentNode.insertBefore(prev, els[els.length - 1].nextSibling);
    } else {
      wrapper.appendChild(prev);
    }

    if (els.length > PARA_MARGIN) {
      // 20 paragraphs away from the end of the chapter.
      els[els.length - PARA_MARGIN].parentNode.insertBefore(next, els[els.length - PARA_MARGIN]);
    } else if (els.length > 0) {
      els[0].parentNode.insertBefore(next, els[0]);
    } else {
      wrapper.appendChild(next);
    }

    sentinelObserver.observe(prev);
    sentinelObserver.observe(next);
  }

  function onSentinel(entries) {
    for (var i = 0; i < entries.length; i++) {
      var e = entries[i];
      if (!e.isIntersecting) continue;
      var el = e.target;
      var chapter = parseInt(el.dataset.chapter || '0', 10);
      if (el.dataset.sentinel === 'next') fetchNext(chapter);
      else fetchPrev(chapter);
    }
  }

  var sentinelObserver = new IntersectionObserver(onSentinel, {
    root: viewport,
    rootMargin: '240px 0px',
    threshold: 0
  });

  // -------------------------------------------------------------------------
  // Chapter lifecycle: fetch → inject → index → prune
  // -------------------------------------------------------------------------

  function createChapter(idx, html) {
    var wrapper = document.createElement('div');
    wrapper.className = 'reader-chapter';
    wrapper.dataset.chapterIndex = String(idx);
    wrapper.innerHTML = html;   // scripts stripped at parse time; never executed
    var els = leafBlocks(wrapper);
    for (var i = 0; i < els.length; i++) {
      els[i].dataset.elemIndex = String(i);
    }
    state.elements[idx] = els;
    state.counts[idx] = els.length;
    addSentinels(wrapper, els, idx);
    return wrapper;
  }

  function registerChapter(wrapper, idx) {
    state.loaded[idx] = true;
    var els = state.elements[idx] || [];
    for (var i = 0; i < els.length; i++) elementObserver.observe(els[i]);
  }

  function appendChapter(idx, html) {
    if (state.loaded[idx]) return;
    var wrapper = createChapter(idx, html);
    content.appendChild(wrapper);
    registerChapter(wrapper, idx);
  }

  function prependChapter(idx, html) {
    if (state.loaded[idx]) return;
    var before = viewport.scrollHeight;
    var wrapper = createChapter(idx, html);
    var first = content.querySelector('.reader-chapter');
    if (first) content.insertBefore(wrapper, first);
    else content.appendChild(wrapper);
    // Keep the visual position stable while content is added above.
    viewport.scrollTop += viewport.scrollHeight - before;
    registerChapter(wrapper, idx);
  }

  function deleteChapter(idx, quiet) {
    if (!state.loaded[idx]) return;
    state.loaded[idx] = false;
    var wrapper = content.querySelector('.reader-chapter[data-chapter-index="' + idx + '"]');
    if (!wrapper) return;
    var shiftsScroll = !quiet && idx < state.chapter;
    var h = shiftsScroll ? wrapper.offsetHeight : 0;
    var els = state.elements[idx] || [];
    for (var i = 0; i < els.length; i++) elementObserver.unobserve(els[i]);
    var sentinels = wrapper.querySelectorAll('.reader-sentinel');
    for (var j = 0; j < sentinels.length; j++) sentinelObserver.unobserve(sentinels[j]);
    if (wrapper.parentNode) wrapper.parentNode.removeChild(wrapper);
    delete state.elements[idx];
    delete state.counts[idx];
    delete state.visibleFlags[idx];
    if (shiftsScroll) viewport.scrollTop -= h;
  }

  function purgeAll() {
    var idxs = Object.keys(state.loaded);
    for (var i = 0; i < idxs.length; i++) {
      deleteChapter(parseInt(idxs[i], 10), true);
    }
  }

  function purgeExcept(keep) {
    var idxs = Object.keys(state.loaded);
    for (var i = 0; i < idxs.length; i++) {
      var idx = parseInt(idxs[i], 10);
      if (idx !== keep) deleteChapter(idx, true);
    }
  }

  function isOutOfView(wrapper) {
    var r = wrapper.getBoundingClientRect();
    var vr = viewport.getBoundingClientRect();
    return r.bottom <= vr.top + 1 || r.top >= vr.bottom - 1;
  }

  // Spec: once the previous chapter scrolls out of view it is deleted ~20
  // paragraphs into the new one — and symmetrically when scrolling up.
  function pruneChapters() {
    var focus = state.chapter;
    var idxs = Object.keys(state.loaded);
    for (var i = 0; i < idxs.length; i++) {
      var idx = parseInt(idxs[i], 10);
      if (idx === focus) continue;
      var wrapper = content.querySelector('.reader-chapter[data-chapter-index="' + idx + '"]');
      if (!wrapper || !isOutOfView(wrapper)) continue;
      if (idx < focus) {
        if (state.chapterElement >= PARA_MARGIN || focus - idx >= 2) {
          deleteChapter(idx, false);
        }
      } else {
        var v = visibilityRange(focus);
        var count = state.counts[focus] || 0;
        var intoFromEnd = v.max >= 0 ? count - v.max : 0;
        if (intoFromEnd >= PARA_MARGIN || idx - focus >= 2) {
          deleteChapter(idx, false);
        }
      }
    }
  }

  // -------------------------------------------------------------------------
  // Continuous scrolling — the get_next_chapter / get_previous_chapter flow
  // -------------------------------------------------------------------------

  function fetchNext(fromChapter) {
    if (state.mode !== 'scroll') return;
    var target = fromChapter + 1;
    if (target < 0 || target >= state.total) { state.noNext = true; return; }
    if (state.loaded[target] || state.fetching['n' + target]) return;
    var gen = state.gen;
    state.fetching['n' + target] = true;
    fetch('/get_next_chapter/' + fromChapter)
      .then(function (res) { return res.text(); })
      .then(function (html) {
        delete state.fetching['n' + target];
        if (gen !== state.gen) return;
        if (!html || !html.trim()) { state.noNext = true; return; }
        appendChapter(target, html);
        pruneChapters();
      })
      .catch(function () { delete state.fetching['n' + target]; });
  }

  function fetchPrev(fromChapter) {
    if (state.mode !== 'scroll') return;
    if (fromChapter <= 0) { state.noPrev = true; return; } // first section: inactive
    var target = fromChapter - 1;
    if (state.loaded[target] || state.fetching['p' + target]) return;
    var gen = state.gen;
    state.fetching['p' + target] = true;
    fetch('/get_previous_chapter/' + fromChapter)
      .then(function (res) { return res.text(); })
      .then(function (html) {
        delete state.fetching['p' + target];
        if (gen !== state.gen) return;
        if (!html || !html.trim()) { state.noPrev = true; return; }
        prependChapter(target, html);
        pruneChapters();
      })
      .catch(function () { delete state.fetching['p' + target]; });
  }

  // -------------------------------------------------------------------------
  // Scrolling helpers
  // -------------------------------------------------------------------------

  function scrollElementIntoView(el) {
    var r = el.getBoundingClientRect();
    var vr = viewport.getBoundingClientRect();
    viewport.scrollTop += r.top - vr.top - 12;
    if (state.mode === 'page') {
      viewport.scrollLeft += r.left - vr.left - 24;
      snapAssist();
    }
  }

  // -------------------------------------------------------------------------
  // Jumps (goto / TOC / internal links / boundary page turns)
  // -------------------------------------------------------------------------

  function jumpTo(target, element, anchor) {
    if (target < 0 || target >= state.total) return;
    if (state.loaded[target]) {
      state.gen++;
      applyJump(target, element, anchor);
      return;
    }
    var gen = ++state.gen;
    state.pendingJump = { chapter: target, element: element, anchor: anchor || null };
    purgeAll();
    state.fetching['j' + target] = true;
    fetch('/get_chapter/' + target)
      .then(function (res) { return res.text(); })
      .then(function (html) {
        delete state.fetching['j' + target];
        if (gen !== state.gen) return;
        if (!html || !html.trim()) return;
        appendChapter(target, html);
        applyPendingJump();
      })
      .catch(function () { delete state.fetching['j' + target]; });
  }

  function applyPendingJump() {
    var j = state.pendingJump;
    if (!j || !state.loaded[j.chapter]) return;
    state.pendingJump = null;
    applyJump(j.chapter, j.element, j.anchor);
  }

  function applyJump(target, element, anchor) {
    state.noNext = target >= state.total - 1;
    state.noPrev = target <= 0;
    state.chapter = target;
    state.chapterElement = (element !== null && element !== undefined && element >= 0) ? element : 0;

    if (anchor) {
      var el = document.getElementById(anchor);
      if (!el) {
        var named = document.getElementsByName(anchor);
        if (named && named.length) el = named[0];
      }
      if (el) {
        scrollElementIntoView(el);
        state.chapterElement = elementIndexIn(target, el);
        postPosition(true);
        reportChapter();
        return;
      }
    }

    if (state.mode === 'page') {
      if (element >= 0) {
        var el2 = elementByIndex(target, element);
        if (el2) { scrollElementIntoView(el2); snapAssist(); }
        else viewport.scrollLeft = 0;
      } else if (element === -1) {
        // End of chapter (previous-chapter boundary turn).
        viewport.scrollLeft = viewport.scrollWidth - viewport.clientWidth;
        snapAssist();
      } else {
        viewport.scrollLeft = 0;
      }
    } else {
      if (element >= 0) {
        var el3 = elementByIndex(target, element);
        if (el3) scrollElementIntoView(el3);
        else viewport.scrollTop = 0;
      } else if (element === -1) {
        viewport.scrollTop = viewport.scrollHeight;
      } else {
        viewport.scrollTop = 0;
      }
    }
    postPosition(true);
    reportChapter();
  }

  // -------------------------------------------------------------------------
  // Page mode — CSS multi-column, horizontal overflow, scroll-snap mandatory
  // -------------------------------------------------------------------------

  function columnPeriod() { return viewport.clientWidth || 1; }

  function maxScrollLeft() {
    return Math.max(0, viewport.scrollWidth - viewport.clientWidth);
  }

  function atLastColumn() { return viewport.scrollLeft >= maxScrollLeft() - 2; }

  function atFirstColumn() { return viewport.scrollLeft <= 2; }

  function snapAssist() {
    var p = columnPeriod();
    var target = Math.round(viewport.scrollLeft / p) * p;
    if (target < 0) target = 0;
    if (target > maxScrollLeft()) target = maxScrollLeft();
    if (Math.abs(target - viewport.scrollLeft) > 1) {
      viewport.scrollLeft = target;
    }
  }

  function pageForward() {
    if (atLastColumn()) goRelativeChapter(1);
    else viewport.scrollLeft += columnPeriod();
  }

  function pageBack() {
    if (atFirstColumn()) goRelativeChapter(-1);
    else viewport.scrollLeft -= columnPeriod();
  }

  function goRelativeChapter(delta) {
    var target = state.chapter + delta;
    if (target < 0 || target >= state.total) return;
    if (delta > 0 && state.noNext) return;
    if (delta < 0 && state.noPrev) return;
    jumpTo(target, delta > 0 ? 0 : -1, null);
  }

  // -------------------------------------------------------------------------
  // Commands exposed to Dart
  // -------------------------------------------------------------------------

  function setTheme(vars) {
    var v = typeof vars === 'string' ? JSON.parse(vars) : vars;
    if (!v) return;
    for (var k in v) {
      if (Object.prototype.hasOwnProperty.call(v, k)) {
        document.documentElement.style.setProperty(k, v[k]);
      }
    }
    var meta = document.querySelector('meta[name="theme-color"]');
    if (meta && v['--reader-chrome']) meta.setAttribute('content', v['--reader-chrome']);
  }

  function setMode(mode) {
    mode = mode === 'page' ? 'page' : 'scroll';
    if (mode === state.mode) return;
    state.mode = mode;
    document.body.className = mode === 'page' ? 'mode-page' : '';
    if (mode === 'page') {
      // Page mode paginates exactly one chapter at a time.
      purgeExcept(state.chapter);
      var el = elementByIndex(state.chapter, state.chapterElement);
      if (el) scrollElementIntoView(el);
      else viewport.scrollLeft = 0;
      snapAssist();
    } else {
      var el2 = elementByIndex(state.chapter, state.chapterElement);
      if (el2) scrollElementIntoView(el2);
      else viewport.scrollTop = 0;
    }
    postPosition(true);
  }

  function setFontSize(px) {
    var v = typeof px === 'number' ? px : parseFloat(px);
    if (!v || !isFinite(v) || v < 8 || v > 40) return;
    document.documentElement.style.setProperty('--reader-font-size', v + 'px');
  }

  function gotoChapter(chapter, element, anchor) {
    var c = parseInt(chapter, 10) || 0;
    var e = (element === undefined || element === null) ? 0 : parseInt(element, 10);
    jumpTo(c, isNaN(e) ? 0 : e, anchor || null);
  }

  function getPosition() { return positionPayload(); }

  window.readerApi = {
    setTheme: setTheme,
    setMode: setMode,
    setFontSize: setFontSize,
    goto: gotoChapter,
    getPosition: getPosition
  };

  // -------------------------------------------------------------------------
  // Input: link interception + page-mode tap zones / boundary swipes
  // -------------------------------------------------------------------------

  function handleLink(ev, a) {
    var href = a.getAttribute('href') || '';
    if (!href) { ev.preventDefault(); return; }
    if (href.charAt(0) === '#') {
      var id = href.substring(1);
      var target = document.getElementById(id);
      if (!target) {
        var named = document.getElementsByName(id);
        target = named && named.length ? named[0] : null;
      }
      if (!target) ev.preventDefault();
      return; // same-document anchor: the browser scrolls natively
    }
    var u;
    try { u = new URL(href, location.href); } catch (e) { ev.preventDefault(); return; }
    if (u.protocol !== 'http:' && u.protocol !== 'https:') { ev.preventDefault(); return; }
    if (u.host !== location.host) {
      ev.preventDefault();
      report('externalLink', u.href);
      return;
    }
    ev.preventDefault();
    var path = '';
    try {
      path = decodeURIComponent(u.pathname.replace(/^\/+/, ''));
    } catch (e2) {
      path = u.pathname.replace(/^\/+/, '');
    }
    report('internalLink', JSON.stringify({
      path: path,
      anchor: u.hash ? u.hash.substring(1) : ''
    }));
  }

  document.addEventListener('click', function (ev) {
    var a = ev.target && ev.target.closest ? ev.target.closest('a') : null;
    if (a) { handleLink(ev, a); return; }
    if (state.mode !== 'page') return;
    var w = viewport.clientWidth;
    if (ev.clientX > w * 0.7) pageForward();
    else if (ev.clientX < w * 0.3) pageBack();
  });

  var touchStartX = 0, touchStartY = 0, touchStartTime = 0;
  document.addEventListener('touchstart', function (ev) {
    if (!ev.touches || ev.touches.length !== 1) return;
    touchStartX = ev.touches[0].clientX;
    touchStartY = ev.touches[0].clientY;
    touchStartTime = Date.now();
  }, { passive: true });

  document.addEventListener('touchend', function (ev) {
    if (state.mode !== 'page') return;
    if (!ev.changedTouches || ev.changedTouches.length !== 1) return;
    var dx = ev.changedTouches[0].clientX - touchStartX;
    var dy = ev.changedTouches[0].clientY - touchStartY;
    var dt = Date.now() - touchStartTime;
    if (dt > 600) return;
    if (Math.abs(dx) < 60 || Math.abs(dy) > Math.abs(dx)) return;
    // The native scroller + snap handles columns in between; the JS only
    // turns the chapter at the boundaries.
    if (dx < 0 && atLastColumn()) goRelativeChapter(1);
    else if (dx > 0 && atFirstColumn()) goRelativeChapter(-1);
  }, { passive: true });

  // -------------------------------------------------------------------------
  // Scroll + resize handlers
  // -------------------------------------------------------------------------

  var scrollTimer = null;
  viewport.addEventListener('scroll', function () {
    if (scrollTimer) return;
    scrollTimer = setTimeout(function () {
      scrollTimer = null;
      recomputeFocus();
      if (state.mode === 'page') snapAssist();
      pruneChapters();
      postPosition(false);
    }, 120);
  }, { passive: true });

  var resizeTimer = null;
  window.addEventListener('resize', function () {
    clearTimeout(resizeTimer);
    resizeTimer = setTimeout(function () {
      if (state.mode === 'page') {
        var el = elementByIndex(state.chapter, state.chapterElement);
        if (el) scrollElementIntoView(el);
        snapAssist();
      }
      postPosition(true);
    }, 250);
  });

  // -------------------------------------------------------------------------
  // Boot
  // -------------------------------------------------------------------------

  setTheme(window.__READER_THEME__ || {});
  document.body.className = state.mode === 'page' ? 'mode-page' : '';
  if (cfg.fontSize) setFontSize(cfg.fontSize);

  fetch('/get_chapter/' + state.chapter)
    .then(function (res) { return res.text(); })
    .then(function (html) {
      if (!html || !html.trim()) {
        report('error', JSON.stringify({ message: 'empty first chapter' }));
        return;
      }
      appendChapter(state.chapter, html);
      if (cfg.startElement) {
        var el = elementByIndex(state.chapter, cfg.startElement);
        if (el) scrollElementIntoView(el);
      } else if (state.mode === 'page') {
        viewport.scrollLeft = 0;
      }
      recomputeFocus();
      postPosition(true);
      report('ready', positionPayload());
    })
    .catch(function (err) {
      report('error', JSON.stringify({ message: String(err) }));
    });
})();
  </script>
</body>
</html>
''';
