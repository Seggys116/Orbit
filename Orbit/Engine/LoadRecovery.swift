import Foundation
import Network

// retries a page that failed for want of a connection as soon as there is one. nothing runs while no page is waiting.
@MainActor
final class LoadRecovery {
    static let shared = LoadRecovery()

    private var waiting: [UUID: () -> Void] = [:]
    private var monitor: NWPathMonitor?
    private var reconnectedAt: ContinuousClock.Instant?

    nonisolated static func isConnectionFailure(_ code: Int) -> Bool {
        [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorDataNotAllowed,
         NSURLErrorInternationalRoamingOff, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed,
         NSURLErrorCannotConnectToHost, NSURLErrorTimedOut].contains(code)
    }

    func retryWhenConnected(_ id: UUID, _ retry: @escaping () -> Void) {
        waiting[id] = retry
        // the path is up before names resolve, so a retry that fails right after a reconnect gets one more
        if let at = reconnectedAt, at.duration(to: .now) < .seconds(5) {
            reconnectedAt = nil
            Task {
                try? await Task.sleep(for: .seconds(2))
                waiting.removeValue(forKey: id)?()
                if waiting.isEmpty { stop() }
            }
        }
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        self.monitor = monitor
        nonisolated(unsafe) var wasDown = false
        monitor.pathUpdateHandler = { path in
            guard path.status == .satisfied else {
                wasDown = true
                return
            }
            // the first report describes the connection that just failed; only a change is news
            guard wasDown else {
                wasDown = true
                return
            }
            Task { @MainActor in LoadRecovery.shared.connected() }
        }
        monitor.start(queue: DispatchQueue(label: "orbit.load-recovery"))
    }

    func forget(_ id: UUID) {
        guard waiting.removeValue(forKey: id) != nil, waiting.isEmpty else { return }
        stop()
    }

    func connected() {
        let retries = waiting.values
        waiting = [:]
        reconnectedAt = .now
        stop()
        retries.forEach { $0() }
    }

    private func stop() {
        monitor?.cancel()
        monitor = nil
    }
}
