import Foundation

// MARK: - Policy

nonisolated public struct TabRendererReleasePolicy: Equatable, Sendable {

    public var minimumIdle: TimeInterval

    public var limit: Int?

    // The share of the eligible tabs one pass takes, never less than one; nil is no share limit.
    public var fraction: Double?

    // Whether a released page that was on screen is photographed first, so reselecting it shows the page while it reloads.
    // Off under memory pressure: the picture costs memory and keeps the page's process alive for the capture.
    public var capturesSnapshot: Bool

    // a page with a half-filled form is not released to make room, since reloading empties the form; only critical memory overrides that, and takes such pages last
    public var sparesTabsWithUnsavedInput: Bool

    public init(minimumIdle: TimeInterval, limit: Int?, fraction: Double? = nil, capturesSnapshot: Bool = true, sparesTabsWithUnsavedInput: Bool = true) {
        self.minimumIdle = minimumIdle
        self.limit = limit
        self.fraction = fraction
        self.capturesSnapshot = capturesSnapshot
        self.sparesTabsWithUnsavedInput = sparesTabsWithUnsavedInput
    }

    public static func memoryPressureWarning(idleThreshold: TimeInterval) -> TabRendererReleasePolicy {
        TabRendererReleasePolicy(minimumIdle: idleThreshold, limit: 2, capturesSnapshot: false)
    }

    public static let memoryPressureCritical = TabRendererReleasePolicy(minimumIdle: 0, limit: nil, fraction: 0.25, capturesSnapshot: false, sparesTabsWithUnsavedInput: false)

    public static func budgetOvershoot(_ overshoot: Int, idleThreshold: TimeInterval) -> TabRendererReleasePolicy {
        TabRendererReleasePolicy(minimumIdle: idleThreshold, limit: max(0, overshoot))
    }
}

// MARK: - Store API

public extension BrowserStore {

    // Only what the document alone can decide. Which tabs are on screen is per window (each window's visible Space,
    // the split it shows), so the environment passes those in as protected rather than every Space's active tab
    // and every split being kept here forever.
    func isEligibleForRendererRelease(_ id: TabID) -> Bool {
        guard let tab = state.tabs[id] else { return false }
        guard tab.section != .archived else { return false }
        return true
    }

    func tabsToReleaseRenderers(
        liveTabIDs: Set<TabID>,
        protectedTabIDs: Set<TabID> = [],
        lastResortTabIDs: Set<TabID> = [],
        policy: TabRendererReleasePolicy,
        now: Date = Date()
    ) -> [TabID] {
        let candidates = liveTabIDs
            .subtracting(protectedTabIDs)
            .filter { isEligibleForRendererRelease($0) }
            .compactMap { id -> (id: TabID, lastAccessedAt: Date)? in
                guard let tab = state.tabs[id] else { return nil }
                guard now.timeIntervalSince(tab.lastAccessedAt) >= policy.minimumIdle else { return nil }
                return (id, tab.lastAccessedAt)
            }
            .sorted { $0.lastAccessedAt == $1.lastAccessedAt ? $0.id < $1.id : $0.lastAccessedAt < $1.lastAccessedAt }
            .map(\.id)

        let ordered = candidates.filter { !lastResortTabIDs.contains($0) } + candidates.filter { lastResortTabIDs.contains($0) }
        var count = policy.limit ?? ordered.count
        if let fraction = policy.fraction {
            count = min(count, max(1, Int(Double(ordered.count) * fraction)))
        }
        return Array(ordered.prefix(count))
    }

    func setRendererLive(_ id: TabID, _ isLive: Bool) {
        guard let tab = state.tabs[id], tab.isUnloaded == isLive else { return }
        var newState = state
        newState.tabs[id]?.isUnloaded = !isLive
        state = newState
    }
}
