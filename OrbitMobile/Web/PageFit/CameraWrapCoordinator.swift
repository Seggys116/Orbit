import Foundation
import OSLog
import UIKit
import WebKit

// refits a page so a camera cut-out, and the status bar's cluster beside it, hides nothing: text flows around it,
// toolbar rows step clear of it or scroll sideways short of it, floating controls move out from under it, or the
// page's top moves below it. with page fit off (or the site shown as original) only the last is used. the page is
// looked at again as it changes, but edits only land while it is at rest.
@MainActor
final class CameraWrapCoordinator {
    static let shared = CameraWrapCoordinator()

    private static let logger = Logger(subsystem: "com.orbit.browser", category: "PageFit")
    // points kept between the camera and a page pushed below it.
    private static let insetGap: CGFloat = 4
    private static let mutationInterval: Duration = .seconds(1)
    // how long the page must stay still after scrolling before it counts as at rest.
    private static let restInterval: Duration = .milliseconds(250)
    // how far the page must move from where it was last wrapped before it is looked at again.
    private static let meaningfulScroll: CGFloat = 8

    private struct ScrollPosition {
        var offset: CGPoint
        let zoom: CGFloat
    }

    private struct Entry {
        weak var tab: WebTab?
        var exclusions: [CGRect] = []
        var baseTopInset: CGFloat = 0
        var task: Task<Void, Never>?
        var hasEdits = false
        var lastMutationRun: ContinuousClock.Instant?
        var handler: CameraWrapMessageHandler?
        // a run that found the page scrolling, to be made once it comes to rest.
        var waitingForRest = false
        // what the last applied plan was made from, so an unchanged page is left alone.
        var lastSpots: [CameraWrapSpot] = []
        var lastDecisions: [CameraWrapDecision] = []
        var lastApplied: Set<CameraWrapElementID> = []
        var observations: [NSKeyValueObservation] = []
        var lastScroll: ContinuousClock.Instant?
        var restTask: Task<Void, Never>?
        var wrapped: ScrollPosition?
    }

    private var entries: [TabID: Entry] = [:]
    private let cache = CameraWrapCache()
    private let settings = PageFitSettings.shared
    // set while orbit moves the page's inset, so the scroll that causes is not taken for the page's own.
    private var isInsetting = false

    private init() {}

    func setExclusions(_ rects: [CGRect], baseTopInset: CGFloat, for tab: WebTab) {
        let rects = Self.merged(rects.map(\.integral).filter { !$0.isEmpty })
        Self.logger.debug("camera wrap exclusions \(rects.map { NSCoder.string(for: $0) }.joined(separator: " "), privacy: .public)")
        var entry = entries[tab.id] ?? Entry()
        guard rects != entry.exclusions || (!rects.isEmpty && abs(baseTopInset - entry.baseTopInset) > 0.5) else { return }
        entry.tab = tab
        entry.exclusions = rects
        entry.baseTopInset = baseTopInset
        entries[tab.id] = entry
        if !rects.isEmpty { observe(tab) }
        if rects.isEmpty {
            clear(tab)
        } else {
            schedule(tab, settle: .milliseconds(120))
        }
    }

    // a camera and the status cluster drawn around it arrive as overlapping rectangles; the page fits around each
    // area once.
    static func merged(_ rects: [CGRect]) -> [CGRect] {
        var areas: [CGRect] = []
        for rect in rects {
            var area = rect
            while let index = areas.firstIndex(where: { $0.intersects(area) }) {
                area = area.union(areas.remove(at: index))
            }
            areas.append(area)
        }
        return areas.sorted { ($0.minY, $0.minX) < ($1.minY, $1.minX) }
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

    // the page changed what lies under a camera, or undid an edit; runs are spaced out so a busy page cannot
    // keep the wrap running, but the last change is always looked at.
    func pageDidMutate(_ tab: WebTab) {
        guard hasExclusions(tab) else { return }
        let now = ContinuousClock.now
        var settle = Duration.milliseconds(100)
        if let last = entries[tab.id]?.lastMutationRun, now - last < Self.mutationInterval {
            settle = max(settle, Self.mutationInterval - (now - last))
        }
        entries[tab.id]?.lastMutationRun = now + settle
        schedule(tab, settle: settle)
    }

    // a single-page site moved to another route without loading a new page.
    private func pageURLDidChange(_ tab: WebTab) {
        guard hasExclusions(tab) else { return }
        schedule(tab, settle: .milliseconds(400))
    }

    // scrolling stopped: a run that was held back is made, and pinned bars that scrolled into place are looked at.
    private func scrollDidRest(_ tab: WebTab) {
        guard hasExclusions(tab) else { return }
        entries[tab.id]?.waitingForRest = false
        schedule(tab, settle: .milliseconds(150))
    }

    func forget(_ tab: WebTab) {
        guard let entry = entries.removeValue(forKey: tab.id) else { return }
        entry.task?.cancel()
        entry.restTask?.cancel()
        entry.observations.forEach { $0.invalidate() }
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
            guard Self.isAtRest(tab) else {
                entries[tab.id]?.waitingForRest = true
                return
            }
            await wrap(tab)
        }
    }

