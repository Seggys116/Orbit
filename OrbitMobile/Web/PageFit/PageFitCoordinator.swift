import Foundation
import Observation
import OSLog
import WebKit

nonisolated enum PageFitStatus: Equatable, Sendable {
    case idle
    case measuring
    case fitted(ruleCount: Int, usedAppleIntelligence: Bool)
    case original
    case notNeeded
    case disabled
}

// one per tab, so a status change redraws only what shows that tab.
@MainActor
@Observable
private final class PageFitStatusSlot {
    var status: PageFitStatus
    // set once the tab is forgotten, so whatever read the slot looks again.
    var isRemoved = false

    init(_ status: PageFitStatus) {
        self.status = status
    }
}

// what orbit has in a document; an injection that would leave it equal changes nothing.
private struct PageFitContents: Equatable {
    let style: String?
    let viewportTag: Bool
    let reflowsText: Bool

    init(_ result: PageFitProbeResult) {
        style = result.orbitStyle
        viewportTag = result.orbitReflowed
        reflowsText = result.orbitReflowedText
    }

    init(_ css: PageFitCSS) {
        style = css.text.isEmpty ? nil : css.text
        viewportTag = css.reflows
        reflowsText = css.reflows && css.reflowsText
    }
}

@MainActor
@Observable
final class PageFitCoordinator {
    static let shared = PageFitCoordinator()

    private static let logger = Logger(subsystem: "com.orbit.browser", category: "PageFit")
    private static let lateLayoutDelay: Duration = .milliseconds(1500)
    private static let widthChangeThreshold: CGFloat = 40

    @ObservationIgnored private var slots: [TabID: PageFitStatusSlot] = [:]
    // read by lookups that found no slot, so a tab's first status still reaches them.
    private var missingStatusEpoch: UInt64 = 0
    @ObservationIgnored private var tracked: [TabID: TrackedTab] = [:]
    @ObservationIgnored private var tasks: [TabID: Task<Void, Never>] = [:]
    @ObservationIgnored private var widths: [TabID: CGFloat] = [:]
    @ObservationIgnored private let cache = PageFitCache()
    @ObservationIgnored private let settings = PageFitSettings.shared

    private struct TrackedTab {
        weak var tab: WebTab?
    }

    private init() {}

    func state(for tabID: TabID) -> PageFitStatus {
        guard let slot = slots[tabID], !slot.isRemoved else {
            _ = missingStatusEpoch
            return .idle
        }
        return slot.status
    }

    func pageDidFinish(_ tab: WebTab) {
        start(tab, recheck: true, settle: nil)
    }

    func viewportDidChange(_ tab: WebTab) {
        let width = tab.webView.bounds.width
        guard width > 0 else { return }
        if let last = widths[tab.id], abs(width - last) <= Self.widthChangeThreshold { return }
        widths[tab.id] = width
        guard slots[tab.id] != nil else { return }
        start(tab, recheck: false, settle: .milliseconds(300))
    }

    func setShowsOriginal(_ showsOriginal: Bool, for tab: WebTab) {
        guard let host = Self.host(of: tab.webView.url) else { return }
        settings.setShowsOriginal(showsOriginal, host: host)
        start(tab, recheck: false, settle: nil)
    }

    // the site was added to or taken off "shown as original", from the page menu or from settings.
    func originalChoiceDidChange(host: String) {
        for tab in tracked.values.compactMap(\.tab) where Self.host(of: tab.webView.url) == host {
            start(tab, recheck: false, settle: nil)
        }
    }

    func forget(_ tabID: TabID) {
        tasks.removeValue(forKey: tabID)?.cancel()
        removeStatus(for: tabID)
        widths.removeValue(forKey: tabID)
        tracked.removeValue(forKey: tabID)
    }

    private func setStatus(_ status: PageFitStatus, for id: TabID) {
        if let slot = slots[id] {
            if slot.status != status { slot.status = status }
        } else {
            slots[id] = PageFitStatusSlot(status)
            missingStatusEpoch &+= 1
        }
    }

    private func removeStatus(for id: TabID) {
        slots.removeValue(forKey: id)?.isRemoved = true
    }

    // MARK: running

    private func start(_ tab: WebTab, recheck: Bool, settle: Duration?) {
        tracked[tab.id] = TrackedTab(tab: tab)
        tasks[tab.id]?.cancel()
        tasks[tab.id] = Task { [weak self, weak tab] in
            guard let self, let tab else { return }
            if let settle {
                try? await Task.sleep(for: settle)
            }
            // a run replaced or forgotten before it began must not put a status back.
            if Task.isCancelled { return }
            await fit(tab)
            await fitRows(tab)
            // the camera wrap measures the fitted layout, so it follows every fit.
            if !Task.isCancelled { CameraWrapCoordinator.shared.layoutDidSettle(tab) }
            guard recheck, !Task.isCancelled else { return }
            try? await Task.sleep(for: Self.lateLayoutDelay)
            guard !Task.isCancelled else { return }
            await fit(tab)
            await fitRows(tab)
            if !Task.isCancelled { CameraWrapCoordinator.shared.layoutDidSettle(tab) }
        }
    }

