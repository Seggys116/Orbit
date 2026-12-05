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
    // orbit's viewport tag is already in the page from an earlier fit.
    let orbitReflowed: Bool

    var overflowsHorizontally: Bool { scrollWidth > viewportWidth + 2 }

    // a desktop-only page drawn at 980 px and shrunk: worth reflowing at the device width when it is mostly text,
    // left alone when it is a positioned, graphical layout that would fall apart.
    var wantsReflow: Bool {
        if orbitReflowed { return true }
        guard !hasViewportMeta, screenWidth > 0 else { return false }
        return Double(viewportWidth) >= Double(screenWidth) * 1.3 && textLength >= 400 && positionedCount <= 4
    }

    var needsFit: Bool { wantsReflow || !findings.isEmpty || overflowsHorizontally }
}

enum PageFitProbe {
    static let styleID = "orbit-page-fit"
    static let world = WKContentWorld.world(name: "OrbitPageFit")

    static func run(in webView: WKWebView) async throws -> PageFitProbeResult {
        let value = try await webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: world)
        guard let json = value as? String, let data = json.data(using: .utf8) else {
            throw PageFitError.probeFailed
        }
        return try JSONDecoder().decode(PageFitProbeResult.self, from: data)
    }

    static func inject(_ css: PageFitCSS, in webView: WKWebView) async throws {
        _ = try await webView.callAsyncJavaScript(injectScript, arguments: ["css": css.text, "reflow": css.reflows], in: nil, contentWorld: world)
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
      const picked = [];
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
      for (let i = 0; i < limit && findings.length < MAX; i++) {
        const el = all[i];
        if (el === column || skipTags.has(el.tagName) || el.ownerSVGElement) continue;
        if (picked.some(p => p.contains(el))) continue;
        const cs = getComputedStyle(el);
        const rect = el.getBoundingClientRect();
        if (!visible(cs, rect)) continue;
        const problem = classify(el, cs, rect);
        if (!problem) continue;
        if ((problem === 'overflowsViewport' || problem === 'fixedWidthTooWide' || problem === 'wideTable' || problem === 'wideMedia')
            && clippedByAncestor(el)) continue;
        const selector = selectorFor(el);
        if (!selector) continue;
        picked.push(el);
        findings.push(describe(el, cs, rect, problem, selector));
      }

      const ours = document.getElementById('orbit-page-fit-viewport');
      const siteMeta = Array.from(document.querySelectorAll('meta[name="viewport" i]')).filter(m => m !== ours);
      const hasViewportMeta = siteMeta.some(m => /width\s*=\s*device-width|initial-scale/i.test(m.getAttribute('content') || ''));
      const textLength = body ? Math.min((body.innerText || '').length, 100000) : 0;
      let positionedCount = 0;
      for (let i = 0; i < Math.min(all.length, 1500); i++) {
        const el = all[i];
        if (skipTags.has(el.tagName)) continue;
        const cs = getComputedStyle(el);
        if (cs.position !== 'absolute') continue;
        const r = el.getBoundingClientRect();
        if (r.width > 40 && r.height > 40) positionedCount++;
      }

      return JSON.stringify({
        hasViewportMeta: hasViewportMeta,
        screenWidth: (window.screen && window.screen.width) || 0,
        textLength: textLength,
        positionedCount: positionedCount,
        orbitReflowed: !!ours,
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
      (document.head || document.documentElement).appendChild(tag);
    } else if (!reflow && meta) {
      meta.remove();
    }
    return true;
    """#
}

nonisolated enum PageFitError: Error {
    case probeFailed
    case timedOut
}
