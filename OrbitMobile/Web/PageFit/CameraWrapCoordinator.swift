import Foundation
import OSLog
import UIKit
import WebKit

// refits a page so a camera cut-out over it hides nothing: text flows around it, a toolbar row steps clear of it,
// or the page's top moves below it. with page fit off (or the site shown as original) only the last is used.
@MainActor
final class CameraWrapCoordinator {
    static let shared = CameraWrapCoordinator()

    private static let logger = Logger(subsystem: "com.orbit.browser", category: "PageFit")
    // points kept between the camera and a page pushed below it.
    private static let insetGap: CGFloat = 4
    private static let mutationInterval: Duration = .seconds(1)

    private struct Entry {
        weak var tab: WebTab?
        var exclusions: [CGRect] = []
        var baseTopInset: CGFloat = 0
        var task: Task<Void, Never>?
        var hasEdits = false
        var lastMutationRun: ContinuousClock.Instant?
        var handler: CameraWrapMessageHandler?
    }

    private var entries: [TabID: Entry] = [:]
    private let cache = CameraWrapCache()
    private let settings = PageFitSettings.shared

    private init() {}

    func setExclusions(_ rects: [CGRect], baseTopInset: CGFloat, for tab: WebTab) {
        let rects = rects.map(\.integral).filter { !$0.isEmpty }
        Self.logger.debug("camera wrap exclusions \(rects.map { NSCoder.string(for: $0) }.joined(separator: " "), privacy: .public)")
        var entry = entries[tab.id] ?? Entry()
        guard rects != entry.exclusions || (!rects.isEmpty && abs(baseTopInset - entry.baseTopInset) > 0.5) else { return }
        entry.tab = tab
        entry.exclusions = rects
        entry.baseTopInset = baseTopInset
        entries[tab.id] = entry
        if rects.isEmpty {
            clear(tab)
        } else {
            schedule(tab, settle: .milliseconds(120))
        }
    }

    func viewportDidChange(_ tab: WebTab) {
        guard hasExclusions(tab) else { return }
        schedule(tab, settle: .milliseconds(300))
    }

    func layoutDidSettle(_ tab: WebTab) {
        guard hasExclusions(tab) else { return }
        schedule(tab, settle: nil)
    }

    // page fit switched on or off: wrapped pages move between the full wrap and the plain inset.
    func settingsDidChange() {
        for entry in entries.values where !entry.exclusions.isEmpty {
            if let tab = entry.tab { schedule(tab, settle: nil) }
        }
    }

    func pageDidMutate(_ tab: WebTab) {
        guard hasExclusions(tab) else { return }
        let now = ContinuousClock.now
        if let last = entries[tab.id]?.lastMutationRun, now - last < Self.mutationInterval { return }
        entries[tab.id]?.lastMutationRun = now
        schedule(tab, settle: .milliseconds(100))
    }

    func forget(_ tab: WebTab) {
        guard let entry = entries.removeValue(forKey: tab.id) else { return }
        entry.task?.cancel()
        if entry.handler != nil {
            tab.webView.configuration.userContentController.removeScriptMessageHandler(
                forName: CameraWrapProbe.messageName,
                contentWorld: CameraWrapProbe.world
            )
        }
    }

    // MARK: running

    private func hasExclusions(_ tab: WebTab) -> Bool {
        !(entries[tab.id]?.exclusions.isEmpty ?? true)
    }

    private func schedule(_ tab: WebTab, settle: Duration?) {
        entries[tab.id]?.task?.cancel()
        entries[tab.id]?.task = Task { [weak self, weak tab] in
            if let settle {
                try? await Task.sleep(for: settle)
            }
            guard let self, let tab, !Task.isCancelled else { return }
            await wrap(tab)
        }
    }

