import Foundation

// one shared instance per engine kind, created the first time it is asked for.
@MainActor
final class SpeechEngineRegistry {

    static let shared = SpeechEngineRegistry()

    private var engines: [SpeechEngineKind: any SpeechEngine] = [:]
    private var observedKind: SpeechEngineKind
    private var observer: NSObjectProtocol?

    init() {
        observedKind = SpeechSettings.engine
        observer = NotificationCenter.default.addObserver(
            forName: SpeechSettings.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            let owner = self
            Task { @MainActor in owner?.settingsChanged() }
        }
    }

    isolated deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    /// the engine the person picked under settings > voices.
    var current: any SpeechEngine { engine(for: SpeechSettings.engine) }

    func engine(for kind: SpeechEngineKind) -> any SpeechEngine {
        if let existing = engines[kind] { return existing }
        let created: any SpeechEngine
        switch kind {
        case .kokoro: created = KokoroSpeechEngine.shared
        case .openAI: created = OpenAIRealtimeSpeechEngine()
        case .system: created = SystemSpeechEngine()
        }
        engines[kind] = created
        return created
    }

    func unloadAll() {
        let loaded = Array(engines.values)
        Task {
            for engine in loaded { await engine.unload() }
        }
    }

    private func settingsChanged() {
        let kind = SpeechSettings.engine
        guard kind != observedKind else { return }
        let previous = engines[observedKind]
        observedKind = kind
        if let previous {
            Task { await previous.unload() }
        }
    }
}
