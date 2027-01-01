import OSLog
import UIKit
import WebKit

// keeps the per-site dark theme on every open tab of an enabled site. the engine rides in as a document-start script
// in every frame so a page never flashes white, and is run again live when the setting changes. it lives in a content
// world of its own, so the page can neither see nor change it.
@MainActor
final class SiteDarkModeCoordinator {
    private static let world = WKContentWorld.world(name: "OrbitDarkMode")
    private static let settleDelay: Duration = .milliseconds(800)
    private static let logger = Logger(subsystem: "com.orbit.browser", category: "SiteDarkMode")

    private struct Installed {
        var host: String
        var fixups: [SiteDarkModeFixup]
        var script: WKUserScript
    }

    private struct FrameTracking {
        weak var controller: WKUserContentController?
        var handler: DarkModeFrameHandler
    }

    private static let frameMessageName = "orbitDarkModeFrame"
    private static let maximumFrames = 64
    // each frame reports itself so a live change can reach it too: a web frame at document start, a blank or generated
    // one once something is put in it, so the empty ones pages create by the dozen send nothing.
    private static let frameScript = """
    (function(){
    if(window===window.top)return;
    var id=window.__orbitFrameID||(window.__orbitFrameID=Math.random().toString(36).slice(2));
    function report(){try{window.webkit.messageHandlers.\(frameMessageName).postMessage({type:'frame',id:id})}catch(e){}}
    if(/^https?:$/.test(location.protocol)){report();return}
    function filled(){return !!(document.body&&document.body.firstChild)}
    if(filled()){report();return}
    var watcher=new MutationObserver(function(){if(filled()){watcher.disconnect();report()}});
    watcher.observe(document,{childList:true,subtree:true});
    })();
    """

    private struct Frame {
        let id: String
        let info: WKFrameInfo
    }

