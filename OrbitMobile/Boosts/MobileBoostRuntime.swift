import Observation
import SwiftUI
import WebKit

// applies every enabled boost to the pages it matches, as BoostRuntime does on the mac: the compiled scripts go into
// each tab's content controller in the page world, and an edit restyles the pages already showing.
@MainActor
final class MobileBoostRuntime {
    static let shared = MobileBoostRuntime()

    private(set) var store: BoostStore?

    private struct Installed {
        weak var tab: WebTab?
        var sources: Set<String>
    }

    private var installed: [TabID: Installed] = [:]
    // every boost a page may still carry a style for, so a deleted one is taken off too.
    private var styledBoostIDs: Set<UUID> = []

    func configure(store: BoostStore) {
        guard self.store !== store else { return }
        self.store = store
        styledBoostIDs = Set(store.boosts.map(\.id))
        observe()
    }

    func attach(_ tab: WebTab) {
        install(into: tab)
    }

    func forget(_ id: TabID) {
        installed.removeValue(forKey: id)
    }

    // MARK: scripts

    static func webKitScript(_ script: UserScript) -> WKUserScript {
        let source = UserScriptSource.wrapped(script, tag: script.id.uuidString)
        let time: WKUserScriptInjectionTime = script.injectionTime == .documentStart ? .atDocumentStart : .atDocumentEnd
        if let world = script.contentWorld {
            return WKUserScript(source: source, injectionTime: time, forMainFrameOnly: !script.allFrames, in: .world(name: world))
        }
        return WKUserScript(source: source, injectionTime: time, forMainFrameOnly: !script.allFrames)
    }

    private func install(into tab: WebTab) {
        let controller = tab.webView.configuration.userContentController
        let scripts = (store?.allCompiledScripts() ?? []).map(Self.webKitScript)
        let sources = Set(scripts.map(\.source))
        let previous = installed[tab.id]?.sources ?? []
        if previous == sources, installed[tab.id]?.tab === tab { return }
        // the controller can only drop every script at once, so the others go back in.
        if !previous.isEmpty {
            let others = controller.userScripts.filter { !previous.contains($0.source) }
            controller.removeAllUserScripts()
            for script in others { controller.addUserScript(script) }
        }
        for script in scripts { controller.addUserScript(script) }
        installed[tab.id] = Installed(tab: tab, sources: sources)
    }

    // MARK: live changes

    private func observe() {
        withObservationTracking {
            _ = store?.boosts
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.boostsDidChange()
                self.observe()
            }
        }
    }

    // also run when Boosts are switched on or off for every site.
    func boostsDidChange() {
        for (id, entry) in installed {
            guard let tab = entry.tab else {
                installed.removeValue(forKey: id)
                continue
            }
            install(into: tab)
            restyle(tab)
        }
        styledBoostIDs = Set(store?.boosts.map(\.id) ?? [])
    }

    // swaps each boost's stylesheet in the page for its current css, or removes it where the boost no longer applies.
    func restyle(_ tab: WebTab) {
        guard let store, let host = tab.webView.url?.host()?.lowercased() else { return }
        let matching = Set(store.boosts(forHost: host).map(\.id))
        let ids = styledBoostIDs.union(store.boosts.map(\.id))
        var replacements: [String] = []
        for id in ids {
            let boost = store.boost(id) ?? Boost(id: id, name: "", host: "")
            let applies = BoostsGlobalSettings.isEnabled && boost.isEnabled && matching.contains(id)
            let css = applies ? BoostCompiler.compiledCSS(for: boost) : ""
            let tag = BoostCompiler.scriptID(for: boost, kind: .stylesheet).uuidString
            replacements.append(UserScriptSource.liveStylesheetReplacement(tag: tag, css: css))
        }
        guard !replacements.isEmpty else { return }
        tab.webView.evaluateJavaScript(replacements.joined(separator: "\n"), completionHandler: nil)
    }
}

// zap mode on one page: a tap on the page picks an element, the ladder widens the pick to related elements, and the
// chosen selector is hidden by the boost.
@MainActor
@Observable
final class BoostZapSession {
    private(set) var isActive = false
    var pick: ZapPick?
    var level: Double = 0
    private(set) var matchCount = 0

    @ObservationIgnored private weak var tab: WebTab?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?

    var selectedSelector: String? {
        guard let pick else { return nil }
        let index = min(Int(level), max(pick.ladder.count - 1, 0))
        return pick.ladder.indices.contains(index) ? pick.ladder[index] : pick.ladder.first ?? pick.tag
    }

    var narrowestSelector: String? { pick.map { $0.ladder.first ?? $0.tag } }

    func start(on tab: WebTab) {
        stop()
        self.tab = tab
        isActive = true
        pick = nil
        level = 0
        pollTask = Task { [weak self, weak tab] in
            guard let tab else { return }
            _ = await Self.run(ZapEngine.activateScript, in: tab)
            while !Task.isCancelled {
                if let raw = await Self.run(ZapEngine.pollScript, in: tab), let picked = ZapEngine.decodePick(raw) {
                    self?.pick = picked
                    self?.level = 0
                    self?.preview()
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        previewTask?.cancel()
        previewTask = nil
        pick = nil
        isActive = false
        if let tab {
            tab.webView.evaluateJavaScript(ZapEngine.deactivateScript, completionHandler: nil)
        }
    }

    func clearPick() {
        pick = nil
        if let tab {
            tab.webView.evaluateJavaScript(ZapEngine.clearPreviewScript, completionHandler: nil)
        }
    }

    func preview() {
        previewTask?.cancel()
        guard let selector = selectedSelector, let tab else { return }
        previewTask = Task { [weak self, weak tab] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, let tab else { return }
            let result = await Self.run(ZapEngine.previewScript(selector: selector), in: tab)
            self?.matchCount = (result as? Int) ?? (result as? NSNumber)?.intValue ?? 0
        }
    }

    private static func run(_ script: String, in tab: WebTab) async -> Any? {
        await withCheckedContinuation { continuation in
            tab.webView.evaluateJavaScript(script) { result, _ in
                continuation.resume(returning: result)
            }
        }
    }
}
