import WebKit

enum FloatingVideoScript {
    static let world = WKContentWorld.world(name: PictureInPicturePlayerScript.worldName)
    static let message = PictureInPicturePlayerScript.messageName

    static let observe = #"""
    (() => {
      const send = body => window.webkit.messageHandlers.\#(message).postMessage(body);
      const videos = new Map();
      const ids = new WeakMap();
      const eligible = new WeakSet();
      const token = () => crypto.getRandomValues(new Uint32Array(4)).join('-');
      const visible = el => el.checkVisibility({opacityProperty: true, visibilityProperty: true});
      const number = n => Number.isFinite(n) ? n : null;
      function project(box) {
        if (window !== top) {
          parent.postMessage({orbitVideoBox: box}, '*');
          return;
        }
        const view = visualViewport;
        send({box: box.id, x: box.x - view.offsetLeft, y: box.y - view.offsetTop,
              width: box.width, height: box.height, viewport: view.width, fixed: box.fixed});
      }
      function fixed(el) {
        for (; el; el = el.parentElement) {
          const position = getComputedStyle(el).position;
          if (position === 'fixed' || position === 'sticky') return true;
        }
        return false;
      }
      window.addEventListener('message', event => {
        const box = event.data?.orbitVideoBox;
        if (!event.isTrusted || !box || typeof box.id !== 'string' || event.source === window) return;
        const frame = Array.from(document.querySelectorAll('iframe, frame')).find(f => f.contentWindow === event.source);
        if (!frame || !frame.offsetWidth || !frame.offsetHeight) return;
        const r = frame.getBoundingClientRect();
        const sx = r.width / frame.offsetWidth, sy = r.height / frame.offsetHeight;
        const shown = visible(frame);
        project({id: box.id, x: r.x + (frame.clientLeft + box.x) * sx, y: r.y + (frame.clientTop + box.y) * sy,
                 width: shown ? box.width * sx : 0, height: shown ? box.height * sy : 0, fixed: fixed(frame)});
      });
      function measure(video, id) {
        const r = video.getBoundingClientRect();
        const shown = visible(video);
        let width = shown ? r.width : 0, height = shown ? r.height : 0;
        const fit = getComputedStyle(video).objectFit;
        if (video.videoWidth && video.videoHeight && (fit === 'contain' || fit === 'scale-down')) {
          const factor = Math.min(width / video.videoWidth, height / video.videoHeight, fit === 'contain' ? Infinity : 1);
          width = video.videoWidth * factor;
          height = video.videoHeight * factor;
        }
        project({id, x: r.x + (r.width - width) / 2, y: r.y + (r.height - height) / 2,
                 width, height, fixed: fixed(video)});
      }
      function remove(id) {
        videos.delete(id);
        send({removed: id});
        if (!videos.size) removal.disconnect();
      }
      const removal = new MutationObserver(() => {
        for (const [id, video] of videos) if (!video.isConnected) remove(id);
      });
      function report(event) {
        const video = event.target;
        if (!(video instanceof HTMLVideoElement)) return;
        let id = ids.get(video);
        if (event.type === 'emptied' || video.ended || !video.isConnected) {
          if (id) remove(id);
          eligible.delete(video);
          return;
        }
        if (!video.videoWidth || !video.videoHeight || (video.paused && !videos.has(id))) return;
        if ((!video.muted && video.volume > 0) || (!video.autoplay && navigator.userActivation?.isActive)) eligible.add(video);
        if (!id) { id = token(); ids.set(video, id); }
        if (!videos.size) removal.observe(document, {childList: true, subtree: true});
        videos.set(id, video);
        const ranges = video.seekable;
        send({id, eligible: eligible.has(video), aspect: video.videoWidth / video.videoHeight,
              time: number(video.currentTime), duration: number(video.duration),
              start: ranges.length ? number(ranges.start(0)) : null,
              end: ranges.length ? number(ranges.end(ranges.length - 1)) : null,
              paused: video.paused, ended: video.ended, rate: video.playbackRate, muted: video.muted,
              waiting: !video.paused && (video.readyState < 3 || video.seeking || event.type === 'waiting')});
        measure(video, id);
      }
      for (const name of ['play','playing','pause','waiting','seeking','seeked','ratechange','durationchange',
                          'loadedmetadata','canplay','volumechange','ended','emptied','resize']) {
        document.addEventListener(name, report, true);
      }
      window.addEventListener('pagehide', () => {
        for (const id of videos.keys()) remove(id);
      });
      window.addEventListener('pageshow', event => {
        if (event.persisted) document.querySelectorAll('video').forEach(target => report({target}));
      });
      window.orbitVideo = async (id, name, value) => {
        const video = videos.get(id);
        if (!video) return false;
        switch (name) {
          case 'measure': measure(video, id); break;
          case 'play': await video.play(); break;
          case 'pause': video.pause(); break;
          case 'mute': video.muted = !video.muted; break;
          case 'seekBy':
          case 'seekTo': {
            let time = name === 'seekBy' ? video.currentTime + value : value;
            const ranges = video.seekable;
            if (ranges.length) time = Math.min(Math.max(time, ranges.start(0)), ranges.end(ranges.length - 1));
            return time;
          }
          case 'currentTime': video.currentTime = value; break;
          case 'system':
            if (video.paused || video.webkitPresentationMode !== 'inline' ||
                !video.webkitSupportsPresentationMode?.('picture-in-picture')) return false;
            video.webkitSetPresentationMode('picture-in-picture');
            break;
          case 'inline':
            if (video.webkitPresentationMode === 'picture-in-picture') video.webkitSetPresentationMode('inline');
            break;
          default: return false;
        }
        return true;
      };
    })();
    """#

    static let command = "return await window.orbitVideo(id, name, value);"
    static let seek = """
    const handler = window.__orbitMediaActions?.seekto;
    if (typeof handler !== 'function') return false;
    handler({action: 'seekto', seekTime: time});
    return true;
    """
}
