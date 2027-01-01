import Network
import UIKit
import WebKit

// while idle, loads the likeliest next pages one at a time, so switching to them shows a page already there.
@MainActor
final class PageWarmup {
    private weak var registry: WebTabRegistry?
    private var run: Task<Void, Never>?
    private var warmedTabIDs: Set<TabID> = []
    private var recentStarts: [ContinuousClock.Instant] = []
    private static let settle: Duration = .milliseconds(900)
    private static let perPage: Duration = .seconds(10)
    private static let warmLimit = 12
    private static let rateWindow: Duration = .seconds(300)
    private static var latestPath: NWPath?
    private static var waitingForPath: [CheckedContinuation<NWPath, Never>] = []
    private static let monitor: NWPathMonitor = {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            Task { @MainActor in
                latestPath = path
                for waiter in waitingForPath { waiter.resume(returning: path) }
                waitingForPath.removeAll()
            }
        }
        monitor.start(queue: DispatchQueue(label: "orbit.warmup-path", qos: .utility))
        return monitor
    }()

    init(registry: WebTabRegistry) {
        self.registry = registry
    }

    // restarts after every page the person opens; one still running gives way to the newer choice.
    func scheduleAround(_ browser: MobileBrowser) {
        run?.cancel()
        guard hasBudget else { return }
        run = Task { [weak self, weak browser] in
            try? await Task.sleep(for: Self.settle, tolerance: .milliseconds(300))
            guard !Task.isCancelled, let self, let browser, let reach = await Self.reach() else { return }
            for (index, candidate) in browser.likelyNextTabs(limit: reach).map(\.id).enumerated() {
                guard !Task.isCancelled, UIApplication.shared.applicationState == .active, hasBudget,
                      let currentReach = await Self.reach(), index < currentReach, !Task.isCancelled else { return }
                // each page takes a while, so the tab may have closed since the list was made.
                guard let tab = browser.store.tab(candidate), tab.section != .archived,
                      registry?.existing(candidate) == nil, let live = browser.warmPage(tab) else { continue }
                warmedTabIDs.insert(candidate)
                recentStarts.append(.now)
                await finish(live)
            }
        }
    }

    private var hasBudget: Bool {
        warmedTabIDs = warmedTabIDs.filter { registry?.existing($0)?.isWarming == true }
        let cutoff = ContinuousClock.now - Self.rateWindow
        recentStarts.removeAll { $0 < cutoff }
        return warmedTabIDs.count < Self.warmLimit && recentStarts.count < Self.warmLimit
    }

    func stop() {
        run?.cancel()
        run = nil
    }

    private func finish(_ tab: WebTab) async {
        let deadline = ContinuousClock.now + Self.perPage
        while !Task.isCancelled, registry?.existing(tab.id) === tab, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(400), tolerance: .milliseconds(200))
            if tab.webView.url != nil, !tab.webView.isLoading { return }
        }
    }

    private static func reach() async -> Int? {
        let info = ProcessInfo.processInfo
        guard !info.isLowPowerModeEnabled, info.thermalState == .nominal || info.thermalState == .fair else { return nil }
        let path = await currentPath()
        guard path.status == .satisfied, !path.isConstrained else { return nil }
        return path.isExpensive ? 2 : 6
    }

    private static func currentPath() async -> NWPath {
        if let latestPath { return latestPath }
        _ = monitor
        return await withCheckedContinuation { waitingForPath.append($0) }
    }
}
