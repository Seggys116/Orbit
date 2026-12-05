import Foundation

/// javascript for the per-site dark theme. the engine is injected at document start in every frame for enabled hosts
/// and can be evaluated again later: it is idempotent and a second call only swaps the fixups.
nonisolated enum SiteDarkModeScript {

    /// `palette` is the model's designed theme; nil uses the engine's default theme. re-evaluating the engine with a
    /// new palette restyles the live page.
    static func engineSource(palette: SiteDarkModePalette?, fixups: [SiteDarkModeFixup], dimImages: Bool = true) -> String {
        let valid = SiteDarkModeFixup.validated(fixups)
        let json = (try? JSONEncoder().encode(valid)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        return engineTemplate
            .replacingOccurrences(of: "%%FIXUPS%%", with: json)
            .replacingOccurrences(of: "%%DIM%%", with: dimImages ? "true" : "false")
            .replacingOccurrences(of: "%%PALETTE%%", with: palette?.scriptJSON ?? "null")
    }

    /// the default theme with the given fixups.
    static func engineSource(fixups: [SiteDarkModeFixup], dimImages: Bool = true) -> String {
        engineSource(palette: nil, fixups: fixups, dimImages: dimImages)
    }

    /// the engine for a site with whatever the store holds for it: the designed palette and the cached fixups
    /// (site-wide, plus the structural ones recorded for `path`).
    @MainActor
    static func engineSource(forHost host: String, path: String? = nil, dimImages: Bool = true) -> String {
        engineSource(
            palette: SiteDarkModeStore.palette(forHost: host),
            fixups: SiteDarkModeStore.fixups(forHost: host, path: path) ?? [],
            dimImages: dimImages
        )
    }

    /// runs `source` (an engine or removal source) inside a view transition: the page changes behind a circular clip
    /// that grows from the origin, given as fractions of the viewport, over 0.7 s on cubic-bezier(0.2, 0, 0, 1) and
    /// large enough to cover the far corner. it applies plainly, with no animation, when the document has no view
    /// transitions or is hidden, and crossfades for 0.2 s under prefers-reduced-motion. use it in the main frame for
    /// a toggle the user made, never for an automatic apply on page load; other frames take `source` directly.
    static func transitionSource(wrapping source: String, originX: Double, originY: Double) -> String {
        func fraction(_ value: Double) -> String {
            String(min(max(value.isFinite ? value : 0.5, 0), 1))
        }
        return transitionTemplate
            .replacingOccurrences(of: "%%OX%%", with: fraction(originX))
            .replacingOccurrences(of: "%%OY%%", with: fraction(originY))
            .replacingOccurrences(of: "%%SOURCE%%", with: source)
    }

    /// the entry point for a user toggle in the main frame: the engine (on) or its removal (off) behind the wipe.
    /// the script evaluates to a promise that settles when the page's wipe is about to start, with a status such as
    /// `transition|vs=visible|hidden=false`; `applied:novt`, `applied:hidden` and `applied:error` mean the change was
    /// applied with no animation, `reduced` a 0.2 s crossfade, `skipped` and `timeout` an unplayed or late one.
    /// run it with an awaiting evaluate (`toggleBody` for a function body), and start any rim on `transition`.
    static func toggleSource(
        on: Bool,
        originX: Double,
        originY: Double,
        palette: SiteDarkModePalette? = nil,
        fixups: [SiteDarkModeFixup] = [],
        dimImages: Bool = true
    ) -> String {
        let inner = on ? engineSource(palette: palette, fixups: fixups, dimImages: dimImages) : removalSource()
        return transitionSource(wrapping: inner, originX: originX, originY: originY)
    }

    /// `toggleSource` as a function body for `callAsyncJavaScript`, which awaits the returned promise.
    static func toggleBody(
        on: Bool,
        originX: Double,
        originY: Double,
        palette: SiteDarkModePalette? = nil,
        fixups: [SiteDarkModeFixup] = [],
        dimImages: Bool = true
    ) -> String {
        "return " + toggleSource(on: on, originX: originX, originY: originY, palette: palette, fixups: fixups, dimImages: dimImages)
    }

    /// the status word of a toggle result: `transition`, `reduced`, `applied:hidden`, ...
    static func transitionOutcome(_ result: String) -> String {
        result.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? result
    }

    private static let transitionTemplate = #"""
    (function () {
      var W = window, doc = document, OX = %%OX%%, OY = %%OY%%;
      function apply() {
        %%SOURCE%%
      }
      function report(status) { return status + '|vs=' + doc.visibilityState + '|hidden=' + doc.hidden; }
      var reduce = false;
      try { reduce = W.matchMedia('(prefers-reduced-motion: reduce)').matches; } catch (e) { reduce = false; }
      var plain = null;
      if (typeof doc.startViewTransition !== 'function') { plain = 'applied:novt'; }
      else if (doc.visibilityState !== 'visible') { plain = 'applied:hidden'; }
      else if (!doc.documentElement) { plain = 'applied:noroot'; }
      if (plain) {
        apply();
        return Promise.resolve(report(plain));
      }
      // settles when the page's own wipe is about to start, so a host can start its rim in step with it
      return new Promise(function (resolve) {
        var settled = false;
        function settle(status) { if (!settled) { settled = true; resolve(report(status)); } }
        var transition;
        try {
          transition = doc.startViewTransition(function () {
            apply();
            // the first drain of the pass has run synchronously; one frame later the visible part is painted
            return new Promise(function (done) {
              var finished = false;
              function finish() { if (!finished) { finished = true; done(); } }
              W.requestAnimationFrame(finish);
              W.setTimeout(finish, 150);
            });
          });
        } catch (e) {
          apply();
          settle('applied:error');
          return;
        }
        W.setTimeout(function () { settle('timeout'); }, 1500);
        transition.ready.then(function () {
          var root = doc.documentElement, w = W.innerWidth, h = W.innerHeight, x = OX * w, y = OY * h;
          // the default blend and fade would add the two images together; both stay opaque and normal
          var steady = { mixBlendMode: ['normal', 'normal'], opacity: [1, 1] };
          if (reduce) {
            root.animate({ mixBlendMode: ['normal', 'normal'], opacity: [0, 1] }, { duration: 200, easing: 'ease-out', pseudoElement: '::view-transition-new(root)' });
            root.animate(steady, { duration: 200, pseudoElement: '::view-transition-old(root)' });
            settle('reduced');
            return;
          }
          var reach = Math.ceil(Math.hypot(Math.max(x, w - x), Math.max(y, h - y)) + 2);
          var at = ' at ' + x + 'px ' + y + 'px)';
          root.animate(
            { clipPath: ['circle(0px' + at, 'circle(' + reach + 'px' + at], mixBlendMode: ['normal', 'normal'], opacity: [1, 1] },
            { duration: 700, easing: 'cubic-bezier(0.2, 0, 0, 1)', pseudoElement: '::view-transition-new(root)' }
          );
          root.animate(steady, { duration: 700, pseudoElement: '::view-transition-old(root)' });
          settle('transition');
        }).catch(function () { settle('skipped'); });
      });
    })();
    """#

    /// a json digest `{mode, host, entries:[{i, role, use, hex, share, sel}]}` of the page's own colours by role,
    /// measured with the theme switched off; entries is empty unless the page was themed. run it after the engine.
    static func paletteSource() -> String {
        #"""
        (function () {
          var S = window.__orbitDarkMode;
          if (!S || !S.installed) { return JSON.stringify({ mode: 'off', entries: [] }); }
          try { return S.palette(); } catch (e) { return JSON.stringify({ mode: 'error', entries: [] }); }
        })();
        """#
    }

    /// undoes the engine live: style element, attributes, observers and the root color-scheme.
    static func removalSource() -> String {
        #"""
        (function () {
          // uses the document only: it must work from a different javascript global than the engine's
          var doc = document, root = doc.documentElement;
          var S = window.__orbitDarkMode;
          if (S && S.retire) { S.retire(); }
          if (!root) { return true; }
          // deleting the epoch retires every engine instance in every global
          root.removeAttribute('data-orbit-dark-mode-epoch');
          ['orbit-dark-mode', 'orbit-dark-mode-provisional'].forEach(function (id) {
            var el = doc.getElementById(id);
            if (el && el.parentNode) { el.parentNode.removeChild(el); }
          });
          var probe = doc.querySelector('[data-odm-probe]');
          if (probe && probe.parentNode) { probe.parentNode.removeChild(probe); }
          function marked(sheet) {
            try { return !!sheet.cssRules.length && sheet.cssRules[0].selectorText === '.odm-marker-sheet'; } catch (e) { return false; }
          }
          var adopted = doc.adoptedStyleSheets || [];
          if (adopted.some(marked)) { doc.adoptedStyleSheets = adopted.filter(function (s) { return !marked(s); }); }
          var saved = root.getAttribute('data-orbit-dm-scheme');
          if (saved !== null) {
            var cut = saved.indexOf('|'), scheme = cut >= 0 ? saved.slice(0, cut) : '', prio = cut >= 0 ? saved.slice(cut + 1) : '';
            if (scheme) { root.style.setProperty('color-scheme', scheme, prio); } else { root.style.removeProperty('color-scheme'); }
          }
          root.removeAttribute('data-orbit-dm-scheme');
          root.removeAttribute('data-orbit-dm');
          var names = ['bg', 'fg', 'bd', 'gr', 'sh', 'fl', 'st', 'ps', 'bb', 'bt', 'fv', 'ic', 'pc', 'k', 'kr', 'fx', 'fxd'];
          var list = doc.querySelectorAll(names.map(function (n) { return '[data-odm-' + n + ']'; }).join(','));
          var at = 0;
          function slice() {
            // a newer install has started: its attributes are not ours to strip
            if (root.hasAttribute('data-orbit-dark-mode-epoch')) { return; }
            var end = Math.min(at + 500, list.length);
            for (; at < end; at++) {
              for (var j = 0; j < names.length; j++) { list[at].removeAttribute('data-odm-' + names[j]); }
            }
            if (at < list.length) { setTimeout(slice, 0); }
          }
          slice();
          return true;
        })();
        """#
    }

    /// a json digest `{mode, items:[{i, sel, tag, role, why, bgFrom, bgTo, fgFrom, fgTo, w, h}]}`; items is empty
    /// unless the page was themed.
    static func probeSource() -> String {
        #"""
        (function () {
          var S = window.__orbitDarkMode;
          if (!S || !S.installed) { return JSON.stringify({ mode: 'off', items: [] }); }
          try { return S.probe(); } catch (e) { return JSON.stringify({ mode: 'error', items: [] }); }
        })();
        """#
    }

    private static let engineTemplate = #"""
    (function () {
      'use strict';
      var W = window, doc = document, KEY = '__orbitDarkMode';
      var FIXUPS = %%FIXUPS%%;
      var DIM_IMAGES = %%DIM%%;
      var PALETTE = %%PALETTE%%;
      var existing = W[KEY];
      var EPOCH_ATTR = 'data-orbit-dark-mode-epoch';
      var SCHEME_ATTR = 'data-orbit-dm-scheme';
      var SHEET_MARKER = '.odm-marker-sheet{}';
      if (existing && existing.installed && existing.alive()) { existing.setDim(DIM_IMAGES); existing.setPalette(PALETTE); existing.setFixups(FIXUPS); return 'updated'; }

      var ATTRS = ['bg', 'fg', 'bd', 'gr', 'sh', 'fl', 'st', 'ps', 'bb', 'bt', 'fv', 'ic', 'pc'];
      var BOOST = { bb: 1, bt: 1, fv: 1 };
      var ATTRS_ALL = ATTRS.concat(['k', 'kr', 'fx', 'fxd']);
      var PROP_OF = { bg: 'background-color', fg: 'color', bd: 'border-color', gr: 'background-image', sh: 'box-shadow', fl: 'fill', st: 'stroke', ps: 'text-shadow', bb: 'background-color', bt: 'box-shadow', fv: 'color', pc: 'color' };
      var BASE = { r: 24, g: 26, b: 27, a: 1 };
      var WHITE = { r: 255, g: 255, b: 255, a: 1 };
      var BLACK = { r: 0, g: 0, b: 0, a: 1 };
      var MAX_SEL = 160;
      var MAX_TABLE = 3000;
      var SKIP = { script: 1, style: 1, link: 1, meta: 1, head: 1, title: 1, noscript: 1, template: 1, br: 1, wbr: 1, base: 1, area: 1, source: 1, track: 1, param: 1, defs: 1, symbol: 1, clipPath: 1, mask: 1, linearGradient: 1, radialGradient: 1, stop: 1, pattern: 1, marker: 1, filter: 1 };
      var MEDIA = { img: 1, video: 1, canvas: 1, picture: 1, iframe: 1, object: 1, embed: 1, audio: 1 };

      var S = {
        installed: true, dead: false, mode: 'pending', fixups: [], cssom: '', attrRules: [], fxRules: [],
        tables: {}, keepTable: new Map(), eff: new WeakMap(), svgBig: new WeakMap(), svgLight: new WeakMap(), fillOut: new Set(), svgLogo: new WeakMap(), origBg: new WeakMap(), iconCache: new Map(), iconWait: new Map(), queue: [],
        inQ: new WeakSet(), dirty: new WeakSet(), sheetState: new WeakMap(), hasKeep: false, initialDone: false,
        sched: false, dim: DIM_IMAGES, pendingKeep: [], prevScheme: '', prevSchemePrio: '', el: null, adopted: null, prov: null, obs: null
      };
      Object.defineProperty(W, KEY, { value: S, configurable: true, enumerable: false, writable: true });
      S.epoch = Math.random().toString(36).slice(2) + Date.now().toString(36);
      S.epochWritten = false;
      S.pal = compilePalette(PALETTE);
      S.palKey = JSON.stringify(PALETTE);

      // stops this instance without touching the document; removal and newer installs own the cleanup
      S.retire = function () {
        S.dead = true;
        S.installed = false;
        if (S.obs) { S.obs.disconnect(); S.obs = null; }
        if (S.bootObs) { S.bootObs.disconnect(); S.bootObs = null; }
        if (S.sheetTimer) { W.clearTimeout(S.sheetTimer); S.sheetTimer = 0; }
        doc.removeEventListener('DOMContentLoaded', onReady);
        W.removeEventListener('load', onLoad);
        S.queue = [];
        if (W[KEY] === S) { try { delete W[KEY]; } catch (e) { W[KEY] = undefined; } }
      };

      // false once removal deleted the epoch attribute or a newer install replaced it
      S.alive = function () {
        if (S.dead) { return false; }
        if (S.epochWritten) {
          var root = doc.documentElement;
          if (!root || root.getAttribute(EPOCH_ATTR) !== S.epoch) { S.retire(); return false; }
        }
        return true;
      };

      // colour helpers

      var colorCache = Object.create(null);
      var probeNode = null;
      var KEYWORDS = { currentcolor: 1, inherit: 1, initial: 1, unset: 1, revert: 1, 'revert-layer': 1, none: 1, auto: 1, normal: 1 };

      function clamp01(x) { return x < 0 ? 0 : x > 1 ? 1 : x; }

      function parseRgbText(v) {
        var m = /^rgba?\(\s*([\d.]+)\s*(?:,|\s)\s*([\d.]+)\s*(?:,|\s)\s*([\d.]+)\s*(?:(?:,|\/)\s*([\d.]+)(%?))?\s*\)$/.exec(v);
        if (m) {
          var a = m[4] === undefined ? 1 : parseFloat(m[4]) / (m[5] ? 100 : 1);
          return { r: +m[1], g: +m[2], b: +m[3], a: clamp01(a) };
        }
        m = /^color\(srgb\s+([\d.]+)\s+([\d.]+)\s+([\d.]+)(?:\s*\/\s*([\d.]+)(%?))?\s*\)$/.exec(v);
        if (m) {
          var a2 = m[4] === undefined ? 1 : parseFloat(m[4]) / (m[5] ? 100 : 1);
          return { r: +m[1] * 255, g: +m[2] * 255, b: +m[3] * 255, a: clamp01(a2) };
        }
        return null;
      }

      function parseHex(v) {
        var m = /^#([0-9a-f]{3,8})$/.exec(v);
        if (!m) { return null; }
        var h = m[1];
        if (h.length === 3 || h.length === 4) { h = h.split('').map(function (c) { return c + c; }).join(''); }
        if (h.length !== 6 && h.length !== 8) { return null; }
        return {
          r: parseInt(h.substr(0, 2), 16), g: parseInt(h.substr(2, 2), 16), b: parseInt(h.substr(4, 2), 16),
          a: h.length === 8 ? parseInt(h.substr(6, 2), 16) / 255 : 1
        };
      }

      function viaProbe(v) {
        var root = doc.documentElement;
        if (!root) { return null; }
        if (!probeNode) {
          probeNode = doc.createElement('span');
          probeNode.setAttribute('data-odm-probe', '');
          probeNode.style.setProperty('display', 'none', 'important');
          root.appendChild(probeNode);
        }
        probeNode.style.color = '';
        probeNode.style.color = v;
        if (!probeNode.style.color) { return null; }
        return parseRgbText(W.getComputedStyle(probeNode).color.toLowerCase());
      }

      function parseColor(raw) {
        if (!raw) { return null; }
        var v = String(raw).trim().toLowerCase();
        if (v in colorCache) { return colorCache[v]; }
        var out = null;
        if (v === 'transparent') { out = { r: 0, g: 0, b: 0, a: 0 }; }
        else if (v.charAt(0) === '#') { out = parseHex(v); }
        else if (KEYWORDS[v] || v.indexOf('var(') >= 0) { out = null; }
        else {
          out = parseRgbText(v);
          if (!out && /^[a-z-]+$|^[a-z-]+\(/.test(v)) { out = viaProbe(v); }
        }
        colorCache[v] = out;
        return out;
      }

      function toHsl(c) {
        var r = c.r / 255, g = c.g / 255, b = c.b / 255;
        var mx = Math.max(r, g, b), mn = Math.min(r, g, b), l = (mx + mn) / 2, h = 0, s = 0, d = mx - mn;
        if (d > 0) {
          s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn);
          if (mx === r) { h = (g - b) / d + (g < b ? 6 : 0); }
          else if (mx === g) { h = (b - r) / d + 2; }
          else { h = (r - g) / d + 4; }
          h /= 6;
        }
        return [h, s, l];
      }

      function fromHsl(h, s, l, a) {
        function f(p, q, t) {
          if (t < 0) { t += 1; }
          if (t > 1) { t -= 1; }
          if (t < 1 / 6) { return p + (q - p) * 6 * t; }
          if (t < 1 / 2) { return q; }
          if (t < 2 / 3) { return p + (q - p) * (2 / 3 - t) * 6; }
          return p;
        }
        var r, g, b;
        if (s === 0) { r = g = b = l; }
        else {
          var q = l < 0.5 ? l * (1 + s) : l + s - l * s, p = 2 * l - q;
          r = f(p, q, h + 1 / 3); g = f(p, q, h); b = f(p, q, h - 1 / 3);
        }
        return { r: r * 255, g: g * 255, b: b * 255, a: a };
      }

      function lin(x) { x /= 255; return x <= 0.03928 ? x / 12.92 : Math.pow((x + 0.055) / 1.055, 2.4); }
      function lum(c) { return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b); }
      function ratio(a, b) { var x = lum(a), y = lum(b); return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05); }
      function over(t, b) {
        var a = t.a;
        if (a >= 1) { return t; }
        return { r: t.r * a + b.r * (1 - a), g: t.g * a + b.g * (1 - a), b: t.b * a + b.b * (1 - a), a: 1 };
      }
      function opaque(c) { return { r: c.r, g: c.g, b: c.b, a: 1 }; }
      function dist(a, b) { return Math.max(Math.abs(a.r - b.r), Math.abs(a.g - b.g), Math.abs(a.b - b.b), Math.abs(a.a - b.a) * 255); }
      function fmt(c) {
        var r = Math.round(c.r), g = Math.round(c.g), b = Math.round(c.b);
        return c.a >= 1 ? 'rgb(' + r + ', ' + g + ', ' + b + ')' : 'rgba(' + r + ', ' + g + ', ' + b + ', ' + (Math.round(c.a * 1000) / 1000) + ')';
      }
      function hex(c) {
        if (!c) { return ''; }
        function h2(x) { var s = Math.max(0, Math.min(255, Math.round(x))).toString(16); return s.length < 2 ? '0' + s : s; }
        return '#' + h2(c.r) + h2(c.g) + h2(c.b);
      }

      // colour transforms. each is idempotent so a themed value read back is left alone.

      // the model's design choices become numbers here; every colour is computed from them, never taken from the
      // model. without a design the defaults below are the whole theme.
      function compilePalette(p) {
        var out = { designed: false, tone: 'default', hue: 0, base: 0.08, elev: 0.16, textL: 0.9, span: 0.1, bar: 'dark', accents: [] };
        if (!p) { return out; }
        out.designed = true;
        out.tone = p.tone === 'warm' || p.tone === 'cool' ? p.tone : 'neutral';
        out.hue = typeof p.hue === 'number' ? p.hue : (out.tone === 'warm' ? 0.09 : 0.6);
        out.base = typeof p.depth === 'number' ? p.depth : 0.11;
        out.elev = out.base + 0.05;
        out.textL = typeof p.text === 'number' ? p.text : 0.9;
        out.span = 0.2;
        out.bar = p.bar === 'keep' ? 'keep' : 'dark';
        (p.accents || []).forEach(function (e) {
          var s = parseHex(String(e.s).toLowerCase());
          if (s) { out.accents.push({ s: s, m: e.m === 'soften' || e.m === 'mute' ? e.m : 'keep' }); }
        });
        return out;
      }

      // the designed accent a colour belongs to, by nearest rgb distance
      function accentFor(c) {
        var list = S.pal.accents, best = null, bestD = 24 * 24;
        for (var i = 0; i < list.length; i++) {
          var s = list[i].s, d = (s.r - c.r) * (s.r - c.r) + (s.g - c.g) * (s.g - c.g) + (s.b - c.b) * (s.b - c.b);
          if (d <= bestD) { bestD = d; best = list[i]; }
        }
        return best;
      }

      // keep: hue and saturation as authored; soften: saturation x 0.75; mute: saturation x 0.35. text and link uses
      // move into the readable lightness band, control fills keep their exact lightness.
      function applyAccent(c, entry, forText) {
        if (entry.m === 'keep' && !forText) { return c; }
        var h = toHsl(c), s = entry.m === 'soften' ? h[1] * 0.75 : entry.m === 'mute' ? h[1] * 0.35 : h[1];
        var l = forText ? Math.min(Math.max(h[2], 0.58), 0.72) : h[2];
        return fromHsl(h[0], s, l, c.a);
      }

      // a dark surface: neutral, or the site's faint tint; the default theme keeps a trace of each colour's own hue
      function surfaceColor(h, s, nl, a) {
        var p = S.pal;
        if (!p.designed) { return fromHsl(h, Math.min(s * 0.15, 0.08), nl, a); }
        if (p.tone === 'neutral') { return fromHsl(0, 0, nl, a); }
        return fromHsl(p.hue, 0.04, nl, a);
      }

      function elevatedColor(h) {
        var p = S.pal;
        if (!p.designed) { return fromHsl(h, 0.05, p.elev, 1); }
        return surfaceColor(h, 0, p.elev, 1);
      }

      // surfaces become dark; saturated mid tones are accents and keep their fill
      function mapBgColor(c) {
        var acc = accentFor(c);
        if (acc) { return applyAccent(c, acc, false); }
        var h = toHsl(c), s = h[1], l = h[2];
        if (s >= 0.35 && l >= 0.22 && l <= 0.7) { return fromHsl(h[0], s, Math.min(Math.max(l, 0.25), 0.5), c.a); }
        if (l > 0.5) { return surfaceColor(h[0], s, S.pal.base + (1 - l) * 0.24, c.a); }
        return surfaceColor(h[0], s, Math.min(l, 0.2), c.a);
      }

      // lightness only, hue kept; goes toward whichever of white or black reads better on the background
      function ensureContrast(c, bg, min) {
        var need = min || 4.5;
        if (ratio(c, bg) >= need) { return c; }
        var h = toHsl(c), up = ratio({ r: 255, g: 255, b: 255 }, bg) >= ratio({ r: 0, g: 0, b: 0 }, bg), l = h[2];
        for (var i = 0; i < 25; i++) {
          l = up ? Math.min(1, l + 0.04) : Math.max(0, l - 0.04);
          var t = fromHsl(h[0], h[1], l, c.a);
          if (ratio(t, bg) >= need) { return t; }
        }
        return fromHsl(h[0], h[1], up ? 1 : 0, c.a);
      }

      function mapFgColor(c, bg) {
        var acc = accentFor(c);
        if (acc) { return ensureContrast(applyAccent(c, acc, true), bg); }
        var h = toHsl(c), s = h[1], l = h[2], nl;
        if (s >= 0.4 && l > 0.15 && l < 0.75) { nl = Math.min(Math.max(l, 0.58), 0.78); }
        else if (l < 0.5) { nl = S.pal.textL - (l / 0.5) * S.pal.span; }
        else { nl = Math.max(l, S.pal.textL - 0.2); }
        return ensureContrast(fromHsl(h[0], s, nl, c.a), bg);
      }

      // small tinted surfaces (badges, chips, icon circles) sit one step above the page, keeping their hue
      function raisedTint(c) {
        var h = toHsl(c);
        return fromHsl(h[0], Math.min(h[1], 0.6), 0.22, c.a);
      }

      function isLightTint(c) {
        var h = toHsl(c);
        return c.a >= 0.5 && h[1] >= 0.2 && h[2] > 0.7;
      }

      // svg fill and stroke: tinted light shapes are surfaces, everything else is a glyph colour
      // the colour monochrome dark icons are lifted to: the secondary text lightness, never below 0.70
      function iconColor(c) {
        var h = toHsl(c);
        return fromHsl(h[0], Math.min(h[1], 0.1), Math.max(S.pal.textL - 0.2, 0.7), c.a);
      }

      function isMonoDark(c) {
        var h = toHsl(c);
        return h[2] < 0.35 && h[1] < 0.4;
      }

      function mapPaint(c, bg) {
        if (isLightTint(c)) { return raisedTint(c); }
        if (isMonoDark(c)) { return ensureContrast(iconColor(c), bg, 3); }
        return mapFgColor(c, bg);
      }

      function mapBorderColor(c) {
        var h = toHsl(c), s = h[1], l = h[2], nl;
        if (s >= 0.35 && l >= 0.22 && l <= 0.7) { nl = Math.min(Math.max(l, 0.25), 0.55); }
        else if (l > 0.6) { nl = 0.28 + (1 - l) * 0.2; }
        else { nl = Math.max(l, 0.28); }
        return fromHsl(h[0], s, nl, c.a);
      }

      function soften(c) {
        var o = toHsl(c)[2] > 0.5 ? mapBgColor(c) : c;
        return { r: o.r, g: o.g, b: o.b, a: Math.min(o.a, 0.45) };
      }

      function mapCustom(name, c) {
        var n = name.toLowerCase(), h = toHsl(c);
        if (/border|outline|divider|stroke|separator|rule/.test(n)) { return mapBorderColor(c); }
        if (/text|fg|foreground|font|ink|label|heading|link|icon/.test(n)) { return mapFgColor(c, BASE); }
        if (/bg|background|surface|canvas|paper|card|panel|fill|overlay|body|page|shade|tint/.test(n)) { return mapBgColor(c); }
        if (h[1] >= 0.4 && h[2] > 0.15 && h[2] < 0.75) { return mapFgColor(c, BASE); }
        return h[2] > 0.5 ? mapBgColor(c) : mapFgColor(c, BASE);
      }

      var TOKEN = /url\([^)]*\)|#[0-9a-f]{3,8}\b|(?:rgba?|hsla?|hwb|lab|lch|oklab|oklch|color)\([^)]*\)|\b(?:white|black|gray|grey|silver|red|blue|green|yellow|orange|purple|transparent)\b/gi;
      function mapTokens(str, fn) {
        return str.replace(TOKEN, function (t) {
          if (t.charAt(0) === 'u' || t.charAt(0) === 'U') { return t; }
          var c = parseColor(t);
          return c && c.a > 0 ? fmt(fn(c)) : t;
        });
      }

      // stylesheet pass: remaps colour declarations of every readable rule into one generated sheet

      var FG_PROPS = { 'color': 1, 'caret-color': 1, 'text-decoration-color': 1, 'text-emphasis-color': 1, '-webkit-text-fill-color': 1, '-webkit-text-stroke-color': 1, 'column-rule-color': 1, 'fill': 1, 'stroke': 1 };
      var BD_PROPS = {
        'border-top-color': 1, 'border-right-color': 1, 'border-bottom-color': 1, 'border-left-color': 1,
        'border-block-start-color': 1, 'border-block-end-color': 1, 'border-inline-start-color': 1, 'border-inline-end-color': 1, 'outline-color': 1
      };

      function convertDecl(p, v) {
        if (p.charAt(0) === '-' && p.charAt(1) === '-') {
          var cc = parseColor(v);
          return cc && cc.a > 0 ? fmt(mapCustom(p, cc)) : null;
        }
        if (v.indexOf('var(') >= 0) { return null; }
        var c;
        if (p === 'fill' || p === 'stroke') {
          c = parseColor(v);
          if (!c || c.a === 0) { return null; }
          var out = fmt(mapPaint(c, BASE));
          S.fillOut.add(out);
          return out;
        }
        if (FG_PROPS[p]) { c = parseColor(v); return c && c.a > 0 ? fmt(mapFgColor(c, BASE)) : null; }
        if (p === 'background-color') { c = parseColor(v); return c && c.a > 0 ? fmt(mapBgColor(c)) : null; }
        if (BD_PROPS[p]) { c = parseColor(v); return c && c.a > 0 ? fmt(mapBorderColor(c)) : null; }
        if (p === 'background-image') { return v.indexOf('gradient') >= 0 ? mapTokens(v, mapBgColor) : null; }
        if (p === 'box-shadow' || p === 'text-shadow') { return mapTokens(v, soften); }
        return null;
      }

      function convertStyle(style) {
        var out = '';
        for (var i = 0; i < style.length; i++) {
          var p = style[i], v = style.getPropertyValue(p);
          if (!v) { continue; }
          var nv = convertDecl(p, v.trim());
          if (nv !== null && nv !== '') { out += p + ':' + nv + '!important;'; }
        }
        return out;
      }

      function ctorName(rule) { return rule.constructor && rule.constructor.name; }

      function convertRules(rules, depth) {
        var out = '';
        if (depth > 6) { return out; }
        for (var i = 0; i < rules.length; i++) {
          var rule = rules[i], n = ctorName(rule);
          try {
            if (n === 'CSSStyleRule') {
              var d = convertStyle(rule.style), nested = '';
              if (rule.cssRules && rule.cssRules.length) { nested = convertRules(rule.cssRules, depth + 1); }
              if (d || nested) { out += rule.selectorText + '{' + d + nested + '}'; }
            } else if (n === 'CSSImportRule') {
              var sh = rule.styleSheet;
              if (sh) {
                var inner = convertRules(sh.cssRules, depth + 1), mt = rule.media && rule.media.mediaText;
                if (inner) { out += (mt && mt !== 'all') ? '@media ' + mt + '{' + inner + '}' : inner; }
              }
            } else if (n === 'CSSLayerBlockRule') {
              out += convertRules(rule.cssRules, depth + 1);
            } else if (n === 'CSSMediaRule' || n === 'CSSSupportsRule' || n === 'CSSContainerRule') {
              var text = rule.cssText, head = text.slice(0, text.indexOf('{')).trim();
              if (/prefers-color-scheme:\s*light/.test(head)) { continue; }
              if (n === 'CSSMediaRule' && /\bprint\b/.test(head) && !/\bscreen\b/.test(head)) { continue; }
              var inner2 = convertRules(rule.cssRules, depth + 1);
              if (inner2) { out += head + '{' + inner2 + '}'; }
            }
          } catch (e) { /* unreadable rule */ }
        }
        return out;
      }

      function isMarkedSheet(sheet) {
        try { return !!sheet.cssRules.length && sheet.cssRules[0].selectorText === '.odm-marker-sheet'; } catch (e) { return false; }
      }

      function allSheets() {
        var list = Array.prototype.slice.call(doc.styleSheets || []);
        var adopted = doc.adoptedStyleSheets || [];
        for (var i = 0; i < adopted.length; i++) { if (adopted[i] !== S.adopted && !isMarkedSheet(adopted[i])) { list.push(adopted[i]); } }
        return list.filter(function (sheet) { return !(sheet.ownerNode && sheet.ownerNode.id === 'orbit-dark-mode'); });
      }

      // true when the generated css changed
      function processSheets() {
        var css = '';
        allSheets().forEach(function (sheet) {
          if (sheet === S.adopted || (S.el && sheet.ownerNode === S.el) || (S.prov && sheet.ownerNode === S.prov)) { return; }
          if (sheet.disabled) { return; }
          var mt = sheet.media && sheet.media.mediaText;
          if (mt && /\bprint\b/.test(mt) && !/\bscreen\b|\ball\b/.test(mt)) { return; }
          var rules;
          try { rules = sheet.cssRules; } catch (e) { return; }
          var state = S.sheetState.get(sheet);
          if (!state || state.len !== rules.length) {
            state = { len: rules.length, css: convertRules(rules, 0) };
            S.sheetState.set(sheet, state);
          }
          if (state.css) { css += (mt && mt !== 'all') ? '@media ' + mt + '{' + state.css + '}' : state.css; }
        });
        if (css === S.cssom) { return false; }
        S.cssom = css;
        return true;
      }

      function hasDarkRules() {
        function scan(rules, d) {
          for (var i = 0; i < rules.length; i++) {
            try {
              var r = rules[i];
              if (r.media && /prefers-color-scheme\s*:\s*dark/.test(r.media.mediaText || '')) { return true; }
              if (r.styleSheet && d < 3 && scan(r.styleSheet.cssRules, d + 1)) { return true; }
              if (r.cssRules && d < 3 && scan(r.cssRules, d + 1)) { return true; }
            } catch (e) { /* unreadable rule */ }
          }
          return false;
        }
        var sheets = allSheets();
        for (var i = 0; i < sheets.length; i++) {
          try { if (scan(sheets[i].cssRules, 0)) { return true; } } catch (e) { /* cross-origin sheet */ }
        }
        return false;
      }

      // generated sheet

      function baseCss() {
        var css = SHEET_MARKER + 'html{background-color:#181a1b;color:#e8e6e3}' +
          '::selection{background-color:#2f4f7f!important;color:#fff!important}' +
          'input::placeholder,textarea::placeholder{color:#9aa0a6!important}' +
          '[data-odm-fx~="invert"]:not(#o):not(#o){filter:invert(1) hue-rotate(180deg)!important}' +
          '[data-odm-fx~="dim"]:not(#o):not(#o){filter:brightness(0.8)!important}' +
          '[data-odm-ic]:not(#o):not(#o){filter:invert(1) brightness(0.72)!important}';
        if (S.dim) { css += 'img,video{filter:brightness(0.9)}'; }
        return css;
      }

      function currentSheet() { return S.adopted || (S.el && S.el.sheet) || null; }

      function setText(text) {
        if (S.adopted) { S.adopted.replaceSync(text); } else if (S.el) { S.el.textContent = text; }
      }

      function commit() {
        setText(baseCss() + S.cssom + S.attrRules.join('') + S.fxRules.join(''));
      }

      function emit(list, text) {
        list.push(text);
        var sheet = currentSheet();
        if (!sheet) { return; }
        try { sheet.insertRule(text, sheet.cssRules.length); } catch (e) { /* invalid rule text */ }
      }

      function setSheetDisabled(flag) {
        var sheet = currentSheet();
        if (sheet) { sheet.disabled = flag; }
      }

      function createStyle() {
        var root = doc.documentElement;
        S.el = doc.createElement('style');
        S.el.id = 'orbit-dark-mode';
        S.el.textContent = baseCss();
        root.appendChild(S.el);
        if (!S.el.sheet && typeof CSSStyleSheet === 'function') {
          try {
            S.adopted = new CSSStyleSheet();
            S.adopted.replaceSync(baseCss());
            doc.adoptedStyleSheets = (doc.adoptedStyleSheets || []).concat([S.adopted]);
          } catch (e) { S.adopted = null; }
        }
      }

      function tableId(kind, value) {
        var t = S.tables[kind] || (S.tables[kind] = new Map());
        var id = t.get(value);
        if (id === undefined) {
          // bounded so animated colours cannot grow the sheet without limit; 0 leaves the element unthemed
          if (t.size >= MAX_TABLE) { return 0; }
          id = t.size + 1;
          t.set(value, id);
          if (kind === 'pc') {
            var sel = '[data-odm-pc="' + id + '"]:not(#o)';
            emit(S.attrRules, sel + '::before,' + sel + '::after{color:' + value + '!important}');
          } else {
            emit(S.attrRules, '[data-odm-' + kind + '="' + id + '"][data-odm-' + kind + ']' + (BOOST[kind] ? ':not(#o):not(#o)' : '') +
              '{' + PROP_OF[kind] + ':' + value + '!important}');
          }
        }
        return id;
      }

      // original styles: reads computed values with the generated sheet and the root scheme switched off

      function withOriginal(fn) {
        var root = doc.documentElement;
        setSheetDisabled(true);
        if (S.prov) { S.prov.disabled = true; }
        if (S.prevScheme) { root.style.setProperty('color-scheme', S.prevScheme, S.prevSchemePrio); } else { root.style.removeProperty('color-scheme'); }
        try { return fn(); }
        finally {
          root.style.setProperty('color-scheme', 'dark');
          if (S.prov) { S.prov.disabled = false; }
          setSheetDisabled(false);
          if (S.obs) {
            var pending = S.obs.takeRecords().filter(function (r) { return !(r.target === root && r.type === 'attributes'); });
            if (pending.length) { onMutations(pending); }
          }
        }
      }

      // per element pass

      function isOurs(node) {
        return node === S.el || node === S.prov || node === probeNode ||
          (node.nodeType === 1 && node.hasAttribute('data-odm-probe'));
      }

      function hasText(el) {
        for (var c = el.firstChild; c; c = c.nextSibling) {
          if (c.nodeType === 3 && /\S/.test(c.nodeValue)) { return true; }
        }
        return false;
      }

      function getEff(el) {
        if (!el || el.nodeType !== 1) { return BASE; }
        var e = S.eff.get(el);
        if (e) { return e; }
        var parent = getEff(el.parentElement);
        var own = parseColor(W.getComputedStyle(el).backgroundColor);
        e = own && own.a > 0 ? opaque(over(mapBgColor(own), parent)) : parent;
        S.eff.set(el, e);
        return e;
      }

      // a large inline svg named like a logo whose every painted shape is dark and neutral: its line art is lifted
      // like an icon. a logo with any colour or light shape is left alone. decided once, before any shape is themed.
      function isMonoLogoSvg(root) {
        var v = S.svgLogo.get(root);
        if (v === undefined) {
          v = false;
          var holder = root.parentElement;
          if (/logo|brand|wordmark/.test(nameOf(root) + ' ' + (holder ? nameOf(holder) : ''))) {
            var shapes = root.querySelectorAll('path,circle,rect,ellipse,polygon,polyline,line,text,use'), n = Math.min(shapes.length, 80), dark = 0;
            v = n > 0;
            for (var i = 0; i < n && v; i++) {
              var cs = W.getComputedStyle(shapes[i]);
              [parseColor(cs.fill), parseColor(cs.stroke)].forEach(function (c) {
                if (!c || c.a <= 0.5) { return; }
                if (isMonoDark(c)) { dark++; } else { v = false; }
              });
            }
            v = v && dark > 0;
          }
          S.svgLogo.set(root, v);
        }
        return v;
      }

      function svgIsBig(root) {
        var v = S.svgBig.get(root);
        if (v === undefined) {
          var r = root.getBoundingClientRect();
          v = r.width > 240 || r.height > 240;
          S.svgBig.set(root, v);
        }
        return v;
      }

      // true when the icon draws on an untinted light shape that stays light, so its dark glyphs must stay dark
      function svgHasLightSurface(root) {
        var v = S.svgLight.get(root);
        if (v === undefined) {
          v = false;
          var shapes = root.querySelectorAll('circle,rect,ellipse,path,polygon'), n = Math.min(shapes.length, 24);
          for (var i = 0; i < n && !v; i++) {
            var c = parseColor(W.getComputedStyle(shapes[i]).fill);
            if (c && c.a > 0.5) { var h = toHsl(c); v = h[2] > 0.7 && h[1] < 0.2; }
          }
          S.svgLight.set(root, v);
        }
        return v;
      }

      function svgPaint(c, bg, lightSurface) {
        if (lightSurface && toHsl(c)[2] < 0.5) { return c; }
        return mapPaint(c, bg);
      }

      // a wide saturated band (site header, banner, nav bar): returns its dark surface and accent line, or the
      // brand fill when the palette keeps brand bars
      function barOf(el, own) {
        var t = el.localName;
        if (t === 'button' || t === 'a' || t === 'input' || t === 'select' || t === 'label') { return null; }
        var h = toHsl(own);
        if (h[1] < 0.35 || h[2] < 0.2 || h[2] > 0.85) { return null; }
        var r = el.getBoundingClientRect();
        // wide brand surfaces count, from a nav bar up to a hero band, but not a page-sized wrapper
        if (r.width < Math.min(600, (W.innerWidth || 1024) * 0.6) || r.height < 24 || r.height > Math.max(320, (W.innerHeight || 800) * 0.9)) { return null; }
        // the authored fill, not the already themed one, decides what the band held: light text on it or dark
        var orig = withOriginal(function () { return parseColor(W.getComputedStyle(el).backgroundColor); });
        if (!orig || orig.a < 0.5) { orig = own; }
        orig = opaque(orig);
        S.origBg.set(el, orig);
        var oh = toHsl(orig), entry = accentFor(orig), accent = opaque(entry ? applyAccent(orig, entry, false) : orig);
        if (S.pal.bar === 'keep') {
          // a band that held light text keeps its fill exactly; the text stays light
          if (ratio(WHITE, orig) >= ratio(BLACK, orig)) { return { surface: orig, line: null }; }
          return { surface: accent, line: null };
        }
        return { surface: elevatedColor(oh[0]), line: accent };
      }

      // true when a 16x16 sample shows only dark, single-colour, opaque pixels; cross-origin images taint the canvas
      // and read as unknown (false), so brand logos and photos are never touched
      function sampleMono(img, needTransparency) {
        try {
          var canvas = doc.createElement('canvas');
          canvas.width = 16;
          canvas.height = 16;
          var ctx = canvas.getContext('2d');
          ctx.drawImage(img, 0, 0, 16, 16);
          var d = ctx.getImageData(0, 0, 16, 16).data, n = 0, clear = 0;
          for (var i = 0; i < d.length; i += 4) {
            if (d[i + 3] < 48) { clear++; continue; }
            n++;
            var mx = Math.max(d[i], d[i + 1], d[i + 2]), mn = Math.min(d[i], d[i + 1], d[i + 2]);
            if ((0.2126 * d[i] + 0.7152 * d[i + 1] + 0.0722 * d[i + 2]) / 255 >= 0.35 || mx - mn > 40) { return false; }
          }
          return n >= 6 && (!needTransparency || clear >= 38);
        } catch (e) { return false; }
      }

      function bgUrl(bi) {
        var m = /^url\((['"]?)(.*?)\1\)$/.exec(bi.trim());
        return m ? m[2] : null;
      }

      // background-image icons load asynchronously; a dark single-colour one is marked when its sample is ready
      function checkBgIcon(el, url) {
        var state = S.iconCache.get(url);
        if (state === true) { return true; }
        if (state === 'pending') { S.iconWait.get(url).push(el); return false; }
        if (state !== undefined) { return false; }
        S.iconCache.set(url, 'pending');
        S.iconWait.set(url, [el]);
        var image = new W.Image();
        image.crossOrigin = 'anonymous';
        image.onload = function () {
          var ok = sampleMono(image), waiting = S.iconWait.get(url) || [];
          S.iconCache.set(url, ok);
          S.iconWait.delete(url);
          if (ok && S.alive()) {
            waiting.forEach(function (e) { if (e.isConnected) { e.setAttribute('data-odm-ic', '1'); } });
          }
        };
        image.onerror = function () { S.iconCache.set(url, false); S.iconWait.delete(url); };
        image.src = url;
        return false;
      }

      function isIconish(el, tag) {
        if (tag === 'i') { return true; }
        if (el.clientWidth > 64 || el.clientHeight > 64) { return false; }
        return /icon|\bfa\b|\bfa[sbrl]\b|fa-|glyph|social|material/.test(nameOf(el));
      }

      // a small dark element that only holds an icon: it takes the raised surface so the icon does not sit
      // black on black
      function isIconBacking(el, tag) {
        var w = el.clientWidth, h = el.clientHeight;
        if (w <= 0 || w > 64 || h <= 0 || h > 64 || tag === 'img' || hasText(el)) { return false; }
        return !!el.querySelector('svg,img,i') || /icon|social/.test(nameOf(el));
      }

      // fields the user types into take a raised surface with a visible border instead of near-black
      function isTextControl(el, tag) {
        if (tag === 'textarea' || tag === 'select') { return true; }
        if (tag !== 'input') { return false; }
        return !/^(checkbox|radio|range|color|file|image|submit|button|reset|hidden)$/.test((el.getAttribute('type') || 'text').toLowerCase());
      }

      // a small floating button (help, chat) with a near-black fill sits on the raised surface
      function isFixedChip(el, cs) {
        var w = el.clientWidth, h = el.clientHeight;
        return cs.position === 'fixed' && w > 0 && w <= 64 && h > 0 && h <= 64;
      }

      function isBadge(el, cs) {
        var r = el.getBoundingClientRect();
        if (r.width <= 0 || r.height <= 0) { return false; }
        if (r.width <= 120 && r.height <= 120) { return true; }
        var radius = cs.borderTopLeftRadius || '';
        var round = radius.indexOf('%') >= 0 ? parseFloat(radius) >= 40 : parseFloat(radius) >= Math.min(r.width, r.height) / 2;
        return round && Math.min(r.width, r.height) <= 160;
      }

      function planFor(el) {
        if (!el.isConnected || el.hasAttribute('data-odm-k')) { return null; }
        if (S.hasKeep) {
          var kr = el.closest('[data-odm-kr]');
          if (kr && kr !== el) { S.pendingKeep.push(el); return null; }
        }
        var tag = el.localName;
        if (SKIP[tag]) { return null; }
        var cs = W.getComputedStyle(el), p = {}, has = false;

        if (el instanceof SVGElement) {
          if (tag === 'svg') { return null; }
          var root = el.ownerSVGElement;
          if (!root || (svgIsBig(root) && !isMonoLogoSvg(root))) { return null; }
          var seff = getEff(el.parentElement);
          var lightSurface = svgHasLightSurface(root);
          var fill = parseColor(cs.fill), stroke = parseColor(cs.stroke);
          if (fill && fill.a > 0 && !el.hasAttribute('data-odm-fl') && !S.fillOut.has(cs.fill)) {
            var nf = svgPaint(fill, seff, lightSurface);
            if (dist(fill, nf) > 3) { p.fl = fmt(nf); has = true; }
          }
          if (stroke && stroke.a > 0 && !el.hasAttribute('data-odm-st') && !S.fillOut.has(cs.stroke)) {
            var ns = svgPaint(stroke, seff, lightSurface);
            if (dist(stroke, ns) > 3) { p.st = fmt(ns); has = true; }
          }
          return has ? p : null;
        }

        var parent = el.parentElement, peff = parent ? getEff(parent) : BASE;
        var own = parseColor(cs.backgroundColor), eff = peff, nb = null;
        if (own && own.a > 0) {
          var themed = el.hasAttribute('data-odm-bg') || el.hasAttribute('data-odm-bb');
          var bar = own.a >= 0.8 && !themed ? barOf(el, own) : null;
          if (bar) {
            nb = bar.surface;
            if (dist(own, nb) > 2) { p.bb = fmt(nb); has = true; }
            if (bar.line) { p.bt = 'inset 0 -3px 0 ' + fmt(bar.line); has = true; }
          } else if (themed) { nb = own; }
          else {
            var oh = toHsl(own);
            nb = mapBgColor(own);
            if (own.a >= 0.5 && isTextControl(el, tag)) { nb = surfaceColor(0, 0, S.pal.elev + 0.04, 1); }
            else if (own.a >= 0.5 && oh[1] >= 0.2 && (oh[2] > 0.5 || oh[2] < 0.2) && isBadge(el, cs)) { nb = raisedTint(own); }
            else if (own.a >= 0.5 && oh[2] < 0.2 && (isIconBacking(el, tag) || isFixedChip(el, cs))) { nb = elevatedColor(oh[0]); }
            if (dist(own, nb) > 2) { p.bg = fmt(nb); has = true; }
          }
          eff = opaque(over(nb, peff));
        }
        var bi = cs.backgroundImage, photo = false;
        if (bi && bi !== 'none') {
          var hasG = bi.indexOf('gradient') >= 0, hasU = bi.indexOf('url(') >= 0;
          if (hasG) {
            var mg = mapTokens(bi, mapBgColor);
            if (mg !== bi) { p.gr = mg; has = true; }
          }
          if (hasU && !hasG && !(own && own.a >= 0.95)) { photo = true; }
        }
        if (photo) { eff = { r: peff.r, g: peff.g, b: peff.b, a: 1, photo: true }; }
        else if (peff.photo && !nb) { eff = peff; }
        S.eff.set(el, eff);

        if (!MEDIA[tag]) {
          var fg = parseColor(cs.color);
          if (fg) {
            if (eff.photo) {
              if (hasText(el)) { p.ps = '0px 1px 3px rgba(0, 0, 0, 0.65)'; has = true; }
            } else {
              var inherits = parent && !nb && W.getComputedStyle(parent).color === cs.color;
              if (!inherits) {
                var nfg = mapFgColor(fg, eff);
                if (dist(fg, nfg) > 3) { p.fg = fmt(nfg); has = true; }
              }
            }
          }
        }

        var sides = ['Top', 'Right', 'Bottom', 'Left'], bc = [], any = false, bchanged = false;
        for (var i = 0; i < 4; i++) {
          var s = sides[i], raw = cs['border' + s + 'Color'];
          var col = parseColor(raw), w = parseFloat(cs['border' + s + 'Width']), st = cs['border' + s + 'Style'];
          if (w > 0 && st !== 'none' && st !== 'hidden' && col && col.a > 0) {
            any = true;
            var nc = isTextControl(el, tag) ? fromHsl(0, 0, 0.42, 1) : mapBorderColor(col);
            if (dist(col, nc) > 2) { bchanged = true; }
            bc.push(fmt(nc));
          } else { bc.push(raw); }
        }
        if (any && bchanged) { p.bd = bc.join(' '); has = true; }

        var sh = cs.boxShadow;
        if (sh && sh !== 'none') {
          var ms = mapTokens(sh, soften);
          if (ms !== sh) { p.sh = ms; has = true; }
        }

        // monochrome dark icons are lifted to the secondary text colour; only single-colour dark images qualify
        if (tag === 'img') {
          if (!el.hasAttribute('data-odm-fx') && el.clientWidth > 0 && el.clientHeight > 0) {
            if (!el.complete || !el.naturalWidth) {
              el.addEventListener('load', function () { if (S.alive()) { enqueue(el); schedule(); } }, { once: true });
            } else {
              // larger images, such as a logo, must also show transparency so a dark photo is never inverted
              var small = el.clientWidth <= 48 && el.clientHeight <= 48;
              var iconSrc = (el.currentSrc || el.src) + (small ? '' : '#transparent'), mono = S.iconCache.get(iconSrc);
              if (mono === undefined) { mono = sampleMono(el, !small); S.iconCache.set(iconSrc, mono); }
              if (mono === true) { p.ic = 1; has = true; }
            }
          }
        } else if (bi && bi.indexOf('url(') >= 0 && bi.indexOf('gradient') < 0 && !MEDIA[tag] && !el.hasAttribute('data-odm-fx') &&
          el.clientWidth > 0 && el.clientWidth <= 48 && el.clientHeight <= 48 && !hasText(el)) {
          var iconUrl = bgUrl(bi);
          if (iconUrl && checkBgIcon(el, iconUrl)) { p.ic = 1; has = true; }
        }
        if (isIconish(el, tag)) {
          var pseudos = ['::before', '::after'];
          for (var q = 0; q < 2; q++) {
            var ps = W.getComputedStyle(el, pseudos[q]), ct = ps.content;
            if (!ct || ct === 'none' || ct === 'normal' || ct === '""' || ct === "''") { continue; }
            var pcol = parseColor(ps.color);
            if (pcol && pcol.a > 0 && isMonoDark(pcol)) { p.pc = fmt(iconColor(pcol)); has = true; break; }
          }
        }
        return has ? p : null;
      }

      function clearAttrs(el) {
        for (var i = 0; i < ATTRS.length; i++) { el.removeAttribute('data-odm-' + ATTRS[i]); }
      }

      // final guarantee: every rendered text and background pair passes 4.5:1 (3:1 for large text), whatever the
      // palette or the page's own rules produced; only lightness changes, so the hue is kept
      function validateChunk(list) {
        var memo = new Map(), fixes = [], surfaces = new Map(), i;
        // the element that paints the background under el, as long as it can be restyled
        function surfaceSource(el) {
          for (var n = el; n && n.nodeType === 1; n = n.parentElement) {
            if (n.hasAttribute('data-odm-k')) { return null; }
            var c = parseColor(W.getComputedStyle(n).backgroundColor);
            if (c && c.a >= 0.5) { return { el: n, color: opaque(c) }; }
          }
          return null;
        }
        function darkerSurface(c, fg, min) {
          var h = toHsl(c), l = h[2], t = c;
          for (var k = 0; k < 20; k++) {
            l = Math.max(l - 0.03, 0.06);
            t = fromHsl(h[0], h[1], l, 1);
            if (ratio(fg, t) >= min) { break; }
          }
          return t;
        }
        function rendered(el) {
          if (!el || el.nodeType !== 1) { return BASE; }
          var m = memo.get(el);
          if (m) { return m; }
          var parent = rendered(el.parentElement);
          var c = parseColor(W.getComputedStyle(el).backgroundColor);
          m = c && c.a > 0 ? opaque(over(c, parent)) : parent;
          memo.set(el, m);
          return m;
        }
        for (i = 0; i < list.length; i++) {
          var el = list[i], tag = el.localName;
          if (!el.isConnected || SKIP[tag] || MEDIA[tag] || el instanceof SVGElement || el.hasAttribute('data-odm-k') || !hasText(el)) { continue; }
          var known = S.eff.get(el);
          if (known && known.photo) { continue; }
          var cs = W.getComputedStyle(el), fg = parseColor(cs.color);
          if (!fg || fg.a === 0) { continue; }
          var bg = rendered(el);
          var size = parseFloat(cs.fontSize) || 16, weight = parseInt(cs.fontWeight, 10) || 400;
          var min = size >= 24 || (size >= 18.66 && weight >= 700) ? 3 : 4.5;
          var fixed = null;
          if (ratio(over(fg, bg), bg) < min) {
            // light text on a surface that suits light text stays light: the surface darkens instead
            var source = toHsl(fg)[2] >= 0.6 ? surfaceSource(el) : null;
            if (source && ratio(WHITE, S.origBg.get(source.el) || source.color) >= ratio(BLACK, S.origBg.get(source.el) || source.color)) {
              var darker = darkerSurface(source.color, opaque(fg), min), have = surfaces.get(source.el);
              if (!have || toHsl(darker)[2] < toHsl(have)[2]) { surfaces.set(source.el, darker); }
              continue;
            }
            fixed = ensureContrast(opaque(fg), bg, min);
          }
          else if (lum(bg) < 0.1) {
            // labels and links on a dark surface stay at or above the secondary text lightness
            var fh = toHsl(fg), floorL = Math.max(S.pal.textL - 0.2, 0.7);
            if (fh[2] < floorL) { fixed = ensureContrast(fromHsl(fh[0], fh[1], floorL, 1), bg, min); }
          }
          if (fixed) { fixes.push([el, fmt(fixed)]); }
        }
        for (i = 0; i < fixes.length; i++) {
          var id = String(tableId('fv', fixes[i][1]));
          if (id !== '0') { fixes[i][0].setAttribute('data-odm-fv', id); }
        }
        surfaces.forEach(function (color, node) {
          var sid = String(tableId('bb', fmt(color)));
          if (sid !== '0') { node.setAttribute('data-odm-bb', sid); }
        });
      }

      function runChunk(list) {
        var i, el, plans = [];
        for (i = 0; i < list.length; i++) {
          el = list[i];
          S.inQ.delete(el);
          if (S.dirty.has(el)) { S.dirty.delete(el); S.eff.delete(el); clearAttrs(el); }
        }
        S.pendingKeep = [];
        for (i = 0; i < list.length; i++) {
          try { plans.push(planFor(list[i])); } catch (e) { plans.push(null); }
        }
        for (i = 0; i < list.length; i++) {
          var p = plans[i];
          if (!p) { continue; }
          for (var k in p) {
            if (k === 'ic') { list[i].setAttribute('data-odm-ic', '1'); continue; }
            var id = String(tableId(k, p[k])), name = 'data-odm-' + k;
            if (id === '0') { list[i].removeAttribute(name); }
            else if (list[i].getAttribute(name) !== id) { list[i].setAttribute(name, id); }
          }
        }
        if (S.pendingKeep.length) {
          var keeps = S.pendingKeep;
          S.pendingKeep = [];
          keepNodes(keeps, '');
        }
        try { validateChunk(list); } catch (e) { /* element went away */ }
      }

      function enqueue(el) {
        if (!el || el.nodeType !== 1 || isOurs(el) || S.inQ.has(el)) { return; }
        S.inQ.add(el);
        S.queue.push(el);
      }

      function enqueueTree(root, cap) {
        enqueue(root);
        var all = root.getElementsByTagName('*'), n = Math.min(all.length, cap);
        for (var i = 0; i < n; i++) { enqueue(all[i]); }
      }

      function drain(limit) {
        var done = 0;
        while (S.queue.length && done < limit) {
          var chunk = S.queue.splice(0, 200);
          done += chunk.length;
          runChunk(chunk);
        }
      }

      function schedule() {
        if (S.sched || S.dead) { return; }
        S.sched = true;
        var fired = false, timer = 0;
        function go() {
          if (fired) { return; }
          fired = true;
          S.sched = false;
          W.clearTimeout(timer);
          pump();
        }
        W.requestAnimationFrame(go);
        timer = W.setTimeout(go, 120);
      }

      function pump() {
        if (!S.alive()) { return; }
        var t0 = W.performance.now();
        while (S.queue.length) {
          runChunk(S.queue.splice(0, 150));
          if (W.performance.now() - t0 > 12) { break; }
        }
        if (S.queue.length) { schedule(); return; }
        if (!S.initialDone) { finishInitial(); } else { applyFixups(); }
      }

      function finishInitial() {
        S.initialDone = true;
        if (S.prov && S.prov.parentNode) { S.prov.parentNode.removeChild(S.prov); }
        S.prov = null;
        applyFixups();
      }

      // mutations

      var COLOR_PROP = /color|background|border|fill|stroke|shadow|outline|^--/;

      function styleProps(text) {
        var map = {};
        (text || '').split(';').forEach(function (d) {
          var i = d.indexOf(':');
          if (i > 0) { map[d.slice(0, i).trim().toLowerCase()] = d.slice(i + 1).trim(); }
        });
        return map;
      }

      // only inline style edits that touch a colour property are worth a re-plan
      function styleRelevant(before, after) {
        if (before === after) { return false; }
        var a = styleProps(before), b = styleProps(after), k;
        for (k in a) { if (a[k] !== b[k] && COLOR_PROP.test(k)) { return true; } }
        for (k in b) { if (a[k] !== b[k] && COLOR_PROP.test(k)) { return true; } }
        return false;
      }

      // a class or style change on html or body can restyle anything; the queue replans it in time slices
      function invalidateAll() {
        var all = doc.getElementsByTagName('*'), n = Math.min(all.length, 60000);
        for (var i = 0; i < n; i++) { S.dirty.add(all[i]); enqueue(all[i]); }
      }

      function onMutations(records) {
        if (!S.alive()) { return; }
        var sheetsChanged = false;
        for (var i = 0; i < records.length; i++) {
          var r = records[i];
          if (r.target === S.el || (r.target.nodeType === 1 && isOurs(r.target))) { continue; }
          if (r.type === 'attributes') {
            var t = r.target, isStyle = r.attributeName === 'style', now = t.getAttribute(r.attributeName);
            if (isStyle ? !styleRelevant(r.oldValue, now) : r.oldValue === now) { continue; }
            if (t === doc.documentElement || t === doc.body) { invalidateAll(); continue; }
            S.dirty.add(t);
            enqueue(t);
            var all = t.getElementsByTagName('*'), n = Math.min(all.length, isStyle ? 60 : 500);
            for (var j = 0; j < n; j++) { S.dirty.add(all[j]); enqueue(all[j]); }
            continue;
          }
          for (var a = 0; a < r.addedNodes.length; a++) {
            var node = r.addedNodes[a];
            if (node.nodeType !== 1 || isOurs(node)) { continue; }
            var name = node.localName;
            if (name === 'style' || name === 'link') {
              sheetsChanged = true;
              if (name === 'link') { node.addEventListener('load', scheduleSheets); }
            } else { enqueueTree(node, 2000); }
          }
          for (var d = 0; d < r.removedNodes.length; d++) {
            var gone = r.removedNodes[d];
            if (gone.nodeType === 1 && (gone.localName === 'style' || gone.localName === 'link')) { sheetsChanged = true; }
          }
        }
        if (sheetsChanged) { scheduleSheets(); }
        if (S.queue.length) { schedule(); }
      }

      function scheduleSheets() {
        if (S.dead || S.sheetTimer) { return; }
        if (!S.alive()) { return; }
        S.sheetTimer = W.setTimeout(function () {
          S.sheetTimer = 0;
          if (!S.alive() || S.mode !== 'theme') { return; }
          if (processSheets()) { commit(); }
          if (doc.documentElement) { enqueueTree(doc.documentElement, 6000); }
          schedule();
        }, 100);
      }

      function startObserver() {
        S.obs = new W.MutationObserver(onMutations);
        S.obs.observe(doc.documentElement, { childList: true, subtree: true, attributes: true, attributeOldValue: true, attributeFilter: ['style', 'class'] });
      }

      // fixups

      function validSel(s) {
        if (typeof s !== 'string') { return false; }
        s = s.trim();
        if (!s || s.length > 200) { return false; }
        if (/[{};<@\\\n\r]/.test(s) || /url\(/i.test(s)) { return false; }
        var parts = s.split(',');
        for (var i = 0; i < parts.length; i++) {
          var t = parts[i].trim().toLowerCase();
          if (t === '' || t === 'html' || t === 'body' || t === ':root' || t === '*' || t === 'html body' || t === 'html > body') { return false; }
        }
        try { doc.querySelector(s); } catch (e) { return false; }
        return true;
      }

      var TREATMENTS = { keepOriginal: 1, invert: 1, dim: 1, lightBackdrop: 1, preserveBrandColor: 1 };

      function readOriginalTuple(el) {
        var cs = W.getComputedStyle(el);
        return {
          color: cs.color, bg: cs.backgroundColor, bi: cs.backgroundImage, sh: cs.boxShadow,
          bc: [cs.borderTopColor, cs.borderRightColor, cs.borderBottomColor, cs.borderLeftColor],
          fill: cs.fill, stroke: cs.stroke
        };
      }

      function keepDecls(t, mode, svg) {
        var bg = t.bg;
        if (mode === 'backdrop') { var c = parseColor(bg); if (!c || c.a === 0) { bg = '#eceff1'; } }
        var d = 'color:' + t.color + '!important;background-color:' + bg + '!important;border-color:' + t.bc.join(' ') +
          '!important;box-shadow:' + t.sh + '!important;background-image:' + t.bi + '!important;';
        if (svg) { d += 'fill:' + t.fill + '!important;stroke:' + t.stroke + '!important;'; }
        if (mode === 'keep' || mode === 'backdrop') { d += 'color-scheme:light!important;'; }
        if (mode === 'backdrop') { d += 'border-radius:6px!important;'; }
        return d;
      }

      function keepNodes(nodes, rootMode) {
        var tuples = withOriginal(function () { return nodes.map(readOriginalTuple); });
        for (var i = 0; i < nodes.length; i++) {
          var el = nodes[i], svg = el instanceof SVGElement && el.localName !== 'svg';
          var decls = keepDecls(tuples[i], i === 0 && rootMode ? rootMode : '', svg);
          var id = S.keepTable.get(decls);
          if (id === undefined) {
            id = S.keepTable.size + 1;
            S.keepTable.set(decls, id);
            emit(S.fxRules, '[data-odm-k="' + id + '"]:not(#o):not(#o){' + decls + '}');
          }
          el.setAttribute('data-odm-k', id);
        }
      }

      function keepSubtree(root, mode) {
        var nodes = [root];
        var all = root.getElementsByTagName('*'), n = Math.min(all.length, 400);
        for (var i = 0; i < n; i++) { nodes.push(all[i]); }
        root.setAttribute('data-odm-kr', mode);
        S.hasKeep = true;
        keepNodes(nodes, mode);
      }

      function applyTreatment(el, t) {
        if (t === 'invert') { el.setAttribute('data-odm-fx', 'invert'); }
        else if (t === 'dim') { el.setAttribute('data-odm-fx', 'dim'); }
        else if (t === 'keepOriginal') { keepSubtree(el, 'keep'); }
        else if (t === 'preserveBrandColor') { keepSubtree(el, 'brand'); }
        else if (t === 'lightBackdrop') { keepSubtree(el, 'backdrop'); }
      }

      function applyFixups() {
        if (!S.alive() || S.mode !== 'theme' || !S.fixups.length) { return; }
        for (var i = 0; i < S.fixups.length; i++) {
          var fx = S.fixups[i], nodes;
          try { nodes = doc.querySelectorAll(fx.selector); } catch (e) { continue; }
          var n = Math.min(nodes.length, 40);
          for (var j = 0; j < n; j++) {
            var el = nodes[j];
            if (el === doc.body || el === doc.documentElement || el.hasAttribute('data-odm-fxd')) { continue; }
            el.setAttribute('data-odm-fxd', '1');
            try { applyTreatment(el, fx.treatment); } catch (e) { /* element went away */ }
          }
        }
      }

      function clearFixupMarks() {
        var marked = doc.querySelectorAll('[data-odm-k],[data-odm-kr],[data-odm-fx],[data-odm-fxd]');
        for (var i = 0; i < marked.length; i++) {
          ['k', 'kr', 'fx', 'fxd'].forEach(function (a) { marked[i].removeAttribute('data-odm-' + a); });
        }
        S.fxRules = [];
        S.keepTable = new Map();
        S.hasKeep = false;
        S.eff = new WeakMap();
      }

      // a new palette restarts the pass: the old attributes and generated rules were built from the old one
      function retheme() {
        var marked = doc.querySelectorAll(ATTRS.map(function (a) { return '[data-odm-' + a + ']'; }).join(','));
        for (var i = 0; i < marked.length; i++) { clearAttrs(marked[i]); }
        S.tables = {};
        S.attrRules = [];
        S.eff = new WeakMap();
        S.sheetState = new WeakMap();
        S.fillOut = new Set();
        S.queue = [];
        S.inQ = new WeakSet();
        S.initialDone = false;
        clearFixupMarks();
        S.cssom = '';
        processSheets();
        commit();
        enqueueTree(doc.documentElement, 60000);
        drain(4000);
        if (S.queue.length) { schedule(); } else { finishInitial(); }
      }

      S.setPalette = function (p) {
        var key = JSON.stringify(p);
        if (key === S.palKey) { return; }
        S.palKey = key;
        PALETTE = p;
        S.pal = compilePalette(p);
        if (S.mode === 'theme' && S.el && S.alive()) { retheme(); }
      };

      S.setDim = function (flag) {
        if (S.dim === flag) { return; }
        S.dim = flag;
        if (S.mode === 'theme' && (S.el || S.adopted)) { commit(); }
      };

      S.setFixups = function (list) {
        var valid = (Array.isArray(list) ? list : []).filter(function (f) {
          return f && TREATMENTS[f.treatment] && validSel(f.selector);
        });
        var same = JSON.stringify(valid) === JSON.stringify(S.fixups);
        if (same) { return; }
        S.fixups = valid;
        if (S.mode === 'theme' && S.el) {
          clearFixupMarks();
          commit();
          if (S.initialDone) { applyFixups(); enqueueTree(doc.documentElement, 6000); schedule(); }
        }
      };

      // probe

      function nameOf(el) {
        return [el.id, el.getAttribute('class'), el.getAttribute('alt'), el.getAttribute('aria-label'), el.getAttribute('title'), el.getAttribute('src')]
          .filter(Boolean).join(' ').toLowerCase();
      }

      function validId(el) {
        var id = el.id;
        if (!id || !/^[A-Za-z][\w-]*$/.test(id)) { return false; }
        return doc.querySelectorAll('#' + id).length === 1;
      }

      function uniqueMatch(sel, el) {
        var found;
        try { found = doc.querySelectorAll(sel); } catch (e) { return false; }
        return found.length === 1 && found[0] === el;
      }

      // id or class selectors survive on other pages of the site; nth-of-type paths do not
      function anchoredSelector(el) {
        if (validId(el)) { return '#' + el.id; }
        var cls = (el.getAttribute('class') || '').split(/\s+/).filter(function (c) {
          return /^[A-Za-z_][\w-]{0,29}$/.test(c) && !/\d{3,}/.test(c);
        }).slice(0, 3);
        if (!cls.length) { return null; }
        var sel = el.localName + '.' + cls.join('.');
        return sel.length <= MAX_SEL && uniqueMatch(sel, el) ? sel : null;
      }

      function cssPath(el) {
        var anchored = anchoredSelector(el);
        if (anchored) { return anchored; }
        var parts = [], cur = el;
        while (cur && cur.nodeType === 1 && cur !== doc.documentElement) {
          if (validId(cur)) { parts.unshift('#' + cur.id); break; }
          var tag = cur.localName, seg = tag, p = cur.parentElement;
          if (p) {
            var idx = 0, same = 0;
            for (var k = p.firstElementChild; k; k = k.nextElementSibling) {
              if (k.localName === tag) { same++; if (k === cur) { idx = same; } }
            }
            if (same > 1) { seg += ':nth-of-type(' + idx + ')'; }
          }
          parts.unshift(seg);
          if (cur === doc.body) { break; }
          cur = p;
        }
        while (parts.length > 1 && parts.join(' > ').length > MAX_SEL) { parts.shift(); }
        var sel = parts.join(' > ');
        if (!sel || sel.length > MAX_SEL) { return null; }
        var found;
        try { found = doc.querySelectorAll(sel); } catch (e) { return null; }
        return found.length === 1 && found[0] === el ? sel : null;
      }

      function effColor(el, original) {
        var chain = [];
        for (var n = el; n && n.nodeType === 1; n = n.parentElement) {
          var c = parseColor(W.getComputedStyle(n).backgroundColor);
          if (c && c.a > 0) { chain.push(c); if (c.a >= 0.95) { break; } }
        }
        var acc = original ? { r: 255, g: 255, b: 255, a: 1 } : BASE;
        for (var i = chain.length - 1; i >= 0; i--) { acc = over(chain[i], acc); }
        return acc;
      }

      var DIAGRAM_RE = /diagram|chart|graph|figure|infographic|schematic|plot|illustration|screenshot/;

      function isBrandy(el, r) {
        if (r.width * r.height < 1200) { return false; }
        var c = parseColor(W.getComputedStyle(el).backgroundColor);
        if (!c || c.a < 0.8) { return false; }
        var h = toHsl(c);
        if (h[1] < 0.35 || h[2] < 0.2 || h[2] > 0.6) { return false; }
        var t = el.localName;
        return t === 'button' || t === 'a' || t === 'header' || t === 'nav' || el.getAttribute('role') === 'button' ||
          /btn|button|cta|brand|primary|navbar|banner|header/.test(nameOf(el));
      }

      function isLowContrast(el) {
        if (!hasText(el)) { return false; }
        var fg = parseColor(W.getComputedStyle(el).color);
        if (!fg || fg.a === 0) { return false; }
        var bg = effColor(el, false);
        return ratio(over(fg, bg), bg) < 4.5;
      }

      // the colour an svg is drawn with: its first painted shape, else its own fill
      function svgFill(svg) {
        var shapes = svg.querySelectorAll('path,circle,rect,polygon,ellipse,use'), n = Math.min(shapes.length, 12);
        for (var i = 0; i < n; i++) {
          var c = parseColor(W.getComputedStyle(shapes[i]).fill);
          if (c && c.a > 0.5) { return c; }
        }
        return parseColor(W.getComputedStyle(svg).fill);
      }

      function textLength(el) {
        var n = 0;
        for (var c = el.firstChild; c; c = c.nextSibling) { if (c.nodeType === 3) { n += c.nodeValue.trim().length; } }
        return n;
      }

      // the page's own colours by role and weight, measured before theming (area for surfaces, text length for
      // text, edge length for borders); near-identical colours are merged
      S.palette = function () {
        var out = { mode: S.mode, host: W.location.hostname, entries: [] };
        if (!S.alive() || S.mode !== 'theme' || !doc.body) { return JSON.stringify(out); }
        var buckets = [], vw = W.innerWidth || 1024;
        function byWeight(a, b) { return b.w - a.w; }
        function add(role, use, c, weight, el) {
          if (!c || c.a < 0.3 || !(weight > 0)) { return; }
          var b = null;
          for (var i = 0; i < buckets.length; i++) {
            var x = buckets[i];
            if (x.role !== role || x.use !== use) { continue; }
            var d = (x.r - c.r) * (x.r - c.r) + (x.g - c.g) * (x.g - c.g) + (x.b - c.b) * (x.b - c.b);
            if (d <= 18 * 18) { b = x; break; }
          }
          if (!b) {
            if (buckets.length > 400) { buckets.sort(byWeight); buckets.length = 300; }
            b = { role: role, use: use, r: c.r, g: c.g, b: c.b, w: 0, els: [] };
            buckets.push(b);
          }
          var total = b.w + weight;
          b.r = (b.r * b.w + c.r * weight) / total;
          b.g = (b.g * b.w + c.g * weight) / total;
          b.b = (b.b * b.w + c.b * weight) / total;
          b.w = total;
          b.els.push([el, weight]);
          if (b.els.length > 6) { b.els.sort(function (p, q) { return q[1] - p[1]; }); b.els.length = 3; }
        }
        var list = [doc.documentElement, doc.body], all = doc.body.getElementsByTagName('*'), n = Math.min(all.length, 4000);
        for (var i = 0; i < n; i++) { list.push(all[i]); }
        withOriginal(function () {
          for (var k = 0; k < list.length; k++) {
            var el = list[k], tag = el.localName;
            if (SKIP[tag] || el.ownerSVGElement) { continue; }
            var cs = W.getComputedStyle(el);
            if (cs.display === 'none' || cs.visibility === 'hidden') { continue; }
            var r = el.getBoundingClientRect();
            if (r.width < 1 || r.height < 1) { continue; }
            var area = Math.min(r.width, 3000) * Math.min(r.height, 4000), wide = r.width >= Math.min(600, vw * 0.6);
            var bg = parseColor(cs.backgroundColor);
            if (bg && bg.a >= 0.5) {
              var h = toHsl(bg);
              if (h[1] < 0.35 || h[2] < 0.2 || h[2] > 0.85) { add('background', '', bg, area, el); }
              else {
                var control = /^(button|a|input|select|summary)$/.test(tag) || el.getAttribute('role') === 'button' || /btn|button|cta/.test(nameOf(el));
                if (!control && wide && r.height >= 24 && r.height <= 320) { add('accent', 'bar', bg, area, el); }
                else if (!control && wide && r.height > 320) { add('background', '', bg, area, el); }
                else { add('accent', 'control', bg, area, el); }
              }
            }
            var len = textLength(el);
            if (len > 0) {
              var fg = parseColor(cs.color);
              if (fg && fg.a >= 0.3) {
                var fh = toHsl(fg), weight = Math.min(len, 400) * (parseFloat(cs.fontSize) || 16) / 16;
                if (fh[1] >= 0.35 && fh[2] >= 0.15 && fh[2] <= 0.85) { add('accent', 'link', fg, weight, el); }
                else { add('text', '', fg, weight, el); }
              }
            }
            var sides = ['Top', 'Right', 'Bottom', 'Left'];
            for (var s = 0; s < 4; s++) {
              var bw = parseFloat(cs['border' + sides[s] + 'Width']), bs = cs['border' + sides[s] + 'Style'];
              if (bw > 0 && bs !== 'none' && bs !== 'hidden') {
                add('border', '', parseColor(cs['border' + sides[s] + 'Color']), (r.width + r.height) * bw, el);
                break;
              }
            }
            if (tag === 'svg' && r.width <= 240 && r.height <= 240) {
              var fill = svgFill(el);
              if (fill) {
                var sh = toHsl(fill);
                if (fill.a >= 0.5 && sh[1] >= 0.35 && sh[2] >= 0.15 && sh[2] <= 0.85) { add('accent', 'icon', fill, area * 0.3, el); }
              }
            }
          }
        });
        var limits = { background: 8, text: 6, border: 4, accent: 6 }, totals = {}, picked = [];
        buckets.forEach(function (b) { totals[b.role] = (totals[b.role] || 0) + b.w; });
        ['background', 'text', 'border', 'accent'].forEach(function (role) {
          buckets.filter(function (b) { return b.role === role; }).sort(byWeight).slice(0, limits[role]).forEach(function (b) {
            b.share = b.w / (totals[role] || 1);
            if (role === 'accent' || b.share >= 0.01) { picked.push(b); }
          });
        });
        picked.forEach(function (b, idx) {
          var sels = [];
          b.els.sort(function (p, q) { return q[1] - p[1]; }).slice(0, 2).forEach(function (x) {
            var sel = cssPath(x[0]);
            if (sel && sel.length <= 80) { sels.push(sel); }
          });
          out.entries.push({ i: idx, role: b.role, use: b.use, hex: hex(b), share: Math.round(b.share * 100) / 100, sel: sels });
        });
        return JSON.stringify(out);
      };

      S.probe = function () {
        var out = { mode: S.mode, items: [] };
        if (!S.alive() || S.mode !== 'theme' || !doc.body) { return JSON.stringify(out); }
        drain(Infinity);
        var caps = { logo: 12, brand: 10, diagram: 10, contrast: 8 };
        var counts = { logo: 0, brand: 0, diagram: 0, contrast: 0 };
        var picked = [], all = doc.body.getElementsByTagName('*'), limit = Math.min(all.length, 5000);
        for (var i = 0; i < limit && picked.length < 40; i++) {
          var el = all[i], tag = el.localName;
          if (SKIP[tag] || el.ownerSVGElement) { continue; }
          var r = el.getBoundingClientRect();
          if (r.width < 12 || r.height < 12) { continue; }
          var name = nameOf(el), role = el.getAttribute('role') || '', why = null;
          var graphic = tag === 'img' || tag === 'svg' || tag === 'picture' || tag === 'canvas' || tag === 'object' || role === 'img';
          if (graphic) {
            var src = el.getAttribute('src') || '';
            if (counts.logo < caps.logo && (/logo|wordmark/.test(name) || (/brand/.test(name) && el.closest('header,nav,[role=banner]')))) { why = 'logo'; }
            else if (counts.diagram < caps.diagram && r.width >= 120 && r.height >= 80 &&
              (DIAGRAM_RE.test(name) || (tag === 'svg' && r.width >= 160) ||
               (tag === 'img' && /\.(svg|png|gif)(\?|#|$)/.test(src) && r.width >= 160 && r.height >= 100 && !/avatar|photo|hero|banner|thumb|profile/.test(name)))) { why = 'diagram'; }
          } else if (counts.brand < caps.brand && isBrandy(el, r)) { why = 'brand'; }
          else if (counts.contrast < caps.contrast && isLowContrast(el)) { why = 'contrast'; }
          if (!why) { continue; }
          counts[why]++;
          picked.push({ el: el, why: why, role: role, w: Math.round(r.width), h: Math.round(r.height) });
        }
        var chosen = [], seen = {};
        picked.forEach(function (c) {
          var sel = cssPath(c.el);
          if (!sel || seen[sel]) { return; }
          seen[sel] = true;
          c.sel = sel;
          chosen.push(c);
        });
        chosen.forEach(function (c) {
          c.bgTo = hex(effColor(c.el, false));
          c.fgTo = hex(parseColor(W.getComputedStyle(c.el).color));
          c.fillTo = c.el.localName === 'svg' ? hex(svgFill(c.el)) : '';
        });
        withOriginal(function () {
          chosen.forEach(function (c) {
            c.bgFrom = hex(effColor(c.el, true));
            c.fgFrom = hex(parseColor(W.getComputedStyle(c.el).color));
          });
        });
        chosen.forEach(function (c, n) {
          out.items.push({
            i: n, sel: c.sel, tag: c.el.localName, role: c.role, why: c.why,
            bgFrom: c.bgFrom, bgTo: c.bgTo, fgFrom: c.fgFrom, fgTo: c.fgTo, fillTo: c.fillTo, w: c.w, h: c.h
          });
        });
        return JSON.stringify(out);
      };

      // lifecycle

      function pageBg() {
        var els = [doc.body, doc.documentElement];
        for (var i = 0; i < els.length; i++) {
          if (!els[i]) { continue; }
          var c = parseColor(W.getComputedStyle(els[i]).backgroundColor);
          if (c && c.a >= 0.5) { return over(c, { r: 255, g: 255, b: 255, a: 1 }); }
        }
        return null;
      }

      // true when the page already has a dark theme of its own
      function pageIsDark() {
        var seen = withOriginal(function () {
          return {
            bg: pageBg(),
            fg: parseColor(W.getComputedStyle(doc.body || doc.documentElement).color),
            scheme: W.getComputedStyle(doc.documentElement).colorScheme || ''
          };
        });
        var bg = seen.bg, fg = seen.fg;
        // no painted background means the canvas: white unless the page itself declares a dark scheme
        var bgDark = bg ? lum(bg) < 0.15 : /\bdark\b/.test(seen.scheme);
        if (!bgDark) { return false; }
        var textLight = !!fg && lum(fg) > 0.4;
        var meta = doc.querySelector('meta[name="color-scheme"]');
        var metaDark = !!meta && /\bdark\b/i.test(meta.getAttribute('content') || '');
        return metaDark || textLight || hasDarkRules();
      }

      function startTheme() {
        S.mode = 'theme';
        doc.documentElement.setAttribute('data-orbit-dm', 'dark');
        createStyle();
        processSheets();
        commit();
        enqueueTree(doc.documentElement, 60000);
        drain(4000);
        startObserver();
        if (S.queue.length) { schedule(); } else { finishInitial(); }
      }

      function leaveAlone() {
        S.mode = 'native';
        doc.documentElement.setAttribute('data-orbit-dm', 'native');
        if (S.prov && S.prov.parentNode) { S.prov.parentNode.removeChild(S.prov); }
        S.prov = null;
      }

      function onReady() {
        if (!S.alive() || S.mode !== 'pending') { return; }
        if (pageIsDark()) { leaveAlone(); } else { startTheme(); }
      }

      function onLoad() {
        if (!S.alive()) { return; }
        if (S.mode === 'native') { if (!pageIsDark()) { startTheme(); } }
        else if (S.mode === 'theme') { scheduleSheets(); }
      }

      S.teardown = S.retire;

      // leftovers of an earlier instance, which may have lived in another javascript global
      function cleanLeftovers(root) {
        ['orbit-dark-mode', 'orbit-dark-mode-provisional'].forEach(function (id) {
          var old = doc.getElementById(id);
          if (old && old.parentNode) { old.parentNode.removeChild(old); }
        });
        var adopted = doc.adoptedStyleSheets || [];
        if (adopted.some(isMarkedSheet)) {
          doc.adoptedStyleSheets = adopted.filter(function (s) { return !isMarkedSheet(s); });
        }
        var sel = ATTRS_ALL.map(function (a) { return '[data-odm-' + a + ']'; }).join(',');
        var marked = doc.querySelectorAll(sel);
        for (var i = 0; i < marked.length; i++) {
          for (var j = 0; j < ATTRS_ALL.length; j++) { marked[i].removeAttribute('data-odm-' + ATTRS_ALL[j]); }
        }
      }

      function begin() {
        var root = doc.documentElement;
        var saved = root.getAttribute(SCHEME_ATTR), cut = saved === null ? -1 : saved.indexOf('|');
        if (cut >= 0) {
          S.prevScheme = saved.slice(0, cut);
          S.prevSchemePrio = saved.slice(cut + 1);
        } else {
          S.prevScheme = root.style.getPropertyValue('color-scheme');
          S.prevSchemePrio = root.style.getPropertyPriority('color-scheme');
        }
        cleanLeftovers(root);
        root.setAttribute(SCHEME_ATTR, S.prevScheme + '|' + S.prevSchemePrio);
        root.setAttribute(EPOCH_ATTR, S.epoch);
        S.epochWritten = true;
        root.style.setProperty('color-scheme', 'dark');
        root.setAttribute('data-orbit-dm', 'pending');
        S.prov = doc.createElement('style');
        S.prov.id = 'orbit-dark-mode-provisional';
        S.prov.textContent = 'html,body{background-color:#181a1b!important}';
        root.appendChild(S.prov);
        S.fixups = [];
        S.setFixups(FIXUPS);
        W.addEventListener('load', onLoad);
        if (doc.readyState === 'loading') { doc.addEventListener('DOMContentLoaded', onReady); } else { onReady(); }
      }

      S.fixups = [];
      if (doc.documentElement) { begin(); }
      else {
        S.bootObs = new W.MutationObserver(function () {
          if (doc.documentElement && !S.dead) { S.bootObs.disconnect(); S.bootObs = null; begin(); }
        });
        S.bootObs.observe(doc, { childList: true });
      }
      return 'installed';
    })();
    """#
}
