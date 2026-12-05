import Foundation

/// Read-only page walk for the reader. The script never mutates the live DOM and returns null on any failure.
///
/// Result shape (all keys optional except `blocks`, `sd`, `removed`):
///   { v, url, title, byline, site, pub, lang, rtl, lead: {s, a}, excerpt, blocks: [...], sd: {types, items}, removed }
/// Blocks: {t:"h", l, c} {t:"p", c} {t:"q", c} {t:"ul"|"ol", i:[runs]} {t:"code", l, x}
///         {t:"img", s, a, c, w, h} {t:"tbl", cap, h:[...], r:[[...]]} {t:"hr"}
/// Inline runs `c` are arrays of: "text" | ["b", runs] | ["i", runs] | ["c", "code"] | ["a", href, runs] | ["br"].
nonisolated enum ReaderExtractionScript {

    static func source(maxBlocks: Int = 1200) -> String {
        let limit = max(1, min(maxBlocks, 5000))
        return #"""
        (function () {
          'use strict';
          function run() {
            var MAX_BLOCKS = \#(limit);
            var T0 = Date.now();
            var SCORE_DEADLINE = T0 + 80, SD_DEADLINE = T0 + 140, DEADLINE = T0 + 260;
            var doc = document, win = window;
            var body = doc.body, html = doc.documentElement;
            if (!body || !html) { return null; }
            var base = doc.baseURI || location.href;

            function norm(s) {
              return s ? String(s).replace(/[​﻿]/g, '').replace(/[\s ]+/g, ' ').trim() : '';
            }
            function keyOf(s) { return norm(s).toLowerCase().replace(/[^a-z0-9À-￿]/g, ''); }
            function safe(fn, fallback) { try { return fn(); } catch (e) { return fallback; } }

            // ---- urls ----
            function resolve(u) {
              if (!u) { return null; }
              u = String(u).trim();
              if (!u) { return null; }
              try { return new URL(u, base).href; } catch (e) { return null; }
            }
            function webUrl(u) {
              var r = resolve(u);
              return r && /^https?:/i.test(r) ? r : null;
            }
            function linkUrl(u) {
              u = (u || '').trim();
              if (!u || u.charAt(0) === '#') { return null; }
              if (/^mailto:/i.test(u)) { return u; }
              return webUrl(u);
            }
            function imgUrl(u) {
              u = (u || '').trim();
              if (!u) { return null; }
              if (/^data:image\//i.test(u)) {
                return (u.length < 500 || u.length > 200000) ? null : u;
              }
              return webUrl(u);
            }
            function imgKey(u) {
              return String(u).replace(/^https?:\/\//i, '').split(/[?#]/)[0].replace(/-\d{2,5}x\d{2,5}(?=\.\w+$)/, '');
            }

            // ---- tables of tags and patterns ----
            var SKIP_TAG = {};
            ('script style noscript template svg button input select textarea iframe object embed canvas audio video ' +
             'dialog head link meta map area option optgroup datalist progress meter source track frame frameset ' +
             'applet nav aside footer menu').split(' ').forEach(function (t) { SKIP_TAG[t] = true; });
            var NOISY_TAG = { nav: true, aside: true, footer: true, menu: true };

            var BLOCK = {};
            ('address article blockquote body caption center dd details div dl dt fieldset figcaption figure form ' +
             'h1 h2 h3 h4 h5 h6 header hgroup hr li main ol p pre section summary table tbody td tfoot th thead tr ul legend').split(' ')
              .forEach(function (t) { BLOCK[t] = true; });
            var BLOCK_SEL = 'address,article,aside,blockquote,details,dd,div,dl,dt,fieldset,figcaption,figure,footer,form,' +
              'h1,h2,h3,h4,h5,h6,header,hr,li,main,nav,ol,p,pre,section,table,ul,img,picture';

            var NEG_TOKEN = /^(?:ads?|advert\w*|adsbygoogle|ad-?slot|banner|breadcrumbs?|comments?|disqus\w*|respond|footer|masthead|menu|navbar|navigation|nav|popup|modal|promo\w*|related\w*|shar(?:e|es|ing|ebar|ebuttons?|elinks?|ethis)|social\w*|sidebar|sponsor\w*|subscribe\w*|newsletter\w*|cookie\w*|consent|gdpr|outbrain\w*|taboola\w*|toolbar|widget\w*|byline|meta|tags?|toc|cat-links|author-?box|author-?bio|post-?author|dateline|timestamp|(?:article|entry|post|story)-(?:meta|byline|tags|footer|share|comments?)|sr-only|screen-reader-text|visually-?hidden|a11y-hidden|assistive-text|skip-link|noprint|mw-editsection|reference|reflist)(?:[-_][\w-]*)?$/i;
            var ROLE_JUNK = /^(?:navigation|complementary|contentinfo|banner|search|dialog|alertdialog|menu|menubar|toolbar|tablist|tooltip)$/i;
            var NEG_W = /(?:^|[\s_-])(?:ads?|advert\w*|banner|breadcrumbs?|comments?|disqus\w*|footer|header|masthead|menu|nav|navigation|promo\w*|related\w*|shar(?:e|es|ing)\w*|sidebar|social\w*|sponsor\w*|subscribe\w*|newsletter\w*|cookie\w*|consent|modal|popup|outbrain\w*|taboola\w*|widget\w*|toolbar|gdpr|skyscraper|shoutbox)(?:$|[\s_-])/i;
            var POS_W = /article|body|content|entry|hentry|h-entry|main|page|post|text|blog|story|recipe|instructions|ingredients/i;

            var NOISE_SHORT = /^(?:share|share this|share this (?:post|article|story|recipe|page)|share on \w+|shares?|tweet|pin|pin it|pin this|pin for later|email|print|print recipe|print this recipe|save|save recipe|jump to recipe|jump to video|jump to comments|follow|follow us|follow me|subscribe|subscribe now|sign up|sign up now|advertisement|advertisements|ad|ads|sponsored|sponsored content|sponsored post|continue reading|read more|read next|next|previous|prev|more|show more|skip to content|leave a comment|reply|log ?in|comments?|facebook|twitter|x|instagram|pinterest|linkedin|whatsapp|reddit|tumblr|flipboard|copy link|rate this recipe|rate|yum)\W*$/i;
            var NOISE_START = /^\W*(?:advertisement|sponsored content|story continues below|continue reading below|(?:jump|skip) to (?:recipe|content|comments|video|main)|(?:print|pin|save)(?: this| it| for later)?(?: recipe)?\W*$|(?:subscribe|sign up|sign-up|join)\b[^.]{0,120}\b(?:newsletter|updates|mailing list|email|inbox|channel|podcast|feed)\b|(?:you (?:may|might) also like|related (?:posts?|articles?|stories|recipes|reading)|recommended for you|more (?:stories|like this))\b)/i;
            var NOISE_ANY = /(?:follow us on|follow me on|find us on|connect with us|share (?:this|on) (?:facebook|twitter|pinterest|x|email)|(?:post|page|article|website) (?:may )?contains? affiliate|as an amazon associate|i earn from qualifying purchases|we earn a commission|we use cookies|(?:site|website) uses cookies|(?:accept|manage) (?:all )?cookies|cookie (?:policy|preferences|settings)|your email address will not be published|required fields are marked|click here to (?:subscribe|sign up|read|view|share|join|follow|download|watch|learn)|(?:please )?enable javascript|all rights reserved|©\s*\d{4})/i;
            var HEAD_NOISE = /^(?:related(?: posts?| articles?| stories| reading| recipes| content| links)?|you (?:may|might) also like|more (?:stories|from .+|articles|like this)|read next|read more|recommended(?: for you| reading)?|popular(?: posts| stories| now)?|trending(?: now)?|latest (?:posts|news|stories)|(?:\d+ )?(?:comments?|responses?|replies)|leave a (?:reply|comment)|post a comment|share(?: this)?(?: post| article| recipe)?|newsletter|subscribe(?: to .+)?|follow us|advertisement|sponsored(?: content)?)\W*$/i;
            var JUNK_IMG = /\b(?:avatar|gravatar|emoji|smiley|sprite|pixel|tracking|beacon|spacer|logo|icon|badge|profile-?pic)\b/i;
            var JUNK_IMG_SRC = /(?:^|\/)(?:pixel|spacer|blank|clear|transparent|1x1|beacon)[^\/]*\.(?:gif|png)|gravatar\.com|doubleclick|googlesyndication|\/emoji\/|adservice|facebook\.com\/tr/i;
            var CAPTION_CLS = /caption|credit/i;

            // ---- junk detection ----
            function tokensJunk(s) {
              var t = s.split(/\s+/);
              for (var i = 0; i < t.length; i++) {
                if (t[i] && NEG_TOKEN.test(t[i])) { return true; }
              }
              return false;
            }
            // 0 keep, 1 drop silently, 2 drop and count as removed noise
            function junkKind(el) {
              var tag = el.localName;
              if (SKIP_TAG[tag]) { return NOISY_TAG[tag] ? 2 : 1; }
              if (el.hasAttribute('hidden') || el.getAttribute('aria-hidden') === 'true') { return 1; }
              var role = el.getAttribute('role');
              if (role && ROLE_JUNK.test(role)) { return 2; }
              if (el.getAttribute('itemprop') === 'articleBody') { return 0; }
              var cls = el.getAttribute('class'), id = el.getAttribute('id');
              if (cls && tokensJunk(cls)) { return 2; }
              if (id && tokensJunk(id)) { return 2; }
              return 0;
            }
            var junkMemo = new Map();
            function inJunk(el) {
              var chain = [], r = false, cur = el;
              while (cur && cur !== body && cur !== html) {
                var m = junkMemo.get(cur);
                if (m !== undefined) { r = m; break; }
                chain.push(cur);
                if (junkKind(cur) > 0) { r = true; break; }
                cur = cur.parentElement;
              }
              for (var i = 0; i < chain.length; i++) { junkMemo.set(chain[i], r); }
              return r;
            }
            function invisible(el) {
              try {
                var st = win.getComputedStyle(el);
                return st.display === 'none' || st.visibility === 'hidden' || st.visibility === 'collapse';
              } catch (e) { return false; }
            }

            // ---- inline runs ----
            function plain(list) {
              var s = '';
              for (var i = 0; i < list.length; i++) {
                var n = list[i];
                if (typeof n === 'string') { s += n; }
                else if (n[0] === 'br') { s += '\n'; }
                else if (n[0] === 'c') { s += n[1]; }
                else { s += plain(n[0] === 'a' ? n[2] : n[1]); }
              }
              return s;
            }
            function linkLen(list) {
              var t = 0;
              for (var i = 0; i < list.length; i++) {
                var n = list[i];
                if (typeof n === 'string' || n[0] === 'br' || n[0] === 'c') { continue; }
                if (n[0] === 'a') { t += plain(n[2]).length; }
                else { t += linkLen(n[1]); }
              }
              return t;
            }
            function collapse(list, st) {
              for (var i = 0; i < list.length; i++) {
                var n = list[i];
                if (typeof n === 'string') {
                  var s = n.replace(/[\s ]+/g, ' ');
                  if (st.sp && s.charAt(0) === ' ') { s = s.slice(1); }
                  list[i] = s;
                  if (s) { st.sp = s.charAt(s.length - 1) === ' '; }
                } else if (n[0] === 'br') {
                  if (i > 0 && typeof list[i - 1] === 'string') { list[i - 1] = list[i - 1].replace(/ $/, ''); }
                  st.sp = true;
                } else if (n[0] === 'c') {
                  st.sp = false;
                } else {
                  collapse(n[0] === 'a' ? n[2] : n[1], st);
                }
              }
            }
            function prune(list) {
              var out = [];
              for (var i = 0; i < list.length; i++) {
                var n = list[i];
                if (typeof n === 'string') {
                  if (!n) { continue; }
                  if (out.length && typeof out[out.length - 1] === 'string') { out[out.length - 1] += n; }
                  else { out.push(n); }
                } else if (n[0] === 'br') { out.push(n); }
                else if (n[0] === 'c') { if (n[1]) { out.push(n); } }
                else if (n[0] === 'a') {
                  var k = prune(n[2]);
                  if (k.length) { out.push(['a', n[1], k]); }
                } else {
                  var k2 = prune(n[1]);
                  if (k2.length) { out.push([n[0], k2]); }
                }
              }
              return out;
            }
            function trimEdge(list, atEnd) {
              while (list.length) {
                var i = atEnd ? list.length - 1 : 0;
                var n = list[i];
                if (typeof n === 'string') {
                  var s = atEnd ? n.replace(/ +$/, '') : n.replace(/^ +/, '');
                  if (s) { list[i] = s; return; }
                  list.splice(i, 1);
                } else if (n[0] === 'br') {
                  list.splice(i, 1);
                } else if (n[0] === 'c') {
                  return;
                } else {
                  var kids = n[0] === 'a' ? n[2] : n[1];
                  trimEdge(kids, atEnd);
                  if (kids.length) { return; }
                  list.splice(i, 1);
                }
              }
            }
            function clean(list) {
              collapse(list, { sp: true });
              list = prune(list);
              trimEdge(list, false);
              trimEdge(list, true);
              return list;
            }

            var curSubs = null;
            function childrenInto(node, arr, depth) {
              for (var c = node.firstChild; c; c = c.nextSibling) { inlineInto(c, arr, depth); }
            }
            function inlineInto(node, arr, depth) {
              if (node.nodeType === 3) {
                var v = node.nodeValue;
                if (v) { arr.push(v); }
                return;
              }
              if (node.nodeType !== 1) { return; }
              if (depth > 60) {
                var deepText = node.textContent;
                if (deepText) { arr.push(deepText); }
                return;
              }
              if (junkKind(node) || invisible(node)) { return; }
              var tag = node.localName;
              if ((tag === 'ul' || tag === 'ol') && curSubs) { curSubs.push(node); return; }
              inlineBody(node, arr, depth);
            }
            function isEmojiImg(el) {
              var cls = (el.getAttribute('class') || '') + ' ' + (el.getAttribute('src') || '');
              return /emoji|smiley|twemoji/i.test(cls);
            }
            function inlineBody(el, arr, depth) {
              var tag = el.localName, k;
              switch (tag) {
                case 'br': arr.push(['br']); return;
                case 'b': case 'strong':
                  k = []; childrenInto(el, k, depth + 1);
                  if (k.length) { arr.push(['b', k]); }
                  return;
                case 'em': case 'i': case 'cite': case 'dfn': case 'var':
                  k = []; childrenInto(el, k, depth + 1);
                  if (k.length) { arr.push(['i', k]); }
                  return;
                case 'code': case 'kbd': case 'samp': case 'tt':
                  var t = norm(el.textContent);
                  if (t) { arr.push(['c', t]); }
                  return;
                case 'a':
                  var href = el.getAttribute('href') || '';
                  k = []; childrenInto(el, k, depth + 1);
                  if (href.charAt(0) === '#' && norm(plain(k)).length <= 2) { return; }
                  var abs = linkUrl(href);
                  if (abs && k.length) { arr.push(['a', abs, k]); }
                  else { Array.prototype.push.apply(arr, k); }
                  return;
                case 'q':
                  arr.push('“'); childrenInto(el, arr, depth + 1); arr.push('”');
                  return;
                case 'img':
                  if (isEmojiImg(el)) { var alt = el.getAttribute('alt'); if (alt) { arr.push(alt); } }
                  return;
              }
              var isBlock = BLOCK[tag];
              if (isBlock) { arr.push(' '); }
              childrenInto(el, arr, depth + 1);
              if (isBlock) { arr.push(' '); }
            }

            // ---- walk state ----
            var blocks = [], buf = [], mode = 'p', dropLevel = 0, removed = 0, full = false;
            var seenImg = {}, lastKey = '', skipEl = null;
            var titleKeys = {}, bylineKey = '';

            function pushBlock(b) {
              if (blocks.length >= MAX_BLOCKS) { full = true; return; }
              blocks.push(b);
              lastKey = '';
            }
            function emit(b) {
              if (dropLevel) { removed++; return; }
              pushBlock(b);
            }
            function noisy(text, runs) {
              var len = text.length;
              if (len <= 60 && NOISE_SHORT.test(text)) { return true; }
              if (len < 240 && (NOISE_START.test(text) || NOISE_ANY.test(text))) { return true; }
              if (bylineKey && len < 120 && keyOf(text.replace(/^by\s+/i, '')) === bylineKey) { return true; }
              var ld = linkLen(runs) / len;
              if (ld > 0.8 && len < 200) { return true; }
              if (ld > 0.5 && len < 100 && !/[.!?:"”)]$/.test(text)) { return true; }
              return false;
            }
            function emitText(runs, m) {
              var text = plain(runs).trim();
              if (!text) { return; }
              if (dropLevel) { removed++; return; }
              if (noisy(text, runs)) { removed++; return; }
              var k = text.toLowerCase();
              if (m === 'p' && k === lastKey && text.length > 3) { removed++; return; }
              pushBlock({ t: m, c: runs });
              lastKey = m === 'p' ? k : '';
            }
            function flush() {
              if (!buf.length) { return; }
              var runs = clean(buf);
              buf = [];
              if (runs.length) { emitText(runs, mode); }
            }
            function bufText(s) {
              if (s) { buf.push(s); }
            }
            function bufBreak() {
              var i = buf.length - 1;
              while (i >= 0 && typeof buf[i] === 'string' && !/\S/.test(buf[i])) { i--; }
              if (i >= 0 && typeof buf[i] !== 'string' && buf[i][0] === 'br') {
                buf.length = i;
                flush();
              } else {
                buf.push(['br']);
              }
            }
            function countNoise(el) {
              if (/\S/.test(el.textContent || '')) { removed++; }
            }

            // ---- block builders ----
            function heading(el, level) {
              var runs = [];
              childrenInto(el, runs, 0);
              runs = clean(runs);
              var text = plain(runs).trim();
              if (!text) { return; }
              var k = keyOf(text);
              if (k && titleKeys[k]) { return; }
              if (dropLevel && level > dropLevel) { removed++; return; }
              dropLevel = 0;
              if (HEAD_NOISE.test(text)) { dropLevel = level; removed++; return; }
              pushBlock({ t: 'h', l: level, c: runs });
            }

            function liInto(li, runs, subs) {
              var saved = curSubs;
              curSubs = subs;
              childrenInto(li, runs, 0);
              curSubs = saved;
            }
            function collectItems(listEl, items, depth) {
              if (depth > 6) { return; }
              for (var c = listEl.firstElementChild; c; c = c.nextElementSibling) {
                if (items.length >= 300) { return; }
                var tag = c.localName;
                if (tag === 'li') {
                  if (junkKind(c) || invisible(c)) { continue; }
                  var runs = [], subs = [];
                  liInto(c, runs, subs);
                  runs = clean(runs);
                  if (runs.length) { items.push(runs); }
                  for (var s = 0; s < subs.length; s++) {
                    if (!junkKind(subs[s]) && !invisible(subs[s])) { collectItems(subs[s], items, depth + 1); }
                  }
                } else if (tag === 'ul' || tag === 'ol') {
                  if (!junkKind(c) && !invisible(c)) { collectItems(c, items, depth + 1); }
                }
              }
            }
            function listBlock(el, ordered) {
              var items = [];
              collectItems(el, items, 0);
              if (!items.length) { return; }
              if (dropLevel) { removed++; return; }
              var total = 0, links = 0, allShort = true;
              for (var i = 0; i < items.length; i++) {
                var t = plain(items[i]);
                total += t.length;
                links += linkLen(items[i]);
                if (!(t.length <= 60 && NOISE_SHORT.test(t))) { allShort = false; }
              }
              if (!total) { return; }
              if ((items.length >= 2 && links / total > 0.7) || allShort) { removed++; return; }
              pushBlock({ t: ordered ? 'ol' : 'ul', i: items });
            }
            function defList(el) {
              var nodes = el.querySelectorAll(':scope > dt, :scope > dd, :scope > div > dt, :scope > div > dd');
              var items = [], term = null;
              for (var i = 0; i < nodes.length && items.length < 300; i++) {
                var runs = [];
                childrenInto(nodes[i], runs, 0);
                runs = clean(runs);
                if (!runs.length) { continue; }
                if (nodes[i].localName === 'dt') {
                  if (term) { items.push(term); }
                  term = [['b', runs]];
                } else if (term) {
                  items.push(term.concat([': '], runs));
                  term = null;
                } else {
                  items.push(runs);
                }
              }
              if (term) { items.push(term); }
              if (!items.length) { return; }
              emit({ t: 'ul', i: items.map(clean) });
            }

            function codeLanguage(el) {
              var codeEl = el.querySelector('code');
              var holders = [el, codeEl, el.parentElement];
              var re = /(?:^|[\s:])(?:language|lang|highlight-source|brush)[-:\s]+([\w+#.-]+)/i;
              for (var i = 0; i < holders.length; i++) {
                var h = holders[i];
                if (!h) { continue; }
                var m = re.exec(h.getAttribute('class') || '');
                if (m) { return m[1].toLowerCase(); }
                var d = h.getAttribute('data-lang') || h.getAttribute('data-language');
                if (d && /^[\w+#.-]{1,30}$/.test(d)) { return d.toLowerCase(); }
              }
              return null;
            }
            function codeBlock(el) {
              var text = (el.textContent || '').replace(/\r/g, '').replace(/^\n+/, '').replace(/\s+$/, '');
              if (!text) { return; }
              if (text.length > 20000) { text = text.slice(0, 20000); }
              var b = { t: 'code', x: text };
              var lang = codeLanguage(el);
              if (lang) { b.l = lang; }
              emit(b);
            }

            function largestOf(srcset) {
              if (!srcset) { return null; }
              var parts = srcset.split(/,\s+/), best = null, bestW = -1;
              for (var i = 0; i < parts.length; i++) {
                var t = parts[i].trim().split(/\s+/);
                if (!t[0]) { continue; }
                var desc = t[1] || '', w = 1000;
                if (/^\d+(?:\.\d+)?w$/i.test(desc)) { w = parseFloat(desc); }
                else if (/^\d+(?:\.\d+)?x$/i.test(desc)) { w = parseFloat(desc) * 1000; }
                if (w > bestW) { bestW = w; best = t[0].replace(/,+$/, ''); }
              }
              return best;
            }
            var SRCSET_ATTRS = ['srcset', 'data-srcset', 'data-lazy-srcset'];
            var LAZY_ATTRS = ['data-src', 'data-lazy-src', 'data-original', 'data-lazy', 'data-hi-res-src',
              'data-full-url', 'data-large-file', 'data-orig-file', 'data-image', 'data-url'];
            function pickSrc(img) {
              var chosen = null, i, v;
              for (i = 0; i < SRCSET_ATTRS.length && !chosen; i++) {
                v = largestOf(img.getAttribute(SRCSET_ATTRS[i]));
                if (v) { chosen = imgUrl(v); }
              }
              for (i = 0; i < LAZY_ATTRS.length && !chosen; i++) { chosen = imgUrl(img.getAttribute(LAZY_ATTRS[i])); }
              if (!chosen) { chosen = imgUrl(img.getAttribute('src')); }
              if (!chosen && img.parentElement && img.parentElement.localName === 'picture') {
                var sources = img.parentElement.querySelectorAll('source');
                for (i = 0; i < sources.length && !chosen; i++) {
                  v = largestOf(sources[i].getAttribute('srcset') || sources[i].getAttribute('data-srcset'));
                  if (v) { chosen = imgUrl(v); }
                }
              }
              return chosen;
            }
            function dimOf(img, natural, attr) {
              var n = img[natural];
              if (n > 1) { return n; }
              var raw = img.getAttribute(attr);
              if (raw && !/%/.test(raw)) {
                var a = parseFloat(raw);
                if (a > 0) { return a; }
              }
              return 0;
            }
            function imageBlockFor(el) {
              var img = el.localName === 'img' ? el : el.querySelector('img');
              if (!img) { return null; }
              var ident = (img.getAttribute('class') || '') + ' ' + (img.getAttribute('id') || '') + ' ' + (img.getAttribute('alt') || '');
              if (JUNK_IMG.test(ident)) { return null; }
              var src = pickSrc(img);
              if (!src || JUNK_IMG_SRC.test(src.length > 400 ? '' : src)) { return null; }
              var w = dimOf(img, 'naturalWidth', 'width'), h = dimOf(img, 'naturalHeight', 'height');
              var current = resolve(img.currentSrc || img.src);
              if (img.complete && img.naturalWidth === 1 && img.naturalHeight === 1 && current === src) { return null; }
              if (!w || !h) {
                try {
                  var r = img.getBoundingClientRect();
                  if (r.width > 1 && r.height > 1) { w = w || Math.round(r.width); h = h || Math.round(r.height); }
                } catch (e) {}
              }
              if (w && w < 48) { return null; }
              if (h && h < 48) { return null; }
              var key = imgKey(src);
              if (seenImg[key]) { return null; }
              seenImg[key] = true;
              var b = { t: 'img', s: src };
              var alt = norm(img.getAttribute('alt'));
              if (alt) { b.a = alt.slice(0, 600); }
              if (w > 0) { b.w = Math.round(w); }
              if (h > 0) { b.h = Math.round(h); }
              return b;
            }
            function imageEmit(el) {
              var b = imageBlockFor(el);
              if (b) { emit(b); }
            }

            function figureBlock(el) {
              flush();
              var cap = el.querySelector('figcaption');
              var capText = cap ? norm(cap.innerText || cap.textContent).slice(0, 500) : '';
              var start = blocks.length;
              var savedSkip = skipEl;
              skipEl = cap;
              walkChildren(el);
              flush();
              skipEl = savedSkip;
              if (!capText || blocks.length <= start) { return; }
              var last = blocks[blocks.length - 1];
              if (last.t === 'img' && !last.c) { last.c = capText; }
              else if (last.t === 'tbl' && !last.cap) { last.cap = capText; }
              else { pushBlock({ t: 'p', c: [['i', [capText]]] }); }
            }

            function cellText(c) {
              return norm(c.innerText || c.textContent).slice(0, 400);
            }
            function tableBlock(el) {
              flush();
              var role = (el.getAttribute('role') || '').toLowerCase();
              var rows = el.rows || [];
              var matrix = [], maxCols = 0, totalLen = 0, cells = 0, i, j;
              for (i = 0; i < rows.length && i < 200 && cells < 2000; i++) {
                if (Date.now() > DEADLINE) { full = true; break; }
                var line = [], rc = rows[i].cells;
                for (j = 0; j < rc.length && j < 30; j++) {
                  var t = cellText(rc[j]);
                  line.push({ text: t, th: rc[j].localName === 'th' });
                  totalLen += t.length;
                  cells++;
                }
                if (line.length > maxCols) { maxCols = line.length; }
                matrix.push({ cells: line, head: rows[i].parentNode && rows[i].parentNode.localName === 'thead' });
              }
              var hasTh = !!el.querySelector('th');
              var avg = cells ? totalLen / cells : 0;
              var layout = role === 'presentation' || role === 'none' || !!el.querySelector('table') ||
                maxCols < 2 || matrix.length < 2 || (!hasTh && avg > 160);
              if (layout) { walkChildren(el); flush(); return; }
              if (dropLevel) { removed++; return; }
              var header = [], bodyRows = [];
              var start = 0;
              if (matrix.length && matrix[0].head) {
                while (start < matrix.length && matrix[start].head) { start++; }
                header = matrix[start - 1].cells.map(function (c) { return c.text; });
              } else if (matrix.length && matrix[0].cells.every(function (c) { return c.th; })) {
                header = matrix[0].cells.map(function (c) { return c.text; });
                start = 1;
              }
              var cols = Math.min(maxCols, 12);
              for (i = start; i < matrix.length && bodyRows.length < 100; i++) {
                var row = matrix[i].cells.map(function (c) { return c.text; }).slice(0, cols);
                while (row.length < cols) { row.push(''); }
                if (row.some(function (c) { return c; })) { bodyRows.push(row); }
              }
              header = header.slice(0, cols);
              while (header.length && header.length < cols) { header.push(''); }
              if (!bodyRows.length) { return; }
              var b = { t: 'tbl', h: header, r: bodyRows };
              if (el.caption) {
                var ct = norm(el.caption.textContent);
                if (ct) { b.cap = ct.slice(0, 300); }
              }
              emit(b);
            }

            function attachCaption(i) {
              var b = blocks[i], prev = blocks[i - 1];
              if (b && b.t === 'p' && prev && prev.t === 'img' && !prev.c) {
                var t = norm(plain(b.c)).slice(0, 400);
                if (t) { prev.c = t; blocks.pop(); }
              }
            }

            var walkDepth = 0;
            function walkChildren(node) {
              if (walkDepth >= 60) { bufText(node.textContent); return; }
              walkDepth++;
              for (var c = node.firstChild; c; c = c.nextSibling) {
                if (full) { break; }
                if (c.nodeType === 3) { bufText(c.nodeValue); }
                else if (c.nodeType === 1) { walkElement(c); }
              }
              walkDepth--;
            }
            function walkElement(el) {
              if (el === skipEl) { return; }
              if (Date.now() > DEADLINE) { full = true; return; }
              var tag = el.localName;
              var jk = junkKind(el);
              if (jk) {
                if (jk === 2) { countNoise(el); }
                return;
              }
              if (invisible(el)) { return; }
              if (/^h[1-6]$/.test(tag)) { flush(); heading(el, +tag.charAt(1)); return; }
              switch (tag) {
                case 'br': bufBreak(); return;
                case 'ul': case 'ol': flush(); listBlock(el, tag === 'ol'); return;
                case 'dl': flush(); defList(el); return;
                case 'blockquote':
                  flush();
                  var prevMode = mode;
                  mode = 'q';
                  walkChildren(el);
                  flush();
                  mode = prevMode;
                  return;
                case 'pre': flush(); codeBlock(el); return;
                case 'table': tableBlock(el); return;
                case 'figure': figureBlock(el); return;
                case 'picture': flush(); imageEmit(el); return;
                case 'img':
                  if (isEmojiImg(el)) { bufText(el.getAttribute('alt') || ''); return; }
                  flush();
                  imageEmit(el);
                  return;
                case 'hr': flush(); emit({ t: 'hr' }); return;
                case 'form':
                  if (el.querySelector('input:not([type="hidden"]),textarea,select') && (el.textContent || '').length < 800) {
                    countNoise(el);
                    return;
                  }
                  flush(); walkChildren(el); flush();
                  return;
              }
              if (BLOCK[tag]) {
                flush();
                var start = blocks.length;
                var cls = el.getAttribute('class') || '';
                walkChildren(el);
                flush();
                if (blocks.length === start + 1 && CAPTION_CLS.test(cls)) { attachCaption(start); }
                return;
              }
              if (el.firstElementChild && el.querySelector(BLOCK_SEL)) { walkChildren(el); return; }
              var tmp = [];
              inlineBody(el, tmp, 0);
              for (var i = 0; i < tmp.length; i++) { buf.push(tmp[i]); }
            }

            function blockText(b) {
              switch (b.t) {
                case 'h': case 'p': case 'q': return plain(b.c);
                case 'ul': case 'ol': return b.i.map(plain).join(' ');
                case 'code': return b.x;
                case 'tbl': return b.h.join(' ') + ' ' + b.r.map(function (r) { return r.join(' '); }).join(' ');
              }
              return '';
            }
            function countWords(list) {
              var n = 0;
              for (var i = 0; i < list.length; i++) {
                var t = blockText(list[i]);
                if (t) { n += (t.match(/\S+/g) || []).length; }
              }
              return n;
            }
            function finalize(list) {
              var out = [];
              for (var i = 0; i < list.length; i++) {
                if (list[i].t === 'hr' && (!out.length || out[out.length - 1].t === 'hr')) { continue; }
                out.push(list[i]);
              }
              while (out.length && (out[out.length - 1].t === 'hr' || out[out.length - 1].t === 'h')) {
                if (out[out.length - 1].t === 'h') { removed++; }
                out.pop();
              }
              return out;
            }
            function walkRoot(root) {
              blocks = []; buf = []; mode = 'p'; dropLevel = 0; removed = 0; full = false;
              seenImg = {}; lastKey = ''; skipEl = null; curSubs = null; walkDepth = 0;
              walkChildren(root);
              flush();
              return { blocks: finalize(blocks), removed: removed };
            }

            // ---- content root ----
            var ldMemo = new Map();
            function linkDensity(el) {
              var hit = ldMemo.get(el);
              if (hit !== undefined) { return hit; }
              var total = (el.textContent || '').length, ll = 0;
              var as = el.getElementsByTagName('a');
              for (var j = 0; j < as.length; j++) { ll += (as[j].textContent || '').length; }
              var d = total ? Math.min(1, ll / total) : 0;
              ldMemo.set(el, d);
              return d;
            }
            function semanticFallback() {
              var list = doc.querySelectorAll('article, main, [role="main"], [itemprop="articleBody"]');
              var best = null, bestLen = 0;
              for (var i = 0; i < list.length && i < 60; i++) {
                if (inJunk(list[i])) { continue; }
                var l = (list[i].textContent || '').length;
                if (l > bestLen) { best = list[i]; bestLen = l; }
              }
              return best || body;
            }
            function chooseRoot() {
              var scores = new Map();
              function classWeight(el) {
                var s = (el.getAttribute('class') || '') + ' ' + (el.getAttribute('id') || ''), w = 0;
                if (NEG_W.test(s)) { w -= 25; }
                if (POS_W.test(s)) { w += 25; }
                return w;
              }
              function init(el) {
                var s = classWeight(el), t = el.localName;
                if (t === 'div') { s += 5; }
                else if (t === 'pre' || t === 'td' || t === 'blockquote') { s += 3; }
                else if (t === 'address' || t === 'ol' || t === 'ul' || t === 'dl' || t === 'dd' || t === 'dt' || t === 'li' || t === 'form') { s -= 3; }
                else if (/^h[1-6]$/.test(t) || t === 'th') { s -= 5; }
                if (el.getAttribute('itemprop') === 'articleBody') { s += 40; }
                if (t === 'article') { s += 15; }
                if (t === 'main' || el.getAttribute('role') === 'main') { s += 15; }
                var it = el.getAttribute('itemtype');
                if (it && /Article|BlogPosting|Recipe|HowTo|Review/i.test(it)) { s += 20; }
                scores.set(el, s);
                return s;
              }
              function credit(start, len, text) {
                var commas = (text.match(/[,،、，]/g) || []).length;
                var sc = 1 + commas + Math.min(Math.floor(len / 100), 3);
                var anc = start;
                for (var lvl = 0; anc && lvl < 5 && anc !== body && anc !== html; lvl++, anc = anc.parentElement) {
                  var cur = scores.has(anc) ? scores.get(anc) : init(anc);
                  scores.set(anc, cur + sc / (lvl === 0 ? 1 : lvl === 1 ? 2 : lvl * 3));
                }
              }
              var paras = doc.querySelectorAll('p, pre, td');
              for (var i = 0; i < paras.length && i < 8000; i++) {
                if ((i & 63) === 63 && Date.now() > SCORE_DEADLINE) { break; }
                var p = paras[i];
                var text = p.textContent || '';
                var len = text.trim().length;
                if (len < 25 || inJunk(p)) { continue; }
                credit(p.parentElement, len, text);
              }
              if (scores.size === 0) {
                var divs = doc.querySelectorAll('div, section, article, main');
                for (var d = 0; d < divs.length && d < 3000; d++) {
                  if ((d & 63) === 63 && Date.now() > SCORE_DEADLINE) { break; }
                  var direct = '';
                  for (var c = divs[d].firstChild; c; c = c.nextSibling) {
                    if (c.nodeType === 3) { direct += c.nodeValue; }
                  }
                  var dl = direct.trim().length;
                  if (dl >= 80 && !inJunk(divs[d])) { credit(divs[d], dl, direct); }
                }
              }
              var sem = doc.querySelectorAll('article, main, [role="main"], [itemprop="articleBody"]');
              for (var s = 0; s < sem.length && s < 60; s++) {
                var el = sem[s];
                if (el === body || inJunk(el)) { continue; }
                var tl = (el.textContent || '').length;
                if (tl < 200) { continue; }
                if (!scores.has(el)) { scores.set(el, init(el) + Math.min(tl / 100, 30)); }
              }
              if (!scores.size) { return semanticFallback(); }

              var arr = [];
              scores.forEach(function (v, node) { arr.push([node, v]); });
              arr.sort(function (a, b) { return b[1] - a[1]; });
              var best = null, bestAdj = -Infinity;
              for (var k = 0; k < arr.length && k < 8; k++) {
                var adj = arr[k][1] * (1 - linkDensity(arr[k][0]));
                if (adj > bestAdj) { bestAdj = adj; best = arr[k][0]; }
              }
              if (!best) { return semanticFallback(); }

              var lastScore = bestAdj, threshold = lastScore / 3;
              var parent = best.parentElement;
              while (parent && parent !== body && parent !== html) {
                if (!scores.has(parent)) { parent = parent.parentElement; continue; }
                var ps = scores.get(parent) * (1 - linkDensity(parent));
                if (ps < threshold) { break; }
                if (ps > lastScore) { best = parent; break; }
                lastScore = ps;
                parent = parent.parentElement;
              }
              return best;
            }

            // ---- metadata ----
            var metas = Object.create(null);
            (function () {
              var ml = doc.getElementsByTagName('meta');
              var attrs = ['property', 'name', 'itemprop', 'http-equiv'];
              for (var i = 0; i < ml.length; i++) {
                var content = ml[i].getAttribute('content');
                if (!content) { continue; }
                for (var a = 0; a < attrs.length; a++) {
                  var k = (ml[i].getAttribute(attrs[a]) || '').toLowerCase();
                  if (k && !(k in metas)) { metas[k] = norm(content); }
                }
              }
            })();
            function metaFirst(keys) {
              for (var i = 0; i < keys.length; i++) {
                var v = metas[keys[i]];
                if (v) { return v; }
              }
              return '';
            }

            // ---- structured data ----
            var PRIORITY_TYPE = /^(?:recipe|howto|product|review|faqpage|qapage|event|discussionforumposting)$/;
            var ARTICLE_TYPE = /article|blogposting|posting$/;
            var NESTED_OK = /^(?:recipe|howto|product|review|faqpage|qapage|event)$/;
            function typeName(t) { return String(t).replace(/^.*[\/#]/, '').toLowerCase(); }
            var sdTypes = [], sdSeen = {}, sdItems = [], sdBytes = 0, ldObjects = [];
            function noteType(t) {
              if (t && !sdSeen[t]) { sdSeen[t] = true; sdTypes.push(t); }
            }
            function typesOf(node) {
              var t = node['@type'];
              if (!t) { return []; }
              return (Array.isArray(t) ? t : [t]).filter(function (x) { return typeof x === 'string'; }).map(typeName);
            }
            function noteNested(node, depth) {
              if (!node || typeof node !== 'object' || depth > 4) { return; }
              if (Array.isArray(node)) {
                for (var i = 0; i < node.length && i < 60; i++) { noteNested(node[i], depth + 1); }
                return;
              }
              typesOf(node).forEach(function (t) { if (NESTED_OK.test(t)) { noteType(t); } });
              for (var k in node) {
                if (Object.prototype.hasOwnProperty.call(node, k) && k.charAt(0) !== '@') { noteNested(node[k], depth + 1); }
              }
            }
            function collectLd(node, depth, out) {
              if (!node || typeof node !== 'object' || depth > 8) { return; }
              if (Array.isArray(node)) {
                for (var i = 0; i < node.length && i < 200; i++) { collectLd(node[i], depth + 1, out); }
                return;
              }
              var graph = node['@graph'];
              var copy = node;
              if (graph) {
                collectLd(graph, depth + 1, out);
                if (!node['@type']) { return; }
                copy = {};
                for (var k in node) { if (Object.prototype.hasOwnProperty.call(node, k) && k !== '@graph') { copy[k] = node[k]; } }
              }
              if (copy['@type']) { out.push(copy); }
            }
            function addSdItem(obj, rank) {
              var s;
              try { s = JSON.stringify(obj); } catch (e) { return; }
              if (!s || s.length > 120000) { return; }
              if (sdItems.length >= 40 || sdBytes + s.length > 200000) { return; }
              sdBytes += s.length;
              sdItems.push({ s: s, r: rank });
            }
            function rankOf(types) {
              for (var i = 0; i < types.length; i++) { if (PRIORITY_TYPE.test(types[i])) { return 0; } }
              for (var j = 0; j < types.length; j++) { if (ARTICLE_TYPE.test(types[j])) { return 1; } }
              return 2;
            }
            function microValue(p) {
              var t = p.localName, v;
              if (t === 'meta') { return p.getAttribute('content') || ''; }
              if (t === 'a' || t === 'link' || t === 'area') {
                v = p.getAttribute('href');
                return v ? (resolve(v) || v) : norm(p.textContent).slice(0, 2000);
              }
              if (t === 'img' || t === 'audio' || t === 'video' || t === 'source' || t === 'embed' || t === 'iframe') {
                return resolve(p.getAttribute('src')) || '';
              }
              if (t === 'time') { return p.getAttribute('datetime') || norm(p.textContent); }
              if (t === 'data' || t === 'meter') { return p.getAttribute('value') || norm(p.textContent); }
              return p.getAttribute('content') || norm(p.textContent).slice(0, 2000);
            }
            function microObj(el, type, depth) {
              var o = {};
              if (type) { o['@type'] = type; }
              var props = el.querySelectorAll('[itemprop]'), n = 0;
              for (var i = 0; i < props.length && i < 600 && n < 300; i++) {
                if ((i & 31) === 31 && Date.now() > SD_DEADLINE) { break; }
                var p = props[i];
                var owner = p.parentElement ? p.parentElement.closest('[itemscope]') : null;
                if (owner !== el) { continue; }
                n++;
                var val;
                if (p.hasAttribute('itemscope')) {
                  if (depth >= 4) { continue; }
                  var tt = (p.getAttribute('itemtype') || '').split(/\s+/)[0].replace(/^.*[\/#]/, '');
                  val = microObj(p, tt, depth + 1);
                } else {
                  val = microValue(p);
                }
                if (val === undefined || val === '') { continue; }
                var names = (p.getAttribute('itemprop') || '').split(/\s+/);
                for (var q = 0; q < names.length; q++) {
                  var name = names[q];
                  if (!name || name.charAt(0) === '_') { continue; }
                  if (Object.prototype.hasOwnProperty.call(o, name)) {
                    if (!Array.isArray(o[name])) { o[name] = [o[name]]; }
                    o[name].push(val);
                  } else {
                    o[name] = val;
                  }
                }
              }
              return o;
            }
            function collectStructuredData() {
              var scripts = doc.querySelectorAll('script[type*="ld+json" i]');
              var parsedBytes = 0;
              for (var i = 0; i < scripts.length && i < 30; i++) {
                if (Date.now() > SD_DEADLINE || parsedBytes > 1000000) { break; }
                var rawText = scripts[i].textContent || '';
                if (rawText.length > 400000) { continue; }
                parsedBytes += rawText.length;
                var raw = rawText.replace(/^\s*(?:<!--|\/\/<!\[CDATA\[)/, '').replace(/(?:-->|\/\/\]\]>)\s*$/, '').trim();
                if (!raw) { continue; }
                var parsed;
                try { parsed = JSON.parse(raw); } catch (e) { continue; }
                var objs = [];
                collectLd(parsed, 0, objs);
                for (var j = 0; j < objs.length; j++) {
                  var types = typesOf(objs[j]);
                  types.forEach(noteType);
                  noteNested(objs[j], 0);
                  ldObjects.push(objs[j]);
                  addSdItem(objs[j], rankOf(types));
                }
              }
              var ldSeen = {};
              for (var key in sdSeen) { ldSeen[key] = true; }
              var scopes = doc.querySelectorAll('[itemscope][itemtype]');
              var microRe = /schema\.org\/(Recipe|HowTo|Product|Review|FAQPage|QAPage|Event)\s*$/i;
              function microType(el) {
                var toks = (el.getAttribute('itemtype') || '').split(/\s+/);
                for (var t = 0; t < toks.length; t++) {
                  var m = microRe.exec(toks[t]);
                  if (m) { return m[1]; }
                }
                return null;
              }
              for (var s = 0; s < scopes.length && s < 40; s++) {
                if (Date.now() > SD_DEADLINE) { break; }
                var name = microType(scopes[s]);
                if (!name || ldSeen[name.toLowerCase()]) { continue; }
                var up = scopes[s].parentElement ? scopes[s].parentElement.closest('[itemscope]') : null;
                if (up && microType(up)) { continue; }
                var obj = microObj(scopes[s], name, 0);
                noteType(name.toLowerCase());
                noteNested(obj, 0);
                addSdItem(obj, rankOf([name.toLowerCase()]));
              }
              var ordered = sdItems.map(function (it, idx) { return { it: it, idx: idx }; });
              ordered.sort(function (a, b) { return a.it.r - b.it.r || a.idx - b.idx; });
              return ordered.map(function (o) { return o.it.s; });
            }

            function ldValue(prop) {
              for (var i = 0; i < ldObjects.length; i++) {
                if (ldObjects[i][prop]) { return ldObjects[i][prop]; }
              }
              return null;
            }
            function ldNames(v) {
              if (!v) { return []; }
              if (typeof v === 'string') { return [v]; }
              if (Array.isArray(v)) {
                var out = [];
                v.forEach(function (x) { out = out.concat(ldNames(x)); });
                return out;
              }
              return v.name ? ldNames(v.name) : [];
            }

            // ---- title, byline, dates ----
            var rootEl = chooseRoot();
            var sdItemsJson = safe(collectStructuredData, []);

            var siteName = metaFirst(['og:site_name']);
            var appName = metaFirst(['application-name', 'apple-mobile-web-app-title']);
            var strippedSite = '';
            // registrable label: en.wikipedia.org -> wikipedia, www.bbc.co.uk -> bbc
            var hostToken = (function () {
              var labels = (location.hostname || '').replace(/^www\./, '').split('.');
              if (labels.length === 1) { return labels[0]; }
              var n = labels.length;
              if (n >= 3 && labels[n - 1].length === 2 && /^(?:co|com|org|net|gov|ac|edu)$/.test(labels[n - 2])) { return labels[n - 3]; }
              return labels[n - 2];
            })();
            function sameSite(part) {
              var a = keyOf(part);
              if (!a) { return false; }
              var names = [siteName, appName, hostToken.length >= 3 ? hostToken : ''];
              for (var i = 0; i < names.length; i++) {
                var b = keyOf(names[i]);
                if (!b) { continue; }
                if (a === b || a.indexOf(b) >= 0 || (b.indexOf(a) >= 0 && a.length >= 4)) { return true; }
              }
              return false;
            }
            function stripSite(t) {
              if (!t) { return t; }
              var tokens = t.split(/(\s+(?:\||–|—|·|•|-|::|»)\s+)/);
              if (tokens.length < 3) { return t; }
              var removed = '', rest;
              if (sameSite(tokens[tokens.length - 1])) {
                removed = tokens[tokens.length - 1];
                rest = tokens.slice(0, -2);
              } else if (sameSite(tokens[0])) {
                removed = tokens[0];
                rest = tokens.slice(2);
              } else {
                return t;
              }
              var out = norm(rest.join(''));
              if (out.length < 3) { return t; }
              if (!strippedSite) { strippedSite = norm(removed); }
              return out;
            }

            var docTitle = norm(doc.title);
            var h1El = rootEl.querySelector('h1') || doc.querySelector('article h1, main h1') || doc.querySelector('h1');
            var h1Text = h1El ? norm(h1El.textContent) : '';
            if (h1Text.length < 3 || h1Text.length > 250) { h1Text = ''; }
            var titleCand = metaFirst(['og:title', 'twitter:title']);
            if (!titleCand) {
              titleCand = (h1Text && docTitle.toLowerCase().indexOf(h1Text.toLowerCase()) >= 0) ? h1Text : (docTitle || h1Text);
            }
            var title = stripSite(titleCand);
            if (h1Text && keyOf(h1Text) === keyOf(title)) { title = h1Text; }
            stripSite(docTitle);
            if (!siteName) { siteName = strippedSite || appName; }
            [title, titleCand, docTitle, stripSite(docTitle), h1Text].forEach(function (t) {
              var k = keyOf(t);
              if (k) { titleKeys[k] = true; }
            });

            function cleanByline(t) {
              t = norm(t).replace(/^(?:written\s+)?by[:\s]+/i, '').replace(/\s*[|•·].*$/, '').trim();
              if (t.length < 2 || t.length > 100 || /^https?:/i.test(t) || t.charAt(0) === '@') { return ''; }
              if ((t.match(/\S+/g) || []).length > 12) { return ''; }
              return t;
            }
            function findByline() {
              var m = cleanByline(metaFirst(['author', 'article:author', 'parsely-author', 'dc.creator', 'sailthru.author', 'byl']));
              if (m) { return m; }
              var ld = ldNames(ldValue('author'));
              for (var i = 0; i < ld.length; i++) {
                var l = cleanByline(ld[i]);
                if (l) { return l; }
              }
              var sels = ['[rel~="author"]', '[itemprop="author"]',
                '.byline, .author, [class*="byline"], [class*="author-name"], [class*="authorName"], [data-testid*="byline"]'];
              for (var s = 0; s < sels.length; s++) {
                var list = doc.querySelectorAll(sels[s]);
                for (var j = 0; j < list.length && j < 20; j++) {
                  var el = list[j];
                  if (el.closest('[id*="comment" i], [class*="comment" i]')) { continue; }
                  var nameEl = el.querySelector('[itemprop="name"]') || el;
                  var t = cleanByline(el.localName === 'meta' ? el.getAttribute('content') : nameEl.textContent);
                  if (t) { return t; }
                }
              }
              return '';
            }
            var byline = safe(findByline, '');
            if (byline) { bylineKey = keyOf(byline); }

            function validDate(s) {
              s = norm(s);
              if (!s || s.length > 60) { return ''; }
              return (!isNaN(Date.parse(s)) || /^\d{4}(?:-\d{2}){0,2}/.test(s)) ? s : '';
            }
            function findPublished() {
              var m = validDate(metaFirst(['article:published_time', 'og:article:published_time', 'datepublished', 'pubdate',
                'publishdate', 'publish-date', 'date', 'dc.date.issued', 'dc.date', 'parsely-pub-date', 'sailthru.date']));
              if (m) { return m; }
              var ld = ldValue('datePublished');
              if (typeof ld === 'string' && validDate(ld)) { return validDate(ld); }
              var sels = ['time[itemprop="datePublished"][datetime]', 'time[pubdate][datetime]', 'time[datetime]'];
              for (var s = 0; s < sels.length; s++) {
                var el = rootEl.querySelector(sels[s]) || doc.querySelector(sels[s]);
                if (el) {
                  var v = validDate(el.getAttribute('datetime'));
                  if (v) { return v; }
                }
              }
              return '';
            }
            var published = safe(findPublished, '');

            var lang = (html.getAttribute('lang') || body.getAttribute('lang') || metaFirst(['content-language', 'og:locale']))
              .replace(/_/g, '-').trim();
            if (lang.length > 35) { lang = ''; }
            var rtl = safe(function () {
              if ((html.getAttribute('dir') || '').toLowerCase() === 'rtl' || (body.getAttribute('dir') || '').toLowerCase() === 'rtl') { return true; }
              return win.getComputedStyle(rootEl).direction === 'rtl';
            }, false);

            var excerptText = metaFirst(['description', 'og:description', 'twitter:description']).slice(0, 500);

            // ---- walk ----
            var res = walkRoot(rootEl);
            if (rootEl !== body && countWords(res.blocks) < 60) {
              var alt = walkRoot(body);
              if (countWords(alt.blocks) > countWords(res.blocks)) { res = alt; }
            }

            // ---- lead image ----
            var lead = safe(function () {
              var src = webUrl(metaFirst(['og:image:secure_url', 'og:image', 'twitter:image', 'twitter:image:src']));
              if (!src) {
                var ldImg = ldValue('image');
                var first = Array.isArray(ldImg) ? ldImg[0] : ldImg;
                if (first && typeof first === 'object') { first = first.url; }
                if (typeof first === 'string') { src = webUrl(first); }
              }
              if (!src) { return null; }
              var k = imgKey(src);
              for (var i = 0; i < res.blocks.length; i++) {
                if (res.blocks[i].t === 'img' && imgKey(res.blocks[i].s) === k) { return null; }
              }
              var o = { s: src };
              var a = norm(metaFirst(['og:image:alt', 'twitter:image:alt']));
              if (a) { o.a = a.slice(0, 600); }
              return o;
            }, null);

            var result = {
              v: 1,
              url: location.href,
              title: title || '',
              blocks: res.blocks,
              sd: { types: sdTypes, items: sdItemsJson },
              removed: res.removed
            };
            var siteOut = siteName || '';
            if (siteOut) { result.site = siteOut; }
            if (byline) { result.byline = byline; }
            if (published) { result.pub = published; }
            if (lang) { result.lang = lang; }
            if (rtl) { result.rtl = true; }
            if (lead) { result.lead = lead; }
            if (excerptText) { result.excerpt = excerptText; }
            return result;
          }
          try { return run(); } catch (e) { return null; }
        })()
        """#
    }
}
