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

@MainActor
@Observable
final class PageFitCoordinator {
    static let shared = PageFitCoordinator()

    private static let logger = Logger(subsystem: "com.orbit.browser", category: "PageFit")
    private static let lateLayoutDelay: Duration = .milliseconds(1500)
    private static let widthChangeThreshold: CGFloat = 40

    private var statuses: [TabID: PageFitStatus] = [:]
    @ObservationIgnored private var tasks: [TabID: Task<Void, Never>] = [:]
    @ObservationIgnored private var widths: [TabID: CGFloat] = [:]
    @ObservationIgnored private let cache = PageFitCache()
    @ObservationIgnored private let settings = PageFitSettings.shared

    private init() {}

    func state(for tabID: TabID) -> PageFitStatus {
        statuses[tabID] ?? .idle
    }

    func pageDidFinish(_ tab: WebTab) {
        start(tab, recheck: true, settle: nil)
    }

    func viewportDidChange(_ tab: WebTab) {
        let width = tab.webView.bounds.width
        guard width > 0 else { return }
        if let last = widths[tab.id], abs(width - last) <= Self.widthChangeThreshold { return }
        widths[tab.id] = width
        guard statuses[tab.id] != nil else { return }
        start(tab, recheck: false, settle: .milliseconds(300))
    }

    func setShowsOriginal(_ showsOriginal: Bool, for tab: WebTab) {
        guard let host = Self.host(of: tab.webView.url) else { return }
        settings.setShowsOriginal(showsOriginal, host: host)
        start(tab, recheck: false, settle: nil)
    }

    func forget(_ tabID: TabID) {
        tasks.removeValue(forKey: tabID)?.cancel()
        statuses.removeValue(forKey: tabID)
        widths.removeValue(forKey: tabID)
    }

    // MARK: running

    private func start(_ tab: WebTab, recheck: Bool, settle: Duration?) {
        tasks[tab.id]?.cancel()
        tasks[tab.id] = Task { [weak self, weak tab] in
            guard let self, let tab else { return }
            if let settle {
                try? await Task.sleep(for: settle)
                if Task.isCancelled { return }
            }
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
            statuses.removeValue(forKey: id)
            return
        }
        let hadStyle: Bool
        if case .fitted = statuses[id] { hadStyle = true } else { hadStyle = false }

        guard settings.isEnabled else {
            statuses[id] = .disabled
            if hadStyle { await unfit(tab) }
            return
        }
        guard !settings.showsOriginal(host: host) else {
            statuses[id] = .original
            await unfit(tab)
            return
        }

        if !hadStyle { statuses[id] = .measuring }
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
            if statuses[id] == .measuring { statuses[id] = .idle }
            return
        }
        guard isCurrent(tab, url: url) else { return }
        widths[id] = tab.webView.bounds.width

        guard result.needsFit else {
            statuses[id] = .notNeeded
            await inject(.empty, into: tab)
            return
        }

        let wantsModel = settings.usesAppleIntelligence && PageFitIntelligence.isAvailable
        let key = PageFitCacheKey(url: url, host: host, result: result, appleIntelligence: wantsModel)
        if let hit = cache.outcome(for: key) {
            await finish(tab, url: url, css: hit.css, usedAppleIntelligence: hit.usedAppleIntelligence)
            return
        }

        var css = PageFitFixer.css(for: result)
        if !css.isEmpty { await inject(css, into: tab) }
        guard isCurrent(tab, url: url) else { return }

        var usedModel = false
        var modelFailed = false
        let indices = PageFitPlanner.candidateIndices(in: result)
        if wantsModel, !indices.isEmpty {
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
        await finish(tab, url: url, css: css, usedAppleIntelligence: usedModel)
    }

    private func finish(_ tab: WebTab, url: URL, css: PageFitCSS, usedAppleIntelligence: Bool) async {
        await inject(css, into: tab)
        guard isCurrent(tab, url: url) else { return }
        statuses[tab.id] = css.isEmpty
            ? .notNeeded
            : .fitted(ruleCount: css.ruleCount, usedAppleIntelligence: usedAppleIntelligence)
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

    private func inject(_ css: PageFitCSS, into tab: WebTab) async {
        do {
            try await PageFitProbe.inject(css, in: tab.webView)
        } catch {
            Self.logger.error("inject failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