    private func clear(_ tab: WebTab) {
        guard var entry = entries[tab.id] else { return }
        entry.task?.cancel()
        entry.task = nil
        let hadEdits = entry.hasEdits
        entry.hasEdits = false
        entries[tab.id] = entry
        tab.setCameraTopInset(0)
        guard hadEdits else { return }
        Task { [weak tab] in
            guard let tab else { return }
            do {
                try await CameraWrapProbe.remove(in: tab.webView)
            } catch {
                Self.logger.error("camera wrap removal failed: \(error.localizedDescription, privacy: .public)")
            }
            tab.sampleTopColor()
        }
    }

    private static func host(of url: URL?) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url.host()?.lowercased()
    }

    private func wrap(_ tab: WebTab) async {
        guard let entry = entries[tab.id], !entry.exclusions.isEmpty else { return }
        let exclusions = entry.exclusions
        let baseTop = entry.baseTopInset
        let url = tab.webView.url
        let host = Self.host(of: url)
        let scheme = url?.scheme?.lowercased()
        let canEdit = scheme == "http" || scheme == "https" || scheme == "file"
        let fitsPages = settings.isEnabled && !(host.map { settings.showsOriginal(host: $0) } ?? false)

        guard canEdit, fitsPages else {
            if entry.hasEdits { await removeEdits(from: tab) }
            guard isCurrent(tab, url: url, exclusions: exclusions) else { return }
            tab.setCameraTopInset(Self.topInset(for: Array(exclusions.indices), in: exclusions, baseTop: baseTop))
            tab.sampleTopColor()
            return
        }

        registerHandler(for: tab)
        let pageRects = exclusions.map { $0.offsetBy(dx: 0, dy: -baseTop) }
        let result: CameraWrapProbeResult
        do {
            result = try await CameraWrapProbe.run(in: tab.webView, exclusions: pageRects)
        } catch {
            Self.logger.error("camera wrap probe failed: \(error.localizedDescription, privacy: .public)")
            guard isCurrent(tab, url: url, exclusions: exclusions) else { return }
            tab.setCameraTopInset(Self.topInset(for: Array(exclusions.indices), in: exclusions, baseTop: baseTop))
            return
        }
        guard isCurrent(tab, url: url, exclusions: exclusions) else { return }

        let clear = Set(result.spots.filter { $0.empty == true }.map(\.i))
        let decisions = await decisions(for: result, url: url, host: host).filter { !clear.contains($0.index) }
        guard isCurrent(tab, url: url, exclusions: exclusions) else { return }

        var applied: Set<Int> = []
        do {
            applied = try await CameraWrapProbe.apply(decisions, spots: result.spots, in: tab.webView)
        } catch {
            Self.logger.error("camera wrap apply failed: \(error.localizedDescription, privacy: .public)")
        }
        guard isCurrent(tab, url: url, exclusions: exclusions) else { return }
        entries[tab.id]?.hasEdits = !applied.isEmpty

        let summary = decisions.map { "\($0)" }.joined(separator: "; ") + " spots " + result.spots.map { "\($0)" }.joined(separator: "; ")
        Self.logger.debug("camera wrap on \(host ?? "-", privacy: .public): \(summary, privacy: .public), applied \(applied.sorted(), privacy: .public)")
        let inset = exclusions.indices.filter { !applied.contains($0) && !clear.contains($0) }
        tab.setCameraTopInset(Self.topInset(for: inset, in: exclusions, baseTop: baseTop))
        tab.sampleTopColor()
    }

    private func decisions(for result: CameraWrapProbeResult, url: URL?, host: String?) async -> [CameraWrapDecision] {
        let wantsModel = settings.usesAppleIntelligence && PageFitIntelligence.isAvailable
        let key = CameraWrapCacheKey(url: url, host: host, result: result, appleIntelligence: wantsModel)
        if let hit = cache.decisions(for: key) { return hit }
        var decisions = CameraWrapFixer.decisions(for: result)
        var modelFailed = false
        if wantsModel {
            if let planned = await CameraWrapPlanner.plan(for: result) {
                decisions = planned
            } else {
                modelFailed = true
            }
        }
        if !modelFailed { cache.store(decisions, for: key) }
        return decisions
    }

    private func removeEdits(from tab: WebTab) async {
        do {
            try await CameraWrapProbe.remove(in: tab.webView)
        } catch {
            Self.logger.error("camera wrap removal failed: \(error.localizedDescription, privacy: .public)")
        }
        entries[tab.id]?.hasEdits = false
    }

    private func isCurrent(_ tab: WebTab, url: URL?, exclusions: [CGRect]) -> Bool {
        !Task.isCancelled && tab.webView.url == url && entries[tab.id]?.exclusions == exclusions
    }

    // pushing the top down only helps a camera at the top of the page; one further down is left to the wrap.
    private static func topInset(for indices: [Int], in exclusions: [CGRect], baseTop: CGFloat) -> CGFloat {
        indices.reduce(0) { inset, index in
            let rect = exclusions[index]
            let fromTop = rect.minY - baseTop
            guard fromTop <= max(60, rect.height * 2), rect.maxY > baseTop else { return inset }
            return max(inset, rect.maxY - baseTop + insetGap)
        }
    }

    private func registerHandler(for tab: WebTab) {
        guard entries[tab.id]?.handler == nil else { return }
        let handler = CameraWrapMessageHandler(tab: tab)
        tab.webView.configuration.userContentController.add(
            handler,
            contentWorld: CameraWrapProbe.world,
            name: CameraWrapProbe.messageName
        )
        entries[tab.id]?.handler = handler
    }
}

