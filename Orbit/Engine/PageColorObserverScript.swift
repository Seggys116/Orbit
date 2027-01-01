import Foundation

public enum PageColorObserverScript {

    public static let channelName = "orbitPageColor"

    public static let scriptID = UUID(uuidString: "B7C4D2E1-5A83-4F16-9C0D-2E7A46B18F30")!

    public static let minimumPostInterval: Duration = .milliseconds(250)

    /// When the page is read again after something that may have changed its colour, counted from that moment. After the last one nothing runs until the next such event.
    public static let settleReReadDelays: [Duration] = [.milliseconds(300), .seconds(1), .seconds(3), .seconds(8)]

    public static let scrollQuietInterval: Duration = .milliseconds(150)

    // MARK: - Source

    public static let bridgePostExpression =
        "__orbitPost('\(channelName)', JSON.stringify(payload))"

    static func milliseconds(_ duration: Duration) -> Int {
        Int(duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000)
    }

    public static func source(postExpression: String) -> String {
        let minimumPostIntervalMS = milliseconds(minimumPostInterval)
        let settleDelaysMS = settleReReadDelays.map { String(milliseconds($0)) }.joined(separator: ", ")
        let scrollQuietMS = milliseconds(scrollQuietInterval)

        return """
        (function() {
          var __orbitInstalledKey = Symbol.for('__orbitPageColorObserverInstalled');
          if (window[__orbitInstalledKey]) { return; }
          window[__orbitInstalledKey] = true;

          // Captured now, before the engine deletes the global binding.
          var __orbitPost = window.__orbitPostMessage;

        \(PageThemeColorScript.resolverSource)

          var MINIMUM_POST_INTERVAL_MS = \(minimumPostIntervalMS);
          var SETTLE_DELAYS_MS = [\(settleDelaysMS)];
          var SCROLL_QUIET_MS = \(scrollQuietMS);

          // undefined, not null: null is a real postable answer.
          var lastPostedColor;
          var lastPostedDocument;
          var lastPostTime = 0;
          var pendingTimer = null;
          var scrollTimer = null;
          var lastScrollEvent = null;
          var settleTimer = null;
          var mediaQueryLists = [];

          function post(payload) {
            try { \(postExpression); } catch (e) {}
          }

          function evaluateAndPost() {
            pendingTimer = null;
            lastPostTime = Date.now();
            var reading;
            try { reading = __orbitReadPageColor(); } catch (e) { return; }
            if (!reading) { return; }
            // "No colour yet" while still parsing would flash the chrome to its fallback.
            if (reading.color === null && !reading.ready) { return; }
            if (reading.color === lastPostedColor && reading.document === lastPostedDocument) { return; }
            lastPostedColor = reading.color;
            lastPostedDocument = reading.document;
            post({ color: reading.color, document: reading.document, ready: reading.ready });
          }

          function schedule() {
            if (pendingTimer !== null) { return; }
            var elapsed = Date.now() - lastPostTime;
            var delay = elapsed >= MINIMUM_POST_INTERVAL_MS ? 0 : (MINIMUM_POST_INTERVAL_MS - elapsed);
            pendingTimer = setTimeout(evaluateAndPost, delay);
          }

          function scheduleAfterScrollSettles(event) {
            if (event && event === lastScrollEvent) { return; }
            lastScrollEvent = event;
            if (scrollTimer !== null) { clearTimeout(scrollTimer); }
            scrollTimer = setTimeout(function() {
              scrollTimer = null;
              schedule();
            }, SCROLL_QUIET_MS);
          }

          function stopSettling() {
            if (settleTimer !== null) { clearTimeout(settleTimer); settleTimer = null; }
          }

          function armSettleStep(step) {
            if (step >= SETTLE_DELAYS_MS.length) { return; }
            var elapsed = step === 0 ? 0 : SETTLE_DELAYS_MS[step - 1];
            settleTimer = setTimeout(function() {
              settleTimer = null;
              schedule();
              armSettleStep(step + 1);
            }, SETTLE_DELAYS_MS[step] - elapsed);
          }

          // A hidden page has no chrome to colour; becoming visible starts this again.
          function settle() {
            stopSettling();
            if (!document.hidden) { armSettleStep(0); }
          }

          function scheduleAndSettle() {
            schedule();
            settle();
          }

          function settleAfterInput(event) {
            if (event.isTrusted) { settle(); }
          }

          function scheduleIfPaintedRoot(event) {
            if (event.target === document.documentElement || event.target === document.body) { schedule(); }
          }

          function refreshMediaQueryListeners() {
            for (var i = 0; i < mediaQueryLists.length; i++) {
              try { mediaQueryLists[i].removeEventListener('change', schedule); } catch (e) {}
            }
            mediaQueryLists = [];
            if (!window.matchMedia) { return; }
            var queries = ['(prefers-color-scheme: dark)'].concat(__orbitDeclaredMediaQueries());
            for (var j = 0; j < queries.length; j++) {
              try {
                var list = window.matchMedia(queries[j]);
                list.addEventListener('change', schedule);
                mediaQueryLists.push(list);
              } catch (e) {}
            }
          }

          // <html>/<body> watched for their own attributes only; a subtree observer there fires on every DOM write.
          var UNPAINTED = /^(title|script|noscript|template)$/;

          function canRepaint(node) {
            return node.nodeType === 1 && !UNPAINTED.test(node.localName);
          }

          // titles and injected scripts churn <head> without being able to change a colour
          function headChangeCanRepaint(record) {
            var name = record.target.localName;
            if (record.type === 'attributes') { return name === 'meta' || name === 'link' || name === 'style'; }
            if (name === 'style') { return true; }
            if (UNPAINTED.test(name)) { return false; }
            return Array.prototype.some.call(record.addedNodes, canRepaint)
              || Array.prototype.some.call(record.removedNodes, canRepaint);
          }

          var headObserver = new MutationObserver(function(records) {
            if (!records.some(headChangeCanRepaint)) { return; }
            refreshMediaQueryListeners();
            schedule();
          });
          var rootObserver = new MutationObserver(schedule);

          function observeDocument() {
            try {
              if (document.head) {
                headObserver.observe(document.head, {
                  childList: true,
                  subtree: true,
                  attributes: true,
                  attributeFilter: ['content', 'media', 'name']
                });
              }
            } catch (e) {}
            // No attributeFilter: dark-mode toggles use class/style/data-theme/etc.; an enumerated list is always incomplete.
            try {
              if (document.documentElement) {
                rootObserver.observe(document.documentElement, { attributes: true });
              }
            } catch (e) {}
            try {
              if (document.body) {
                rootObserver.observe(document.body, { attributes: true });
              }
            } catch (e) {}
          }

          function resubscribe() {
            observeDocument();
            refreshMediaQueryListeners();
            schedule();
          }

          document.addEventListener('readystatechange', resubscribe, true);
          document.addEventListener('DOMContentLoaded', resubscribe, true);
          window.addEventListener('load', function() {
            resubscribe();
            settle();
          });
          window.addEventListener('pageshow', scheduleAndSettle);

          window.addEventListener('resize', schedule);

          // capture: true because scroll doesn't bubble. window as well as
          // document: some pages scroll the viewport without a document target.
          document.addEventListener('scroll', scheduleAfterScrollSettles, { passive: true, capture: true });
          window.addEventListener('scroll', scheduleAfterScrollSettles, { passive: true, capture: true });

          // pushState/replaceState are left unwrapped (a patched native fn fails anti-bot's toString() check); navigatesuccess, or the input behind the route change, covers them.
          window.addEventListener('popstate', scheduleAndSettle);
          window.addEventListener('hashchange', scheduleAndSettle);
          try {
            if (window.navigation) { window.navigation.addEventListener('navigatesuccess', scheduleAndSettle); }
          } catch (e) {}

          document.addEventListener('click', settleAfterInput, { passive: true, capture: true });
          document.addEventListener('keyup', settleAfterInput, { passive: true, capture: true });

          document.addEventListener('transitionend', scheduleIfPaintedRoot, { passive: true, capture: true });
          document.addEventListener('animationend', scheduleIfPaintedRoot, { passive: true, capture: true });

          document.addEventListener('visibilitychange', function() {
            if (document.hidden) { stopSettling(); } else { scheduleAndSettle(); }
          });

          resubscribe();
          settle();
        })();
        """
    }

    public static var userScript: UserScript {
        UserScript(
            id: scriptID,
            kind: .javaScript,
            source: source(postExpression: bridgePostExpression),
            injectionTime: .documentStart,
            matchPatterns: ["<all_urls>"],
            // An ad iframe reporting its own background as the page's colour would be actively wrong.
            allFrames: false
        )
    }

    // MARK: - Decoding

    public static func decode(_ raw: Any?) -> PageThemeColorScript.Reading? {
        PageThemeColorScript.decode(raw)
    }

    public static func decode(payloadJSON json: String) -> PageThemeColorScript.Reading? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        else { return nil }
        return PageThemeColorScript.decode(object)
    }
}
