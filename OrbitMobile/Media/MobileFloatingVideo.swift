import AVFAudio
import Observation
import OSLog
import UIKit
import WebKit

@MainActor
@Observable
final class MobileFloatingVideo {
    static let shared = MobileFloatingVideo()
    static let settingsKey = "floatVideoWhenLeavingTab"
    private static let log = Logger(subsystem: "com.orbit.browser", category: "FloatingVideo")

    private var floatingID: TabID?
    @ObservationIgnored private var pages: [TabID: VideoPage] = [:]
    @ObservationIgnored private let hosts = NSMapTable<NSUUID, FloatingVideoHost>.strongToWeakObjects()
    @ObservationIgnored private weak var player: FloatingVideoPlayer?
    @ObservationIgnored private var video: VideoSource?
    @ObservationIgnored private var system: VideoSource?
    @ObservationIgnored private var activatedAudio = false
    // what the audio session was last set up for; video progress reports arrive far more often than this changes.
    @ObservationIgnored private var lastPlaying: Bool?
    @ObservationIgnored private var isReadAloudActive = false
    @ObservationIgnored private var sessionObservers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        // someone else changing the session's category has to be answered again while a video plays. a route change
        // leaves the session active, so it stays ours to deactivate.
        sessionObservers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lastPlaying = nil }
        })
        // a call, siri or an alarm takes the session away.
        sessionObservers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            let resumes = type == .ended && options.contains(.shouldResume)
            MainActor.assumeIsolated { self?.forgetAudioSession(restoring: resumes) }
        })
        sessionObservers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.forgetAudioSession(restoring: true) }
        })
        // reading aloud holds the session while it runs; once it lets go, a playing video needs it back.
        sessionObservers.append(center.addObserver(forName: ReadAloudController.audioSessionDidChange, object: nil, queue: .main) { [weak self] note in
            let isReading = note.userInfo?[ReadAloudController.audioSessionIsActiveKey] as? Bool == true
            MainActor.assumeIsolated {
                self?.isReadAloudActive = isReading
                self?.forgetAudioSession(restoring: !isReading)
            }
        })
    }

    func register(_ host: FloatingVideoHost, for browser: MobileBrowser) {
        hosts.setObject(host, forKey: browser.id as NSUUID)
    }

    func unregister(_ host: FloatingVideoHost) {
        if player?.superview === host { close() }
        if let browser = host.browser, hosts.object(forKey: browser.id as NSUUID) === host {
            hosts.removeObject(forKey: browser.id as NSUUID)
        }
    }

    func attach(_ tab: WebTab) {
        let page = VideoPage(tab)
        pages[tab.id] = page
        let controller = tab.webView.configuration.userContentController
        controller.add(page, contentWorld: FloatingVideoScript.world, name: FloatingVideoScript.message)
        controller.addUserScript(WKUserScript(source: MediaTransportScript.source, injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false, in: .page))
        controller.addUserScript(WKUserScript(source: FloatingVideoScript.observe, injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false, in: FloatingVideoScript.world))
    }

    func isFloating(_ tabID: TabID) -> Bool { tabID == floatingID }

    func willLeave(_ tabID: TabID, in browser: MobileBrowser) {
        guard !isFloating(tabID), OrbitDefaults.standard.object(forKey: Self.settingsKey) as? Bool != false,
              let host = hosts.object(forKey: browser.id as NSUUID), let window = host.window,
              let page = pages[tabID], let tab = page.tab, tab.webView.window === window,
              !tab.reader.isPresented, !tab.reader.isPreparing, !ReaderCenter.shared.isReading(tabID: tabID),
              let source = page.largest(), let rect = source.rect else { return }
        close()
        (tab.webView.superview as? WebContainerView)?.leaveStandIn()
        PageParking.shared.didUnpark(tabID)
        floatingID = tabID
        video = source
        page.suspended = true
        PageFitCoordinator.shared.forget(tabID)
        CameraWrapCoordinator.shared.forget(tab)
        tab.reader.shutdown()
        let player = FloatingVideoPlayer(webView: tab.webView, rect: rect, host: host)
        self.player = player
        player.update(source.playback, rect: rect)
        source.command("measure")
    }

    func willShow(_ tabID: TabID) {
        if isFloating(tabID) { releasePlayer(returning: true) }
        guard let page = pages[tabID], page.suspended, let tab = page.tab else { return }
        page.suspended = false
        PageFitCoordinator.shared.pageDidFinish(tab)
        tab.reader.pageDidFinish()
    }

    func reset(_ tabID: TabID) {
        if isFloating(tabID) { releasePlayer(returning: false) }
        if system?.tab?.id == tabID { system = nil }
        pages[tabID]?.sources.removeAll()
        pages[tabID]?.suspended = false
        updateAudio()
    }

    func forget(_ tabID: TabID) {
        reset(tabID)
        pages.removeValue(forKey: tabID)?.tab?.webView.configuration.userContentController
            .removeScriptMessageHandler(forName: FloatingVideoScript.message, contentWorld: FloatingVideoScript.world)
    }

    // drops a page being replaced under the same tab id. nothing a view watches changes, so a view body may ask;
    // `release` does the rest on a later turn.
    func detach(_ tab: WebTab) {
        if system?.tab === tab { system = nil }
        guard pages[tab.id]?.tab === tab else { return }
        pages.removeValue(forKey: tab.id)
        tab.webView.configuration.userContentController
            .removeScriptMessageHandler(forName: FloatingVideoScript.message, contentWorld: FloatingVideoScript.world)
    }

    func release(_ tab: WebTab) {
        if video?.tab === tab { releasePlayer(returning: false) }
        updateAudio()
    }

    func close() {
        video?.command("pause")
        releasePlayer(returning: false)
    }

    func backToTab() {
        guard let id = floatingID, let browser = (player?.superview as? FloatingVideoHost)?.browser,
              browser.store.tab(id) != nil else { return }
        browser.commandBar = nil
        willShow(id)
        browser.select(id)
    }

    func command(_ name: String, value: Double = 0) {
        video?.command(name, value: value)
    }

    private func releasePlayer(returning: Bool) {
        guard floatingID != nil else { return }
        let tab = video?.tab
        let window = player?.window
        floatingID = nil
        if returning, let tab, let window {
            PageParking.shared.park(tab, in: window)
        }
        player?.releasePage(returning: returning)
        player = nil
        video = nil
        if !returning { tab?.state.needsRepaint = true }
    }

    fileprivate func changed(_ source: VideoSource, removed: Bool = false) {
        updateAudio()
        if removed, system === source { system = nil }
        guard source === video else { return }
        if removed {
            releasePlayer(returning: false)
        } else {
            player?.update(source.playback, rect: source.rect)
        }
    }

    private func forgetAudioSession(restoring: Bool) {
        lastPlaying = nil
        activatedAudio = false
        if restoring { updateAudio() }
    }

    private func updateAudio() {
        guard !isReadAloudActive else { return }
        let playing = pages.values.contains { page in page.sources.values.contains { $0.playing && $0.eligible } }
        guard playing != lastPlaying else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            if playing {
                if session.category != .playback || session.mode != .moviePlayback {
                    try session.setCategory(.playback, mode: .moviePlayback)
                    activatedAudio = false
                }
                if !activatedAudio {
                    try session.setActive(true)
                    activatedAudio = true
                }
            } else if activatedAudio {
                activatedAudio = false
                try session.setActive(false, options: .notifyOthersOnDeactivation)
            }
            lastPlaying = playing
        } catch {
            Self.log.error("audio session: \(error.localizedDescription, privacy: .public)")
        }
    }

    func resign(_ browser: MobileBrowser) {
        let floating = (player?.superview as? FloatingVideoHost)?.browser === browser ? video : nil
        if floating != nil { player?.deactivate() }
        guard system == nil else { return }
        let active = browser.activeTab.flatMap { pages[$0.id]?.largest(forFloating: false) }
        guard let source = floating?.playing == true ? floating : active,
              source.tab?.webView.window?.windowScene === browser.windowScene else { return }
        system = source
        source.command("system") { [weak self, weak source] entered in
            if !entered, self?.system === source { self?.system = nil }
            if entered, self?.system !== source { source?.command("inline") }
        }
    }

    func resume(_ browser: MobileBrowser) {
        if (player?.superview as? FloatingVideoHost)?.browser === browser { player?.activate() }
        guard let system, system.tab?.webView.window?.windowScene === browser.windowScene else { return }
        self.system = nil
        system.command("inline")
    }
}

