extension OrbitInspectAgent {
    // reads the head the way a crawler does. read-only: nothing is evaluated, written to the page or kept.
    static let metadataSource = ##"""

      var meta_timer = null;
      var meta_observer = null;
      var meta_watching = false;
      var meta_last = "";
      var META_JSONLD_LIMIT = 200000;
      var META_JSONLD_TOTAL = 800000;

      function meta_clip(text, limit) {
        text = String(text === null || text === undefined ? "" : text);
        return text.length > limit ? text.slice(0, limit) : text;
      }

      function meta_attr(el, name) {
        var value = el.getAttribute(name);
        return value === null ? "" : String(value);
      }

      function meta_html(el) {
        try { return meta_clip(el.outerHTML, 600); } catch (e) { return ""; }
      }

      function meta_absolute(raw) {
        try { return new URL(raw, document.baseURI).href; } catch (e) { return String(raw); }
      }

      function meta_collapse(text) {
        return String(text || "").replace(/\s+/g, " ").trim();
      }

      function meta_firstParagraph() {
        var list = document.querySelectorAll("p");
        for (var index = 0; index < list.length && index < 80; index++) {
          var el = list[index];
          if (isOurs(el)) { continue; }
          var text = meta_collapse(el.innerText || el.textContent);
          if (text.length < 25) { continue; }
          if (el.closest && el.closest("nav,footer,aside,[hidden],[aria-hidden='true'],[role='navigation'],noscript,template")) { continue; }
          var style = getComputedStyle(el);
          if (style.display === "none" || style.visibility === "hidden") { continue; }
          if (!el.getClientRects().length) { continue; }
          return text.slice(0, 300);
        }
        return "";
      }

      function meta_snapshot() {
        var out = { t: "meta.snapshot", url: "", documentURL: "", redirectCount: 0, title: "", titleCount: 0, titleLength: 0 };
        try { out.url = String(location.href); } catch (e) {}
        out.documentURL = out.url;
        try {
          var nav = performance.getEntriesByType && performance.getEntriesByType("navigation")[0];
          if (nav && nav.name) { out.documentURL = String(nav.name); }
          if (nav && typeof nav.redirectCount === "number") { out.redirectCount = nav.redirectCount; }
        } catch (e) {}

        try { out.title = meta_clip(document.title, 2000); } catch (e) {}
        try {
          var titles = document.head ? document.head.querySelectorAll("title") : [];
          out.titleCount = titles.length;
          out.titleLength = titles.length ? String(titles[0].textContent || "").length : 0;
        } catch (e) {}

        out.metas = [];
        try {
          Array.prototype.forEach.call(document.head ? document.head.querySelectorAll("meta") : [], function (el) {
            if (out.metas.length >= 300) { return; }
            var content = el.getAttribute("content");
            out.metas.push({
              name: meta_clip(meta_attr(el, "name"), 200),
              property: meta_clip(meta_attr(el, "property"), 200),
              equiv: meta_clip(meta_attr(el, "http-equiv"), 200),
              itemprop: meta_clip(meta_attr(el, "itemprop"), 200),
              charset: meta_clip(meta_attr(el, "charset"), 80),
              content: content === null ? null : meta_clip(content, 2000),
              media: meta_clip(meta_attr(el, "media"), 200),
              html: meta_html(el)
            });
          });
        } catch (e) {}

        out.links = [];
        try {
          Array.prototype.forEach.call(document.head ? document.head.querySelectorAll("link") : [], function (el) {
            if (out.links.length >= 300) { return; }
            var raw = meta_attr(el, "href");
            out.links.push({
              rel: meta_clip(meta_attr(el, "rel"), 200),
              raw: meta_clip(raw, 2000),
              href: raw ? meta_clip(meta_absolute(raw), 2000) : "",
              hreflang: meta_clip(meta_attr(el, "hreflang"), 80),
              sizes: meta_clip(meta_attr(el, "sizes"), 200),
              type: meta_clip(meta_attr(el, "type"), 200),
              media: meta_clip(meta_attr(el, "media"), 200),
              as: meta_clip(meta_attr(el, "as"), 80),
              cors: el.hasAttribute("crossorigin") ? (meta_attr(el, "crossorigin") || "anonymous") : "",
              html: meta_html(el)
            });
          });
        } catch (e) {}

        out.bases = [];
        try {
          Array.prototype.forEach.call(document.querySelectorAll("base[href]"), function (el) {
            if (out.bases.length < 5) { out.bases.push(meta_clip(meta_attr(el, "href"), 2000)); }
          });
        } catch (e) {}

        out.lang = "";
        out.dir = "";
        try {
          var root = document.documentElement;
          out.lang = meta_clip(root ? meta_attr(root, "lang") : "", 80);
          out.dir = meta_clip(root ? meta_attr(root, "dir") : "", 20);
        } catch (e) {}

        out.jsonld = [];
        try {
          var budget = META_JSONLD_TOTAL;
          Array.prototype.forEach.call(document.querySelectorAll("script[type]"), function (el) {
            if (out.jsonld.length >= 20 || budget <= 0) { return; }
            if (meta_attr(el, "type").trim().toLowerCase() !== "application/ld+json") { return; }
            var text = String(el.textContent || "");
            var truncated = text.length > META_JSONLD_LIMIT;
            if (truncated) { text = text.slice(0, META_JSONLD_LIMIT); }
            budget -= text.length;
            out.jsonld.push({ text: text, truncated: truncated });
          });
        } catch (e) {}

        out.microdata = 0;
        try { out.microdata = document.querySelectorAll("[itemtype]").length; } catch (e) {}

        out.characterSet = "";
        out.contentType = "";
        out.compatMode = "";
        out.doctype = false;
        try {
          out.characterSet = String(document.characterSet || "");
          out.contentType = String(document.contentType || "");
          out.compatMode = String(document.compatMode || "");
          out.doctype = !!document.doctype;
        } catch (e) {}

        out.headNoscript = false;
        try { out.headNoscript = !!(document.head && document.head.querySelector("noscript")); } catch (e) {}

        // crawlers read the head only: a tag in the body is lost, often after an invalid element.
        out.metasInBody = 0;
        try {
          out.metasInBody = document.body ? document.body.querySelectorAll("meta[name],meta[property],link[rel~='canonical']").length : 0;
        } catch (e) {}

        out.h1 = [];
        try {
          Array.prototype.forEach.call(document.querySelectorAll("h1"), function (el) {
            if (out.h1.length >= 4 || isOurs(el)) { return; }
            var text = meta_collapse(el.innerText || el.textContent);
            if (text) { out.h1.push(text.slice(0, 300)); }
          });
        } catch (e) {}

        out.paragraph = "";
        try { out.paragraph = meta_firstParagraph(); } catch (e) {}

        out.themeColors = [];
        try {
          out.metas.forEach(function (entry) {
            if (entry.name.toLowerCase() === "theme-color") { out.themeColors.push({ content: entry.content || "", media: entry.media }); }
          });
        } catch (e) {}

        out.bg = "";
        try {
          var paint = getComputedStyle(document.body || document.documentElement).backgroundColor;
          if (!paint || paint === "transparent" || /,\s*0\)$/.test(paint)) { paint = getComputedStyle(document.documentElement).backgroundColor; }
          out.bg = String(paint || "");
        } catch (e) {}

