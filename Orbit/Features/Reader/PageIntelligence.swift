import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

// on-device first: apple intelligence runs when it is available; the fallback (the mac's assist provider)
// runs only when it is not, and only when the host app supplied one.

nonisolated enum PageIntelligenceStatus: Equatable, Sendable {
    case available
    case unavailable(reason: String)

    var isAvailable: Bool { self == .available }
}

/// a text completion the host app offers when apple intelligence is unavailable. the reply is expected to be json
/// when the prompt asks for json; callers decode and validate it like on-device output.
nonisolated struct PageTextFallback: Sendable {
    var name: String
    var complete: @Sendable (_ system: String, _ user: String, _ maxOutputTokens: Int) async throws -> String
}

nonisolated enum PageIntelligenceRoute: Equatable, Sendable {
    case onDevice
    case fallback
    case unavailable(reason: String)
}

nonisolated enum PageIntelligenceError: Error, Equatable, Sendable {
    case unavailable(String)
    case timedOut
    case emptyReply
    case malformedReply(String)
}

nonisolated enum PageIntelligence {

    static let timeout: Duration = .seconds(20)

    static var onDeviceStatus: PageIntelligenceStatus {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return .available
            case .unavailable(let reason):
                switch reason {
                case .deviceNotEligible:
                    return .unavailable(reason: "This device is not eligible for Apple Intelligence.")
                case .appleIntelligenceNotEnabled:
                    return .unavailable(reason: "Apple Intelligence is not turned on.")
                case .modelNotReady:
                    return .unavailable(reason: "The Apple Intelligence model is still downloading.")
                @unknown default:
                    return .unavailable(reason: "Apple Intelligence is not available right now.")
                }
            }
        }
        #endif
        return .unavailable(reason: "Apple Intelligence needs macOS 26 or iOS 26.")
    }

    /// true when the on-device model can take images (macos 27 and ios 27).
    static var onDeviceSupportsImages: Bool {
        // the image apis came with xcode 27's sdk; codeql builds with xcode 26.
        #if canImport(FoundationModels) && compiler(>=6.4)
        if #available(macOS 27.0, iOS 27.0, *) {
            guard onDeviceStatus.isAvailable else { return false }
            return SystemLanguageModel.default.capabilities.contains(.vision)
        }
        #endif
        return false
    }

    static func route(fallback: PageTextFallback?) -> PageIntelligenceRoute {
        route(onDevice: onDeviceStatus, fallback: fallback)
    }

    static func route(onDevice: PageIntelligenceStatus, fallback: PageTextFallback?) -> PageIntelligenceRoute {
        switch onDevice {
        case .available:
            return .onDevice
        case .unavailable(let reason):
            return fallback == nil ? .unavailable(reason: reason) : .fallback
        }
    }

    /// races `operation` against `timeout`; the loser is cancelled.
    static func withTimeout<T: Sendable>(
        _ timeout: Duration = PageIntelligence.timeout,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            defer { group.cancelAll() }
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw PageIntelligenceError.timedOut
            }
            guard let first = try await group.next() else { throw PageIntelligenceError.emptyReply }
            return first
        }
    }

    /// pulls the first json object out of a fallback reply that may wrap it in prose or a code fence.
    static func jsonObjectText(in reply: String) -> String? {
        guard let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end else { return nil }
        return String(reply[start...end])
    }

    static func decodeFallbackReply<T: Decodable>(_ type: T.Type, from reply: String) throws -> T {
        guard let text = jsonObjectText(in: reply), let data = text.data(using: .utf8) else {
            throw PageIntelligenceError.malformedReply("no json object in the reply")
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw PageIntelligenceError.malformedReply(String(describing: error))
        }
    }
}