private final class VideoPage: NSObject, WKScriptMessageHandler {
    weak var tab: WebTab?
    var suspended = false
    var sources: [String: VideoSource] = [:]

    init(_ tab: WebTab) { self.tab = tab }

    func largest(forFloating: Bool = true) -> VideoSource? {
        guard let bounds = tab?.webView.bounds else { return nil }
        return sources.values.compactMap { source -> (VideoSource, CGFloat)? in
            guard source.eligible, source.playing, let rect = source.rect else { return nil }
            let visible = rect.intersection(bounds)
            guard !visible.isEmpty else { return nil }
            if forFloating && (visible.width < 200 || visible.height < 110) { return nil }
            return (source, visible.width * visible.height)
        }.max { $0.1 < $1.1 }?.0
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let tab, message.webView === tab.webView, let body = message.body as? [String: Any] else { return }
        if let id = body["removed"] as? String, let source = sources.removeValue(forKey: id) {
            MobileFloatingVideo.shared.changed(source, removed: true)
        } else if let id = body["box"] as? String, message.frameInfo.isMainFrame, let source = sources[id] {
            source.measure(body)
            MobileFloatingVideo.shared.changed(source)
        } else if let id = body["id"] as? String, let playback = PictureInPicturePlayback(message: body, at: .now) {
            let source = sources[id] ?? VideoSource(id: id, tab: tab, frame: message.frameInfo)
            sources[id] = source
            source.eligible = body["eligible"] as? Bool == true
            source.playback = playback
            MobileFloatingVideo.shared.changed(source)
        }
    }
}

