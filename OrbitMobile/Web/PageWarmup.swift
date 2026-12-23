import Network
import UIKit
import WebKit

// while idle, loads the likeliest next pages one at a time, so switching to them shows a page already there.
@MainActor
final class PageWarmup {
    private weak var registry: WebTabRegistry?
    private var run: Task<Void, Never>?
    private var warmed = 0
    private static let settle: Duration = .milliseconds(900)
    private static let perPage: Duration = .seconds(10)
    private static let sessionLimit = 12

    init(registry: WebTabRegistry) {
        self.registry = registry
    }

    // restarts after every page the person opens; one still running gives way to the newer choice.
    func scheduleAround(_ browser: MobileBrowser) {
        guard warmed < Self.sessionLimit else { return }
        run?.cancel()
        run = Task { [weak self, weak browser] in
            try? await Task.sleep(for: Self.settle, tolerance: .milliseconds(300))
            guard !Task.isCancelled, let self, let browser, let reach = await Self.reach() else { return }
            for candidate in browser.likelyNextTabs(limit: reach).map(\.id) {
                guard !Task.isCancelled, UIApplication.shared.applicationState == .active, warmed < Self.sessionLimit else { return }
                // each page takes a while, so the tab may have closed since the list was made.
                guard let tab = browser.store.tab(candidate), tab.section != .archived,
                      registry?.existing(candidate) == nil, let live = browser.warmPage(tab) else { continue }
                warmed += 1
                await finish(live)
            }
        }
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
        let monitor = NWPathMonitor()
        defer { monitor.cancel() }
        return await withCheckedContinuation { continuation in
            nonisolated(unsafe) var answered = false
            monitor.pathUpdateHandler = { path in
                guard !answered else { return }
                answered = true
                continuation.resume(returning: path)
            }
            monitor.start(queue: DispatchQueue(label: "orbit.warmup-path"))
        }
    }
}