final class CameraWrapMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var tab: WebTab?

    init(tab: WebTab) {
        self.tab = tab
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let tab, message.webView === tab.webView, message.frameInfo.isMainFrame else { return }
        CameraWrapCoordinator.shared.pageDidMutate(tab)
    }
}

nonisolated struct CameraWrapCacheKey: Hashable, Sendable {
    let host: String
    let pathBucket: String
    let widthBucket: Int
    let signature: Int
    let appleIntelligence: Bool

    init(url: URL?, host: String?, result: CameraWrapProbeResult, appleIntelligence: Bool) {
        self.host = host ?? url?.scheme ?? ""
        pathBucket = url?.pathComponents.dropFirst().first ?? ""
        widthBucket = Int((Double(result.viewportWidth) / 10).rounded()) * 10
        self.appleIntelligence = appleIntelligence
        var hasher = Hasher()
        for spot in result.spots {
            hasher.combine(spot.i)
            hasher.combine(spot.side)
            hasher.combine(Int(spot.cam.x / 4))
            hasher.combine(Int(spot.cam.y / 4))
            hasher.combine(Int(spot.cam.w / 4))
            hasher.combine(Int(spot.cam.h / 4))
            if let target = spot.target {
                hasher.combine(target.tag)
                hasher.combine(target.display)
                hasher.combine(target.pinned)
                hasher.combine(target.controls)
                hasher.combine(target.flows)
            } else {
                hasher.combine("none")
            }
        }
        signature = hasher.finalize()
    }
}

final class CameraWrapCache {
    private let capacity: Int
    private var entries: [CameraWrapCacheKey: [CameraWrapDecision]] = [:]
    private var order: [CameraWrapCacheKey] = []

    init(capacity: Int = 100) {
        self.capacity = capacity
    }

    func decisions(for key: CameraWrapCacheKey) -> [CameraWrapDecision]? {
        guard let value = entries[key] else { return nil }
        touch(key)
        return value
    }

    func store(_ decisions: [CameraWrapDecision], for key: CameraWrapCacheKey) {
        entries[key] = decisions
        touch(key)
        while order.count > capacity {
            entries.removeValue(forKey: order.removeFirst())
        }
    }

    private func touch(_ key: CameraWrapCacheKey) {
        if let index = order.firstIndex(of: key) { order.remove(at: index) }
        order.append(key)
    }
}