    private static func host(of url: URL?) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url.host()?.lowercased()
    }

    private func fit(_ tab: WebTab) async {
        let id = tab.id
        guard let url = tab.webView.url, let host = Self.host(of: url) else {
            removeStatus(for: id)
            return
        }
        let hadStyle: Bool
        if case .fitted = slots[id]?.status { hadStyle = true } else { hadStyle = false }

        guard settings.isEnabled else {
            setStatus(.disabled, for: id)
            if hadStyle { await unfit(tab) }
            return
        }
        guard !settings.showsOriginal(host: host) else {
            setStatus(.original, for: id)
            await unfit(tab)
            return
        }

        if !hadStyle { setStatus(.measuring, for: id) }
        var result: PageFitProbeResult
        do {
            result = try await PageFitProbe.run(in: tab.webView)
            // reflow first, then measure the reflowed layout: its overflow is what the remaining rules must fix.
            if result.wantsDeviceWidth, !result.orbitReflowed {
                var reflow = PageFitCSS.empty
                reflow.reflows = true
                reflow.reflowsText = result.wantsReflow
                try await PageFitProbe.inject(reflow, in: tab.webView)
                try await Task.sleep(for: .milliseconds(350))
                guard isCurrent(tab, url: url) else { return }
                result = try await PageFitProbe.run(in: tab.webView)
            }
        } catch is CancellationError {
            return
        } catch {
            Self.logger.error("probe failed: \(error.localizedDescription, privacy: .public)")
            if slots[id]?.status == .measuring { setStatus(.idle, for: id) }
            return
        }
        guard isCurrent(tab, url: url) else { return }
        widths[id] = tab.webView.bounds.width

        var contents: PageFitContents? = PageFitContents(result)
        guard result.needsFit else {
            setStatus(.notNeeded, for: id)
            await inject(.empty, into: tab, holding: contents)
            return
        }

        let wantsModel = settings.usesAppleIntelligence && PageFitIntelligence.isAvailable
        let key = PageFitCacheKey(url: url, host: host, result: result, appleIntelligence: wantsModel)
        if let hit = cache.outcome(for: key) {
            await finish(tab, url: url, css: hit.css, holding: contents, usedAppleIntelligence: hit.usedAppleIntelligence)
            return
        }

        var css = PageFitFixer.css(for: result)
        if !css.isEmpty { contents = await inject(css, into: tab, holding: contents) }
        guard isCurrent(tab, url: url) else { return }

        var usedModel = false
        var modelFailed = false
        let indices = PageFitPlanner.candidateIndices(in: result)
        if wantsModel, !indices.isEmpty {
            // the page can change while the model thinks, so what it holds is no longer known.
            contents = nil
            if let rules = await PageFitPlanner.plan(for: result, indices: indices) {
                css.append(PageFitValueValidator.css(for: rules, findings: result.findings))
                usedModel = !rules.isEmpty
            } else {
                modelFailed = true
            }
        }
        guard isCurrent(tab, url: url) else { return }

        if !modelFailed {
            cache.store(PageFitOutcome(css: css, usedAppleIntelligence: usedModel), for: key)
        }
        await finish(tab, url: url, css: css, holding: contents, usedAppleIntelligence: usedModel)
    }

    private func finish(_ tab: WebTab, url: URL, css: PageFitCSS, holding contents: PageFitContents?, usedAppleIntelligence: Bool) async {
        await inject(css, into: tab, holding: contents)
        guard isCurrent(tab, url: url) else { return }
        setStatus(
            css.isEmpty ? .notNeeded : .fitted(ruleCount: css.ruleCount, usedAppleIntelligence: usedAppleIntelligence),
            for: tab.id
        )
    }

    // a top row whose items overlap or overflow lets its text field narrow, in every layout and whether or not a
    // camera sits over the page; with page fit off, or the site shown as original, the page keeps its own rows.
    private func fitRows(_ tab: WebTab) async {
        guard !Task.isCancelled, let host = Self.host(of: tab.webView.url) else { return }
        let enabled = settings.isEnabled && !settings.showsOriginal(host: host)
        do {
            let rows = try await PageFitProbe.fitRows(in: tab.webView, enabled: enabled)
            if rows > 0 { Self.logger.debug("fitted \(rows) top rows on \(host, privacy: .public)") }
        } catch {
            Self.logger.error("row fit failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func isCurrent(_ tab: WebTab, url: URL) -> Bool {
        !Task.isCancelled && tab.webView.url == url
    }

    // webkit keeps the scale a removed viewport tag gave the page, so once orbit's tag comes out only a fresh load
    // shows the page as it ships; that load finds the fit off and leaves it alone.
    private func unfit(_ tab: WebTab) async {
        do {
            if try await PageFitProbe.inject(.empty, in: tab.webView) { tab.webView.reload() }
        } catch {
            Self.logger.error("inject failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // skips the round trip when the document already holds this; returns what it holds afterwards, nil if unknown.
    @discardableResult
    private func inject(_ css: PageFitCSS, into tab: WebTab, holding contents: PageFitContents?) async -> PageFitContents? {
        let wanted = PageFitContents(css)
        guard wanted != contents else { return contents }
        do {
            try await PageFitProbe.inject(css, in: tab.webView)
            return wanted
        } catch {
            Self.logger.error("inject failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
