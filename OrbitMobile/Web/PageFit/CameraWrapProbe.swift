import CoreGraphics
import Foundation
import WebKit

nonisolated enum CameraWrapStrategy: String, Codable, Sendable {
    // a float spacer with shape-outside lets the text under the camera flow around it.
    case wrapText
    // padding on the camera's side moves a header or toolbar row's controls clear of it.
    case padRow
    // the page's top is pushed below the camera through the web view's content inset.
    case insetPage
}

nonisolated enum CameraWrapSide: String, Codable, Sendable {
    case left
    case right
}

nonisolated struct CameraWrapRect: Codable, Equatable, Sendable {
    let x: Double
    let y: Double
    let w: Double
    let h: Double
}

// the element the camera sits over, after walking up to the nearest toolbar row, pinned bar or text block.
nonisolated struct CameraWrapTarget: Codable, Equatable, Sendable {
    let tag: String
    let display: String
    let position: String
    // fixed or sticky, itself or through an ancestor.
    let pinned: Bool
    let controls: Bool
    // a block whose own inline content is text, the kind a float can push aside.
    let flows: Bool
    let textLength: Int
    let x: Int
    let y: Int
    let w: Int
    let h: Int

    var isRow: Bool {
        ["flex", "inline-flex", "grid", "inline-grid", "table", "inline-table", "table-cell"].contains(display)
    }

    var isBlock: Bool {
        ["block", "flow-root", "list-item"].contains(display)
    }
}

nonisolated struct CameraWrapSpot: Codable, Equatable, Sendable {
    // index into the exclusions the probe was given.
    let i: Int
    let side: CameraWrapSide
    // the camera in the page's css pixels, at the page's resting scroll position.
    let cam: CameraWrapRect
    let target: CameraWrapTarget?
    // nothing but the page's background sits under the camera, so nothing needs to move.
    var empty: Bool? = nil
}

nonisolated struct CameraWrapProbeResult: Codable, Equatable, Sendable {
    let viewportWidth: Int
    let viewportHeight: Int
    let spots: [CameraWrapSpot]
}

// one exclusion's chosen strategy, with the gap kept between the camera and the content, in css pixels.
nonisolated struct CameraWrapDecision: Equatable, Sendable {
    let index: Int
    let strategy: CameraWrapStrategy
    let gap: Double
}

enum CameraWrapProbe {
    static let messageName = "orbitCameraWrap"
    static var world: WKContentWorld { PageFitProbe.world }

    // exclusions are in web view points measured from the page's resting top; the page converts them to css pixels.
    static func run(in webView: WKWebView, exclusions: [CGRect]) async throws -> CameraWrapProbeResult {
        let cams: [[String: Double]] = exclusions.enumerated().map { index, rect in
            ["i": Double(index), "x": rect.minX, "y": rect.minY, "w": rect.width, "h": rect.height]
        }
        let width = max(Double(webView.bounds.width), 1)
        let value = try await webView.callAsyncJavaScript(
            prelude + probeScript,
            arguments: ["cams": cams, "viewWidth": width],
            in: nil,
            contentWorld: world
        )
        guard let json = value as? String, let data = json.data(using: .utf8) else {
            throw PageFitError.probeFailed
        }
        return try JSONDecoder().decode(CameraWrapProbeResult.self, from: data)
    }

    // applies wrapText and padRow decisions and returns the indices that hold; the rest need the inset.
    static func apply(_ decisions: [CameraWrapDecision], spots: [CameraWrapSpot], in webView: WKWebView) async throws -> Set<Int> {
        let byIndex = Dictionary(spots.map { ($0.i, $0) }, uniquingKeysWith: { first, _ in first })
        let items: [[String: Any]] = decisions.compactMap { decision in
            guard decision.strategy != .insetPage, let spot = byIndex[decision.index] else { return nil }
            return [
                "i": decision.index,
                "strategy": decision.strategy.rawValue,
                "side": spot.side.rawValue,
                "x": spot.cam.x, "y": spot.cam.y, "w": spot.cam.w, "h": spot.cam.h,
                "gap": decision.gap,
            ]
        }
        let value = try await webView.callAsyncJavaScript(
            prelude + applyScript,
            arguments: ["items": items],
            in: nil,
            contentWorld: world
        )
        let applied = (value as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue }
        return Set(applied)
    }

    static func remove(in webView: WKWebView) async throws {
        _ = try await webView.callAsyncJavaScript(prelude + "clearEdits(); return true;", arguments: [:], in: nil, contentWorld: world)
    }

