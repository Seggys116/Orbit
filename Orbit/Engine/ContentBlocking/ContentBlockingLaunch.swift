import Foundation

/// Lets launch work that the first page does not need wait for that page's first commit, with a cap so it still runs
/// if no page ever commits. `pageDidCommit()` is called from the first main-frame commit of any tab.
@MainActor
final class LaunchGate {

    static let shared = LaunchGate()

    private(set) var hasFirstPageCommitted = false
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    func pageDidCommit() {
        guard !hasFirstPageCommitted else { return }
        hasFirstPageCommitted = true
        let pending = waiters
        waiters = [:]
        for continuation in pending.values { continuation.resume() }
    }

    /// Returns at the first commit or when `timeout` passes, whichever is first. Returns at once if a page already committed.
    func waitForFirstCommit(timeout: Duration) async {
        if hasFirstPageCommitted { return }
        let id = UUID()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters[id] = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: timeout)
                self?.waiters.removeValue(forKey: id)?.resume()
            }
        }
    }
}

enum ContentBlockingReadiness {

    /// Returns when `readiness` finishes or `timeout` passes, whichever is first; the readiness work itself is never cancelled.
    @MainActor
    static func wait(for readiness: Task<Void, Never>, timeout: Duration) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = ResumeOnce(continuation)
            Task { @MainActor in
                await readiness.value
                once.resume()
            }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                once.resume()
            }
        }
    }

    private final class ResumeOnce {
        private var continuation: CheckedContinuation<Void, Never>?
        init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }
        func resume() {
            continuation?.resume()
            continuation = nil
        }
    }
}
