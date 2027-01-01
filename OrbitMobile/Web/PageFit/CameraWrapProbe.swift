import CoreGraphics
import Foundation
import WebKit

nonisolated enum CameraWrapStrategy: String, Codable, Sendable {
    // a float spacer with shape-outside lets the text under the camera flow around it.
    case wrapText
    // padding on the camera's side moves a header or toolbar row's controls clear of it; a row that no longer fits
    // becomes a strip that scrolls sideways.
    case padRow
    // the row ends short of the camera and scrolls sideways, so every control in it can still be reached.
    case scrollRow
    // a small floating control (a pinned menu or close button) moves out from under the camera.
    case shiftControl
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

// an element the camera sits over, after walking up to the nearest toolbar row, pinned bar or text block.
nonisolated struct CameraWrapTarget: Codable, Equatable, Sendable {
    // index among the elements found under this camera.
    let k: Int
    let tag: String
    let display: String
    let position: String
    // fixed or sticky, itself or through an ancestor.
    let pinned: Bool
    let controls: Bool
    // a block whose own inline content is text, the kind a float can push aside.
    let flows: Bool
    let textLength: Int
    // it already scrolls sideways.
    let scrolls: Bool
    // a row whose contents would no longer fit once room is made for the camera.
    let crowded: Bool
    // a small absolutely or fixed positioned element, such as a floating menu button.
    let floating: Bool
    // css pixels the element must give up on the camera's side.
    let need: Int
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

    // something a person reads or uses, which must not stay hidden.
    var isImportant: Bool { controls || flows || textLength > 0 }
}

nonisolated struct CameraWrapSpot: Codable, Equatable, Sendable {
    // index into the exclusions the probe was given.
    let i: Int
    let side: CameraWrapSide
    // the camera in the page's css pixels, at the page's resting scroll position.
    let cam: CameraWrapRect
    // every element whose content the camera covers, top to bottom.
    let targets: [CameraWrapTarget]
    // nothing but the page's background sits under the camera, so nothing needs to move.
    var empty: Bool? = nil
    // looked at over the page as it is scrolled now rather than over its top; such a spot never moves the page.
    var view: Bool? = nil
    // the exclusion this spot was measured for.
    var of: Int? = nil
}

nonisolated struct CameraWrapProbeResult: Codable, Equatable, Sendable {
    let viewportWidth: Int
    let viewportHeight: Int
    let spots: [CameraWrapSpot]
    // the edits made last time are all still in place.
    var intact: Bool? = nil
    // the page's scroll position when it was measured, in css pixels.
    var scrollY: Double? = nil
}

// one element's chosen strategy, with the gap kept between the camera and the content, in css pixels.
nonisolated struct CameraWrapDecision: Equatable, Hashable, Sendable {
    let index: Int
    let element: Int
    let strategy: CameraWrapStrategy
    let gap: Double
}

nonisolated struct CameraWrapElementID: Hashable, Sendable, CustomStringConvertible {
    let index: Int
    let element: Int

    var description: String { "\(index):\(element)" }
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
        let value = try await call(
            "return window.__orbitCameraWrapLib.probe(cams, viewWidth);",
            arguments: ["cams": cams, "viewWidth": width],
            in: webView
        )
        guard let json = value as? String, let data = json.data(using: .utf8) else {
            throw PageFitError.probeFailed
        }
        return try JSONDecoder().decode(CameraWrapProbeResult.self, from: data)
    }

    // applies every decision but insetPage and returns the elements that now sit clear of their camera.
    static func apply(
        _ decisions: [CameraWrapDecision],
        result: CameraWrapProbeResult,
        in webView: WKWebView
    ) async throws -> Set<CameraWrapElementID> {
        let spots = result.spots
        let byIndex = Dictionary(spots.map { ($0.i, $0) }, uniquingKeysWith: { first, _ in first })
        let items: [[String: Any]] = decisions.compactMap { decision in
            guard decision.strategy != .insetPage, let spot = byIndex[decision.index] else { return nil }
            return [
                "i": decision.index,
                "k": decision.element,
                "strategy": decision.strategy.rawValue,
                "side": spot.side.rawValue,
                "x": spot.cam.x, "y": spot.cam.y, "w": spot.cam.w, "h": spot.cam.h,
                "gap": decision.gap,
            ]
        }
        let cams: [[String: Any]] = spots.map {
            ["i": $0.i, "x": $0.cam.x, "y": $0.cam.y, "w": $0.cam.w, "h": $0.cam.h, "view": $0.view ?? false]
        }
        let value = try await call(
            "return window.__orbitCameraWrapLib.apply(items, cams, measuredScrollY);",
            arguments: ["items": items, "cams": cams, "measuredScrollY": result.scrollY ?? 0],
            in: webView
        )
        let applied = (value as? [Any] ?? []).compactMap { item -> CameraWrapElementID? in
            guard let pair = item as? [Any], pair.count == 2,
                  let index = (pair[0] as? NSNumber)?.intValue, let element = (pair[1] as? NSNumber)?.intValue else { return nil }
            return CameraWrapElementID(index: index, element: element)
        }
        return Set(applied)
    }

    static func remove(in webView: WKWebView) async throws {
        _ = try await call("return window.__orbitCameraWrapLib.remove();", arguments: [:], in: webView)
    }

    // the library is sent only to a document that does not hold it yet, as after each navigation.
    private static func call(_ entry: String, arguments: [String: Any], in webView: WKWebView) async throws -> Any? {
        let missing = "orbit-camera-wrap-missing"
        let guarded = "if (!window.__orbitCameraWrapLib) return '\(missing)';\n" + entry
        let value = try await webView.callAsyncJavaScript(guarded, arguments: arguments, in: nil, contentWorld: world)
        guard value as? String == missing else { return value }
        return try await webView.callAsyncJavaScript(library + entry, arguments: arguments, in: nil, contentWorld: world)
    }

    private static let library = "if (!window.__orbitCameraWrapLib) window.__orbitCameraWrapLib = (() => {\n"
        + prelude
        + "\nfunction probe(cams, viewWidth) {\n" + probeScript + "\n}\n"
        + "function apply(items, cams, measuredScrollY) {\n" + applyScript + "\n}\n"
        + exports
        + "\n})();\n"

    private static let exports = #"""
    return {
      probe: (cams, viewWidth) => { begin(); return probe(cams, viewWidth); },
      apply: (items, cams, measuredScrollY) => { begin(); return apply(items, cams, measuredScrollY); },
      remove: () => { begin(); clearEdits(); state.cams = []; return true; }
    };
    """#

    // installed once in a document; state lives on the isolated world's window, so it survives until the page navigates.
    private static let prelude = #"""
    let root, body, styles;
    // a pass reads the document as it is now and asks for each element's style once; the declarations stay live.
    function begin() {
      root = document.documentElement;
      body = document.body;
      styles = new WeakMap();
    }
    function styleOf(el) {
      let cs = styles.get(el);
      if (!cs) styles.set(el, cs = getComputedStyle(el));
      return cs;
    }
    const state = window.__orbitCameraWrap || (window.__orbitCameraWrap = {
      edits: [], observer: null, pageObserver: null, timer: 0, quiet: 0, cams: [], print: '',
      touched: new Set(), added: new Set(), removed: false
    });
    const TOUCHED_LIMIT = 40;
    const SUBTREE_LIMIT = 200;
    const CONTROLS = 'a[href],button,input,select,textarea,summary,[role=button],[role=link],[role=search],[role=tab],[tabindex]';
    // rows that lay controls out across the page: flex and grid, and the tables older sites build headers from
    // (padding moves a table's or cell's contents in; a table row ignores padding).
    const ROW = /^(inline-)?(flex|grid|table)$|^table-cell$/;
    const FLEX = /^(inline-)?flex$/;
    const BLOCK = new Set(['block', 'flow-root', 'list-item']);
    const SPACER = 'data-orbit-camera-spacer';
    const px = v => parseFloat(v) || 0;
    const pinnedStyle = cs => cs.position === 'fixed' || cs.position === 'sticky';
    const placedStyle = cs => cs.position === 'fixed' || cs.position === 'absolute';

    function pinnedAncestor(el) {
      for (let n = el; n && n.nodeType === 1 && n !== root; n = n.parentElement) {
        if (pinnedStyle(styleOf(n))) return n;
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
        } else if (c.nodeType === 1 && !c.hasAttribute(SPACER)) {
          const d = styleOf(c).display;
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
          if (k.hasAttribute(SPACER)) continue;
          const cs = styleOf(k);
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

    const atTop = () => scrollY <= 1 && scrollX <= 1;

    function hitAt(x, y) {
      const inView = x >= 0 && y >= 0 && x < innerWidth && y < innerHeight;
      const v = inView ? document.elementFromPoint(x, y) : null;
      if (v && pinnedAncestor(v)) return v;
      if (atTop()) return v;
      return descend(x, y);
    }

    function targetFor(el) {
      const vw = root.clientWidth, vh = innerHeight;
      let firstBlock = null;
      for (let n = el; n && n.nodeType === 1 && n !== body && n !== root; n = n.parentElement) {
        if (n.hasAttribute(SPACER)) return null;
        const cs = styleOf(n);
        const r = n.getBoundingClientRect();
        if (ROW.test(cs.display) && r.width >= vw * 0.4 && r.height <= Math.max(160, vh * 0.3) && hasControls(n)) return n;
        const pinned = pinnedStyle(cs);
        if (placedStyle(cs) && r.width < vw * 0.45 && r.height <= 120 && hasControls(n) && drawn(n)) return n;
        if (BLOCK.has(cs.display)) {
          if (!pinned && flowsInline(n)) return n;
          if (!firstBlock) firstBlock = n;
        }
        if (pinned) return n;
      }
      return firstBlock;
    }

    // the element's rectangle in the same space as the cameras: viewport for pinned elements, else the document.
    function boxOf(el, pinned) {
      const r = el.getBoundingClientRect();
      const ox = pinned ? 0 : scrollX, oy = pinned ? 0 : scrollY;
      return { left: r.left + ox, top: r.top + oy, right: r.right + ox, bottom: r.bottom + oy, width: r.width, height: r.height };
    }

    // how far the element's content must step back from the camera's side.
    function needFor(el, cs, box, cam, side, gap) {
      return side === 'left'
        ? cam.x + cam.w + gap - box.left - px(cs.borderLeftWidth)
        : box.right - px(cs.borderRightWidth) - (cam.x - gap);
    }

    // whether a row's contents would spill out once `need` px are taken from its camera side, tried on the live
    // layout and put back before anything paints.
    function wouldCrowd(el, cs, side, need) {
      if (!ROW.test(cs.display) || need <= 0) return false;
      const prop = side === 'left' ? 'padding-left' : 'padding-right';
      const saved = { value: el.style.getPropertyValue(prop), priority: el.style.getPropertyPriority(prop) };
      const sizing = { value: el.style.getPropertyValue('box-sizing'), priority: el.style.getPropertyPriority('box-sizing') };
      const before = spill(el);
      el.style.setProperty(prop, Math.ceil(px(cs.getPropertyValue(prop)) + need) + 'px', 'important');
      el.style.setProperty('box-sizing', 'border-box', 'important');
      const spills = spill(el) > before + 1;
      restoreProp(el, { prop: prop, value: saved.value, priority: saved.priority });
      restoreProp(el, { prop: 'box-sizing', value: sizing.value, priority: sizing.priority });
      return spills;
    }

    // a camera seen at the current scroll position, in the space `el` is measured in: pinned elements keep viewport
    // coordinates, everything else moves into the document's. a camera at the page's resting top is the same in both.
    function camIn(el, cam, view) {
      if (!view || pinnedAncestor(el)) return cam;
      return { x: cam.x + scrollX, y: cam.y + scrollY, w: cam.w, h: cam.h };
    }

    function describe(el, k, viewCam, side, view) {
      const cs = styleOf(el);
      const pinned = !!pinnedAncestor(el);
      const cam = camIn(el, viewCam, view);
      const box = boxOf(el, pinned);
      const vw = root.clientWidth;
      const need = Math.max(0, needFor(el, cs, box, cam, side, 6));
      const scrolls = (cs.overflowX === 'auto' || cs.overflowX === 'scroll') && el.scrollWidth > el.clientWidth + 1;
      const rnd = Math.round;
      return {
        k: k, tag: el.tagName.toLowerCase(), display: cs.display, position: cs.position, pinned: pinned,
        controls: hasControls(el), flows: BLOCK.has(cs.display) && flowsInline(el),
        textLength: Math.min((el.textContent || '').trim().length, 100000),
        scrolls: scrolls,
        crowded: !scrolls && wouldCrowd(el, cs, side, need),
        floating: placedStyle(cs) && box.width < vw * 0.45 && box.height <= 120,
        need: rnd(need),
        x: rnd(box.left), y: rnd(box.top), w: rnd(box.width), h: rnd(box.height)
      };
    }

    // whether anything a person would miss is drawn where `area` overlaps the camera: text, images, media or
    // controls, inside `within` when given. a camera over a page's empty margin needs nothing moved.
    const REPLACED = new Set(['IMG', 'SVG', 'VIDEO', 'CANVAS', 'IFRAME', 'INPUT', 'BUTTON', 'SELECT', 'TEXTAREA', 'PICTURE', 'OBJECT', 'EMBED']);
    function showsContent(cam, within) {
      const steps = 5;
      for (let i = 0; i <= steps; i++) {
        for (let j = 0; j <= steps; j++) {
          const x = cam.x + cam.w * i / steps, y = cam.y + cam.h * j / steps;
          if (x < 0 || y < 0 || x >= innerWidth || y >= innerHeight) continue;
          const el = document.elementFromPoint(Math.min(x, innerWidth - 1), Math.min(y, innerHeight - 1));
          if (!el || el === root || el === body || el.hasAttribute(SPACER)) continue;
          if (within && !within.contains(el)) continue;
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

    // an element faded out, hidden or clipped away draws nothing, whatever it holds.
    function drawn(el) {
      const r = el.getBoundingClientRect();
      if (r.width <= 1 || r.height <= 1) return false;
      for (let n = el, depth = 0; n && n.nodeType === 1 && n !== body && depth < 12; n = n.parentElement, depth++) {
        const cs = styleOf(n);
        if (cs.visibility === 'hidden' || parseFloat(cs.opacity) < 0.05) return false;
        if (cs.clip && cs.clip.startsWith('rect(0') && cs.position === 'absolute') return false;
      }
      return true;
    }

    // whether the point lands on something drawn rather than an element's bare background: text, media or a control.
    function contentAt(hit, x, y, view) {
      // a see-through control laid over an icon (a menu's toggle) is still what a tap there reaches.
      if (!drawn(hit)) return hit.matches(CONTROLS);
      if (REPLACED.has(hit.tagName.toUpperCase()) || hit.closest('svg, a, button, [role="button"], input, label, select, textarea')) return true;
      const pinned = !!pinnedAncestor(hit);
      const inView = view || pinned || atTop();
      const ox = inView ? 0 : scrollX, oy = inView ? 0 : scrollY;
      let seen = 0;
      for (const c of hit.childNodes) {
        if (++seen > 200) break;
        if (c.nodeType !== 3 || !c.textContent.trim()) continue;
        const range = document.createRange();
        range.selectNodeContents(c);
        for (const r of range.getClientRects()) {
          if (x >= r.left + ox - 2 && x <= r.right + ox + 2 && y >= r.top + oy - 2 && y <= r.bottom + oy + 2) return true;
        }
      }
      const cs = styleOf(hit);
      return cs.backgroundImage !== 'none' && hit.getBoundingClientRect().width < root.clientWidth * 0.5;
    }

    // every element whose content the camera covers, outermost kept when one holds another, top to bottom. a `view`
    // camera is where the camera sits over the page as it is scrolled now; otherwise it is over the page's top.
    function collect(cam, view) {
      const x0 = Math.max(0, cam.x + 1), x1 = Math.min(root.clientWidth - 1, cam.x + cam.w - 1);
      const y0 = Math.max(0, cam.y + 1), y1 = Math.max(y0, cam.y + cam.h - 1);
      if (x1 < x0 || cam.y + cam.h <= 0) return [];
      const rows = Math.max(4, Math.min(30, Math.ceil((y1 - y0) / 6)));
      const found = [];
      for (let j = 0; j <= rows; j++) {
        for (let i = 0; i <= 4; i++) {
          const x = x0 + (x1 - x0) * i / 4, y = y0 + (y1 - y0) * j / rows;
          const hit = view ? (x < innerWidth && y < innerHeight ? document.elementFromPoint(x, y) : null) : hitAt(x, y);
          if (!hit || hit === root || hit === body || !contentAt(hit, x, y, view)) continue;
          const el = targetFor(hit);
          if (!el || found.includes(el)) continue;
          if (found.some(f => f.contains(el))) continue;
          for (let n = found.length - 1; n >= 0; n--) if (el.contains(found[n])) found.splice(n, 1);
          found.push(el);
        }
      }
      const kept = found.filter(el => {
        if (!view && !atTop() && !pinnedAncestor(el)) return true;
        const r = el.getBoundingClientRect();
        const area = {
          x: Math.max(cam.x, r.left), y: Math.max(cam.y, r.top),
          w: Math.min(cam.x + cam.w, r.right) - Math.max(cam.x, r.left),
          h: Math.min(cam.y + cam.h, r.bottom) - Math.max(cam.y, r.top)
        };
        return area.w > 0 && area.h > 0 && showsContent(area, el);
      });
      kept.sort((a, b) => a.getBoundingClientRect().top - b.getBoundingClientRect().top);
      return kept;
    }

    function restoreProp(el, p) {
      if (p.value) el.style.setProperty(p.prop, p.value, p.priority);
      else el.style.removeProperty(p.prop);
    }

    // takes every edit out so the page can be measured as it is; unlift puts them back before anything paints.
    function lift() {
      if (state.observer) state.observer.disconnect();
      if (state.pageObserver) state.pageObserver.disconnect();
      for (let n = state.edits.length - 1; n >= 0; n--) {
        const e = state.edits[n];
        if (e.kind === 'spacer') {
          e.parent = e.el.parentNode;
          e.next = e.el.nextSibling;
          e.el.remove();
        } else {
          for (const p of e.props) restoreProp(e.el, p);
          for (const name in e.attrs || {}) e.el.removeAttribute(name);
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
          for (const name in e.attrs || {}) e.el.setAttribute(name, e.attrs[name]);
        }
      }
      watch();
    }

    function clearEdits() {
      lift();
      for (const e of state.edits) if (e.onScroll) e.el.removeEventListener('scroll', e.onScroll);
      state.edits = [];
      clearTimeout(state.timer);
      clearTimeout(state.quiet);
      state.touched.clear();
      state.added.clear();
      state.removed = false;
    }

    function intact() {
      return state.edits.every(e => e.el.isConnected
        && (e.kind !== 'style' || e.props.every(p => e.el.style.getPropertyValue(p.prop) === p.applied)));
    }

    function notify() {
      try { window.webkit.messageHandlers.orbitCameraWrap.postMessage('changed'); } catch (e) {}
    }

    // what sits under the cameras, coarsely: a change means the page moved something into or out of them.
    function fingerprint() {
      let out = '';
      for (const cam of state.cams) {
        for (const el of collect(cam, cam.view)) {
          const r = boxOf(el, !!pinnedAncestor(el));
          out += el.tagName + ':' + Math.round(r.left / 4) + ',' + Math.round(r.top / 4) + ','
            + Math.round(r.width / 4) + ',' + Math.round(r.height / 4) + ';';
        }
        out += '|';
      }
      return out;
    }

    // false only when nothing was taken out and every changed element, and all that was added inside it, lies wholly
    // below the cameras, where it cannot move what is under them. a changed element without a box, or too many to
    // measure, counts as reaching them.
    function reachesCameras(touched, added, removed) {
      if (removed || touched.size > TOUCHED_LIMIT) return true;
      let bottom = 0;
      for (const cam of state.cams) bottom = Math.max(bottom, cam.y + cam.h);
      for (const el of touched) {
        const r = el.getBoundingClientRect();
        if (r.width <= 0 || r.height <= 0 || r.top < bottom) return true;
      }
      for (const el of added) {
        if (escapes(el, bottom)) return true;
      }
      return false;
    }

    // whether something inside an added element can sit away from it: pinned, placed or pulled up to the cameras,
    // or hidden in a shadow tree where it cannot be seen from here.
    function escapes(el, bottom) {
      const inner = el.getElementsByTagName('*');
      if (inner.length > SUBTREE_LIMIT || el.shadowRoot) return true;
      for (const d of inner) {
        if (d.shadowRoot || pinnedStyle(styleOf(d))) return true;
        const r = d.getBoundingClientRect();
        if (r.width > 0 && r.height > 0 && r.top < bottom) return true;
      }
      return false;
    }

    // the page replacing or restyling an adjusted element, or changing what lies under a camera, asks orbit to
    // look again once the page has been still for a moment.
    function watch() {
      if (!state.observer) {
        state.observer = new MutationObserver(records => {
          const broken = !intact() || records.some(r => r.type === 'attributes' && r.attributeName === 'class');
          if (!broken) return;
          clearTimeout(state.timer);
          state.timer = setTimeout(notify, 300);
        });
      }
      if (!state.pageObserver) {
        state.pageObserver = new MutationObserver(records => {
          for (const r of records) {
            // a banner can leave from a container far below the cameras, and has no box left to measure.
            for (const n of r.removedNodes) if (n.nodeType === 1) state.removed = true;
            if (state.touched.size > TOUCHED_LIMIT) continue;
            state.touched.add(r.target);
            for (const n of r.addedNodes) {
              if (n.nodeType !== 1) continue;
              state.touched.add(n);
              state.added.add(n);
            }
          }
          clearTimeout(state.quiet);
          state.quiet = setTimeout(() => {
            const { touched, added, removed } = state;
            state.touched = new Set();
            state.added = new Set();
            state.removed = false;
            if (!state.cams.length) return;
            begin();
            if (!reachesCameras(touched, added, removed)) return;
            const print = fingerprint();
            if (print !== state.print) notify();
          }, 700);
        });
      }
      for (const e of state.edits) {
        const target = e.kind === 'spacer' ? e.host : e.el;
        if (!target.isConnected) continue;
        state.observer.observe(target, { attributes: true, attributeFilter: ['style', 'class'], childList: true });
        if (target.parentNode) state.observer.observe(target.parentNode, { childList: true });
      }
      if (state.cams.length && body) {
        state.pageObserver.observe(body, { childList: true, subtree: true, attributes: true, attributeFilter: ['class', 'hidden'] });
      }
    }

    // an element in the page's flow at the top of the screen, whose position moves only with what sits above it.
    function topAnchor() {
      if (atTop()) return null;
      for (let y = 1; y < innerHeight / 2; y += 24) {
        const el = document.elementFromPoint(Math.min(8, innerWidth - 1), y);
        if (!el || el === root || el === body || el.hasAttribute(SPACER) || pinnedAncestor(el)) continue;
        return { el: el, top: el.getBoundingClientRect().top };
      }
      return null;
    }

    function setStyle(el, props) {
      for (const p of props) {
        p.value = el.style.getPropertyValue(p.prop);
        p.priority = el.style.getPropertyPriority(p.prop);
        el.style.setProperty(p.prop, p.applied, 'important');
      }
      const edit = { kind: 'style', el: el, props: props };
      state.edits.push(edit);
      return edit;
    }

    function dropEdit(edit) {
      for (const p of edit.props) restoreProp(edit.el, p);
      for (const name in edit.attrs || {}) edit.el.removeAttribute(name);
      if (edit.onScroll) edit.el.removeEventListener('scroll', edit.onScroll);
      const n = state.edits.indexOf(edit);
      if (n >= 0) state.edits.splice(n, 1);
    }

    function wrap(el, f, cam, side, gap) {
      if (f.pinned || !f.flows) return false;
      const cs = styleOf(el);
      const r = el.getBoundingClientRect();
      const top = r.top + scrollY + px(cs.borderTopWidth) + px(cs.paddingTop);
      const left = r.left + scrollX + px(cs.borderLeftWidth) + px(cs.paddingLeft);
      const right = r.right + scrollX - px(cs.borderRightWidth) - px(cs.paddingRight);
      // a spacer placed for an earlier block still reaches down into this one, and its text already flows round.
      for (const e of state.edits) {
        if (e.kind !== 'spacer' || e.cam.x !== cam.x || e.cam.y !== cam.y || e.cam.w !== cam.w || e.cam.h !== cam.h) continue;
        const s = e.el.getBoundingClientRect();
        if (s.bottom + scrollY >= cam.y + cam.h && s.top + scrollY <= top) return true;
      }
      const height = cam.y + cam.h + gap - top;
      const width = side === 'left' ? cam.x + cam.w + gap - left : right - (cam.x - gap);
      if (height <= 0 || width <= 0) return true;
      if (width > (right - left) * 0.6) return false;
      const radius = Math.round(Math.min(cam.w, cam.h) / 2 + gap);
      // lines above the camera keep their full width, so text already read above it never reflows.
      const clearTop = Math.max(0, Math.floor(cam.y - gap - top));
      const spacer = document.createElement('div');
      spacer.setAttribute(SPACER, '');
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
      set('shape-outside', side === 'left'
        ? 'inset(' + clearTop + 'px 0 0 0 round 0 0 ' + radius + 'px 0)'
        : 'inset(' + clearTop + 'px 0 0 0 round 0 0 0 ' + radius + 'px)');
      el.insertBefore(spacer, el.firstChild);
      state.edits.push({ kind: 'spacer', el: spacer, host: el, parent: el, next: spacer.nextSibling, cam: cam });
      return true;
    }

    // the fade on a strip's camera side, kept until it is scrolled to its end, and the rule that keeps a strip's
    // items at their own width so they scroll rather than squeeze.
    function ensureStripStyle() {
      if (document.getElementById('orbit-camera-strip')) return;
      const style = document.createElement('style');
      style.id = 'orbit-camera-strip';
      style.textContent =
        '[data-orbit-camera-keep]>*{min-width:min-content!important}'
        + '[data-orbit-camera-fade="right"]:not([data-orbit-camera-end]){'
        + '-webkit-mask-image:linear-gradient(to left,transparent var(--orbit-camera-reserve),#000 calc(var(--orbit-camera-reserve) + 22px))!important;'
        + 'mask-image:linear-gradient(to left,transparent var(--orbit-camera-reserve),#000 calc(var(--orbit-camera-reserve) + 22px))!important}'
        + '[data-orbit-camera-fade="left"]:not([data-orbit-camera-end]){'
        + '-webkit-mask-image:linear-gradient(to right,transparent var(--orbit-camera-reserve),#000 calc(var(--orbit-camera-reserve) + 22px))!important;'
        + 'mask-image:linear-gradient(to right,transparent var(--orbit-camera-reserve),#000 calc(var(--orbit-camera-reserve) + 22px))!important}';
      (document.head || root).appendChild(style);
    }

    const transparentBackground = cs => cs.backgroundImage === 'none'
      && (cs.backgroundColor === 'transparent' || /rgba\([^)]*,\s*0\)$/.test(cs.backgroundColor));

    // makes `el` a strip that scrolls sideways and ends `reserve` px short of the camera. the room is a transparent
    // border, so the element's own background still runs under the camera while scrolled content stops before it.
    function strip(el, side, reserve, shrink, keep) {
      const cs = styleOf(el);
      const props = [];
      const already = cs.overflowX === 'auto' || cs.overflowX === 'scroll';
      if (reserve > 0) {
        const edge = side === 'left' ? 'left' : 'right';
        if (px(cs.getPropertyValue('border-' + edge + '-width')) === 0) {
          props.push({ prop: 'border-' + edge + '-width', applied: Math.ceil(reserve) + 'px' });
          props.push({ prop: 'border-' + edge + '-style', applied: 'solid' });
          props.push({ prop: 'border-' + edge + '-color', applied: 'transparent' });
          if (cs.boxSizing === 'content-box') props.push({ prop: 'box-sizing', applied: 'border-box' });
        } else {
          const width = el.getBoundingClientRect().width;
          if (reserve > width * 0.6) return null;
          props.push({ prop: 'margin-' + edge, applied: Math.ceil(px(cs.getPropertyValue('margin-' + edge)) + reserve) + 'px' });
          props.push({ prop: 'max-width', applied: Math.floor(width - reserve) + 'px' });
        }
      }
      if (!already) {
        props.push({ prop: 'overflow-x', applied: 'auto' });
        props.push({ prop: 'overflow-y', applied: 'hidden' });
      }
      // a flex item that would not shrink below its contents is allowed to, so it scrolls inside its parent.
      if (shrink) {
        props.push({ prop: 'min-width', applied: '0px' });
        props.push({ prop: 'max-width', applied: '100%' });
      }
      props.push({ prop: 'overscroll-behavior-x', applied: 'contain' });
      props.push({ prop: 'scrollbar-width', applied: 'none' });
      if (FLEX.test(cs.display) && cs.flexWrap !== 'nowrap') props.push({ prop: 'flex-wrap', applied: 'nowrap' });
      const fades = transparentBackground(cs);
      if (fades) props.push({ prop: '--orbit-camera-reserve', applied: Math.ceil(Math.max(reserve, 0)) + 'px' });
      const edit = setStyle(el, props);
      edit.attrs = {};
      if (keep && FLEX.test(cs.display)) {
        ensureStripStyle();
        edit.attrs['data-orbit-camera-keep'] = '';
        el.setAttribute('data-orbit-camera-keep', '');
      }
      if (fades && spill(el) > 8) {
        ensureStripStyle();
        edit.attrs['data-orbit-camera-fade'] = side;
        el.setAttribute('data-orbit-camera-fade', side);
        const update = () => {
          const max = el.scrollWidth - el.clientWidth;
          const at = side === 'right' ? Math.abs(el.scrollLeft) >= max - 2 : Math.abs(el.scrollLeft) <= 2;
          if (at) el.setAttribute('data-orbit-camera-end', ''); else el.removeAttribute('data-orbit-camera-end');
        };
        edit.onScroll = update;
        el.addEventListener('scroll', update, { passive: true });
        update();
      }
      return edit;
    }

    // how far a box's laid-out children reach past its content edges, in px. dropdowns and other absolutely
    // positioned pieces are left out: they overflow on purpose and are not part of the row.
    function spill(el) {
      const cs = styleOf(el);
      const r = el.getBoundingClientRect();
      const innerLeft = r.left + px(cs.borderLeftWidth);
      const contentLeft = innerLeft + px(cs.paddingLeft);
      const contentRight = innerLeft + el.clientWidth - px(cs.paddingRight);
      let lo = Infinity, hi = -Infinity, n = 0;
      for (const c of el.children) {
        if (++n > 200) break;
        if (c.hasAttribute(SPACER)) continue;
        const k = styleOf(c);
        if (k.display === 'none' || placedStyle(k)) continue;
        const b = c.getBoundingClientRect();
        if (b.width <= 0) continue;
        lo = Math.min(lo, b.left - px(k.marginLeft));
        hi = Math.max(hi, b.right + px(k.marginRight));
      }
      if (hi === -Infinity) return 0;
      const shift = el.scrollLeft;
      return Math.max(0, hi + shift - contentRight, contentLeft - (lo + shift));
    }

    const overflowsX = el => spill(el) > 1;

    // whether a control inside `row` is cut off: by an ancestor that clips its overflow, or by running past the
    // row's content edge on the camera's side.
    function clipped(control, row, side) {
      const r = control.getBoundingClientRect();
      for (let n = control.parentElement; n && n !== root; n = n.parentElement) {
        const cs = styleOf(n);
        if (cs.overflowX !== 'visible') {
          const a = n.getBoundingClientRect();
          if (r.left < a.left - 1 || r.right > a.right + 1) return true;
        }
        if (n === row) {
          const edge = side === 'left' ? contentEdges(n, cs).left : contentEdges(n, cs).right;
          return side === 'left' ? r.left < edge - 1 : r.right > edge + 1;
        }
      }
      return false;
    }

    // what a row actually draws: the innermost visible elements, icons, images and text holders among them.
    function drawnLeaves(el) {
      const out = [];
      let n = 0;
      for (const d of el.querySelectorAll('*')) {
        if (++n > 400 || out.length >= 80) break;
        if (d.firstElementChild && !REPLACED.has(d.tagName.toUpperCase())) continue;
        if (d.closest('svg') && d.tagName.toUpperCase() !== 'SVG') continue;
        if (drawn(d)) out.push(d);
      }
      return out;
    }

    // an icon drawn as an image, an svg or a css background or mask, which squeezing crops rather than reflows.
    function isIcon(el) {
      if (REPLACED.has(el.tagName.toUpperCase())) return true;
      return [null, '::before', '::after'].some(pseudo => {
        const cs = getComputedStyle(el, pseudo);
        if (pseudo && (cs.content === 'none' || cs.content === 'normal')) return false;
        const mask = cs.webkitMaskImage || cs.maskImage || 'none';
        return cs.backgroundImage !== 'none' || mask !== 'none';
      });
    }

    // a box's content edges, inside its borders and padding.
    function contentEdges(el, cs) {
      const r = el.getBoundingClientRect();
      return {
        left: r.left + px(cs.borderLeftWidth) + px(cs.paddingLeft),
        right: r.right - px(cs.borderRightWidth) - px(cs.paddingRight)
      };
    }

    // whether `d` hangs off an absolutely positioned piece inside `row`, such as a dropdown, which is not part of
    // the row's layout.
    function floatsFree(d, row) {
      for (let n = d; n && n !== row; n = n.parentElement) {
        if (placedStyle(styleOf(n))) return true;
      }
      return false;
    }

    // fields meant to give way to their neighbours: a search box or text field narrows before the row scrolls.
    const ELASTIC = 'input:not([type]),input[type=text],input[type=search],input[type=email],input[type=url],input[type=tel],'
      + 'input[type=password],input[type=number],textarea,select,[role=searchbox],[role=combobox],[contenteditable=""],[contenteditable=true]';
    const FIELD_FLOOR = 96;
    const isElastic = el => !!el.closest(ELASTIC);

    function elasticFields(row) {
      const out = [];
      for (const f of row.querySelectorAll(ELASTIC)) {
        if (out.length >= 4) break;
        if (drawn(f) && !floatsFree(f, row)) out.push(f);
      }
      return out;
    }

    // lets each field in `row`, and every box between it and the row, shrink below its content's width while the
    // items beside them keep theirs, so only the fields give way. returns the edits made, or null when the row holds
    // no field.
    function loosen(row) {
      const fields = elasticFields(row);
      if (!fields.length) return null;
      const chain = new Set();
      for (const field of fields) {
        for (let n = field; n && n !== row; n = n.parentElement) chain.add(n);
      }
      const edits = [];
      const held = new Set();
      for (const n of chain) {
        const cs = styleOf(n);
        const ps = styleOf(n.parentElement);
        const inRow = FLEX.test(ps.display) && !ps.flexDirection.startsWith('column');
        const props = [];
        if (cs.minWidth !== '0px') props.push({ prop: 'min-width', applied: '0px' });
        if (inRow && px(cs.flexShrink) === 0) props.push({ prop: 'flex-shrink', applied: '1' });
        if (!inRow && cs.maxWidth === 'none') props.push({ prop: 'max-width', applied: '100%' });
        if (props.length) edits.push(setStyle(n, props));
        if (!inRow) continue;
        for (const sibling of n.parentElement.children) {
          if (chain.has(sibling) || held.has(sibling) || sibling.hasAttribute(SPACER)) continue;
          held.add(sibling);
          const ss = styleOf(sibling);
          if (ss.display === 'none' || placedStyle(ss) || px(ss.flexShrink) === 0) continue;
          // only an item already squeezed below its own content (a logo spilling out of its box) is held; rows and
          // scrollers beside the field keep their own way of fitting.
          if (FLEX.test(ss.display) || ss.overflowX !== 'visible' || sibling.scrollWidth <= sibling.clientWidth + 1) continue;
          edits.push(setStyle(sibling, [{ prop: 'flex-shrink', applied: '0' }]));
        }
      }
      return edits;
    }

    // rows inside `el` beside the camera that its new padding left too narrow become strips of their own.
    function stripCrowdedRows(el, cam, side) {
      const cs = styleOf(el);
      const r = el.getBoundingClientRect();
      const limit = side === 'left'
        ? r.left + px(cs.borderLeftWidth) + px(cs.paddingLeft) - 4
        : r.right - px(cs.borderRightWidth) - px(cs.paddingRight) + 4;
      let n = 0;
      for (const d of el.querySelectorAll('*')) {
        if (++n > 600) break;
        const ds = styleOf(d);
        if (!FLEX.test(ds.display) || ds.flexDirection.startsWith('column') || ds.overflowX !== 'visible') continue;
        if (!drawn(d) || floatsFree(d, el)) continue;
        const dr = d.getBoundingClientRect();
        const past = side === 'left' ? dr.left < limit : dr.right > limit;
        if (!overflowsX(d) && !past) continue;
        const pinned = !!pinnedAncestor(d);
        const top = dr.top + (pinned ? 0 : scrollY);
        if (top >= cam.y + cam.h || top + dr.height <= cam.y || !hasControls(d)) continue;
        if (state.edits.some(e => e.el !== el && e.kind === 'style' && (e.el === d || e.el.contains(d)))) continue;
        strip(d, side, 0, past);
      }
    }

    // `mayScroll` false leaves a row that cannot fit as it was rather than turning it into a strip.
    function pad(el, f, cam, side, gap, mayScroll = true) {
      if (!f.controls || !(ROW.test(f.display) || f.pinned)) return false;
      const cs = styleOf(el);
      const box = boxOf(el, f.pinned);
      const prop = side === 'left' ? 'padding-left' : 'padding-right';
      const needed = needFor(el, cs, box, cam, side, gap);
      if (needed <= px(cs.getPropertyValue(prop))) return true;
      if (needed > box.width * 0.5) return false;
      const props = [{ prop: prop, applied: Math.ceil(needed) + 'px' }];
      // a full-width bar sized as content-box would grow past the screen by the padding.
      if (cs.boxSizing === 'content-box' && box.width >= root.clientWidth - 1) props.push({ prop: 'box-sizing', applied: 'border-box' });
      const leaves = drawnLeaves(el);
      const before = leaves.map(c => ({ clipped: clipped(c, el, side), width: c.getBoundingClientRect().width }));
      const fieldsBefore = elasticFields(el).map(c => ({ el: c, width: c.getBoundingClientRect().width }));
      const edit = setStyle(el, props);
      const isRow = FLEX.test(cs.display) && !cs.flexDirection.startsWith('column');
      // a field narrowing is how the row makes room; anything else cut off or cropped is squeezed.
      const squeezedNow = () => isRow && leaves.some((c, n) => !isElastic(c)
        && ((!before[n].clipped && clipped(c, el, side)) || (isIcon(c) && c.getBoundingClientRect().width < before[n].width - 1)));
      let loose = null;
      if (isRow && (overflowsX(el) || squeezedNow())) {
        loose = loosen(el);
        const usable = fieldsBefore.every(b => b.el.getBoundingClientRect().width >= Math.min(FIELD_FLOOR, b.width) - 1);
        if (loose && (overflowsX(el) || squeezedNow() || !usable)) {
          for (let n = loose.length - 1; n >= 0; n--) dropEdit(loose[n]);
          loose = null;
        }
      }
      // the row squeezed an item until it cut off its own icon or text: its items keep at least their content's width.
      const squeezed = !loose && squeezedNow();
      if (squeezed) {
        ensureStripStyle();
        edit.attrs = { 'data-orbit-camera-keep': '' };
        el.setAttribute('data-orbit-camera-keep', '');
      }
      // the contents no longer fit: the row scrolls instead, ending short of the camera.
      if (isRow && overflowsX(el)) {
        dropEdit(edit);
        if (!mayScroll) return false;
        return !!strip(el, side, needed - px(cs.getPropertyValue(prop)), false, squeezed);
      }
      stripCrowdedRows(el, cam, side);
      return true;
    }

    // `canDrop` false keeps the strip as the last resort, where the page cannot simply move below the camera.
    function scrollRow(el, f, cam, side, gap, canDrop = false) {
      if (!f.controls || !ROW.test(f.display)) return false;
      const cs = styleOf(el);
      const needed = needFor(el, cs, boxOf(el, f.pinned), cam, side, gap);
      if (needed <= 0) return true;
      if (needed > el.getBoundingClientRect().width * 0.6) return false;
      // a row with a field that can narrow fits without scrolling, so nothing in it is hidden or faded.
      if (elasticFields(el).length && pad(el, f, cam, side, gap, false)) return true;
      // a row that does not already scroll would hide controls as a strip; the page moves below the camera instead.
      if (canDrop && !f.scrolls) return false;
      return !!strip(el, side, needed);
    }

    // whether `el`, where it is drawn now, lies over text, media or controls of the page's other elements.
    function coversContent(el) {
      const r = el.getBoundingClientRect();
      for (let i = 0; i <= 4; i++) {
        for (let j = 0; j <= 2; j++) {
          const x = r.left + 2 + (r.width - 4) * i / 4, y = r.top + 2 + (r.height - 4) * j / 2;
          if (x < 0 || y < 0 || x >= innerWidth || y >= innerHeight) continue;
          for (const h of document.elementsFromPoint(x, y)) {
            if (h === root || h === body || el.contains(h) || h.contains(el) || h.hasAttribute(SPACER)) continue;
            if (contentAt(h, x, y, true)) return true;
          }
        }
      }
      return false;
    }

    // moves a small floating control out from under the camera, sideways when there is room, else below it, but
    // never onto the page's other content; a control with nowhere clear to go is left for the page's inset.
    function shift(el, f, cam, side, gap) {
      const cs = styleOf(el);
      if (!placedStyle(cs)) return false;
      const box = boxOf(el, f.pinned);
      const delta = side === 'right' ? box.right - (cam.x - gap) : cam.x + cam.w + gap - box.left;
      if (delta <= 0) return true;
      const fits = side === 'right' ? box.left - delta >= 0 : box.right + delta <= root.clientWidth;
      if (fits) {
        let edit = null;
        if (cs.right !== 'auto' && (side === 'right' || cs.left === 'auto')) {
          edit = setStyle(el, [{ prop: 'right', applied: Math.round(px(cs.right) + (side === 'right' ? delta : -delta)) + 'px' }]);
        } else if (cs.left !== 'auto') {
          edit = setStyle(el, [{ prop: 'left', applied: Math.round(px(cs.left) + (side === 'right' ? -delta : delta)) + 'px' }]);
        }
        if (edit && !coversContent(el)) return true;
        if (edit) dropEdit(edit);
      }
      const down = cam.y + cam.h + gap - box.top;
      if (cs.top === 'auto' || down <= 0 || box.bottom + down > innerHeight) return false;
      const edit = setStyle(el, [{ prop: 'top', applied: Math.round(px(cs.top) + down) + 'px' }]);
      if (!coversContent(el)) return true;
      dropEdit(edit);
      return false;
    }

    """#

    private static let probeScript = #"""
    const wasIntact = intact();
    // with no edits there is nothing to take out, and the observers can stay as they are.
    const lifted = state.edits.length > 0;
    if (lifted) lift();
    try {
      const vv = window.visualViewport;
      const scale = (vv ? vv.width : innerWidth) / viewWidth;
      const vw = root.clientWidth;
      const tenth = v => Math.round(v * 10) / 10;
      const spots = [];
      // each camera is looked at over the page's top and, once the page is scrolled, over what sits under it now.
      const passes = atTop() ? [false] : [false, true];
      for (const view of passes) {
        for (const c of cams) {
          const cam = { x: tenth(c.x * scale), y: tenth(c.y * scale), w: tenth(c.w * scale), h: tenth(c.h * scale) };
          const side = cam.x + cam.w / 2 < vw / 2 ? 'left' : 'right';
          const targets = collect(cam, view).slice(0, 8).map((el, k) => describe(el, k, cam, side, view));
          const i = Math.round(c.i);
          spots.push({
            i: view ? cams.length + i : i,
            side: side,
            cam: cam,
            targets: targets,
            empty: view || atTop() ? (targets.length === 0 && !showsContent(cam, null)) : false,
            view: view,
            of: i
          });
        }
      }
      return JSON.stringify({
        viewportWidth: vw, viewportHeight: innerHeight, spots: spots, intact: wasIntact, scrollY: Math.round(scrollY)
      });
    } finally {
      if (lifted) unlift();
    }
    """#

    private static let applyScript = #"""
    const anchor = topAnchor();
    clearEdits();
    // the page moved since it was measured: what sits under the cameras now is left for the next look.
    const moved = Math.abs(scrollY - measuredScrollY) > 2;
    state.cams = cams.filter(c => !(c.view && moved)).map(c => ({ x: c.x, y: c.y, w: c.w, h: c.h, view: !!c.view }));
    const found = new Map();
    const camFor = new Map();
    for (const c of cams) {
      if (c.view && moved) continue;
      const cam = { x: c.x, y: c.y, w: c.w, h: c.h };
      camFor.set(Math.round(c.i), { cam: cam, view: !!c.view });
      found.set(Math.round(c.i), collect(cam, !!c.view).slice(0, 8));
    }
    const STRENGTH = { wrapText: 1, shiftControl: 2, padRow: 3, scrollRow: 4 };
    const DROP_DEPTH = 60;
    // an element under two exclusions, or seen both over the page's top and as scrolled now, is fitted once, clear of
    // all of them, measured in its own space.
    const groups = [];
    for (const item of items) {
      const entry = camFor.get(item.i);
      const el = entry && (found.get(item.i) || [])[item.k];
      if (!el) continue;
      const c = camIn(el, entry.cam, entry.view);
      const group = groups.find(g => g.el === el);
      if (!group) {
        groups.push({ el: el, item: item, view: entry.view, gap: item.gap, cam: { x: c.x, y: c.y, w: c.w, h: c.h }, members: [item] });
        continue;
      }
      const x = Math.min(group.cam.x, c.x), y = Math.min(group.cam.y, c.y);
      group.cam = { x: x, y: y, w: Math.max(group.cam.x + group.cam.w, c.x + c.w) - x, h: Math.max(group.cam.y + group.cam.h, c.y + c.h) - y };
      group.members.push(item);
      // the strongest choice wins: a row that must scroll for one exclusion must scroll for both.
      if ((STRENGTH[item.strategy] || 0) > (STRENGTH[group.item.strategy] || 0)) group.item = item;
      group.gap = Math.max(group.gap, item.gap);
    }
    const applied = [];
    for (const g of groups) {
      const item = g.item, el = g.el, cam = g.cam, gap = g.gap;
      const f = describe(el, item.k, cam, item.side, false);
      // a shallow step into the page's top costs little height to clear, so a row that cannot fit beside it lets
      // the page drop below it rather than scroll; deeper cut-outs, or one over a scrolled page, keep the strip.
      const canDrop = !g.view && cam.y + cam.h <= DROP_DEPTH;
      let ok = false;
      if (item.strategy === 'wrapText') ok = wrap(el, f, cam, item.side, gap);
      else if (item.strategy === 'padRow') ok = pad(el, f, cam, item.side, gap, !canDrop);
      else if (item.strategy === 'scrollRow') ok = scrollRow(el, f, cam, item.side, gap, canDrop);
      else if (item.strategy === 'shiftControl') ok = shift(el, f, cam, item.side, gap);
      if (ok) for (const m of g.members) applied.push([m.i, m.k]);
    }
    // a wrap taken out above the screen shortens what is above; the page scrolls by the same amount before it
    // paints, so what is on screen stays put.
    if (anchor) {
      const shift = anchor.el.getBoundingClientRect().top - anchor.top;
      if (Math.abs(shift) >= 1) window.scrollBy(0, shift);
    }
    state.print = fingerprint();
    watch();
    return applied;
    """#
}
