import AppKit
import Foundation
import OSLog
import WebKit

// keeps each page's document-start script and every open page in step with SiteDarkModeStore.
@MainActor
final class SiteDarkModeRuntime {
    static let shared = SiteDarkModeRuntime()

    // a page cannot reach the engine's globals or replace its fixups from the page's own world.
    static let worldName = "OrbitDarkMode"

    private let intelligence = SiteDarkModeIntelligence()
    private let installations = NSMapTable<WKUserContentController, Installation>.weakToStrongObjects()
    private var compiled: [CompiledKey: CompiledScript] = [:]
    private var revision = 0
    private var syncedRevision: Int?
    private var knownEnabled: Set<String> = []
    private var switchedOff: Set<String> = []
    private var observer: NSObjectProtocol?

    init() {}

    func start() {
        guard observer == nil else { return }
        for privateSession in [false, true] {
            for host in SiteDarkModeStore.enabledHosts(privateSession: privateSession) {
                knownEnabled.insert(Self.knownKey(host, privateSession: privateSession))
            }
        }
        observer = NotificationCenter.default.addObserver(
            forName: SiteDarkModeStore.didChangeNotification, object: nil, queue: .main
        ) { [weak self] note in
            let host = note.userInfo?[SiteDarkModeStore.hostUserInfoKey] as? String
            let isPrivateChange = note.userInfo?[SiteDarkModeStore.privateSessionUserInfoKey] as? Bool ?? false
            MainActor.assumeIsolated { self?.hostDidChange(host, privateChange: isPrivateChange) }
        }
    }

    private static func knownKey(_ host: String, privateSession: Bool) -> String {
        (privateSession ? "private:" : "") + host
    }

    // MARK: - queries

    // a private session keeps its own choices and falls back to the saved ones.
    static func isActive(for url: URL?, privateSession: Bool) -> Bool {
        guard let url, let key = SiteDarkModeStore.hostKey(for: url) else { return false }
        return SiteDarkModeStore.isEnabled(forHost: key, privateSession: privateSession)
    }

    // the page that wipes when it changes, and where the wipe starts, as fractions of its viewport.
    struct Reveal {
        let contentsID: ObjectIdentifier
        let originX: Double
        let originY: Double
        // called with the page's status word when its wipe is about to start (`transition`), or why it did not play.
        let onOutcome: @MainActor (String) -> Void

        init(contents: any WebContents, originX: Double, originY: Double, onOutcome: @escaping @MainActor (String) -> Void) {
            contentsID = ObjectIdentifier(contents as AnyObject)
            self.originX = originX
            self.originY = originY
            self.onOutcome = onOutcome
        }
    }

    private static let logger = Logger(subsystem: "com.orbit.browser", category: "SiteDarkMode")

    // runs the toggle in the page and waits for its wipe to be about to start; the log keeps the result, so a page that
    // fell back to a plain change can be told apart from one that played.
    // `then` runs once the page has settled, so nothing else restyles it before the wipe captures the old state.
    private func evaluateTransition(_ body: String, in contents: any WebContents, reveal: Reveal, then: (() -> Void)? = nil) {
        Task {
            let result = try? await contents.evaluateAsyncJavaScript(body, inWorld: Self.worldName) as? String
            let status = result ?? "failed"
            Self.logger.notice("toggle result \(status, privacy: .public)")
            reveal.onOutcome(SiteDarkModeScript.transitionOutcome(status))
            then?()
        }
    }

    // taken by the next change notification, which applies the toggle to that page behind the wipe.
    private var pendingReveal: Reveal?

    @discardableResult
    func toggle(for url: URL?, session: (any EngineSession)?, reveal: Reveal? = nil) -> Bool {
        guard let url, let session, let key = SiteDarkModeStore.hostKey(for: url) else { return false }
        let privateSession = !session.isPersistent
        let isOn = SiteDarkModeStore.isEnabled(forHost: key, privateSession: privateSession)
        pendingReveal = reveal
        SiteDarkModeStore.setEnabled(!isOn, forHost: key, privateSession: privateSession)
        return true
    }

    // the saved choices outlive private windows, the private ones end with the last of them.
    func privateWindowDidClose() {
        guard !WebKitLiveContents.all.contains(where: { !$0.session.isPersistent }) else { return }
        SiteDarkModeStore.endPrivateSession()
    }

    // MARK: - page scripts

    // one per content controller, which a popup shares with its opener
    private final class Installation {
        struct Page {
            var mainHost: String?
            var frameHosts: Set<String> = []
        }

        var pages: [UUID: Page] = [:]
        var scripts: [String: WKUserScript] = [:]
    }

    private struct CompiledKey: Hashable {
        var host: String
        var allFrames: Bool
    }

    private struct CompiledScript {
        var fixups: [SiteDarkModeFixup]
        var script: WKUserScript
    }