private final class VideoSource {
    let id: String
    weak var tab: WebTab?
    let frame: WKFrameInfo
    var playback = PictureInPicturePlayback()
    var eligible = false
    var playing: Bool { !playback.isPaused && !playback.hasEnded }
    private var measured: CGRect?
    private var scrollOrigin: CGPoint?

    init(id: String, tab: WebTab, frame: WKFrameInfo) {
        self.id = id
        self.tab = tab
        self.frame = frame
    }

    func measure(_ body: [String: Any]) {
        guard let web = tab?.webView, let width = body["width"] as? Double, let height = body["height"] as? Double,
              let x = body["x"] as? Double, let y = body["y"] as? Double, let viewport = body["viewport"] as? Double,
              [width, height, x, y, viewport].allSatisfy({ $0.isFinite && abs($0) < 1e7 }), viewport >= 1 else { return }
        let scale = web.bounds.width / viewport
        let offset = web.scrollView.contentOffset
        measured = CGRect(x: x * scale + max(0, -offset.x), y: y * scale + max(0, -offset.y),
                          width: width * scale, height: height * scale)
        scrollOrigin = body["fixed"] as? Bool == true ? nil : offset
    }

    var rect: CGRect? {
        guard let measured, !measured.isEmpty else { return nil }
        guard let scrollOrigin, let offset = tab?.webView.scrollView.contentOffset else { return measured }
        return measured.offsetBy(dx: scrollOrigin.x - offset.x, dy: scrollOrigin.y - offset.y)
    }

    func command(_ name: String, value: Double = 0, completion: ((Bool) -> Void)? = nil) {
        guard let web = tab?.webView else { completion?(false); return }
        web.callAsyncJavaScript(FloatingVideoScript.command, arguments: ["id": id, "name": name, "value": value],
                                in: frame, in: FloatingVideoScript.world) { [weak self, weak web] result in
            guard case .success(let response) = result else { completion?(false); return }
            if name == "seekBy" || name == "seekTo" {
                guard let self, let web, let time = response as? Double, time.isFinite else { return }
                web.callAsyncJavaScript(FloatingVideoScript.seek, arguments: ["time": time], in: self.frame, in: .page) { [weak self] result in
                    if case .success(let handled) = result, handled as? Bool == true { return }
                    self?.command("currentTime", value: time)
                }
            } else {
                completion?(response as? Bool == true)
            }
        }
    }
}
