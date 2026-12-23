import AppKit
import Foundation
import WebKit

extension WebKitWebContents {

    /// Mutes without pausing. The page script keeps every element muted, including ones added later, and WebKit's
    /// page-level audio mute covers media the script cannot reach, such as players in cross-origin frames.
    func applyMute(_ muted: Bool) {
        webView.evaluateJavaScript(MediaSessionObserverScript.setDesiredMuted(muted), completionHandler: nil)
        Self.setPageAudioMuted(webView, muted)
    }

    // _WKMediaMutedState: 0 is none muted, 1 is audio muted. Public API only offers suspending playback, which pauses it.
    private static func setPageAudioMuted(_ webView: WKWebView, _ muted: Bool) {
        let selector = NSSelectorFromString("_setPageMuted:")
        guard webView.responds(to: selector) else { return }
        let implementation = webView.method(for: selector)
        typealias Function = @convention(c) (AnyObject, Selector, UInt) -> Void
        unsafeBitCast(implementation, to: Function.self)(webView, selector, muted ? 1 : 0)
    }

    /// WebKit's own word on whether a video of this page floats, sent as the window opens and closes.
    func pictureInPictureDidChange(_ isFloating: Bool) {
        nativePictureInPicture = isFloating
        if isFloating { PictureInPicturePresenter.shared.claim(for: self) }
        guard mediaState.isPictureInPictureActive != isFloating else { return }
        mediaState.isPictureInPictureActive = isFloating
        delegate?.webContents(self, didChangeMediaState: mediaState)
    }

    /// The window's close button ends playback. Reported before the window goes, so it is not taken for a return to the tab.
    func pictureInPictureWillCloseFromItsWindow() {
        guard mediaState.isPlaying else { return }
        mediaState.isPlaying = false
        delegate?.webContents(self, didChangeMediaState: mediaState)
    }

    /// Sound the page's media events did not announce, such as an element that was never put in the document.
    func audioDidStartOrStop() {
        guard !isClosed else { return }
        webView.evaluateJavaScript(MediaSessionObserverScript.wake, completionHandler: nil)
        Task { await refreshObservedMedia() }
    }

    private func refreshObservedMedia() async {
        guard !isClosed, let probe = await Self.probeMediaSurface(in: webView), !isClosed else { return }
        var changed = false
        if mediaState.isPlaying != probe.playing {
            mediaState.isPlaying = probe.playing
            changed = true
        }
        let floating = nativePictureInPicture ?? probe.inPictureInPicture
        if mediaState.isPictureInPictureActive != floating {
            mediaState.isPictureInPictureActive = floating
            changed = true
        }
        if changed {
            delegate?.webContents(self, didChangeMediaState: mediaState)
        }
    }

    private struct MediaSurfaceProbe {
        var playing: Bool
        var inPictureInPicture: Bool
    }

    private static func probeMediaSurface(in webView: WKWebView) async -> MediaSurfaceProbe? {
        guard let raw = try? await webView.evaluateJavaScript(surfaceProbeSource) else { return nil }
        let text = raw as? String ?? (raw as? NSString).map(String.init)
        guard let text, let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return MediaSurfaceProbe(
            playing: jsonBool(object["playing"]),
            inPictureInPicture: jsonBool(object["pip"])
        )
    }

    private static let surfaceProbeSource = """
    (function() {
      var els = document.querySelectorAll('video, audio');
      var playing = false;
      var pip = false;
      try {
        if (navigator.mediaSession && navigator.mediaSession.playbackState === 'playing') playing = true;
      } catch (e) {}
      function inPip(el) {
        if (typeof el.webkitPresentationMode === 'string') return el.webkitPresentationMode === 'picture-in-picture';
        return document.pictureInPictureElement === el;
      }
      for (var i = 0; i < els.length; i++) {
        var el = els[i];
        if (!el.paused && !el.ended) playing = true;
        try { if (el.tagName === 'VIDEO' && inPip(el)) pip = true; } catch (e) {}
      }
      try {
        // the window's Return button takes the video back inline but leaves document.pictureInPictureElement and the window behind; close it
        var presented = document.pictureInPictureElement;
        if (presented && !inPip(presented)) {
          var exiting = document.exitPictureInPicture();
          if (exiting && exiting.catch) exiting.catch(function() {});
        } else if (presented) {
          pip = true;
        }
      } catch (e) {}
      return JSON.stringify({ playing: playing, pip: pip });
    })()
    """

    private static func jsonBool(_ value: Any?) -> Bool {
        if let flag = value as? Bool { return flag }
        return (value as? NSNumber)?.boolValue ?? false
    }
}

/// `_isPlayingAudio` is observable but private, so its name is checked before anything observes it.
final class WebKitAudioObserver: NSObject {
    private static let keyPath = "_isPlayingAudio"
    private var webView: WKWebView?
    private let onChange: @MainActor () -> Void

    @MainActor
    init?(_ webView: WKWebView, onChange: @escaping @MainActor () -> Void) {
        guard webView.responds(to: NSSelectorFromString(Self.keyPath)) else { return nil }
        self.webView = webView
        self.onChange = onChange
        super.init()
        webView.addObserver(self, forKeyPath: Self.keyPath, options: [], context: nil)
    }

    func invalidate() {
        webView?.removeObserver(self, forKeyPath: Self.keyPath)
        webView = nil
    }

    deinit { webView?.removeObserver(self, forKeyPath: Self.keyPath) }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        MainActor.assumeIsolated { onChange() }
    }
}
