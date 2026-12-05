import Foundation

@MainActor
final class EngineContentBlockerBinding: ContentBlockerBinding {

    private struct WeakSessionBox {
        weak var session: (any EngineSession)?
    }

    private weak var engine: (any BrowserEngine)?
    private var sessions: [ObjectIdentifier: WeakSessionBox] = [:]
    private(set) var supportsContentBlocking = false
    private(set) var canCountBlockedRequests = false

    func update(engine: any BrowserEngine, sessions newSessions: [any EngineSession]) {
        self.engine = engine
        supportsContentBlocking = engine.capabilities.contains(.contentBlocking)
        canCountBlockedRequests = engine.capabilities.contains(.blockedRequestCounts)
        sessions = sessions.filter { $0.value.session != nil }
        for session in newSessions {
            sessions[ObjectIdentifier(session)] = WeakSessionBox(session: session)
        }
    }

    func applyContentBlocker(_ blocker: ContentBlocker?) async {
        guard let engine, supportsContentBlocking else { return }
        for box in sessions.values {
            guard let session = box.session else { continue }
            await engine.applyContentBlocker(blocker, session: session)
        }
    }
}

extension ContentBlockingController {
    public func attach(engine: any BrowserEngine, sessions newSessions: [any EngineSession]) async {
        let target = (binding as? EngineContentBlockerBinding) ?? EngineContentBlockerBinding()
        target.update(engine: engine, sessions: newSessions)
        await attach(binding: target)
    }
}