        return out;
      }

      // an explicit request always posts; the watcher posts only on a change, so an idle page is cheap.
      function meta_post(force) {
        var out = meta_snapshot();
        var signature = "";
        try { signature = JSON.stringify(out); } catch (e) {}
        if (!force && signature && signature === meta_last) { return; }
        meta_last = signature;
        post(out);
      }

      function meta_schedule() {
        if (!meta_watching) { return; }
        if (meta_timer) { clearTimeout(meta_timer); }
        meta_timer = setTimeout(function () {
          meta_timer = null;
          if (!meta_watching) { return; }
          try { meta_post(false); } catch (e) {}
        }, 400);
      }

      function meta_startWatch() {
        if (meta_watching) { return; }
        meta_watching = true;
        try {
          if (typeof MutationObserver !== "function") { return; }
          meta_observer = new MutationObserver(meta_schedule);
          meta_observer.observe(document.head || document.documentElement, {
            childList: true, subtree: true, characterData: true, attributes: true,
            attributeFilter: ["content", "href", "rel", "name", "property", "sizes", "hreflang", "media", "type", "charset"]
          });
          meta_observer.observe(document.documentElement, { attributes: true, attributeFilter: ["lang", "dir"] });
        } catch (e) {}
      }

      function meta_stopWatch() {
        meta_watching = false;
        if (meta_timer) { clearTimeout(meta_timer); meta_timer = null; }
        if (meta_observer) {
          try { meta_observer.disconnect(); } catch (e) {}
          meta_observer = null;
        }
      }

      var meta_listening = false;

      inits.push(function () {
        disposers.push(meta_stopWatch);
        // the listeners cost nothing and are never disposed, so a re-run only skips this.
        if (meta_listening) { return; }
        meta_listening = true;
        window.addEventListener("load", meta_schedule);
        document.addEventListener("DOMContentLoaded", meta_schedule);
      });
      navHooks.push(meta_schedule);

      ops["meta.collect"] = function () { meta_post(true); };
      ops["meta.watch"] = function (message) {
        if (message.on) { meta_startWatch(); } else { meta_stopWatch(); }
      };
    """##
}