    weak var registry: WebTabRegistry?
    private var installed: [TabID: Installed] = [:]
    private var tracking: [TabID: FrameTracking] = [:]
    private var frames: [TabID: [Frame]] = [:]
    private var fixupTasks: [TabID: Task<Void, Never>] = [:]
    private var observer: (any NSObjectProtocol)?

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: SiteDarkModeStore.didChangeNotification, object: nil, queue: .main
        ) { [weak self] note in
            let host = note.object as? String
            let isPrivateChange = note.userInfo?[SiteDarkModeStore.privateSessionUserInfoKey] as? Bool ?? false
            MainActor.assumeIsolated { self?.storeDidChange(host: host, isPrivateChange: isPrivateChange) }
        }
    }

    // a tab on a non-persistent data store is a private session: its own choices last only as long as the session.
    static func isPrivate(_ tab: WebTab) -> Bool {
        !tab.webView.configuration.websiteDataStore.isPersistent
    }

    // MARK: scripts

    // called before a main-frame navigation commits, so the new document starts with the engine or without it.
    func prepare(_ tab: WebTab, for url: URL?) {
        // the frames of the document being left are gone once the new one commits.
        frames[tab.id] = nil
        sync(tab.webView.configuration.userContentController, tabID: tab.id, url: url, isPrivate: Self.isPrivate(tab))
    }

    func prepare(_ controller: WKUserContentController, tabID: TabID, url: URL?, isPrivate: Bool) {
        trackFrames(in: controller, tabID: tabID)
        sync(controller, tabID: tabID, url: url, isPrivate: isPrivate)
    }

    func forget(_ tabID: TabID) {
        fixupTasks.removeValue(forKey: tabID)?.cancel()
        installed.removeValue(forKey: tabID)
        frames.removeValue(forKey: tabID)
        if let record = tracking.removeValue(forKey: tabID) {
            record.controller?.removeScriptMessageHandler(forName: Self.frameMessageName, contentWorld: Self.world)
        }
    }

    private func trackFrames(in controller: WKUserContentController, tabID: TabID) {
        guard tracking[tabID] == nil else { return }
        let handler = DarkModeFrameHandler(coordinator: self, tabID: tabID)
        controller.add(handler, contentWorld: Self.world, name: Self.frameMessageName)
        controller.addUserScript(WKUserScript(source: Self.frameScript, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: Self.world))
        tracking[tabID] = FrameTracking(controller: controller, handler: handler)
    }

    fileprivate func noteFrame(_ info: WKFrameInfo, id: String, tabID: TabID) {
        guard !info.isMainFrame else { return }
        var known = frames[tabID] ?? []
        known.removeAll { $0.id == id }
        if known.count >= Self.maximumFrames { known.removeFirst() }
        known.append(Frame(id: id, info: info))
        frames[tabID] = known
    }

    private func sync(_ controller: WKUserContentController, tabID: TabID, url: URL?, isPrivate: Bool) {
        guard let host = url.flatMap(SiteDarkModeStore.hostKey(for:)),
              SiteDarkModeStore.isEnabled(forHost: host, privateSession: isPrivate) else {
            remove(tabID, from: controller)
            return
        }
        let fixups = SiteDarkModeStore.fixups(forHost: host) ?? []
        if let current = installed[tabID], current.host == host, current.fixups == fixups { return }
        remove(tabID, from: controller)
        let script = WKUserScript(
            source: SiteDarkModeScript.engineSource(fixups: fixups),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: Self.world
        )
        controller.addUserScript(script)
        installed[tabID] = Installed(host: host, fixups: fixups, script: script)
    }

    // the controller can only drop every script at once, so the others go back in.
    private func remove(_ tabID: TabID, from controller: WKUserContentController) {
        guard let current = installed.removeValue(forKey: tabID) else { return }
        let others = controller.userScripts.filter { $0 !== current.script && $0.source != current.script.source }
        controller.removeAllUserScripts()
        for script in others { controller.addUserScript(script) }
    }

    // MARK: live changes

    // a private session's change touches private tabs only. a saved change touches every tab, and each decides for itself
    // whether the site is dark for it, so a private tab with its own choice keeps it.
    private func storeDidChange(host: String?, isPrivateChange: Bool) {
        guard let registry else { return }
        for tab in registry.liveTabs {
            if isPrivateChange, !Self.isPrivate(tab) { continue }
            let tabHost = tab.webView.url.flatMap(SiteDarkModeStore.hostKey(for:))
            guard let tabHost, host == nil || host == tabHost else { continue }
            refresh(tab, host: tabHost)
        }
    }

    // the tab the user just toggled wipes in the page itself (a view transition); the others change plainly.
    private static var pendingReveal: (tabID: TabID, origin: CGPoint, at: Date)?
    private static let revealWindow: TimeInterval = 2

    // call right before changing the store for a toggle the user made in this tab.
    static func requestReveal(for tabID: TabID, origin: CGPoint) {
        pendingReveal = (tabID, origin, Date())
    }

    private static func takeReveal(for tabID: TabID) -> CGPoint? {
        guard let pending = pendingReveal, pending.tabID == tabID else { return nil }
        pendingReveal = nil
        return Date().timeIntervalSince(pending.at) < revealWindow ? pending.origin : nil
    }

    private func refresh(_ tab: WebTab, host: String) {
        let isPrivate = Self.isPrivate(tab)
        let reveal = Self.takeReveal(for: tab.id)
        tab.updatePageAppearance()
        sync(tab.webView.configuration.userContentController, tabID: tab.id, url: tab.webView.url, isPrivate: isPrivate)
        if SiteDarkModeStore.isEnabled(forHost: host, privateSession: isPrivate) {
            let path = tab.webView.url.map(SiteDarkModeStore.path(for:))
            let cached = SiteDarkModeStore.fixups(forHost: host, path: path)
            let fixups = cached ?? []
            let wipe = reveal.map {
                SiteDarkModeScript.toggleBody(on: true, originX: $0.x, originY: $0.y, fixups: fixups)
            }
            run(SiteDarkModeScript.engineSource(fixups: fixups), in: tab, transition: wipe)
            if cached == nil { learnFixups(for: tab, host: host) }
        } else {
            fixupTasks.removeValue(forKey: tab.id)?.cancel()
            let wipe = reveal.map { SiteDarkModeScript.toggleBody(on: false, originX: $0.x, originY: $0.y) }
            run(SiteDarkModeScript.removalSource(), in: tab, transition: wipe)
        }
    }

    func pageDidFinish(_ tab: WebTab) {
        guard let host = tab.webView.url.flatMap(SiteDarkModeStore.hostKey(for:)),
              SiteDarkModeStore.isEnabled(forHost: host, privateSession: Self.isPrivate(tab)) else { return }
        learnFixups(for: tab, host: host)
    }

    // once the page has settled in the dark theme the probe lists what looks wrong; the corrections are kept per site.
    private func learnFixups(for tab: WebTab, host: String) {
        fixupTasks[tab.id]?.cancel()
        let tabID = tab.id
        fixupTasks[tabID] = Task { [weak self, weak tab] in
            try? await Task.sleep(for: Self.settleDelay)
            guard !Task.isCancelled, let self, let tab else { return }
            let path = tab.webView.url.map(SiteDarkModeStore.path(for:))
            // a tab on a non-persistent data store (temporary or private) keeps nothing, so nothing is stored for it.
            let persists = tab.webView.configuration.websiteDataStore.isPersistent
            let returned = await ReaderCenter.shared.darkModeIntelligence.ensureFixups(
                host: host,
                path: path,
                persist: persists,
                probe: { await Self.evaluateText(SiteDarkModeScript.probeSource(), in: tab) },
                fallback: nil
            )
            guard !Task.isCancelled, SiteDarkModeStore.isEnabled(forHost: host, privateSession: !persists),
                  tab.webView.url.flatMap(SiteDarkModeStore.hostKey(for:)) == host else { return }
            // the run is shared per host, so its result may belong to another page; this page's own saved set wins.
            let fixups = (persists ? SiteDarkModeStore.fixups(forHost: host, path: path) : nil) ?? returned
            sync(tab.webView.configuration.userContentController, tabID: tabID, url: tab.webView.url, isPrivate: !persists)
            run(SiteDarkModeScript.engineSource(fixups: fixups), in: tab)
        }
    }

    // the main frame and every frame that has reported itself; a frame that has since gone just fails quietly.
    // `transition` is a function body that replaces the script for the main frame only, where the wipe plays. it is
    // awaited, and the rim starts when the page reports that its own wipe is about to start.
    private func run(_ script: String, in tab: WebTab, transition: String? = nil) {
        if let transition {
            runTransition(transition, in: tab)
        } else {
            tab.webView.evaluateJavaScript(script, in: nil, in: Self.world) { _ in }
        }
        for frame in frames[tab.id] ?? [] {
            tab.webView.evaluateJavaScript(script, in: frame.info, in: Self.world) { _ in }
        }
    }

    private func runTransition(_ body: String, in tab: WebTab) {
        Task { [weak tab] in
            let result = try? await tab?.webView.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: Self.world) as? String
            let status = result ?? "failed"
            Self.logger.notice("toggle result \(status, privacy: .public)")
            if SiteDarkModeScript.transitionOutcome(status) == "transition" { _ = tab?.beginDarkModeReveal() }
        }
    }

    private static func evaluateText(_ script: String, in tab: WebTab) async -> String? {
        let result = try? await tab.webView.evaluateJavaScript(script, in: nil, contentWorld: world)
        return result as? String
    }
}

// the controller keeps its handlers alive, so this one only holds the coordinator weakly.
final class DarkModeFrameHandler: NSObject, WKScriptMessageHandler {
    private weak var coordinator: SiteDarkModeCoordinator?
    private let tabID: TabID

    init(coordinator: SiteDarkModeCoordinator, tabID: TabID) {
        self.coordinator = coordinator
        self.tabID = tabID
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], body["type"] as? String == "frame",
              let id = body["id"] as? String else { return }
        coordinator?.noteFrame(message.frameInfo, id: id, tabID: tabID)
    }
}
