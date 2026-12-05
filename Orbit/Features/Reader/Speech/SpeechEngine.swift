import Foundation

// read aloud speaks through one of these; the person picks the engine under settings > voices.

nonisolated enum SpeechEngineKind: String, Codable, CaseIterable, Sendable {
    case kokoro
    case openAI
    case system

    var displayName: String {
        switch self {
        case .kokoro: return "Kokoro (on this device)"
        case .openAI: return "OpenAI"
        case .system: return "System voices"
        }
    }
}

/// mono float32 pcm for one sentence or short passage.
nonisolated struct SpeechClip: Sendable, Equatable {
    var samples: [Float]
    var sampleRate: Double

    var duration: Double { sampleRate > 0 ? Double(samples.count) / sampleRate : 0 }
}

nonisolated enum SpeechEngineReadiness: Equatable, Sendable {
    case ready
    /// a model has to be downloaded first; the size is what the download will add to disk.
    case needsDownload(modelName: String, bytes: Int64)
    case downloading(modelName: String, fraction: Double?)
    case needsKey
    case unavailable(reason: String)
}

nonisolated enum SpeechEngineError: Error, Equatable, Sendable {
    case notReady(SpeechEngineReadiness)
    case missingKey
    case network(String)
    /// the cloud voice said something other than the text it was given.
    case unfaithful
    case failed(String)
}

/// engines are reference types shared by every reader; they serialise their own work.
protocol SpeechEngine: AnyObject, Sendable {
    nonisolated var kind: SpeechEngineKind { get }

    /// whether the engine can speak `language` (bcp-47, nil for unknown) right now.
    func readiness(for language: String?) async -> SpeechEngineReadiness

    /// loads models or opens a session; throws `SpeechEngineError.notReady` when a download or key is missing.
    func prepare(for language: String?) async throws

    /// speed is 1.0 for normal, clamped by each engine to what it supports.
    func synthesize(_ text: String, language: String?, speed: Double) async throws -> SpeechClip

    /// drops loaded models and open connections; the next prepare starts again.
    func unload() async
}

/// what the read aloud player shows besides play and pause.
nonisolated enum ReadAloudPhase: Equatable, Sendable {
    case idle
    /// loading a model, downloading or opening a session before the first sentence.
    case preparing(message: String, fraction: Double?)
    case playing
    case paused
    case failed(message: String)
}
