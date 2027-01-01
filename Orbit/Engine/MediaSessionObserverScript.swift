import Foundation

public enum MediaSessionObserverScript {

    public static let channelName = "orbitMediaSession"

    public static let scriptID = UUID(uuidString: "6E2C1A54-9E1B-4E86-9D2F-3A8B7C4D5E11")!

    // MARK: - Payload kinds

    public enum PayloadKind: String, Sendable, CaseIterable {
        case metadata
        case playbackState
    }

    // MARK: - Source

    public static let bridgePostExpression =
        "__orbitPost('\(channelName)', JSON.stringify(payload))"

    public static func source(postExpression: String) -> String {
        """
        (function() {
          // Captured now, before the engine deletes the global binding.
          var __orbitPost = window.__orbitPostMessage;

          // null: Orbit has never asked; true/false: Orbit's own mute button asked and
          // must keep winning against the page's own controls and newly added elements.
          window.__orbitDesiredMuted = typeof window.__orbitDesiredMuted === 'boolean' ? window.__orbitDesiredMuted : null;

          var __orbitSent = {};

          function post(payload) {
            var reading = JSON.stringify(payload);
            if (__orbitSent[payload.kind] === reading) { return; }
            try { \(postExpression); __orbitSent[payload.kind] = reading; } catch (e) {}
          }

          window.addEventListener('pageshow', function() { __orbitSent = {}; });

          function reportMetadata() {
            try {
              if (!('mediaSession' in navigator)) { return; }
              var md = navigator.mediaSession.metadata;
              var artwork = null;
              if (md && md.artwork && md.artwork.length > 0) {
                artwork = md.artwork[md.artwork.length - 1].src || null;
              }
              post({
                kind: '\(PayloadKind.metadata.rawValue)',
                title: md ? (md.title || null) : null,
                artist: md ? (md.artist || null) : null,
                artwork: artwork,
                playbackState: navigator.mediaSession.playbackState || 'none'
              });
            } catch (e) {}
          }

          function enforceMute(el) {
            if (window.__orbitDesiredMuted === null) { return; }
            el.muted = window.__orbitDesiredMuted;
          }

          // only a muted page is watched for media added later
          var __orbitMuteWatch = null;
          window.__orbitWatchMute = function() {
            __orbitSent = {};
            if (window.__orbitDesiredMuted !== true) {
              if (__orbitMuteWatch) { __orbitMuteWatch.disconnect(); __orbitMuteWatch = null; }
              return;
            }
            if (__orbitMuteWatch) { return; }
            __orbitMuteWatch = new MutationObserver(function(records) {
              records.forEach(function(record) {
                record.addedNodes.forEach(function(node) {
                  if (node.nodeType !== 1) { return; }
                  if (node.tagName === 'VIDEO' || node.tagName === 'AUDIO') { enforceMute(node); }
                  else if (node.firstElementChild) { node.querySelectorAll('video, audio').forEach(enforceMute); }
                });
              });
            });
            __orbitMuteWatch.observe(document, { childList: true, subtree: true });
          };
          window.__orbitWatchMute();

          function sessionPlaybackState() {
            try {
              if (!('mediaSession' in navigator)) { return 'none'; }
              return navigator.mediaSession.playbackState || 'none';
            } catch (e) { return 'none'; }
          }

          // the presentation mode says whether the window is up; document.pictureInPictureElement alone lingers after the window's own Return button has taken the video back inline
          function isInPictureInPicture(el) {
            try {
              if (typeof el.webkitPresentationMode === 'string') { return el.webkitPresentationMode === 'picture-in-picture'; }
              return document.pictureInPictureElement === el;
            } catch (e) { return false; }
          }

          function pictureInPictureIsOpen(elements) {
            var presented = document.pictureInPictureElement;
            if (presented) { return isInPictureInPicture(presented); }
            return elements.some(isInPictureInPicture);
          }

          // the Return button leaves the window up with nothing in it, so close it
          function closeLingeringPictureInPictureWindow() {
            try {
              var presented = document.pictureInPictureElement;
              if (!presented || isInPictureInPicture(presented)) { return; }
              var exiting = document.exitPictureInPicture();
              if (exiting && exiting.catch) { exiting.catch(function() {}); }
            } catch (e) {}
          }

          function reportPlaybackState() {
            closeLingeringPictureInPictureWindow();
            try {
              var elements = Array.prototype.slice.call(document.querySelectorAll('video, audio'));
              var hasVideo = elements.some(function(el) { return el.tagName === 'VIDEO'; });
              var started = elements.filter(function(el) { return !el.paused && !el.ended; });
              var audible = started.filter(function(el) { return el.readyState >= 2 && !el.muted && el.volume > 0; });
              var sessionState = sessionPlaybackState();
              // paused is the playback flag. readyState lags play(), including on a
              // background tab that has not decoded a frame yet.
              var isPlaying = started.length > 0 || sessionState === 'playing';
              var isAudible = audible.length > 0;
              var hasActiveMediaSession =
                elements.some(function(el) { return el.__orbitPlaybackBegun === true; })
                || sessionState === 'playing'
                || sessionState === 'paused';
              var inPictureInPicture = pictureInPictureIsOpen(elements);
              var canPictureInPicture = elements.some(function(el) {
                if (el.tagName !== 'VIDEO' || el.disablePictureInPicture) { return false; }
                try {
                  if (el.webkitSupportsPresentationMode && el.webkitSupportsPresentationMode('picture-in-picture')) {
                    return true;
                  }
                } catch (e) {}
                return typeof el.requestPictureInPicture === 'function';
              });
              post({
                kind: '\(PayloadKind.playbackState.rawValue)',
                hasVideo: hasVideo,
                isPlaying: isPlaying,
                isAudible: isAudible,
                hasActiveMediaSession: hasActiveMediaSession,
                isPictureInPictureActive: inPictureInPicture,
                isPictureInPictureAvailable: canPictureInPicture
              });
            } catch (e) {}
          }

          var __orbitLastTitle, __orbitLastArtist, __orbitLastArtwork, __orbitLastSessionState;

          function checkMediaSession() {
            try {
              if (!('mediaSession' in navigator)) { return; }
              var md = navigator.mediaSession.metadata;
              var title = md ? (md.title || null) : null;
              var artist = md ? (md.artist || null) : null;
              var artwork = null;
              if (md && md.artwork && md.artwork.length > 0) {
                artwork = md.artwork[md.artwork.length - 1].src || null;
              }
              var state = navigator.mediaSession.playbackState || 'none';
              if (title === __orbitLastTitle && artist === __orbitLastArtist &&
                  artwork === __orbitLastArtwork && state === __orbitLastSessionState) {
                return;
              }
              __orbitLastTitle = title;
              __orbitLastArtist = artist;
              __orbitLastArtwork = artwork;
              __orbitLastSessionState = state;
              reportMetadata();
              if (state === 'playing' || state === 'paused') { reportPlaybackState(); }
            } catch (e) {}
          }

          [
            'play', 'playing', 'pause', 'volumechange', 'loadedmetadata', 'emptied', 'ended',
            'enterpictureinpicture', 'leavepictureinpicture', 'webkitpresentationmodechanged'
          ].forEach(function(eventName) {
            document.addEventListener(eventName, function(event) {
              var el = event.target;
              if (el && (el.tagName === 'VIDEO' || el.tagName === 'AUDIO')) {
                enforceMute(el);
                if (eventName === 'play' || eventName === 'playing') {
                  el.__orbitPlaybackBegun = true;
                } else if (eventName === 'ended' || eventName === 'emptied') {
                  el.__orbitPlaybackBegun = false;
                }
              }
              if (eventName === 'play' || eventName === 'playing') { armPoll(); }
              reportPlaybackState();
              checkMediaSession();
            }, true);
          });

          document.addEventListener('DOMContentLoaded', function() {
            document.querySelectorAll('video, audio').forEach(enforceMute);
            reportPlaybackState();
            checkMediaSession();
          });
          window.addEventListener('load', function() { reportPlaybackState(); checkMediaSession(); });

          function anyLiveMedia() {
            try {
              if (document.pictureInPictureElement) { return true; }
              if (sessionPlaybackState() === 'playing') { return true; }
              var elements = document.querySelectorAll('video, audio');
              for (var i = 0; i < elements.length; i++) {
                var el = elements[i];
                if (!el.paused && !el.ended) { return true; }
                if (isInPictureInPicture(el)) { return true; }
              }
              return false;
            } catch (e) { return true; }
          }

          // Polled, not watched: patching MediaSession's setters fails anti-bot scripts' native-code check.
          // The timer exists only while media plays. A page with nothing playing holds none, visible or not.
          var __orbitPollTimer = null;

          function pollTick() {
            __orbitSent = {};
            if (!anyLiveMedia()) { disarmPoll(); }
            document.querySelectorAll('video, audio').forEach(enforceMute);
            reportPlaybackState();
            checkMediaSession();
          }

          function armPoll() {
            if (__orbitPollTimer === null) { __orbitPollTimer = setInterval(pollTick, 5000); }
          }

          function disarmPoll() {
            if (__orbitPollTimer !== null) { clearInterval(__orbitPollTimer); __orbitPollTimer = null; }
          }

          document.addEventListener('visibilitychange', function() {
            if (document.hidden) { return; }
            __orbitSent = {};
            if (anyLiveMedia()) { armPoll(); }
            document.querySelectorAll('video, audio').forEach(enforceMute);
            reportPlaybackState();
            checkMediaSession();
          });

          // rides on an event the playing media already fires, so a new track shows up without another timer
          var __orbitLastTimeUpdate = 0;
          document.addEventListener('timeupdate', function() {
            var now = Date.now();
            if (now - __orbitLastTimeUpdate < 1000) { return; }
            __orbitLastTimeUpdate = now;
            checkMediaSession();
          }, true);

          function look() {
            reportPlaybackState();
            checkMediaSession();
            if (anyLiveMedia()) { armPoll(); }
          }
          window.__orbitMediaWake = function() { __orbitSent = {}; look(); };

          // a page can announce a track with no media element and no event: look as it settles, then only while it is used
          [1000, 3000, 8000].forEach(function(delay) { setTimeout(look, delay); });
          var __orbitLookPending = false;
          ['click', 'keydown', 'pointermove'].forEach(function(eventName) {
            document.addEventListener(eventName, function() {
              if (__orbitLookPending || __orbitPollTimer !== null) { return; }
              __orbitLookPending = true;
              setTimeout(function() { __orbitLookPending = false; look(); }, 2000);
            }, { capture: true, passive: true });
          });
        })();
        """
    }

