import Foundation
import WebKit

nonisolated enum PageFitProblem: String, Codable, Sendable {
    case overflowsViewport
    case fixedWidthTooWide
    case narrowCentredColumn
    case tallFixedHeader
    case tallFixedFooter
    case wideTable
    case wideMedia
}

nonisolated struct PageFitFinding: Codable, Equatable, Sendable {
    let selector: String
    let tag: String
    let x: Int
    let y: Int
    let w: Int
    let h: Int
    let position: String
    let width: String
    let minWidth: String
    let maxWidth: String
    let problem: PageFitProblem
}

nonisolated struct PageFitProbeResult: Codable, Equatable, Sendable {
    let viewportWidth: Int
    let viewportHeight: Int
    let scrollWidth: Int
    let scrollHeight: Int
    let devicePixelRatio: Double
    let findings: [PageFitFinding]
    // the site declares a mobile viewport of its own (orbit's injected one is not counted).
    let hasViewportMeta: Bool
    let screenWidth: Int
    let textLength: Int
    let positionedCount: Int
    // orbit's viewport tag is already in the page from an earlier fit, and whether that fit also reflowed the text.
    let orbitReflowed: Bool
    let orbitReflowedText: Bool
    // the css of orbit's style element, nil without one and empty when it is not where an injection would put it.
    let orbitStyle: String?
    // even zoomed all the way out the page is wider than the web view: webkit's desktop layout on an ipad sizes a page
    // without a viewport tag to its content but scales it for a wider screen than the page area.
    let widerThanView: Bool

    var overflowsHorizontally: Bool { scrollWidth > viewportWidth + 2 }

    // a desktop-only page drawn at 980 px and shrunk: worth reflowing at the device width when it is mostly text,
    // left alone when it is a positioned, graphical layout that would fall apart.
    var wantsReflow: Bool {
        if orbitReflowedText { return true }
        guard !hasViewportMeta, screenWidth > 0 else { return false }
        return Double(viewportWidth) >= Double(screenWidth) * 1.3 && textLength >= 400 && positionedCount <= 4
    }

    // a device-width viewport tag makes webkit scale the page to the view's own width.
    var wantsDeviceWidth: Bool {
        wantsReflow || orbitReflowed || (!hasViewportMeta && widerThanView)
    }

    var needsFit: Bool { wantsDeviceWidth || !findings.isEmpty || overflowsHorizontally }
}

enum PageFitProbe {
    static let styleID = "orbit-page-fit"
    static let world = WKContentWorld.world(name: "OrbitPageFit")