    // called before a navigation commits and again for its final address, so the script is there at document start
    func prepareNavigation(_ contents: WebKitWebContents, to url: URL, isMainFrame: Bool) {
        let controller = contents.webView.configuration.userContentController
        let host = SiteDarkModeStore.hostKey(for: url)
        let privateSession = !contents.session.isPersistent
        let installation: Installation
        if let existing = installations.object(forKey: controller) {
            installation = existing
        } else {
            installation = Installation()
            installations.setObject(installation, forKey: controller)
        }
        if isMainFrame {
            installation.pages[contents.id] = Installation.Page(mainHost: host)
        } else {
            guard let host, SiteDarkModeStore.isEnabled(forHost: host, privateSession: privateSession) else { return }
            installation.pages[contents.id, default: Installation.Page()].frameHosts.insert(host)
        }
        if installation.pages.count > 1 {
            let live = Set(WebKitLiveContents.all.map(\.id))
            installation.pages = installation.pages.filter { live.contains($0.key) }
        }
        if installation.scripts.isEmpty, SiteDarkModeStore.hasNoEnabledHosts { return }
        apply(installation, to: controller, privateSession: privateSession)
    }

    // the engine has just dropped every script on the controller
    func restoreScripts(on controller: WKUserContentController) {
        guard let installation = installations.object(forKey: controller) else { return }
        for script in installation.scripts.values { controller.addUserScript(script) }
    }

    // a page can open or commit while a change still waits for the old theme to be removed
    func prepareSession(_ session: any EngineSession, env: AppEnvironment) {
        syncScripts(WebKitLiveContents.all)
    }

    private func syncScripts(_ live: [WebKitWebContents]) {
        guard syncedRevision != revision else { return }
        syncedRevision = revision
        for contents in live {
            let controller = contents.webView.configuration.userContentController
            guard let installation = installations.object(forKey: controller) else { continue }
            apply(installation, to: controller, privateSession: !contents.session.isPersistent)
        }
    }

    // other frames get a script only once one of them goes to a dark host, so ad frames never carry it otherwise
    private func apply(_ installation: Installation, to controller: WKUserContentController, privateSession: Bool) {
        var wanted: [String: Bool] = [:]
        for page in installation.pages.values {
            for host in page.frameHosts { wanted[host] = true }
            if let host = page.mainHost, wanted[host] == nil { wanted[host] = false }
        }
        var desired: [String: WKUserScript] = [:]
        for (host, allFrames) in wanted where SiteDarkModeStore.isEnabled(forHost: host, privateSession: privateSession) {
            desired[host] = compiledScript(forHost: host, allFrames: allFrames)
        }
        for (host, script) in installation.scripts where desired[host] !== script {
            Self.remove(script, from: controller)
            installation.scripts[host] = nil
        }
        for (host, script) in desired where installation.scripts[host] == nil {
            controller.addUserScript(script)
            installation.scripts[host] = script
        }
    }

    private func compiledScript(forHost host: String, allFrames: Bool) -> WKUserScript {
        let key = CompiledKey(host: host, allFrames: allFrames)
        let fixups = SiteDarkModeStore.fixups(forHost: host) ?? []
        if let current = compiled[key], current.fixups == fixups { return current.script }
        let script = WKUserScript(
            source: UserScriptSource.scoped(
                SiteDarkModeScript.engineSource(fixups: fixups), patterns: Self.matchPatterns(forHost: host)
            ),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: !allFrames,
            in: WKContentWorld.world(name: Self.worldName)
        )
        compiled[key] = CompiledScript(fixups: fixups, script: script)
        return script
    }

    private static func remove(_ script: WKUserScript, from controller: WKUserContentController) {
        let selector = NSSelectorFromString("_removeUserScript:")
        if controller.responds(to: selector) {
            _ = controller.perform(selector, with: script)
            return
        }
        let others = controller.userScripts.filter { $0 !== script && $0.source != script.source }
        controller.removeAllUserScripts()
        for other in others { controller.addUserScript(other) }
    }

    static func matchPatterns(forHost host: String) -> [String] {
        var hosts = [host]
        if !host.hasPrefix("www.") { hosts.append("www.\(host)") }
        return hosts.flatMap { ["https://\($0)/*", "http://\($0)/*"] }
    }

    // MARK: - live pages