    /// Installed once per session, not per-tab: must keep working across navigations.
    public static var userScript: UserScript {
        UserScript(
            id: scriptID,
            kind: .javaScript,
            source: source(postExpression: bridgePostExpression),
            injectionTime: .documentStart,
            matchPatterns: ["<all_urls>"],
            allFrames: false
        )
    }

    /// Run when WebKit reports sound starting or stopping, which covers media the page never put in its document.
    public static let wake = "window.__orbitMediaWake && window.__orbitMediaWake(); true"

    // MARK: - Mute

    /// Sets the observer's persistent desired-mute flag and mutes/unmutes every
    /// element on the page right now, rather than waiting for the next poll tick.
    public static func setDesiredMuted(_ muted: Bool) -> String {
        """
        (function() {
          window.__orbitDesiredMuted = \(muted);
          document.querySelectorAll('video, audio').forEach(function(el) { el.muted = \(muted); });
          if (window.__orbitWatchMute) { window.__orbitWatchMute(); }
          return true;
        })();
        """
    }

    // MARK: - Decoding

    /// `metadata` can only raise `hasActiveMediaSession`, never lower it.
    public static func apply(payload: [String: Any], to state: MediaState) -> MediaState {
        guard let rawKind = payload["kind"] as? String,
              let kind = PayloadKind(rawValue: rawKind) else { return state }

        var updated = state
        switch kind {
        case .metadata:
            updated.nowPlayingTitle = payload["title"] as? String
            updated.nowPlayingArtist = payload["artist"] as? String
            updated.nowPlayingArtworkURL = (payload["artwork"] as? String).flatMap(URL.init(string:))
            if let playbackState = payload["playbackState"] as? String {
                // "none" is the unset default, not a pause. Applying it used to
                // clear a playback report that had already arrived.
                if playbackState == "playing" {
                    updated.isPlaying = true
                    updated.hasActiveMediaSession = true
                } else if playbackState == "paused" {
                    updated.isPlaying = false
                    updated.hasActiveMediaSession = true
                }
            }
        case .playbackState:
            updated.hasVideo = payload["hasVideo"] as? Bool ?? updated.hasVideo
            updated.isPlaying = payload["isPlaying"] as? Bool ?? updated.isPlaying
            updated.isAudible = payload["isAudible"] as? Bool ?? updated.isAudible
            updated.hasActiveMediaSession =
                payload["hasActiveMediaSession"] as? Bool ?? updated.hasActiveMediaSession
            updated.isPictureInPictureActive =
                payload["isPictureInPictureActive"] as? Bool ?? updated.isPictureInPictureActive
            if let available = payload["isPictureInPictureAvailable"] as? Bool {
                updated.isPictureInPictureAvailable = available
            }
        }
        return updated
    }

    public static func apply(payloadJSON json: String, to state: MediaState) -> MediaState {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let payload = object as? [String: Any] else { return state }
        return apply(payload: payload, to: state)
    }
}
