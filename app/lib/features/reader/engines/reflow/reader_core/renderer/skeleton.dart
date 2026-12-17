import 'dart:convert';

import '../models/reading_mode.dart';

/// Builds the skeleton `index.html` the InAppWebView loads once per book.
///
/// The skeleton is the epub.js-style shell: it owns the reader state (current
/// chapter + element), gives every block element of every injected chapter a
/// `data-elem-index`, tracks visibility with an IntersectionObserver, and
/// talks to Dart over two channels:
///
/// * JS → Dart: `window.flutter_inappwebview.callHandler('readerHost', type, payload)`
///   with types `ready`, `position`, `internalLink`, `externalLink`, `error`.
/// * Dart → JS: `window.readerApi.setTheme/setMode/setFontSize/goto/getPosition`
///   invoked via `evaluateJavascript` from the [ReaderController].
///
/// Chapter flow — lazy loading, prefetching and virtualization — works like
/// this:
///
/// * The DOM is an ordered sequence of `.reader-chapter` wrappers and
///   `.reader-spacer` stand-ins, always in book order. A spacer holds the
///   *measured height* of a chapter that was unloaded, so pruning never
///   changes the scroll geometry and needs no scrollTop compensation in
///   either direction.
/// * Loading is driven by `checkEdges()`, which re-reads the real scroll
///   geometry after every scroll tick and after every mount/prune. It is
///   stateless and self-healing: a prefetch that was dropped or pruned is
///   simply re-triggered on the next tick, unlike one-shot
///   IntersectionObserver transitions which can silently never fire again.
/// * The chapters immediately before/after the reading position are always
///   kept mounted, so scrolling in either direction never hits a dead end.
///
/// Fragments are fetched from the book server's `/get_chapter/<n>` route only
/// (`/get_next_chapter/<n>` and `/get_previous_chapter/<n>` are no longer
/// used and may be removed from the server).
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
  <style id="reader-shell">
    /* The skeleton compensates insertions above the reading position itself
       (scrollTop adjustment right after the DOM change). The engine's native
       scroll anchoring must stay out of the way or the two adjustments stack
       into a double jump. WKWebView has no scroll anchoring at all, so
       disabling it is also the only deterministic behaviour across platforms. */
    #reader-viewport { overflow-anchor: none; }
  </style>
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

  // ---------------------------------------------------------------------------
  // Lazy chapter flow
  //
  // The DOM is an ordered sequence of .reader-chapter wrappers and
  // .reader-spacer stand-ins, always in book order. A chapter is "loaded"
  // while its wrapper is mounted; unloading a far-away wrapper replaces it
  // with a spacer of the same measured height, so pruning never moves the
  // layout and never needs scroll compensation, in either direction.
  //
  // Loading is driven by checkEdges(), re-run after every scroll tick and
  // after every mount/prune. Because it re-reads the real geometry each time
  // instead of waiting for one-shot IntersectionObserver transitions, a
  // dropped or pruned prefetch heals itself on the next tick. This replaces
  // the sentinel system entirely: sentinels fire once per transition, so a
  // chapter that gets pruned while its trigger is still inside the observer
  // margin deadlocks the chain forever.
  // ---------------------------------------------------------------------------

  var NEXT_MARGIN = 1400;   // px from the bottom at which the next chapter loads
  var PREV_MARGIN = 900;    // px from the top at which the previous chapter loads
  var CHAIN_BUDGET = 8;     // max chained auto-loads between user scrolls
  var BLOCK_SEL = 'p,h1,h2,h3,h4,h5,h6,li,blockquote,pre,img,figure,table,hr,div,section,article,aside,header,footer';

  var viewport = document.getElementById('reader-viewport');
  var content = document.getElementById('reader-content');

  var state = {
    chapter: cfg.startChapter || 0,
    chapterElement: cfg.startElement || 0,
    mode: cfg.mode === 'page' ? 'page' : 'scroll',
    total: cfg.totalChapters || 0,
    loaded: {},        // idx -> true while the real wrapper is in the DOM
    spacers: {},       // idx -> spacer element standing in for a pruned chapter
    fetching: {},      // 'c<idx>' -> true while its fragment is in flight
    failed: {},        // idx -> true when the server returned no fragment
    counts: {},        // idx -> leaf element count
    elements: {},      // idx -> [leaf elements]
    visibleFlags: {},  // idx -> { elementIdx -> bool }
    pendingJump: null,
    gen: 0,            // bumped by jumps; stale fetches are dropped
    chainBudget: CHAIN_BUDGET
  };

  var scrollDir = 0;     // 1 = scrolling down, -1 = up, 0 = unknown
  var lastScrollTop = 0;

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
  // Chapter lifecycle: fetch → mount → measure → virtualize
  // -------------------------------------------------------------------------

  function chapterWrapper(idx) {
    return content.querySelector('.reader-chapter[data-chapter-index="' + idx + '"]');
  }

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
    return wrapper;
  }

  function registerChapter(wrapper, idx) {
    state.loaded[idx] = true;
    var els = state.elements[idx] || [];
    for (var i = 0; i < els.length; i++) elementObserver.observe(els[i]);
  }

  function slotIndexOf(el) {
    var v = parseInt(el.dataset.chapterIndex, 10);
    return isNaN(v) ? -1 : v;
  }

  // Inserts a wrapper (or spacer) so that the children of #reader-content
  // stay in strict book order. Spacers occupy their chapter's slot too.
  function insertAtSlot(idx, el) {
    var kids = content.children;
    for (var i = 0; i < kids.length; i++) {
      var k = slotIndexOf(kids[i]);
      if (k !== -1 && k > idx) {
        content.insertBefore(el, kids[i]);
        return;
      }
    }
    content.appendChild(el);
  }

  function firstSlotIndex() {
    var m = -1;
    var kids = content.children;
    for (var i = 0; i < kids.length; i++) {
      var v = slotIndexOf(kids[i]);
      if (v !== -1 && (m === -1 || v < m)) m = v;
    }
    return m;
  }

  function lastSlotIndex() {
    var m = -1;
    var kids = content.children;
    for (var i = 0; i < kids.length; i++) {
      var v = slotIndexOf(kids[i]);
      if (v !== -1 && v > m) m = v;
    }
    return m;
  }

  function loadChapter(idx) {
    if (idx < 0 || idx >= state.total) return Promise.resolve(null);
    if (state.failed[idx]) return Promise.resolve(null);
    if (state.loaded[idx]) return Promise.resolve(chapterWrapper(idx));
    if (state.fetching['c' + idx]) return Promise.resolve(null);
    var gen = state.gen;
    state.fetching['c' + idx] = true;
    return fetch('/get_chapter/' + idx)
      .then(function (res) { return res.text(); })
      .then(function (html) {
        delete state.fetching['c' + idx];
        if (gen !== state.gen) {
          // Stale generation — but if this fetch is the one a pending jump is
          // waiting for, retry it once with the fresh generation.
          if (state.pendingJump && state.pendingJump.chapter === idx) {
            loadChapter(idx);
          }
          return null;
        }
        if (!html || !html.trim()) {
          state.failed[idx] = true;
          if (state.pendingJump && state.pendingJump.chapter === idx) {
            state.pendingJump = null;
          }
          return null;
        }
        return mountChapter(idx, html);
      })
      .catch(function () {
        delete state.fetching['c' + idx];
        return null;
      });
  }

  function mountChapter(idx, html) {
    var wrapper = createChapter(idx, html);
    var spacer = state.spacers[idx] || null;
    var spacerH = spacer ? spacer.getBoundingClientRect().height : 0;
    insertAtSlot(idx, wrapper);
    if (spacer && spacer.parentNode) spacer.parentNode.removeChild(spacer);
    if (spacer) delete state.spacers[idx];
    registerChapter(wrapper, idx);
    // Content appearing above the reading position shifts everything down;
    // absorb the delta synchronously so the text under the user's eyes does
    // not move. (Native scroll anchoring is disabled for #reader-viewport.)
    if (state.mode === 'scroll' && idx < state.chapter) {
      var delta = wrapper.getBoundingClientRect().height - spacerH;
      if (delta) viewport.scrollTop += delta;
    }
    applyPendingJump();
    scheduleCheck();
    return wrapper;
  }

  function unmountChapter(idx, keepGeometry) {
    if (!state.loaded[idx]) return;
    state.loaded[idx] = false;
    var wrapper = chapterWrapper(idx);
    if (!wrapper) return;
    var els = state.elements[idx] || [];
    for (var i = 0; i < els.length; i++) elementObserver.unobserve(els[i]);
    if (keepGeometry) {
      // Same-height spacer: the layout does not move at all, so no scroll
      // compensation is needed and pruning is safe in both directions.
      var spacer = document.createElement('div');
      spacer.className = 'reader-spacer';
      spacer.style.height = wrapper.getBoundingClientRect().height + 'px';
      spacer.dataset.chapterIndex = String(idx);
      if (wrapper.parentNode) content.insertBefore(spacer, wrapper);
      else content.appendChild(spacer);
      state.spacers[idx] = spacer;
    }
    if (wrapper.parentNode) wrapper.parentNode.removeChild(wrapper);
    delete state.elements[idx];
    delete state.counts[idx];
    delete state.visibleFlags[idx];
  }

  function purgeExcept(keep) {
    var idxs = Object.keys(state.loaded);
    for (var i = 0; i < idxs.length; i++) {
      var idx = parseInt(idxs[i], 10);
      if (idx !== keep) unmountChapter(idx, false);
    }
  }

  function isOutOfView(wrapper) {
    var r = wrapper.getBoundingClientRect();
    var vr = viewport.getBoundingClientRect();
    return r.bottom <= vr.top + 1 || r.top >= vr.bottom - 1;
  }

  function pruneFar() {
    if (state.mode !== 'scroll') return;
    var focus = state.chapter;
    var idxs = Object.keys(state.loaded);
    for (var i = 0; i < idxs.length; i++) {
      var idx = parseInt(idxs[i], 10);
      if (idx === focus) continue;
      // The immediate neighbours always stay mounted so that scrolling in
      // either direction never runs into a dead end with nothing to load.
      if (Math.abs(idx - focus) < 2) continue;
      var wrapper = chapterWrapper(idx);
      if (!wrapper || !isOutOfView(wrapper)) continue;
      unmountChapter(idx, true);
    }
  }

  // -------------------------------------------------------------------------
  // Edge checks — the self-healing replacement for the sentinel system
  // -------------------------------------------------------------------------

  function nearBottom() {
    return viewport.scrollTop + viewport.clientHeight >=
        viewport.scrollHeight - NEXT_MARGIN;
  }

  function nearTop() {
    return viewport.scrollTop <= PREV_MARGIN;
  }

  function tryLoad(idx) {
    if (idx < 0 || idx >= state.total) return false;
    if (state.loaded[idx] || state.failed[idx] || state.fetching['c' + idx]) return false;
    loadChapter(idx);
    return true;
  }

  function checkEdges() {
    if (state.mode !== 'scroll') return;
    if (lastSlotIndex() < 0) return;
    // Always keep the immediate neighbours of the reading position warm.
    // This also restores a spacer the moment the focus moves next to it.
    tryLoad(state.chapter - 1);
    tryLoad(state.chapter + 1);
    // Chain further out on real geometry, in the direction the user reads.
    // The chain target is the slot AFTER the last existing one (wrapper or
    // spacer): a just-measured spacer already contributes its height to
    // scrollHeight, so the margin check makes progress and terminates.
    if (scrollDir >= 0 && nearBottom() && state.chainBudget > 0) {
      if (tryLoad(lastSlotIndex() + 1)) state.chainBudget--;
    }
    if (scrollDir <= 0 && nearTop() && state.chainBudget > 0) {
      if (tryLoad(firstSlotIndex() - 1)) state.chainBudget--;
    }
    pruneFar();
  }

  var checkTimer = null;
  function scheduleCheck() {
    if (checkTimer) return;
    checkTimer = setTimeout(function () {
      checkTimer = null;
      checkEdges();
    }, 16);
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
    state.pendingJump = { chapter: target, element: element, anchor: anchor || null };
    state.chainBudget = 0;
    // Bump the generation to drop in-flight prefetches — but not when the
    // fetch that would satisfy this very jump is already in flight.
    if (!state.fetching['c' + target]) state.gen++;
    if (state.mode === 'page') {
      // Page mode paginates exactly one chapter at a time.
      purgeExcept(target);
    }
    if (state.loaded[target]) {
      applyPendingJump();
      scheduleCheck();
      return;
    }
    loadChapter(target);   // mountChapter applies the pending jump when ready
  }

  function applyPendingJump() {
    var j = state.pendingJump;
    if (!j || !state.loaded[j.chapter]) return;
    state.pendingJump = null;
    applyJump(j.chapter, j.element, j.anchor);
  }

  function applyJump(target, element, anchor) {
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
      state.chainBudget = CHAIN_BUDGET;
      var el2 = elementByIndex(state.chapter, state.chapterElement);
      if (el2) scrollElementIntoView(el2);
      else viewport.scrollTop = 0;
      scheduleCheck();
    }
    postPosition(true);
  }

  function setFontSize(px) {
    var v = typeof px === 'number' ? px : parseFloat(px);
    if (!v || !isFinite(v) || v < 8 || v > 40) return;
    document.documentElement.style.setProperty('--reader-font-size', v + 'px');
    // Spacer heights were measured at the old size; re-warm the neighbours so
    // the standing geometry gets re-measured where it matters.
    state.chainBudget = CHAIN_BUDGET;
    scheduleCheck();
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
    // User activity re-arms the chained prefetch budget.
    state.chainBudget = CHAIN_BUDGET;
    var st = viewport.scrollTop;
    if (st > lastScrollTop + 1) scrollDir = 1;
    else if (st < lastScrollTop - 1) scrollDir = -1;
    lastScrollTop = st;
    if (scrollTimer) return;
    scrollTimer = setTimeout(function () {
      scrollTimer = null;
      recomputeFocus();
      if (state.mode === 'page') snapAssist();
      checkEdges();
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
      state.chainBudget = CHAIN_BUDGET;
      scheduleCheck();   // re-measures neighbour spacers, compensating deltas
      postPosition(true);
    }, 250);
  });

  // -------------------------------------------------------------------------
  // Boot
  // -------------------------------------------------------------------------

  document.body.className = state.mode === 'page' ? 'mode-page' : '';
  if (cfg.fontSize) setFontSize(cfg.fontSize);

  loadChapter(state.chapter).then(function (wrapper) {
    if (!wrapper) {
      report('error', JSON.stringify({ message: 'empty first chapter' }));
      return;
    }
    if (cfg.startElement) {
      var el = elementByIndex(state.chapter, cfg.startElement);
      if (el) scrollElementIntoView(el);
    } else if (state.mode === 'page') {
      viewport.scrollLeft = 0;
    }
    recomputeFocus();
    checkEdges();
    postPosition(true);
    report('ready', positionPayload());
  });
})();
  </script>
</body>
</html>
''';

