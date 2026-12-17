extension OrbitInspectAgent {
    // swiftlint:disable:next line_length
    static let lighthouseLayoutSource = ##"""

      // layout probe: reads only. thresholds live in orbitinspectlighthouselayoutlogic.swift.
      // each audit keeps a capped worst-first list plus the count of everything examined. the row filters
      // mirror those swift thresholds, so the cap never keeps what swift would discard.
      var lhl_range = null;
      var lhl_SVGNS = "http://www.w3.org/2000/svg";
      var lhl_SKIP = { SCRIPT: 1, STYLE: 1, NOSCRIPT: 1, TEMPLATE: 1, HEAD: 1, META: 1, LINK: 1, TITLE: 1, BASE: 1,
        BR: 1, WBR: 1, AREA: 1, MAP: 1, COL: 1, COLGROUP: 1, DATALIST: 1, OPTION: 1, OPTGROUP: 1, SOURCE: 1, TRACK: 1, PARAM: 1 };
      var lhl_NOTEXT = { TEXTAREA: 1, SELECT: 1, INPUT: 1, OPTION: 1 };
      var lhl_SLIDER = /(slick|Slick|swiper|Swiper|carousel|Carousel|slider|Slider|splide|Splide|glide|Glide|flickity|Flickity|marquee|Marquee|Ticker|(^|[\s_-])(owl|Owl|ticker))/;
      var lhl_BLOCKISH = { block: 1, flex: 1, grid: 1, "list-item": 1, "flow-root": 1, table: 1 };

      function lhl_round(n) { return Math.round(n * 10) / 10; }

      function lhl_px(value) {
        var n = parseFloat(value);
        return isFinite(n) ? n : 0;
      }

      function lhl_classOf(el) {
        var c = el.className;
        if (typeof c !== "string") { c = el.getAttribute ? (el.getAttribute("class") || "") : ""; }
        return c;
      }

      function lhl_wire(rc, extra) {
        var o = extra || {};
        o.sel = lh_cssSelector(rc.el);
        o.id = idOf(rc.el);
        o.snip = lh_snippet(rc.el);
        return o;
      }

      // worst first, capped; `m` counts the rows that matched before the cap
      function lhl_pack(count, rows) {
        rows.sort(function (a, b) { return b.key - a.key; });
        return {
          n: count,
          m: rows.length,
          r: rows.slice(0, 40).map(function (row) {
            var o = row.o || {};
            if (row.other) { o.osel = lh_cssSelector(row.other.el); o.oid = idOf(row.other.el); }
            return lhl_wire(row.rc, o);
          })
        };
      }

      // the element's own text nodes: line rectangles, distinct line count and their union
      function lhl_textOf(el, fs) {
        var kids = el.childNodes, chars = 0, rects = [], tops = [], seen = 0;
        var ul = Infinity, ut = Infinity, ur = -Infinity, ub = -Infinity;
        var tol = Math.max(2, fs * 0.35);
        for (var i = 0; i < kids.length && i < 60; i++) {
          var node = kids[i];
          if (node.nodeType !== 3) { continue; }
          var value = node.nodeValue || "";
          if (!/\S/.test(value)) { continue; }
          lhl_range.selectNodeContents(node);
          var list = lhl_range.getClientRects();
          var used = false;
          for (var j = 0; j < list.length && seen < 400; j++) {
            var q = list[j];
            if (q.width < 0.5 || q.height < 0.5) { continue; }
            seen++;
            used = true;
            if (rects.length < 12) { rects.push([q.left, q.top, q.right, q.bottom]); }
            if (q.left < ul) { ul = q.left; }
            if (q.top < ut) { ut = q.top; }
            if (q.right > ur) { ur = q.right; }
            if (q.bottom > ub) { ub = q.bottom; }
            var found = false;
            for (var k = 0; k < tops.length; k++) {
              if (Math.abs(tops[k] - q.top) <= tol) { found = true; break; }
            }
            if (!found) { tops.push(q.top); }
          }
          if (used) { chars += value.replace(/\s+/g, " ").trim().length; }
        }
        if (!rects.length) { return null; }
        return { chars: chars, lines: tops.length, tops: tops, rects: rects, l: ul, t: ut, r: ur, b: ub };
      }

      function lhl_make(el, par, c) {
        var st = getComputedStyle(el);
        var rc = {
          el: el, par: par, tag: el.tagName, st: st, disp: st.display, pos: st.position,
          vis: false, kids: [], text: null, x: 0, y: 0, r: 0, b: 0, w: 0, h: 0, fs: lhl_px(st.fontSize),
          op: 1, ah: false, fx: false, tf: false, cp: false, scr: false, scrolls: false, layer: false,
          box: false, ownBg: false, rbg: par ? par.rbg : "", bw: 0
        };
        rc.ah = !!(par && par.ah) || el.getAttribute("aria-hidden") === "true";
        rc.fx = !!(par && par.fx) || rc.pos === "fixed" || rc.pos === "sticky";
        rc.tf = !!(par && par.tf) || (!!st.transform && st.transform !== "none");
        rc.cp = !!(par && par.cp) || (!!st.clipPath && st.clipPath !== "none");
        var opacity = parseFloat(st.opacity);
        rc.op = (par ? par.op : 1) * (isFinite(opacity) ? opacity : 1);
        rc.layer = !!(par && par.layer);
        rc.scr = !!(par && par.scr);
        if (rc.disp === "none") { return rc; }

        var rect = el.getBoundingClientRect();
        rc.x = rect.left; rc.y = rect.top; rc.r = rect.right; rc.b = rect.bottom; rc.w = rect.width; rc.h = rect.height;
        var bg = lh_parseRGBA(st.backgroundColor);
        var alpha = bg ? bg[3] : 0;
        if (alpha >= 0.05) {
          rc.ownBg = alpha >= 0.3 && (!par || st.backgroundColor !== par.rbg);
          rc.rbg = st.backgroundColor;
        }
        if ((rc.pos === "absolute" || rc.pos === "fixed") && alpha >= 0.9) { rc.layer = true; }
        var sides = [st.borderTopWidth, st.borderRightWidth, st.borderBottomWidth, st.borderLeftWidth].map(lhl_px);
        rc.bw = Math.max.apply(null, sides);
        var borderedSides = sides.filter(function (w) { return w >= 1; }).length;
        rc.box = rc.ownBg || borderedSides >= 3 || (!!st.boxShadow && st.boxShadow !== "none");

        var off = rect.right + c.sx <= 0 || rect.bottom + c.sy <= 0 || rect.left + c.sx >= c.docW;
        var shown = true;
        try { if (el.checkVisibility) { shown = el.checkVisibility(); } } catch (e) {}
        rc.vis = shown && st.visibility === "visible" && rc.op >= 0.05 && !rc.ah && !off && rc.w > 2 && rc.h > 2;
        if (!rc.vis) { return rc; }

        var ox = st.overflowX;
        if (ox !== "visible" && rc.tag !== "BODY" && rc.tag !== "HTML") {
          var wide = el.scrollWidth > el.clientWidth + 1;
          if (wide && (ox === "auto" || ox === "scroll" || rc.w < c.cw * 0.9)) { rc.scrolls = true; rc.scr = true; }
        }
        if (!lhl_NOTEXT[rc.tag] && el.firstChild) { rc.text = lhl_textOf(el, rc.fs); }
        if (par && rc.pos !== "absolute" && rc.pos !== "fixed" && rc.disp !== "contents" && st.cssFloat === "none") {
          par.kids.push(rc);
        }
        return rc;
      }

      function lhl_collect(c) {
        var doc = document.documentElement, body = document.body;
        var recs = [], map = new Map();
        var root = lhl_make(doc, null, c);
        recs.push(root);
        map.set(doc, root);
        var bodyRec = null;
        if (body) {
          bodyRec = lhl_make(body, root, c);
          recs.push(bodyRec);
          map.set(body, bodyRec);
        }
        var all = body ? body.getElementsByTagName("*") : [];
        var limit = Math.min(all.length, 4000);
        for (var i = 0; i < limit; i++) {
          if ((i & 31) === 0 && performance.now() > c.deadline) { c.truncated = true; break; }
          var el = all[i];
          if (lhl_SKIP[el.tagName]) { continue; }
          if (el.namespaceURI === lhl_SVGNS && el.parentElement && el.parentElement.namespaceURI === lhl_SVGNS) { continue; }
          if (isOurs(el)) { continue; }
          var par = map.get(el.parentElement) || bodyRec || root;
          var rc = lhl_make(el, par, c);
          recs.push(rc);
          map.set(el, rc);
        }
        if (all.length > limit) { c.truncated = true; }
        return { recs: recs, map: map };
      }

      // 1. text padding
      function lhl_auditPadding(vis) {
        var count = 0, rows = [];
        vis.forEach(function (rc) {
          var t = rc.text;
          if (!t || !rc.box || rc.disp === "inline" || t.chars < 2 || rc.fs <= 0) { return; }
          if (rc.tag === "HTML" || rc.tag === "BODY" || rc.tag === "PRE" || rc.tag === "PROGRESS" || rc.tag === "METER") { return; }
          if (rc.tag === "CODE" && rc.par && rc.par.tag === "PRE") { return; }
          if ((rc.tag === "TD" || rc.tag === "TH") && !rc.ownBg) { return; }
          count++;
          var fs = lhl_round(rc.fs);
          var l = lhl_round(t.l - rc.x), r = lhl_round(rc.r - t.r), tp = lhl_round(t.t - rc.y), bt = lhl_round(rc.b - t.b);
          var needH = Math.max(4, fs * 0.35), needV = Math.max(1, fs * 0.1);
          var shortBy = Math.max(needH - Math.min(l, r), needV - Math.min(tp, bt));
          if (shortBy > 0.25) {
            rows.push({ rc: rc, key: shortBy, o: { fs: fs, l: l, r: r, t: tp, b: bt, w: lhl_round(rc.w), h: lhl_round(rc.h) } });
          }
        });
        return lhl_pack(count, rows);
      }

      // 2. edge gutters
      function lhl_auditEdges(texts, c) {
        var count = 0, rows = [];
        texts.forEach(function (rc) {
          var t = rc.text;
          if (rc.scr || rc.fx || rc.w > c.cw + 1 || rc.x < -1) { return; }
          count++;
          var left = lhl_round(t.l), right = lhl_round(c.cw - t.r);
          if (left >= 0 && left < 12) { rows.push({ rc: rc, key: 12 - left, o: { side: "left", gap: left } }); }
          if (right >= 0 && right < 12) { rows.push({ rc: rc, key: 12 - right, o: { side: "right", gap: right } }); }
        });
        return lhl_pack(count, rows);
      }

      // 3. spacing scale: usage counts per (property, value); zero and fluid values over 64 px are left out
      function lhl_maybeOff(v) {
        var a = Math.abs(v);
        if (a < 1.25) { return false; }
        var step = a < 12 ? 2 : 4;
        return Math.abs(a - Math.round(a / step) * step) > 0.25;
      }

      function lhl_auditSpacing(vis) {
        var usage = {}, keys = [], total = 0;
        function add(prop, value, rc) {
          var v = lhl_round(value);
          if (!isFinite(v) || Math.abs(v) < 0.5 || Math.abs(v) > 64) { return; }
          var key = prop + "|" + v;
          var u = usage[key];
          if (!u) { u = usage[key] = { p: prop, v: v, n: 0, rc: rc }; keys.push(key); }
          u.n++;
          total++;
        }
        vis.forEach(function (rc) {
          if (rc.disp === "inline" || rc.tag === "HTML" || rc.tag === "BODY" || lhl_NOTEXT[rc.tag] || rc.tag === "PROGRESS" || rc.tag === "METER") { return; }
          var st = rc.st;
          add("padding", lhl_px(st.paddingTop), rc);
          add("padding", lhl_px(st.paddingRight), rc);
          add("padding", lhl_px(st.paddingBottom), rc);
          add("padding", lhl_px(st.paddingLeft), rc);
          add("margin", lhl_px(st.marginTop), rc);
          add("margin", lhl_px(st.marginBottom), rc);
          var ml = lhl_px(st.marginLeft), mr = lhl_px(st.marginRight);
          if (Math.abs(ml - mr) > 1) { add("margin", ml, rc); add("margin", mr, rc); }
          if (rc.disp.indexOf("flex") >= 0 || rc.disp.indexOf("grid") >= 0) {
            var rg = st.rowGap, cg = st.columnGap;
            if (rg !== "normal") { add("gap", lhl_px(rg), rc); }
            if (cg !== "normal" && cg !== rg) { add("gap", lhl_px(cg), rc); }
          }
        });
        keys.sort(function (a, b) { return usage[b].n - usage[a].n; });
        var wired = 0, out = [];
        keys.slice(0, 300).forEach(function (key) {
          var u = usage[key];
          var o = { p: u.p, v: u.v, n: u.n };
          if (lhl_maybeOff(u.v) && wired < 40) { wired++; lhl_wire(u.rc, o); }
          out.push(o);
        });
        return { n: total, r: out };
      }

      // 4. sibling rhythm
      function lhl_sig(rc) {
        if (!rc.sig) { rc.sig = rc.tag.toLowerCase() + "." + lhl_classOf(rc.el).trim().replace(/\s+/g, "."); }
        return rc.sig;
      }

      function lhl_runGaps(m) {
        var lines = [], cur = [m[0]], bottom = m[0].b, k;
        for (k = 1; k < m.length; k++) {
          if (m[k].y >= bottom - 1) { lines.push(cur); cur = [m[k]]; bottom = m[k].b; }
          else { cur.push(m[k]); bottom = Math.max(bottom, m[k].b); }
        }
        lines.push(cur);
        var out = [];
        if (lines.length === m.length) {
          var vg = [];
          for (k = 1; k < m.length; k++) { vg.push(m[k].y - m[k - 1].b); }
          out.push({ axis: "v", gaps: vg });
        } else {
          lines.forEach(function (row) {
            if (row.length < 3) { return; }
            var hg = [], ok = true;
            for (var q = 1; q < row.length; q++) {
              var g = row[q].x - row[q - 1].r;
              if (g < -1) { ok = false; break; }
              hg.push(g);
            }
            if (ok) { out.push({ axis: "h", gaps: hg }); }
          });
        }
        return out;
      }

      // mirrors isUnevenRhythm in the swift logic; returns how far the spread is past its floor, or 0
      function lhl_unevenBy(gaps) {
        var n = gaps.length;
        if (n < 2) { return 0; }
        var s = gaps.slice().sort(function (a, b) { return a - b; });
        var lo = s[0], hi = s[n - 1];
        var med = n % 2 === 0 ? (s[n / 2 - 1] + s[n / 2]) / 2 : s[Math.floor(n / 2)];
        var spread = hi - lo, floor = Math.max(4, 0.25 * med);
        if (spread <= floor || hi > 4 * med + 24 || spread > 1.5 * med) { return 0; }
        return spread - floor;
      }

      function lhl_auditRhythm(vis) {
        var count = 0, rows = [];
        vis.forEach(function (rc) {
          var kids = rc.kids;
          if (kids.length < 3 || rc.scr || lhl_SLIDER.test(lhl_classOf(rc.el)) || rc.st.columnCount !== "auto") { return; }
          var i = 0;
          while (i < kids.length) {
            var sig = lhl_sig(kids[i]);
            var j = i + 1;
            while (j < kids.length && lhl_sig(kids[j]) === sig) { j++; }
            if (j - i >= 3 && kids[i].disp !== "inline" && kids[i].tag !== "TR") {
              var run = kids.slice(i, j);
              lhl_runGaps(run).forEach(function (entry) {
                var sizes = run.map(function (k) { return entry.axis === "h" ? k.w : k.h; });
                if (Math.max.apply(null, sizes) > 2.5 * Math.max(1, Math.min.apply(null, sizes))) { return; }
                count++;
                var gaps = entry.gaps.slice(0, 60).map(lhl_round);
                var past = lhl_unevenBy(gaps);
                if (past > 0) { rows.push({ rc: rc, key: past, o: { axis: entry.axis, sig: sig, gaps: gaps } }); }
              });
            }
            i = j;
          }
        });
        return lhl_pack(count, rows);
      }

      // 5. alignment of siblings' left edges (and tops within a flex or grid row)
      function lhl_edgeMisses(kids, axis, rows) {
        var key = axis === "x" ? "x" : "y";
        var clusters = {};
        kids.forEach(function (k) {
          var v = Math.round(k[key] * 2) / 2;
          if (!clusters[v]) { clusters[v] = []; }
          clusters[v].push(k);
        });
        var dominant = Object.keys(clusters).filter(function (v) { return clusters[v].length >= 3; });
        if (!dominant.length) { return; }
        function centre(k) { return axis === "x" ? k.x + k.w / 2 : k.y + k.h / 2; }
        kids.forEach(function (k) {
          var mine = clusters[Math.round(k[key] * 2) / 2].length;
          if (mine > 2) { return; }
          var best = null, bestD = 0;
          dominant.forEach(function (v) {
            var d = k[key] - parseFloat(v);
            var size = clusters[v].length;
            if (Math.abs(d) > 0.5 && Math.abs(d) <= 4 && size > mine && (!best || Math.abs(d) < Math.abs(bestD))) { best = v; bestD = d; }
          });
          if (!best) { return; }
          var group = clusters[best];
          var avg = 0;
          group.forEach(function (m) { avg += centre(m); });
          avg /= group.length;
          var tight = group.every(function (m) { return Math.abs(centre(m) - avg) <= 0.75; });
          var centred = tight && Math.abs(centre(k) - avg) <= 0.75;
          var shown = lhl_round(bestD);
          if (centred || Math.abs(shown) < 0.99 || Math.abs(shown) > 3.01) { return; }
          rows.push({ rc: k, key: Math.abs(shown), o: { axis: axis, d: shown, shared: group.length, minor: mine, centred: centred } });
        });
      }

      function lhl_auditAlignment(vis) {
        var count = 0, rows = [];
        vis.forEach(function (rc) {
          if (rc.scr || rc.kids.length < 4) { return; }
          var kids = rc.kids.filter(function (k) { return lhl_BLOCKISH[k.disp] && k.w >= 40 && k.h >= 12 && !k.scr; });
          if (kids.length < 4) { return; }
          count += kids.length;
          lhl_edgeMisses(kids, "x", rows);
          var flexOrGrid = rc.disp.indexOf("flex") >= 0 || rc.disp.indexOf("grid") >= 0;
          var al = rc.st.alignItems;
          if (flexOrGrid && (al === "normal" || al === "stretch" || al === "flex-start" || al === "start")) {
            var plain = kids.filter(function (k) {
              var self = k.st.alignSelf;
              return self === "auto" || self === "normal" || self === "stretch" || self === "flex-start" || self === "start";
            });
            var lines = [], cur = [], bottom = -Infinity;
            plain.slice().sort(function (a, b) { return a.y - b.y; }).forEach(function (k) {
              if (cur.length && k.y >= bottom - 1) { lines.push(cur); cur = []; bottom = -Infinity; }
              cur.push(k);
              bottom = Math.max(bottom, k.b);
            });
            if (cur.length) { lines.push(cur); }
            lines.forEach(function (row) { if (row.length >= 4) { lhl_edgeMisses(row, "y", rows); } });
          }
        });
        return lhl_pack(count, rows);
      }

      // 6. clipped text: text partly cut by an ancestor that hides overflow
      function lhl_hasText(el) {
        var walker = document.createTreeWalker(el, 4, null, false);
        var n = 0, node;
        while ((node = walker.nextNode()) && n < 200) {
          n++;
          if (/\S/.test(node.nodeValue || "")) { return true; }
        }
        return false;
      }

      function lhl_cutAmount(el, overX, overY) {
        var box = el.getBoundingClientRect();
        var left = box.left + el.clientLeft, top = box.top + el.clientTop;
        var right = left + el.clientWidth, bottom = top + el.clientHeight;
        var best = { px: 0, axis: "" };
        var walker = document.createTreeWalker(el, 4, null, false);
        var node, seen = 0;
        while ((node = walker.nextNode()) && seen < 80) {
          if (!/\S/.test(node.nodeValue || "")) { continue; }
          seen++;
          lhl_range.selectNodeContents(node);
          var list = lhl_range.getClientRects();
          for (var i = 0; i < list.length; i++) {
            var q = list[i];
            if (q.width < 0.5 || q.height < 0.5) { continue; }
            if (overX) {
              var cutR = q.right - right, cutL = left - q.left;
              if (cutR > 1 && q.left < right - 1 && cutR > best.px) { best = { px: cutR, axis: "right" }; }
              if (cutL > 1 && q.right > left + 1 && cutL > best.px) { best = { px: cutL, axis: "left" }; }
            }
            if (overY) {
              var cutB = q.bottom - bottom, cutT = top - q.top;
              if (cutB > 1 && q.top < bottom - 1 && cutB > best.px) { best = { px: cutB, axis: "bottom" }; }
              if (cutT > 1 && q.bottom > top + 1 && cutT > best.px) { best = { px: cutT, axis: "top" }; }
            }
          }
        }
        return best;
      }

      function lhl_auditClip(vis, c) {
        var count = 0, rows = [], examined = 0;
        vis.forEach(function (rc) {
          var st = rc.st, el = rc.el, tag = rc.tag;
          if (tag === "HTML" || tag === "BODY" || tag === "IMG" || tag === "VIDEO" || tag === "CANVAS" || tag === "IFRAME" || tag === "svg" || lhl_NOTEXT[tag]) { return; }
          var ox = st.overflowX, oy = st.overflowY;
          var clipX = ox === "hidden" || ox === "clip", clipY = oy === "hidden" || oy === "clip";
          if ((!clipX && !clipY) || rc.w < 8 || rc.h < 8) { return; }
          if (!lhl_hasText(el)) { return; }
          count++;
          if (examined >= 60 || performance.now() > c.hardStop) { return; }
          var overX = clipX && el.scrollWidth - el.clientWidth > 1;
          var overY = clipY && el.scrollHeight - el.clientHeight > 1;
          if (!overX && !overY) { return; }
          if (/ellipsis/.test(st.textOverflow || "")) { return; }
          var clamp = st.getPropertyValue("-webkit-line-clamp");
          if (clamp && clamp !== "none") { return; }
          if (lhl_SLIDER.test(lhl_classOf(el)) || (st.scrollSnapType && st.scrollSnapType !== "none")) { return; }
          try { if (el.getAnimations && el.getAnimations({ subtree: true }).length) { return; } } catch (e) {}
          examined++;
          var cut = lhl_cutAmount(el, overX, overY);
          if (lhl_round(cut.px) > 1) {
            var horizontal = cut.axis === "left" || cut.axis === "right";
            rows.push({ rc: rc, key: cut.px, o: { axis: cut.axis, cut: lhl_round(cut.px),
              content: horizontal ? el.scrollWidth : el.scrollHeight, box: horizontal ? el.clientWidth : el.clientHeight } });
          }
        });
        return lhl_pack(count, rows);
      }

      // 7. overlapping text lines of unrelated elements, found with a sweep over line tops
      function lhl_auditOverlap(texts, c) {
        var items = [], owners = 0;
        texts.forEach(function (rc) {
          if (rc.fx || rc.layer || rc.tf || rc.cp || rc.scr) { return; }
          owners++;
          rc.text.rects.forEach(function (q) {
            if (q[2] - q[0] >= 8 && q[3] - q[1] >= 8) { items.push({ rc: rc, l: q[0], t: q[1], r: q[2], b: q[3] }); }
          });
        });
        if (items.length > 3000) { items.length = 3000; }
        items.sort(function (a, b) { return a.t - b.t; });
        var active = [], best = {}, order = [];
        for (var i = 0; i < items.length; i++) {
          if ((i & 255) === 0 && performance.now() > c.hardStop) { c.truncated = true; break; }
          var it = items[i];
          active = active.filter(function (o) { return o.b > it.t; });
          for (var k = 0; k < active.length; k++) {
            var o = active[k];
            if (o.rc === it.rc) { continue; }
            var ow = Math.min(o.r, it.r) - Math.max(o.l, it.l);
            var oh = Math.min(o.b, it.b) - Math.max(o.t, it.t);
            if (ow <= 0.5 || oh <= 0.5) { continue; }
            var smaller = Math.min((o.r - o.l) * (o.b - o.t), (it.r - it.l) * (it.b - it.t));
            if (smaller <= 0) { continue; }
            var frac = Math.round(ow * oh / smaller * 100) / 100;
            if (frac <= 0.2 || lhl_round(ow) < 6 || lhl_round(oh) < 6) { continue; }
            if (o.rc.el.contains(it.rc.el) || it.rc.el.contains(o.rc.el)) { continue; }
            if (o.rc.disp === "inline" && it.rc.disp === "inline" && lhl_blockOf(o.rc) === lhl_blockOf(it.rc)) { continue; }
            var key = Math.min(o.rc.i, it.rc.i) + "-" + Math.max(o.rc.i, it.rc.i);
            if (!best[key]) { best[key] = { rc: it.rc, other: o.rc, key: frac, o: { frac: frac, w: lhl_round(ow), h: lhl_round(oh) } }; order.push(key); }
            else if (frac > best[key].key) { best[key].key = frac; best[key].o = { frac: frac, w: lhl_round(ow), h: lhl_round(oh) }; }
          }
          active.push(it);
        }
        return lhl_pack(owners, order.map(function (key) { return best[key]; }));
      }

      // 8 and 9. multi-line text blocks, for line length and line height
      function lhl_pitch(t) {
        var tops = t.tops.slice().sort(function (a, b) { return a - b; });
        var diffs = [];
        for (var i = 1; i < tops.length; i++) { diffs.push(tops[i] - tops[i - 1]); }
        if (!diffs.length) { return 0; }
        diffs.sort(function (a, b) { return a - b; });
        return diffs[Math.floor(diffs.length / 2)];
      }

      function lhl_auditBlocks(texts) {
        var two = 0, three = 0, rows = [];
        texts.forEach(function (rc) {
          var t = rc.text, st = rc.st;
          if (t.lines < 2 || rc.fs <= 0 || rc.disp === "inline" || rc.tag === "PRE" || rc.tag === "CODE" || rc.tag === "BUTTON") { return; }
          if (st.columnCount !== "auto" || (st.columnWidth && st.columnWidth !== "auto")) { return; }
          var lhPx = parseFloat(st.lineHeight);
          var ratio = Math.round(((isFinite(lhPx) && lhPx > 0) ? lhPx / rc.fs : lhl_pitch(t) / rc.fs) * 100) / 100;
          two++;
          if (t.lines >= 3) { three++; }
          var avg = t.chars / t.lines, width = lhl_round(rc.w);
          var heading = /^H[1-6]$/.test(rc.tag) || rc.el.getAttribute("role") === "heading";
          var past = 0;
          if (t.lines >= 3 && avg > 95) { past = Math.max(past, (avg - 95) / 95); }
          if (t.lines >= 6 && avg < 14 && width < 200) { past = Math.max(past, (14 - avg) / 14); }
          if (!(heading && t.lines <= 2 && ratio >= 1.05)) {
            if (ratio < 1.25) { past = Math.max(past, (1.25 - ratio) / 1.25); }
            else if (ratio > 2.4) { past = Math.max(past, (ratio - 2.4) / 2.4); }
          }
          if (past > 0) {
            rows.push({ rc: rc, key: past, o: { lines: t.lines, chars: t.chars, w: width, fs: lhl_round(rc.fs), lh: ratio, head: heading } });
          }
        });
        var packed = lhl_pack(two, rows);
        packed.n3 = three;
        return packed;
      }

      // 10. type scale: visible characters by font size and by first font family
      function lhl_auditType(texts) {
        var sizes = {}, fams = {}, total = 0;
        function tally(map, key, n, rc) {
          if (!map[key]) { map[key] = { n: 0, rc: rc }; }
          map[key].n += n;
        }
        texts.forEach(function (rc) {
          if (rc.fs <= 0) { return; }
          var n = rc.text.chars;
          total += n;
          tally(sizes, String(Math.round(rc.fs * 2) / 2), n, rc);
          var fam = String(rc.st.fontFamily || "").split(",")[0].trim().replace(/^["']|["']$/g, "");
          if (fam) { tally(fams, fam, n, rc); }
        });
        function top(map, name) {
          return Object.keys(map).sort(function (a, b) { return map[b].n - map[a].n; }).slice(0, 30).map(function (key, i) {
            var o = { n: map[key].n };
            o[name] = name === "v" ? parseFloat(key) : key;
            if (i < 15) { lhl_wire(map[key].rc, o); }
            return o;
          });
        }
        return { chars: total, sizes: top(sizes, "v"), fams: top(fams, "f") };
      }

      // 11. spacing between small interactive targets
      function lhl_isTarget(rc) {
        var el = rc.el, tag = rc.tag;
        if (tag === "A") { return el.hasAttribute("href"); }
        if (tag === "BUTTON" || tag === "SELECT" || tag === "TEXTAREA") { return !el.disabled; }
        if (tag === "INPUT") { return el.type !== "hidden" && !el.disabled; }
        var role = el.getAttribute("role");
        if (role === "button" || role === "link") { return true; }
        var ti = el.getAttribute("tabindex");
        return ti !== null && parseInt(ti, 10) >= 0;
      }

      function lhl_blockOf(rc) {
        var cur = rc;
        while (cur.par && cur.disp === "inline") { cur = cur.par; }
        return cur;
      }

      function lhl_auditTargets(vis, c) {
        var min = c.touch ? 48 : 24;
        var list = vis.filter(lhl_isTarget);
        if (list.length > 400) { list.length = 400; }
        var small = 0, rows = [], seen = {};
        list.forEach(function (a, ai) {
          if (a.w >= min && a.h >= min) { return; }
          small++;
          var best = null, bestGap = Infinity, bestIdx = -1;
          list.forEach(function (b, bi) {
            if (a === b || a.el.contains(b.el) || b.el.contains(a.el)) { return; }
            if (a.disp === "inline" && b.disp === "inline" && lhl_blockOf(a) === lhl_blockOf(b)) { return; }
            var gx = Math.max(a.x - b.r, b.x - a.r, 0), gy = Math.max(a.y - b.b, b.y - a.b, 0);
            var gap = Math.sqrt(gx * gx + gy * gy);
            if (gap < bestGap) { bestGap = gap; best = b; bestIdx = bi; }
          });
          var shownGap = lhl_round(bestGap);
          if (!best || shownGap >= 8) { return; }
          var key = Math.min(ai, bestIdx) + "-" + Math.max(ai, bestIdx);
          if (seen[key]) { return; }
          seen[key] = true;
          rows.push({ rc: a, other: best, key: 8 - shownGap, o: { w: lhl_round(a.w), h: lhl_round(a.h), ow: lhl_round(best.w),
            oh: lhl_round(best.h), gap: shownGap } });
        });
        return lhl_pack(small, rows);
      }

      // 12. image distortion
      function lhl_auditImages(vis) {
        var count = 0, rows = [];
        vis.forEach(function (rc) {
          if (rc.tag !== "IMG" || rc.tf) { return; }
          var img = rc.el, st = rc.st;
          if (!img.complete || !(img.naturalWidth > 0) || !(img.naturalHeight > 0)) { return; }
          if (st.objectFit !== "fill") { return; }
          var src = img.currentSrc || img.src || "";
          if (/\.svg(\?|#|$)/i.test(src) || /^data:image\/svg/i.test(src)) { return; }
          var w = rc.w - lhl_px(st.paddingLeft) - lhl_px(st.paddingRight) - lhl_px(st.borderLeftWidth) - lhl_px(st.borderRightWidth);
          var h = rc.h - lhl_px(st.paddingTop) - lhl_px(st.paddingBottom) - lhl_px(st.borderTopWidth) - lhl_px(st.borderBottomWidth);
          if (w < 24 || h < 24) { return; }
          count++;
          var shownW = lhl_round(w), shownH = lhl_round(h);
          var diff = Math.abs((shownW / shownH) / (img.naturalWidth / img.naturalHeight) - 1);
          if (diff > 0.05) {
            rows.push({ rc: rc, key: diff, o: { nw: img.naturalWidth, nh: img.naturalHeight, w: shownW, h: shownH } });
          }
        });
        return lhl_pack(count, rows);
      }

      // 13. fixed and sticky bars pinned to the top or bottom
      function lhl_auditFixed(vis, c) {
        var rows = [];
        vis.forEach(function (rc) {
          if (rc.pos !== "fixed" && rc.pos !== "sticky") { return; }
          if (rc.par && rc.par.fx) { return; }
          if (rc.w < c.cw * 0.5 || rc.h > c.vh * 0.8 || rc.h < 8) { return; }
          var st = rc.st, top, bottom, anchor;
          if (rc.pos === "fixed") {
            if (rc.y <= 1) { anchor = "top"; }
            else if (rc.b >= c.vh - 1) { anchor = "bottom"; }
            else { return; }
            top = rc.y; bottom = rc.b;
          } else if (st.top !== "auto") {
            anchor = "top"; top = lhl_px(st.top); bottom = top + rc.h;
          } else if (st.bottom !== "auto") {
            anchor = "bottom"; bottom = c.vh - lhl_px(st.bottom); top = bottom - rc.h;
          } else { return; }
          rows.push({ rc: rc, key: rc.h, o: { top: lhl_round(top), bottom: lhl_round(bottom), w: lhl_round(rc.w), anchor: anchor } });
        });
        return lhl_pack(rows.length, rows);
      }

      // 14. gap above a heading against the gap below it
      function lhl_neighbor(rc, map, dir) {
        var el = rc.el;
        for (var steps = 0; steps < 4; steps++) {
          el = dir < 0 ? el.previousElementSibling : el.nextElementSibling;
          if (!el) { return null; }
          var n = map.get(el);
          if (n && n.vis && n.pos !== "absolute" && n.pos !== "fixed" && n.disp !== "contents") { return n; }
        }
        return null;
      }

      function lhl_stacked(a, b) {
        var shared = Math.min(a.r, b.r) - Math.max(a.x, b.x);
        return shared > 0.5 * Math.min(a.w, b.w);
      }

      function lhl_auditHeadings(vis, map) {
        var count = 0, rows = [];
        vis.forEach(function (rc) {
          var level = /^H([1-6])$/.exec(rc.tag);
          if (!level || rc.disp === "inline") { return; }
          var prev = lhl_neighbor(rc, map, -1), next = lhl_neighbor(rc, map, 1);
          if (!prev || !next || !lhl_stacked(rc, prev) || !lhl_stacked(rc, next)) { return; }
          var above = rc.y - prev.b, below = next.y - rc.b;
          if (above < -1 || below < -1) { return; }
          count++;
          var shownAbove = lhl_round(above), shownBelow = lhl_round(below);
          if (shownAbove - shownBelow < 4) {
            rows.push({ rc: rc, key: 4 - (shownAbove - shownBelow), o: { level: parseInt(level[1], 10), above: shownAbove, below: shownBelow } });
          }
        });
        return lhl_pack(count, rows);
      }

      function lhl_collectLayout() {
        var started = performance.now();
        try {
          var doc = document.documentElement;
          var c = {
            cw: doc.clientWidth, vh: window.innerHeight, sx: window.scrollX || 0, sy: window.scrollY || 0, docW: 0,
            deadline: started + 250, hardStop: started + 450, truncated: false,
            touch: (typeof navigator.maxTouchPoints === "number" && navigator.maxTouchPoints > 0) || /Mobile|iPhone|iPod|Android/.test(navigator.userAgent || "")
          };
          c.docW = Math.max(doc.scrollWidth, c.cw);
          if (!lhl_range) { lhl_range = document.createRange(); }
          var scan = lhl_collect(c);
          var vis = scan.recs.filter(function (rc) { return rc.vis; });
          var texts = vis.filter(function (rc) { return !!rc.text; });
          texts.forEach(function (rc, i) { rc.i = i; });
          var out = { ok: true, vw: c.cw, vh: c.vh, touch: !!c.touch, scanned: scan.recs.length };
          var run = function (name, fn) {
            try { out[name] = fn(); } catch (e) { out[name] = null; }
          };
          run("pad", function () { return lhl_auditPadding(vis); });
          run("edge", function () { return lhl_auditEdges(texts, c); });
          run("spacing", function () { return lhl_auditSpacing(vis); });
          run("rhythm", function () { return lhl_auditRhythm(vis); });
          run("align", function () { return lhl_auditAlignment(vis); });
          run("clip", function () { return lhl_auditClip(vis, c); });
          run("overlap", function () { return lhl_auditOverlap(texts, c); });
          run("blocks", function () { return lhl_auditBlocks(texts); });
          run("type", function () { return lhl_auditType(texts); });
          run("targets", function () { return lhl_auditTargets(vis, c); });
          run("images", function () { return lhl_auditImages(vis); });
          run("fixed", function () { return lhl_auditFixed(vis, c); });
          run("headings", function () { return lhl_auditHeadings(vis, scan.map); });
          out.truncated = c.truncated;
          out.ms = Math.round(performance.now() - started);
          return out;
        } catch (e) {
          return { ok: false, err: String(e && e.message || e) };
        } finally {
          if (lhl_range) {
            try { if (lhl_range.detach) { lhl_range.detach(); } } catch (e2) {}
            lhl_range = null;
          }
        }
      }

    """##
}
