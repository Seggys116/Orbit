import FluidAudio
import Foundation

/// on-device speech from Kokoro-82M. models are downloaded through KokoroModelStore, never from here.
nonisolated final class KokoroSpeechEngine: SpeechEngine {

    static let shared = KokoroSpeechEngine()

    let kind: SpeechEngineKind = .kokoro

    /// speed is Kokoro's duration scale; this is the range read aloud offers.
    private static let speedRange: ClosedRange<Double> = 0.5...2.0

    private let pool = KokoroManagerPool()

    func readiness(for language: String?) async -> SpeechEngineReadiness {
        guard let plan = await KokoroModelStore.shared.plan(forLanguage: language) else {
            return .unavailable(reason: Self.unavailableReason(for: language))
        }
        switch plan.state {
        case .downloaded:
            return .ready
        case .downloading(let fraction):
            return .downloading(modelName: plan.model.displayName, fraction: fraction)
        case .notDownloaded, .failed:
            return .needsDownload(modelName: plan.model.displayName, bytes: plan.model.expectedBytes ?? 0)
        }
    }

    func prepare(for language: String?) async throws {
        let plan = try await readyPlan(for: language)
        do {
            _ = try await pool.manager(for: plan.model, directory: plan.directory)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SpeechEngineError.failed(error.localizedDescription)
        }
    }

    func synthesize(_ text: String, language: String?, speed: Double) async throws -> SpeechClip {
        let plan = try await readyPlan(for: language)
        let manager: KokoroAneManager
        do {
            manager = try await pool.manager(for: plan.model, directory: plan.directory)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SpeechEngineError.failed(error.localizedDescription)
        }
        let clamped = Float(min(max(speed, Self.speedRange.lowerBound), Self.speedRange.upperBound))
        do {
            // the manager splits input past Kokoro's 510 phoneme limit itself
            let result = try await manager.synthesizeDetailed(text: text, voice: plan.voice, speed: clamped)
            return SpeechClip(samples: result.samples, sampleRate: Double(result.sampleRate))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SpeechEngineError.failed(error.localizedDescription)
        }
    }

    func unload() async {
        await pool.unloadAll()
    }

    /// drops one model's loaded graphs, before its files are deleted.
    func unload(modelID: String) async {
        await pool.unload(modelID: modelID)
    }

    private func readyPlan(for language: String?) async throws -> KokoroModelPlan {
        guard let plan = await KokoroModelStore.shared.plan(forLanguage: language) else {
            throw SpeechEngineError.notReady(.unavailable(reason: Self.unavailableReason(for: language)))
        }
        switch plan.state {
        case .downloaded:
            return plan
        case .downloading(let fraction):
            throw SpeechEngineError.notReady(.downloading(modelName: plan.model.displayName, fraction: fraction))
        case .notDownloaded, .failed:
            throw SpeechEngineError.notReady(
                .needsDownload(modelName: plan.model.displayName, bytes: plan.model.expectedBytes ?? 0))
        }
    }

    private static func unavailableReason(for language: String?) -> String {
        let code = language?.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init)
        let name = code.flatMap { Locale.current.localizedString(forLanguageCode: $0) } ?? language ?? "this language"
        return "Kokoro has no voice for \(name)."
    }
}

/// loads one manager per model off the main actor and keeps it until unloaded.
private actor KokoroManagerPool {
    private var managers: [String: KokoroAneManager] = [:]
    private var loading: [String: Task<KokoroAneManager, Error>] = [:]

    func manager(for model: KokoroModel, directory: URL) async throws -> KokoroAneManager {
        if let loaded = managers[model.id] { return loaded }
        if let pending = loading[model.id] { return try await pending.value }
        let variant = model.variant
        let units = model.computeUnits
        let task = Task {
            let manager = KokoroAneManager(variant: variant, directory: directory, computeUnits: units, version: .v3)
            try await manager.initialize()
            return manager
        }
        loading[model.id] = task
        defer { loading[model.id] = nil }
        let manager = try await task.value
        managers[model.id] = manager
        return manager
    }

    func unload(modelID: String) async {
        loading[modelID]?.cancel()
        loading[modelID] = nil
        guard let manager = managers.removeValue(forKey: modelID) else { return }
        await manager.cleanup()
    }

    func unloadAll() async {
        for id in Array(loading.keys) { loading[id]?.cancel() }
        loading.removeAll()
        let loaded = managers
        managers.removeAll()
        for manager in loaded.values { await manager.cleanup() }
    }
}