    // the url, for route changes that load no page, and the scroll position, to know when scrolling has stopped.
    private func observe(_ tab: WebTab) {
        guard entries[tab.id]?.observations.isEmpty ?? false else { return }
        let url = tab.webView.observe(\.url, options: [.new]) { [weak self, weak tab] _, _ in
            MainActor.assumeIsolated {
                guard let self, let tab else { return }
                self.pageURLDidChange(tab)
            }
        }
        let offset = tab.webView.scrollView.observe(\.contentOffset, options: [.new]) { [weak self, weak tab] _, _ in
            MainActor.assumeIsolated {
                guard let self, let tab else { return }
                self.scrollDidMove(tab)
            }
        }
        entries[tab.id]?.observations = [url, offset]
    }

    private func scrollDidMove(_ tab: WebTab) {
        guard !isInsetting, let entry = entries[tab.id], !entry.exclusions.isEmpty else { return }
        // a held back run waits for any movement to come to rest, however small.
        guard entry.restTask != nil || entry.waitingForRest || Self.hasMoved(tab, from: entry.wrapped) else { return }
        entries[tab.id]?.lastScroll = .now
        guard entries[tab.id]?.restTask == nil else { return }
        entries[tab.id]?.restTask = Task { [weak self, weak tab] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.restInterval)
                guard let self, let tab, !Task.isCancelled else { return }
                let still = entries[tab.id]?.lastScroll.map { ContinuousClock.now - $0 >= Self.restInterval } ?? true
                guard still, Self.isAtRest(tab) else { continue }
                entries[tab.id]?.restTask = nil
                scrollDidRest(tab)
                return
            }
        }
    }

    // a script error carries the page's own message, which says far more than the generic description.
    private static func describe(_ error: Error) -> String {
        let info = (error as NSError).userInfo
        let message = info["WKJavaScriptExceptionMessage"] as? String
        let line = info["WKJavaScriptExceptionLineNumber"] as? NSNumber
        guard let message else { return error.localizedDescription }
        return line.map { "\(message) (line \($0))" } ?? message
    }

    private static func position(of tab: WebTab) -> ScrollPosition {
        let scrollView = tab.webView.scrollView
        return ScrollPosition(offset: scrollView.contentOffset, zoom: scrollView.zoomScale)
    }

    private static func hasMoved(_ tab: WebTab, from wrapped: ScrollPosition?) -> Bool {
        guard let wrapped else { return true }
        let now = position(of: tab)
        return abs(now.offset.x - wrapped.offset.x) > meaningfulScroll
            || abs(now.offset.y - wrapped.offset.y) > meaningfulScroll
            || abs(now.zoom - wrapped.zoom) > 0.01
    }

    private func setTopInset(_ inset: CGFloat, for tab: WebTab) {
        let before = tab.webView.scrollView.contentOffset
        isInsetting = true
        tab.setCameraTopInset(inset)
        isInsetting = false
        let after = tab.webView.scrollView.contentOffset
        entries[tab.id]?.wrapped?.offset.x += after.x - before.x
        entries[tab.id]?.wrapped?.offset.y += after.y - before.y
    }

    private static func isAtRest(_ tab: WebTab) -> Bool {
        let scrollView = tab.webView.scrollView
        return !scrollView.isTracking && !scrollView.isDecelerating && !scrollView.isZooming && !scrollView.isZoomBouncing
    }

    private func clear(_ tab: WebTab) {
        guard var entry = entries[tab.id] else { return }
        entry.task?.cancel()
        entry.task = nil
        entry.restTask?.cancel()
        entry.restTask = nil
        let hadEdits = entry.hasEdits
        entry.hasEdits = false
        entry.waitingForRest = false
        entry.lastSpots = []
        entry.lastDecisions = []
        entry.lastApplied = []
        // nothing to watch for without a camera over the page; a new exclusion observes again.
        entry.observations.forEach { $0.invalidate() }
        entry.observations = []
        entry.wrapped = nil
        entries[tab.id] = entry
        setTopInset(0, for: tab)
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
        entries[tab.id]?.wrapped = Self.position(of: tab)

        guard canEdit, fitsPages else {
            if entry.hasEdits { await removeEdits(from: tab) }
            guard isCurrent(tab, url: url, exclusions: exclusions) else { return }
            setTopInset(Self.topInset(for: Array(exclusions.indices), in: exclusions, baseTop: baseTop), for: tab)
            tab.sampleTopColor()
            return
        }

        registerHandler(for: tab)
        let pageRects = exclusions.map { $0.offsetBy(dx: 0, dy: -baseTop) }
        let result: CameraWrapProbeResult
        do {
            result = try await CameraWrapProbe.run(in: tab.webView, exclusions: pageRects)
        } catch {
            Self.logger.error("camera wrap probe failed: \(Self.describe(error), privacy: .public)")
            guard isCurrent(tab, url: url, exclusions: exclusions) else { return }
            setTopInset(Self.topInset(for: Array(exclusions.indices), in: exclusions, baseTop: baseTop), for: tab)
            return
        }
        guard isCurrent(tab, url: url, exclusions: exclusions) else { return }

        let fallback = CameraWrapFixer.decisions(for: result)
        let wantsModel = settings.usesAppleIntelligence && PageFitIntelligence.isAvailable
        let key = CameraWrapCacheKey(url: url, host: host, result: result, appleIntelligence: wantsModel)
        let cached = cache.decisions(for: key)
        // the facts' own plan lands at once; the model, when it is used, refines it afterwards.
        await place(cached ?? fallback, result: result, tab: tab, url: url, host: host, exclusions: exclusions, baseTop: baseTop)
        guard cached == nil, wantsModel, isCurrent(tab, url: url, exclusions: exclusions) else {
            if cached == nil, !wantsModel { cache.store(fallback, for: key) }
            return
        }
        guard let planned = await CameraWrapPlanner.plan(for: result) else { return }
        cache.store(planned, for: key)
        guard planned != fallback, isCurrent(tab, url: url, exclusions: exclusions), Self.isAtRest(tab) else { return }
        await place(planned, result: result, tab: tab, url: url, host: host, exclusions: exclusions, baseTop: baseTop)
    }

    private func place(
        _ decisions: [CameraWrapDecision],
        result: CameraWrapProbeResult,
        tab: WebTab,
        url: URL?,
        host: String?,
        exclusions: [CGRect],
        baseTop: CGFloat
    ) async {
        let clear = Set(result.spots.filter { $0.empty == true }.map(\.i))
        let decisions = decisions.filter { !clear.contains($0.index) }
        var applied: Set<CameraWrapElementID>
        if let entry = entries[tab.id], result.intact == true, !entry.lastSpots.isEmpty,
           entry.lastSpots == result.spots, entry.lastDecisions == decisions {
            applied = entry.lastApplied
        } else {
            do {
                applied = try await CameraWrapProbe.apply(decisions, result: result, in: tab.webView)
            } catch {
                Self.logger.error("camera wrap apply failed: \(Self.describe(error), privacy: .public)")
                applied = []
            }
            guard isCurrent(tab, url: url, exclusions: exclusions) else { return }
            let summary = decisions.map { "\($0.index):\($0.element) \($0.strategy.rawValue) \($0.gap)" }.joined(separator: ", ")
            Self.logger.debug("camera wrap on \(host ?? "-", privacy: .public): applied \(applied.map(\.description).sorted(), privacy: .public) of \(summary, privacy: .public)")
            Self.logger.debug("camera wrap spots \(result.spots.map { "\($0)" }.joined(separator: "; "), privacy: .public)")
        }
        entries[tab.id]?.hasEdits = !applied.isEmpty
        entries[tab.id]?.lastSpots = result.spots
        entries[tab.id]?.lastDecisions = decisions
        entries[tab.id]?.lastApplied = applied

        let inset = result.spots.filter { spot in
            guard spot.view != true, !clear.contains(spot.i) else { return false }
            guard !spot.targets.isEmpty else { return true }
            // only something a person reads or uses left under the camera is worth moving the whole page for.
            return spot.targets.contains { $0.isImportant && !applied.contains(CameraWrapElementID(index: spot.i, element: $0.k)) }
        }.map(\.i)
        setTopInset(Self.topInset(for: inset, in: exclusions, baseTop: baseTop), for: tab)
        tab.sampleTopColor()
    }

    private func removeEdits(from tab: WebTab) async {
        do {
            try await CameraWrapProbe.remove(in: tab.webView)
        } catch {
            Self.logger.error("camera wrap removal failed: \(error.localizedDescription, privacy: .public)")
        }
        entries[tab.id]?.hasEdits = false
        entries[tab.id]?.lastSpots = []
        entries[tab.id]?.lastDecisions = []
        entries[tab.id]?.lastApplied = []
    }

    private func isCurrent(_ tab: WebTab, url: URL?, exclusions: [CGRect]) -> Bool {
        !Task.isCancelled && tab.webView.url == url && entries[tab.id]?.exclusions == exclusions
    }

    // pushing the top down only helps a camera at the top of the page; one further down is left to the wrap.
    private static func topInset(for indices: [Int], in exclusions: [CGRect], baseTop: CGFloat) -> CGFloat {
        indices.reduce(0) { inset, index in
            guard exclusions.indices.contains(index) else { return inset }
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
            hasher.combine(spot.view ?? false)
            hasher.combine(Int(spot.cam.x / 4))
            hasher.combine(Int(spot.cam.y / 4))
            hasher.combine(Int(spot.cam.w / 4))
            hasher.combine(Int(spot.cam.h / 4))
            hasher.combine(spot.targets.count)
            for target in spot.targets {
                hasher.combine(target.tag)
                hasher.combine(target.display)
                hasher.combine(target.pinned)
                hasher.combine(target.controls)
                hasher.combine(target.flows)
                hasher.combine(target.scrolls)
                hasher.combine(target.crowded)
                hasher.combine(target.floating)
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