    static func run(in webView: WKWebView) async throws -> PageFitProbeResult {
        let arguments: [String: Any] = ["widerThanView": isWiderThanView(webView)]
        let value = try await webView.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: world)
        guard let json = value as? String, let data = json.data(using: .utf8) else {
            throw PageFitError.probeFailed
        }
        return try JSONDecoder().decode(PageFitProbeResult.self, from: data)
    }

    // returns true when it took orbit's viewport tag back out of the page.
    @discardableResult
    static func inject(_ css: PageFitCSS, in webView: WKWebView) async throws -> Bool {
        let arguments: [String: Any] = ["css": css.text, "reflow": css.reflows, "reflowText": css.reflowsText]
        let value = try await webView.callAsyncJavaScript(injectScript, arguments: arguments, in: nil, contentWorld: world)
        return value as? Bool ?? false
    }

    // fits the page's top rows that overflow their own width, by letting a text field in them narrow so the logo and
    // controls beside it keep their size; `enabled` false takes every such edit back out. returns the rows fitted.
    @discardableResult
    static func fitRows(in webView: WKWebView, enabled: Bool) async throws -> Int {
        let value = try await webView.callAsyncJavaScript(rowFitScript, arguments: ["enabled": enabled], in: nil, contentWorld: world)
        return (value as? NSNumber)?.intValue ?? 0
    }

    // the page's width at webkit's narrowest zoom, against the width left between the content insets.
    static func isWiderThanView(_ webView: WKWebView) -> Bool {
        let scrollView = webView.scrollView
        let visible = webView.bounds.width - scrollView.contentInset.left - scrollView.contentInset.right
        guard visible > 0, scrollView.zoomScale > 0 else { return false }
        let narrowest = scrollView.contentSize.width / scrollView.zoomScale * scrollView.minimumZoomScale
        return narrowest > visible + 1
    }

    // the existing style is lifted out while measuring, so a re-probe sees the original layout; the swap is
    // synchronous, so nothing is painted in between.
    private static let script = #"""
    const STYLE_ID = 'orbit-page-fit';
    const previous = document.getElementById(STYLE_ID);
    const previousParent = previous ? previous.parentNode : null;
    if (previous) previous.remove();
    try {
      const root = document.documentElement;
      const vw = root.clientWidth || window.innerWidth;
      const vh = window.innerHeight;
      const rnd = Math.round;
      const body = document.body;
      const findings = [];
      const MAX = 24;
      const mediaTags = new Set(['IMG', 'VIDEO', 'IFRAME', 'CANVAS', 'SVG']);
      const skipTags = new Set(['SCRIPT', 'STYLE', 'LINK', 'META', 'NOSCRIPT', 'TEMPLATE', 'BR', 'HEAD', 'TITLE']);
      const simpleClass = /^[A-Za-z_][A-Za-z0-9_-]{0,39}$/;
      const esc = s => (window.CSS && CSS.escape) ? CSS.escape(s) : String(s).replace(/[^a-zA-Z0-9_-]/g, '\\$&');

      function segmentFor(el) {
        if (el.id) {
          const s = '#' + esc(el.id);
          try { if (document.querySelectorAll(s).length === 1) return { text: s, anchored: true }; } catch (e) {}
        }
        let s = el.tagName.toLowerCase();
        const classes = Array.from(el.classList).filter(c => simpleClass.test(c)).slice(0, 2);
        for (const c of classes) s += '.' + esc(c);
        const parent = el.parentElement;
        if (parent) {
          const same = Array.prototype.filter.call(parent.children, n => n.tagName === el.tagName);
          if (same.length > 1) s += ':nth-of-type(' + (same.indexOf(el) + 1) + ')';
        }
        return { text: s, anchored: false };
      }

      function selectorFor(el) {
        const segments = [];
        let node = el;
        for (let depth = 0; depth < 4 && node && node.nodeType === 1; depth++) {
          const seg = segmentFor(node);
          segments.unshift(seg.text);
          const sel = segments.join(' > ');
          try {
            const hits = document.querySelectorAll(sel);
            if (hits.length === 1 && hits[0] === el) return sel.length <= 240 ? sel : null;
          } catch (e) { return null; }
          if (seg.anchored || node === body) break;
          node = node.parentElement;
        }
        return null;
      }

      function visible(cs, rect) {
        return cs.display !== 'none' && cs.visibility !== 'hidden' && parseFloat(cs.opacity) > 0.01 && rect.width > 0 && rect.height > 0;
      }

      function clippedByAncestor(el) {
        for (let p = el.parentElement; p && p !== body && p !== root; p = p.parentElement) {
          const cs = getComputedStyle(p);
          if (cs.overflowX !== 'visible') {
            const r = p.getBoundingClientRect();
            if (r.right <= vw + 2 && r.width <= vw + 2) return true;
          }
        }
        return false;
      }

      function classify(el, cs, rect) {
        if (rect.left >= vw - 2 || rect.right <= 0) return null;
        const fixedLike = cs.position === 'fixed' || cs.position === 'sticky';
        if (fixedLike && rect.width >= vw * 0.5 && rect.height > vh * 0.18 && rect.height < vh * 0.6) {
          if (rect.top <= 2) return 'tallFixedHeader';
          if (rect.bottom >= vh - 2) return 'tallFixedFooter';
        }
        if (el.tagName === 'TABLE' && (rect.width > vw + 2 || rect.right > vw + 2)) return 'wideTable';
        if (mediaTags.has(el.tagName.toUpperCase()) && rect.width > vw + 2) return 'wideMedia';
        if (rect.width > vw + 2 || parseFloat(cs.minWidth) > vw + 2) return 'fixedWidthTooWide';
        if (rect.right > vw + 2) return 'overflowsViewport';
        return null;
      }

      function describe(el, cs, rect, problem, selector) {
        return {
          selector: selector,
          tag: el.tagName.toLowerCase(),
          x: rnd(rect.left), y: rnd(rect.top), w: rnd(rect.width), h: rnd(rect.height),
          position: cs.position, width: cs.width, minWidth: cs.minWidth, maxWidth: cs.maxWidth,
          problem: problem
        };
      }

      let column = null;
      if (vw >= 600 && body) {
        let best = 0;
        const candidates = document.querySelectorAll('main, [role=main], article, #content, #main, .container, .wrapper, .content, .page');
        for (let i = 0; i < Math.min(candidates.length, 40); i++) {
          const el = candidates[i];
          const cs = getComputedStyle(el);
          const rect = el.getBoundingClientRect();
          if (!visible(cs, rect)) continue;
          const left = rect.left, right = vw - rect.right;
          if (rect.width < vw * 0.82 && rect.width > vw * 0.35 && left >= vw * 0.05 && right >= vw * 0.05
              && Math.abs(left - right) < vw * 0.04 && rect.height > vh * 0.4) {
            const area = rect.width * rect.height;
            if (area > best) { best = area; column = el; }
          }
        }
        if (column) {
          const selector = selectorFor(column);
          if (selector) {
            findings.push(describe(column, getComputedStyle(column), column.getBoundingClientRect(), 'narrowCentredColumn', selector));
          } else {
            column = null;
          }
        }
      }

      const all = body ? body.querySelectorAll('*') : [];
      const limit = Math.min(all.length, 5000);
      // nothing under a picked or undisplayed element can be a finding, and tree order keeps its descendants together.
      // a hidden element's descendants can turn visible again, so those are still looked at.
      let pruned = null;
      for (let i = 0; i < limit && findings.length < MAX; i++) {
        const el = all[i];
        if (pruned && pruned.contains(el)) continue;
        if (el === column || skipTags.has(el.tagName) || el.ownerSVGElement) continue;
        const cs = getComputedStyle(el);
        if (cs.display === 'none') { pruned = el; continue; }
        if (cs.visibility === 'hidden' || parseFloat(cs.opacity) <= 0.01) continue;
        const rect = el.getBoundingClientRect();
        if (!visible(cs, rect)) continue;
        const problem = classify(el, cs, rect);
        if (!problem) continue;
        if ((problem === 'overflowsViewport' || problem === 'fixedWidthTooWide' || problem === 'wideTable' || problem === 'wideMedia')
            && clippedByAncestor(el)) continue;
        const selector = selectorFor(el);
        if (!selector) continue;
        pruned = el;
        findings.push(describe(el, cs, rect, problem, selector));
      }

      const ours = document.getElementById('orbit-page-fit-viewport');
      const siteMeta = Array.from(document.querySelectorAll('meta[name="viewport" i]')).filter(m => m !== ours);
      const hasViewportMeta = siteMeta.some(m => /width\s*=\s*device-width|initial-scale/i.test(m.getAttribute('content') || ''));
      const screenWidth = (window.screen && window.screen.width) || 0;
      const orbitReflowedText = !!ours && ours.dataset.orbitText === '1';
      // both are costly and only decide a reflow, so they stay zero where that is already settled.
      let textLength = 0;
      let positionedCount = 0;
      if (!(hasViewportMeta || orbitReflowedText || vw < screenWidth * 1.3)) {
        textLength = body ? Math.min((body.innerText || '').length, 100000) : 0;
        let undisplayed = null;
        for (let i = 0; i < Math.min(all.length, 1500); i++) {
          const el = all[i];
          if (undisplayed && undisplayed.contains(el)) continue;
          if (skipTags.has(el.tagName)) continue;
          const cs = getComputedStyle(el);
          if (cs.display === 'none') { undisplayed = el; continue; }
          if (cs.position !== 'absolute') continue;
          const r = el.getBoundingClientRect();
          if (r.width > 40 && r.height > 40) positionedCount++;
        }
      }

      return JSON.stringify({
        hasViewportMeta: hasViewportMeta,
        screenWidth: screenWidth,
        textLength: textLength,
        positionedCount: positionedCount,
        orbitReflowed: !!ours,
        orbitReflowedText: orbitReflowedText,
        orbitStyle: previous ? (previousParent === (document.head || root) ? previous.textContent : '') : null,
        widerThanView: !!widerThanView,
        viewportWidth: vw,
        viewportHeight: vh,
        scrollWidth: Math.max(root.scrollWidth, body ? body.scrollWidth : 0),
        scrollHeight: Math.max(root.scrollHeight, body ? body.scrollHeight : 0),
        devicePixelRatio: window.devicePixelRatio || 1,
        findings: findings
      });
    } finally {
      if (previous && previousParent) previousParent.appendChild(previous);
    }
    """#

    // a row is a horizontal flex box near the top of the screen holding a text field beside other drawn items. it is
    // fitted only when its items overlap or run past its edges, and the fit stays only if afterwards nothing overlaps
    // and every field keeps a usable width. edits are inline styles kept on the isolated world's window, taken out
    // before each look so the page is measured as it ships; a resize of a watched row looks again by itself.
    private static let rowFitScript = #"""
    const root = document.documentElement;
    const body = document.body;
    const state = window.__orbitRowFit || (window.__orbitRowFit = { edits: [], rows: [], observer: null, frame: 0, run: null });
    const ELASTIC = 'input:not([type]),input[type=text],input[type=search],input[type=email],input[type=url],input[type=tel],'
      + 'input[type=password],input[type=number],textarea,[role=searchbox],[role=combobox]';
    const FLOOR = 96;
    const px = v => parseFloat(v) || 0;
    const placed = cs => cs.position === 'absolute' || cs.position === 'fixed';
    const horizontal = cs => /^(inline-)?flex$/.test(cs.display) && !cs.flexDirection.startsWith('column') && cs.flexWrap === 'nowrap';

    function drawn(el) {
      const r = el.getBoundingClientRect();
      if (r.width <= 1 || r.height <= 1) return false;
      const cs = getComputedStyle(el);
      return cs.visibility !== 'hidden' && parseFloat(cs.opacity) >= 0.05;
    }

    function set(el, prop, value) {
      state.edits.push({ el: el, prop: prop, value: el.style.getPropertyValue(prop), priority: el.style.getPropertyPriority(prop), applied: value });
      el.style.setProperty(prop, value, 'important');
    }

    // only a value still as orbit set it goes back; one the page or the camera wrap has since changed is theirs.
    function undo(from) {
      for (let n = state.edits.length - 1; n >= from; n--) {
        const e = state.edits[n];
        if (e.el.style.getPropertyValue(e.prop) !== e.applied) continue;
        if (e.value) e.el.style.setProperty(e.prop, e.value, e.priority); else e.el.style.removeProperty(e.prop);
      }
      state.edits.length = from;
    }

    // how far right an item's drawing reaches: its box, and whatever in-flow content runs out of it unclipped. hidden
    // and absolutely positioned pieces, such as a closed dropdown, are not part of the row.
    function reachOf(el) {
      let right = el.getBoundingClientRect().right;
      let seen = 0;
      const walk = node => {
        for (const k of node.children) {
          if (++seen > 200) return;
          const ks = getComputedStyle(k);
          if (ks.display === 'none' || placed(ks) || ks.visibility === 'hidden') continue;
          const r = k.getBoundingClientRect();
          if (r.width > 0 && r.height > 0) right = Math.max(right, r.right);
          if (ks.overflowX === 'visible') walk(k);
        }
      };
      if (getComputedStyle(el).overflowX === 'visible') walk(el);
      return right;
    }

    // the row's laid-out items, left to right, each with how far its drawing reaches.
    function items(row) {
      const out = [];
      for (const c of row.children) {
        const cs = getComputedStyle(c);
        if (cs.display === 'none' || placed(cs) || !drawn(c)) continue;
        const r = c.getBoundingClientRect();
        const reach = reachOf(c);
        out.push({ el: c, left: r.left, right: r.right, reach: reach, spills: reach > r.right + 1 });
      }
      return out.sort((a, b) => a.left - b.left);
    }

    // the items that run into their right-hand neighbour, or out of sight. a row's end items may hang past it into
    // the space around it; they are only lost where something clips them, or at the screen's edge.
    function collisions(row, list) {
      let left = 0, right = root.clientWidth || innerWidth;
      for (let n = row; n && n !== body && n !== root; n = n.parentElement) {
        if (getComputedStyle(n).overflowX === 'visible') continue;
        const r = n.getBoundingClientRect();
        left = Math.max(left, r.left);
        right = Math.min(right, r.right);
        break;
      }
      const out = [];
      list.forEach((it, n) => {
        const limit = n + 1 < list.length ? list[n + 1].left : right;
        if (it.reach > limit + 1 || (n === 0 && it.left < left - 1)) out.push(it);
      });
      return out;
    }

    function crowded(row) {
      const list = items(row);
      return list.length >= 2 && collisions(row, list).length > 0;
    }

    // rows around each field near the top: every horizontal flex ancestor where the field's branch has drawn
    // neighbours, nearest first.
    function candidates() {
      const vw = root.clientWidth || innerWidth;
      const found = [];
      let seen = 0;
      for (const field of document.querySelectorAll(ELASTIC)) {
        if (++seen > 40) break;
        const fr = field.getBoundingClientRect();
        if (fr.bottom <= 0 || fr.top > Math.min(320, innerHeight * 0.4) || !drawn(field)) continue;
        let branch = field;
        for (let n = field.parentElement, depth = 0; n && n !== body && n !== root && depth < 10; branch = n, n = n.parentElement, depth++) {
          const cs = getComputedStyle(n);
          if (!horizontal(cs) || n.getBoundingClientRect().width < vw * 0.4) continue;
          const neighbours = Array.prototype.some.call(n.children, c => c !== branch && !placed(getComputedStyle(c)) && drawn(c));
          if (!neighbours) continue;
          let entry = found.find(e => e.row === n);
          if (!entry) { entry = { row: n, fields: [] }; found.push(entry); }
          if (!entry.fields.includes(field)) entry.fields.push(field);
        }
      }
      return found;
    }

    // the field's branch may shrink below its content; the other items keep the width their drawing needs.
    function loosen(row, fields) {
      const chain = new Set();
      for (const f of fields) for (let n = f; n && n !== row; n = n.parentElement) chain.add(n);
      for (const n of chain) {
        const cs = getComputedStyle(n);
        const inRow = horizontal(getComputedStyle(n.parentElement));
        if (cs.minWidth !== '0px') set(n, 'min-width', '0px');
        if (inRow && px(cs.flexShrink) === 0) set(n, 'flex-shrink', '1');
        if (!inRow && cs.maxWidth === 'none') set(n, 'max-width', '100%');
      }
      const list = items(row);
      const colliding = collisions(row, list);
      for (const it of list) {
        if (chain.has(it.el)) continue;
        if (px(getComputedStyle(it.el).flexShrink) !== 0) set(it.el, 'flex-shrink', '0');
        if (it.spills && colliding.includes(it)) set(it.el, 'min-width', Math.ceil(it.reach - it.left) + 'px');
      }
      space(row, chain);
    }

    // where an item's drawing starts and ends: the icons, images, text and bordered or filled boxes inside it, not the
    // empty part of its box.
    function inked(el) {
      let left = Infinity, right = -Infinity, seen = 0;
      const take = n => {
        const r = n.getBoundingClientRect();
        if (r.width > 0 && r.height > 0) { left = Math.min(left, r.left); right = Math.max(right, r.right); }
      };
      const walk = node => {
        for (const k of node.children) {
          if (++seen > 200) return;
          const ks = getComputedStyle(k);
          if (ks.display === 'none' || placed(ks) || ks.visibility === 'hidden' || parseFloat(ks.opacity) < 0.05) continue;
          const clear = c => /rgba\([^)]*,\s*0\)$|transparent/.test(c);
          const filled = ks.backgroundImage !== 'none' || !clear(ks.backgroundColor)
            || (px(ks.borderLeftWidth) > 0 && !clear(ks.borderLeftColor)) || (px(ks.borderRightWidth) > 0 && !clear(ks.borderRightColor));
          if (!k.firstElementChild || filled || k.tagName === 'IMG' || k.tagName === 'svg' || k.tagName === 'INPUT') take(k);
          else walk(k);
        }
      };
      walk(el);
      if (left === Infinity) {
        const r = el.getBoundingClientRect();
        return { left: r.left, right: r.right };
      }
      return { left: left, right: right };
    }

    // the field's branch keeps clear of its neighbours by the spacing the row already shows between its other items,
    // and never less than 8 px, so the narrowed field sits where the site's own layout would put it.
    function space(row, chain) {
      const list = items(row).map(it => Object.assign(it, { ink: inked(it.el), chained: chain.has(it.el) }));
      const gaps = [];
      for (let n = 0; n + 1 < list.length; n++) {
        if (list[n].chained || list[n + 1].chained) continue;
        const g = list[n + 1].ink.left - list[n].ink.right;
        if (g > 0) gaps.push(g);
      }
      const want = Math.max(8, gaps.length ? Math.min(...gaps) : 0);
      list.forEach((it, n) => {
        if (!it.chained) return;
        const cs = getComputedStyle(it.el);
        const before = n > 0 ? it.ink.left - list[n - 1].ink.right : Infinity;
        const after = n + 1 < list.length ? list[n + 1].ink.left - it.ink.right : Infinity;
        if (before < want) set(it.el, 'margin-left', Math.ceil(px(cs.marginLeft) + want - before) + 'px');
        if (after < want) set(it.el, 'margin-right', Math.ceil(px(cs.marginRight) + want - after) + 'px');
      });
    }

    function fit() {
      undo(0);
      const fitted = [];
      for (const { row, fields } of candidates()) {
        if (!crowded(row)) continue;
        const widths = fields.map(f => f.getBoundingClientRect().width);
        const mark = state.edits.length;
        loosen(row, fields);
        const usable = fields.every((f, n) => f.getBoundingClientRect().width >= Math.min(FLOOR, widths[n]) - 1);
        if (crowded(row) || !usable) { undo(mark); continue; }
        fitted.push(row);
      }
      return fitted;
    }

    // a watched row that changes size (a rotation, a fold, the page relaying itself out) is looked at again on the
    // next frame; orbit's own edits only move items inside a row, never the row itself.
    function watch() {
      if (!state.observer) {
        state.sizes = new WeakMap();
        state.observer = new ResizeObserver(entries => {
          // observing a row reports it once at its current size; only a real change looks again.
          let changed = false;
          for (const e of entries) {
            const box = e.borderBoxSize && e.borderBoxSize[0];
            const r = box ? null : e.target.getBoundingClientRect();
            const size = box ? Math.round(box.inlineSize) + 'x' + Math.round(box.blockSize) : Math.round(r.width) + 'x' + Math.round(r.height);
            if (state.sizes.get(e.target) !== size) { state.sizes.set(e.target, size); changed = true; }
          }
          if (!changed) return;
          cancelAnimationFrame(state.frame);
          state.frame = requestAnimationFrame(() => { if (state.run) state.run(); });
        });
      }
      state.observer.disconnect();
      for (const { row } of candidates()) {
        const r = row.getBoundingClientRect();
        state.sizes.set(row, Math.round(r.width) + 'x' + Math.round(r.height));
        state.observer.observe(row);
      }
    }

    if (!enabled) {
      if (state.observer) state.observer.disconnect();
      cancelAnimationFrame(state.frame);
      state.run = null;
      undo(0);
      return 0;
    }
    state.run = fit;
    const rows = fit();
    watch();
    return rows.length;
    """#

    private static let injectScript = #"""
    const id = 'orbit-page-fit';
    const existing = document.getElementById(id);
    if (existing) existing.remove();
    if (css) {
      const style = document.createElement('style');
      style.id = id;
      style.textContent = css;
      (document.head || document.documentElement).appendChild(style);
    }
    const metaID = 'orbit-page-fit-viewport';
    const meta = document.getElementById(metaID);
    if (reflow && !meta) {
      const tag = document.createElement('meta');
      tag.id = metaID;
      tag.name = 'viewport';
      tag.content = 'width=device-width, initial-scale=1';
      if (reflowText) tag.dataset.orbitText = '1';
      (document.head || document.documentElement).appendChild(tag);
    } else if (reflow && meta) {
      if (reflowText) { meta.dataset.orbitText = '1'; } else { delete meta.dataset.orbitText; }
    } else if (!reflow && meta) {
      meta.remove();
      return true;
    }
    return false;
    """#
}

nonisolated enum PageFitError: Error {
    case probeFailed
    case timedOut
}