    // shared by every call; state lives on the isolated world's window, so it survives until the page navigates.
    private static let prelude = #"""
    const root = document.documentElement;
    const body = document.body;
    const state = window.__orbitCameraWrap || (window.__orbitCameraWrap = { edits: [], observer: null, timer: 0 });
    const CONTROLS = 'a[href],button,input,select,textarea,summary,[role=button],[role=link],[role=search],[role=tab],[tabindex]';
    // rows that lay controls out across the page: flex and grid, and the tables older sites build headers from
    // (padding moves a table's or cell's contents in; a table row ignores padding).
    const ROW = /^(inline-)?(flex|grid|table)$|^table-cell$/;
    const BLOCK = new Set(['block', 'flow-root', 'list-item']);
    const px = v => parseFloat(v) || 0;
    const pinnedStyle = cs => cs.position === 'fixed' || cs.position === 'sticky';

    function pinnedAncestor(el) {
      for (let n = el; n && n.nodeType === 1 && n !== root; n = n.parentElement) {
        if (pinnedStyle(getComputedStyle(n))) return n;
      }
      return null;
    }

    function hasControls(el) {
      return el.matches(CONTROLS) || !!el.querySelector(CONTROLS);
    }

    function flowsInline(el) {
      let text = 0, seen = 0;
      for (const c of el.childNodes) {
        if (++seen > 200) break;
        if (c.nodeType === 3) {
          text += c.textContent.trim().length;
        } else if (c.nodeType === 1 && !c.hasAttribute('data-orbit-camera-spacer')) {
          const d = getComputedStyle(c).display;
          if (d === 'inline' || d === 'inline-block') text += (c.textContent || '').trim().length;
        }
        if (text >= 20) return true;
      }
      return false;
    }

    // the page scrolled away from its top: find what sits at a document point by geometry instead.
    function descend(x, y) {
      let node = body;
      for (let depth = 0; node && depth < 40; depth++) {
        let next = null;
        for (let i = node.children.length - 1; i >= 0; i--) {
          const k = node.children[i];
          if (k.hasAttribute('data-orbit-camera-spacer')) continue;
          const cs = getComputedStyle(k);
          if (cs.display === 'none' || cs.visibility === 'hidden' || pinnedStyle(cs)) continue;
          const r = k.getBoundingClientRect();
          if (r.width <= 0 || r.height <= 0) continue;
          const left = r.left + scrollX, top = r.top + scrollY;
          if (x >= left && x <= left + r.width && y >= top && y <= top + r.height) { next = k; break; }
        }
        if (!next) break;
        node = next;
      }
      return node === body ? null : node;
    }

    function hitAt(x, y) {
      const inView = x >= 0 && y >= 0 && x < innerWidth && y < innerHeight;
      const v = inView ? document.elementFromPoint(x, y) : null;
      if (v && pinnedAncestor(v)) return v;
      if (scrollY <= 1 && scrollX <= 1) return v;
      return descend(x, y);
    }

    function targetFor(el) {
      const vw = root.clientWidth, vh = innerHeight;
      let firstBlock = null;
      for (let n = el; n && n.nodeType === 1 && n !== body && n !== root; n = n.parentElement) {
        const cs = getComputedStyle(n);
        const r = n.getBoundingClientRect();
        if (ROW.test(cs.display) && r.width >= vw * 0.4 && r.height <= Math.max(160, vh * 0.3) && hasControls(n)) return n;
        const pinned = pinnedStyle(cs);
        if (BLOCK.has(cs.display)) {
          if (!pinned && flowsInline(n)) return n;
          if (!firstBlock) firstBlock = n;
        }
        if (pinned) return n;
      }
      return firstBlock;
    }

    function describe(el) {
      const cs = getComputedStyle(el);
      const r = el.getBoundingClientRect();
      const pinned = !!pinnedAncestor(el);
      const rnd = Math.round;
      return {
        tag: el.tagName.toLowerCase(), display: cs.display, position: cs.position, pinned: pinned,
        controls: hasControls(el), flows: BLOCK.has(cs.display) && flowsInline(el),
        textLength: Math.min((el.textContent || '').trim().length, 100000),
        x: rnd(r.left + (pinned ? 0 : scrollX)), y: rnd(r.top + (pinned ? 0 : scrollY)), w: rnd(r.width), h: rnd(r.height)
      };
    }

    function rank(f) {
      if (!f) return -1;
      if (ROW.test(f.display) && f.controls) return 3;
      if (!f.pinned && f.flows) return 2;
      if (f.pinned) return 1;
      return 0;
    }

