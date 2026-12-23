import Foundation

/// Injected only into the frame whose video is floating, and only while it floats.
public enum PictureInPicturePlayerScript {

    public static let messageName = "orbitPictureInPicture"
    public static let worldName = "OrbitPictureInPicture"

    private static let findVideo = """
    function floatingVideo() {
      var el = document.pictureInPictureElement;
      while (el && el.shadowRoot && el.shadowRoot.pictureInPictureElement) { el = el.shadowRoot.pictureInPictureElement; }
      if (el && el.tagName === 'VIDEO') { return el; }
      var all = document.querySelectorAll('video');
      for (var i = 0; i < all.length; i++) {
        if (all[i].webkitPresentationMode === 'picture-in-picture') { return all[i]; }
      }
      return null;
    }
    """

    /// Evaluates to true in the frame that holds the floating video, which then reports every change to it.
    public static let observe = """
    (function() {
      \(findVideo)
      var video = floatingVideo();
      if (!video) { return false; }
      if (window.__orbitPiPStop) { window.__orbitPiPStop(); }
      var handler = window.webkit.messageHandlers.\(messageName);
      function number(value) { return typeof value === 'number' && isFinite(value) ? value : null; }
      function report() {
        var ranges = video.seekable;
        try {
          handler.postMessage({
            time: number(video.currentTime),
            duration: number(video.duration),
            start: ranges && ranges.length ? number(ranges.start(0)) : null,
            end: ranges && ranges.length ? number(ranges.end(ranges.length - 1)) : null,
            rate: video.playbackRate,
            paused: video.paused,
            ended: video.ended,
            muted: video.muted,
            waiting: !video.paused && video.readyState < 3
          });
        } catch (e) {}
      }
      var events = ['play', 'playing', 'pause', 'waiting', 'seeking', 'seeked', 'ratechange', 'durationchange',
                    'loadedmetadata', 'canplay', 'volumechange', 'ended', 'emptied'];
      events.forEach(function(name) { video.addEventListener(name, report); });
      window.__orbitPiPStop = function() {
        events.forEach(function(name) { video.removeEventListener(name, report); });
        window.__orbitPiPStop = null;
      };
      report();
      return true;
    })()
    """

    public static let stopObserving = "window.__orbitPiPStop && window.__orbitPiPStop(); true"

    /// Async body for the page world. Seeks use the site's Media Session handler first; some players break on a bare currentTime.
    public static let command = """
    \(findVideo)
    var video = floatingVideo();
    if (!video) { return false; }
    var actions = window.__orbitMediaActions || {};
    function seek(time) {
      if (video.seekable.length) {
        time = Math.min(Math.max(time, video.seekable.start(0)), video.seekable.end(video.seekable.length - 1));
      }
      if (typeof actions.seekto === 'function') {
        try { actions.seekto({ action: 'seekto', seekTime: time }); } catch (e) { video.currentTime = time; return; }
        setTimeout(function() { if (!video.seeking && Math.abs(video.currentTime - time) > 2) { video.currentTime = time; } }, 200);
      } else {
        video.currentTime = time;
      }
    }
    switch (name) {
      case 'play': await video.play(); break;
      case 'pause': video.pause(); break;
      case 'seekBy': seek(video.currentTime + value); break;
      case 'seekTo': seek(value); break;
      case 'rate': video.playbackRate = value; break;
      case 'unmute': video.muted = false; break;
      default: return false;
    }
    return true;
    """

    /// Which track buttons the page can answer.
    public static let trackActions = "Object.keys(window.__orbitMediaActions || {}).join(' ')"
}

nonisolated public struct PictureInPicturePlayback: Equatable, Sendable {
    public var time: Double = 0
    /// nil for a live stream.
    public var duration: Double?
    public var seekable: ClosedRange<Double>?
    public var rate: Double = 1
    public var isPaused = true
    public var hasEnded = false
    public var isMuted = false
    public var isWaiting = false
    public var reportedAt = Date.distantPast

    public init() {}

    public init?(message: Any, at date: Date) {
        guard let body = message as? [String: Any] else { return nil }
        func number(_ key: String) -> Double? { (body[key] as? NSNumber)?.doubleValue }
        func flag(_ key: String) -> Bool { (body[key] as? NSNumber)?.boolValue ?? false }
        time = number("time") ?? 0
        duration = number("duration").flatMap { $0 > 0 ? $0 : nil }
        if let start = number("start"), let end = number("end"), end > start { seekable = start...end }
        rate = number("rate") ?? 1
        isPaused = flag("paused")
        hasEnded = flag("ended")
        isMuted = flag("muted")
        isWaiting = flag("waiting")
        reportedAt = date
    }

    /// What the scrubber spans: the whole video, or what a live stream still lets you go back to.
    public var span: ClosedRange<Double>? {
        if let duration { return 0...duration }
        guard let seekable, seekable.upperBound - seekable.lowerBound > 30 else { return nil }
        return seekable
    }

    public var isLive: Bool { duration == nil && reportedAt != .distantPast }

    /// The page reports changes only, so the time in between is worked out here.
    public func time(at date: Date) -> Double {
        guard !isPaused, !hasEnded, !isWaiting else { return time }
        let now = time + max(0, date.timeIntervalSince(reportedAt)) * rate
        return duration.map { min(now, $0) } ?? now
    }

    public static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "--:--" }
        let total = Int(max(0, seconds).rounded(.down))
        let (hours, minutes, rest) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}