    // a private change reaches private tabs only; a saved change reaches every tab, and a private tab that has its own choice keeps it.
    private func hostDidChange(_ host: String?, privateChange: Bool) {
        revision += 1
        let reveal = pendingReveal
        pendingReveal = nil
        let live = WebKitLiveContents.all
        guard let host else {
            syncScripts(live)
            return
        }

        var becameEnabled: [Bool: Bool] = [:]
        for privateSession in [false, true] {
            let key = Self.knownKey(host, privateSession: privateSession)
            if SiteDarkModeStore.isEnabled(forHost: host, privateSession: privateSession) {
                becameEnabled[privateSession] = knownEnabled.insert(key).inserted
                switchedOff.remove(key)
            } else {
                if knownEnabled.remove(key) != nil { switchedOff.insert(key) }
                becameEnabled[privateSession] = false
            }
        }
        if !knownEnabled.contains(Self.knownKey(host, privateSession: false)),
           !knownEnabled.contains(Self.knownKey(host, privateSession: true)) {
            compiled = compiled.filter { $0.key.host != host }
        }

        let affected = live.filter {
            $0.navigationState.url.flatMap(SiteDarkModeStore.hostKey(for:)) == host
                && (!privateChange || !$0.session.isPersistent)
        }
        let became = becameEnabled
        func isDark(_ contents: WebKitWebContents) -> Bool {
            SiteDarkModeStore.isEnabled(forHost: host, privateSession: !contents.session.isPersistent)
        }
        let leaving = affected.filter { !isDark($0) }
        let staying = affected.filter(isDark)

        func finish() {
            syncScripts(live)
            for contents in staying {
                let path = contents.navigationState.url.map(SiteDarkModeStore.path(for:))
                let fixups = SiteDarkModeStore.fixups(forHost: host, path: path) ?? []
                let didBecome = became[!contents.session.isPersistent] == true
                if didBecome, let reveal, reveal.contentsID == ObjectIdentifier(contents) {
                    // refining applies the engine plainly; run before the wipe's first frame it would darken the old image too
                    evaluateTransition(
                        SiteDarkModeScript.toggleBody(on: true, originX: reveal.originX, originY: reveal.originY, fixups: fixups),
                        in: contents,
                        reveal: reveal
                    ) { [weak self, weak contents] in
                        guard let self, let contents else { return }
                        self.refine(contents, host: host)
                    }
                } else {
                    evaluate(SiteDarkModeScript.engineSource(fixups: fixups), in: contents)
                    if didBecome { refine(contents, host: host) }
                }
            }
        }

        guard !leaving.isEmpty else {
            finish()
            return
        }
        // the removal runs before the scripts are reinstalled, so nothing re-applies it on the way out
        Task {
            for contents in leaving {
                if let reveal, reveal.contentsID == ObjectIdentifier(contents) {
                    // not awaited here: the wipe settles when it starts, and nothing re-applies the theme meanwhile
                    evaluateTransition(
                        SiteDarkModeScript.toggleBody(on: false, originX: reveal.originX, originY: reveal.originY),
                        in: contents,
                        reveal: reveal
                    )
                } else {
                    _ = try? await contents.evaluateJavaScript(SiteDarkModeScript.removalSource(), inWorld: Self.worldName)
                }
            }
            finish()
        }
    }

    private func evaluate(_ source: String, in contents: any WebContents) {
        Task { _ = try? await contents.evaluateJavaScript(source, inWorld: Self.worldName) }
    }

    // MARK: - refinement

    func pageDidFinishLoading(_ contents: any WebContents, url: URL) {
        guard let host = SiteDarkModeStore.hostKey(for: url) else { return }
        let privateSession = !contents.session.isPersistent
        guard SiteDarkModeStore.isEnabled(forHost: host, privateSession: privateSession) else {
            // back and forward can bring a page back whole, still wearing a theme switched off since
            if switchedOff.contains(Self.knownKey(host, privateSession: privateSession)) {
                evaluate(SiteDarkModeScript.removalSource(), in: contents)
            }
            return
        }
        refine(contents, host: host)
    }

    private func refine(_ contents: any WebContents, host: String) {
        let persistent = contents.session.isPersistent
        guard let url = contents.navigationState.url else { return }
        let path = SiteDarkModeStore.path(for: url)
        Task { [weak contents] in
            guard let contents else { return }
            let ensured = await intelligence.ensureFixups(
                host: host,
                path: path,
                persist: persistent,
                probe: { [weak contents] in
                    guard let contents else { return nil }
                    return try? await contents.evaluateJavaScript(SiteDarkModeScript.probeSource(), inWorld: Self.worldName) as? String
                },
                fallback: PageTextFallbackFactory.make(persistent: persistent, isFeatureEnabled: AssistSettings.isDarkModeRefinementEnabled)
            )
            guard !contents.isClosed, SiteDarkModeStore.isEnabled(forHost: host, privateSession: !persistent),
                  contents.navigationState.url.flatMap(SiteDarkModeStore.hostKey(for:)) == host else { return }
            // a private window applies what it was given and never reads the store back
            let fixups = persistent ? (SiteDarkModeStore.fixups(forHost: host, path: path) ?? ensured) : ensured
            _ = try? await contents.evaluateJavaScript(SiteDarkModeScript.engineSource(fixups: fixups), inWorld: Self.worldName)
        }
    }
}

// builds the assist provider fallback the shared reader and dark mode code asks for; nil when it must not be used.
@MainActor
enum PageTextFallbackFactory {
    static func make(persistent: Bool, isFeatureEnabled: Bool) -> PageTextFallback? {
        guard persistent, isFeatureEnabled, let sink = AssistRuntime.providerOnlySink() else { return nil }
        return PageTextFallback(name: "Assist provider") { @MainActor system, user, maxTokens in
            try await sink.generate(AssistRequest(system: system, user: user, maxOutputTokens: maxTokens, temperature: 0))
        }
    }
}