    // points across the camera; the most specific target any of them lands on wins.
    function pick(cam) {
      const x0 = Math.max(0, cam.x + 1), x1 = Math.min(root.clientWidth - 1, cam.x + cam.w - 1);
      const y0 = Math.max(0, cam.y + 1), y1 = Math.max(y0, cam.y + cam.h - 1);
      if (x1 < x0 || cam.y + cam.h <= 0) return null;
      // a grid across the camera, so a header row crossing only part of it is still found.
      const points = [];
      for (let i = 0; i <= 4; i++) for (let j = 0; j <= 4; j++) points.push([x0 + (x1 - x0) * i / 4, y0 + (y1 - y0) * j / 4]);
      let best = null, bestFacts = null;
      for (const [x, y] of points) {
        const hit = hitAt(x, y);
        const el = hit && targetFor(hit);
        if (!el) continue;
        const facts = describe(el);
        if (rank(facts) > rank(bestFacts)) { best = el; bestFacts = facts; }
      }
      return best ? { el: best, facts: bestFacts } : null;
    }

    // whether anything a person would miss is drawn inside the camera's area: text, images, media or controls. a
    // camera over a page's empty margin needs nothing moved.
    const REPLACED = new Set(['IMG', 'SVG', 'VIDEO', 'CANVAS', 'IFRAME', 'INPUT', 'BUTTON', 'SELECT', 'TEXTAREA', 'PICTURE', 'OBJECT', 'EMBED']);
    function showsContent(cam) {
      const steps = 4;
      for (let i = 0; i <= steps; i++) {
        for (let j = 0; j <= steps; j++) {
          const x = cam.x + cam.w * i / steps, y = cam.y + cam.h * j / steps;
          if (x < 0 || y < 0 || x >= innerWidth || y >= innerHeight) continue;
          const el = document.elementFromPoint(Math.min(x, innerWidth - 1), Math.min(y, innerHeight - 1));
          if (!el || el === root || el === body || el.hasAttribute('data-orbit-camera-spacer')) continue;
          if (REPLACED.has(el.tagName.toUpperCase()) || el.closest('svg, a, button, [role="button"], input, label')) return true;
          for (const c of el.childNodes) {
            if (c.nodeType !== 3 || !c.textContent.trim()) continue;
            const range = document.createRange();
            range.selectNodeContents(c);
            for (const r of range.getClientRects()) {
              if (r.right > cam.x && r.left < cam.x + cam.w && r.bottom > cam.y && r.top < cam.y + cam.h) return true;
            }
          }
        }
      }
      return false;
    }

    function restoreProp(el, p) {
      if (p.value) el.style.setProperty(p.prop, p.value, p.priority);
      else el.style.removeProperty(p.prop);
    }

    // takes every edit out so the page can be measured as it is; unlift puts them back before anything paints.
    function lift() {
      if (state.observer) state.observer.disconnect();
      for (const e of state.edits) {
        if (e.kind === 'spacer') {
          e.parent = e.el.parentNode;
          e.next = e.el.nextSibling;
          e.el.remove();
        } else {
          for (const p of e.props) restoreProp(e.el, p);
        }
      }
    }

    function unlift() {
      for (const e of state.edits) {
        if (e.kind === 'spacer') {
          if (e.parent && e.parent.isConnected) {
            e.parent.insertBefore(e.el, e.next && e.next.parentNode === e.parent ? e.next : e.parent.firstChild);
          }
        } else {
          for (const p of e.props) e.el.style.setProperty(p.prop, p.applied, 'important');
        }
      }
      watch();
    }

    function clearEdits() {
      lift();
      state.edits = [];
      clearTimeout(state.timer);
    }

    // the page replacing or restyling an adjusted element asks orbit to wrap it again.
    function watch() {
      if (!state.edits.length) return;
      if (!state.observer) {
        state.observer = new MutationObserver(records => {
          const broken = state.edits.some(e => !e.el.isConnected
              || (e.kind === 'style' && e.props.some(p => e.el.style.getPropertyValue(p.prop) !== p.applied)))
            || records.some(r => r.type === 'attributes' && r.attributeName === 'class');
          if (!broken) return;
          clearTimeout(state.timer);
          state.timer = setTimeout(() => {
            try { window.webkit.messageHandlers.orbitCameraWrap.postMessage('mutated'); } catch (e) {}
          }, 300);
        });
      }
      for (const e of state.edits) {
        const target = e.kind === 'spacer' ? e.host : e.el;
        if (!target.isConnected) continue;
        state.observer.observe(target, { attributes: true, attributeFilter: ['style', 'class'], childList: true });
        if (target.parentNode) state.observer.observe(target.parentNode, { childList: true });
      }
    }

    function wrap(el, f, cam, side, gap) {
      if (f.pinned || !f.flows) return false;
      const cs = getComputedStyle(el);
      const r = el.getBoundingClientRect();
      const top = r.top + scrollY + px(cs.borderTopWidth) + px(cs.paddingTop);
      const left = r.left + scrollX + px(cs.borderLeftWidth) + px(cs.paddingLeft);
      const right = r.right + scrollX - px(cs.borderRightWidth) - px(cs.paddingRight);
      const height = cam.y + cam.h + gap - top;
      const width = side === 'left' ? cam.x + cam.w + gap - left : right - (cam.x - gap);
      if (height <= 0 || width <= 0) return true;
      if (width > (right - left) * 0.6) return false;
      const radius = Math.round(Math.min(cam.w, cam.h) / 2 + gap);
      const spacer = document.createElement('div');
      spacer.setAttribute('data-orbit-camera-spacer', '');
      spacer.setAttribute('aria-hidden', 'true');
      const set = (k, v) => spacer.style.setProperty(k, v, 'important');
      set('float', side);
      set('clear', 'none');
      set('display', 'block');
      set('width', Math.ceil(width) + 'px');
      set('height', Math.ceil(height) + 'px');
      set('margin', '0');
      set('padding', '0');
      set('border', '0');
      set('pointer-events', 'none');
      set('visibility', 'hidden');
      set('shape-outside', side === 'left' ? 'inset(0 round 0 0 ' + radius + 'px 0)' : 'inset(0 round 0 0 0 ' + radius + 'px)');
      el.insertBefore(spacer, el.firstChild);
      state.edits.push({ kind: 'spacer', el: spacer, host: el, parent: el, next: spacer.nextSibling });
      return true;
    }

    function pad(el, f, cam, side, gap) {
      if (!f.controls || !(ROW.test(f.display) || f.pinned)) return false;
      const cs = getComputedStyle(el);
      const r = el.getBoundingClientRect();
      const prop = side === 'left' ? 'padding-left' : 'padding-right';
      const border = side === 'left' ? px(cs.borderLeftWidth) : px(cs.borderRightWidth);
      const ox = f.pinned ? 0 : scrollX;
      const needed = side === 'left'
        ? cam.x + cam.w + gap - (r.left + ox) - border
        : (r.right + ox) - border - (cam.x - gap);
      if (needed <= px(cs.getPropertyValue(prop))) return true;
      if (needed > r.width * 0.5) return false;
      const props = [{ prop: prop, applied: Math.ceil(needed) + 'px' }];
      // a full-width bar sized as content-box would grow past the screen by the padding.
      if (cs.boxSizing === 'content-box' && r.width >= root.clientWidth - 1) props.push({ prop: 'box-sizing', applied: 'border-box' });
      for (const p of props) {
        p.value = el.style.getPropertyValue(p.prop);
        p.priority = el.style.getPropertyPriority(p.prop);
        el.style.setProperty(p.prop, p.applied, 'important');
      }
      state.edits.push({ kind: 'style', el: el, props: props });
      return true;
    }

    """#

    private static let probeScript = #"""
    lift();
    try {
      const vv = window.visualViewport;
      const scale = (vv ? vv.width : innerWidth) / viewWidth;
      const vw = root.clientWidth;
      const tenth = v => Math.round(v * 10) / 10;
      const spots = [];
      for (const c of cams) {
        const cam = { x: tenth(c.x * scale), y: tenth(c.y * scale), w: tenth(c.w * scale), h: tenth(c.h * scale) };
        const found = pick(cam);
        spots.push({
          i: Math.round(c.i),
          side: cam.x + cam.w / 2 < vw / 2 ? 'left' : 'right',
          cam: cam,
          target: found ? found.facts : null,
          empty: scrollY <= 1 && scrollX <= 1 ? !showsContent(cam) : false
        });
      }
      return JSON.stringify({ viewportWidth: vw, viewportHeight: innerHeight, spots: spots });
    } finally {
      unlift();
    }
    """#

    private static let applyScript = #"""
    clearEdits();
    const applied = [];
    for (const item of items) {
      const cam = { x: item.x, y: item.y, w: item.w, h: item.h };
      const found = pick(cam);
      if (!found) continue;
      const ok = item.strategy === 'wrapText'
        ? wrap(found.el, found.facts, cam, item.side, item.gap)
        : pad(found.el, found.facts, cam, item.side, item.gap);
      if (ok) applied.push(item.i);
    }
    watch();
    return applied;
    """#
}
