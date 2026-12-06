import FluidAudio
import Foundation
import Observation
import OSLog

/// the language families Kokoro has a model for.
nonisolated enum KokoroLanguage: String, CaseIterable, Sendable {
    case english
    case spanish
    case french
    case japanese
    case mandarin

    /// nil language reads as english; a language Kokoro does not cover is nil.
    init?(bcp47 language: String?) {
        guard let language, !language.isEmpty else {
            self = .english
            return
        }
        let code = language.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init)
        switch code {
        case "en": self = .english
        case "es": self = .spanish
        case "fr": self = .french
        case "ja": self = .japanese
        case "zh": self = .mandarin
        default: return nil
        }
    }

    static func isBritishEnglish(_ language: String?) -> Bool {
        guard let language else { return false }
        return language.lowercased().replacingOccurrences(of: "_", with: "-").hasPrefix("en-gb")
    }

    var variant: KokoroAneVariant {
        switch self {
        case .english: return .english
        case .spanish: return .spanish
        case .french: return .french
        case .japanese: return .japanese
        case .mandarin: return .mandarin
        }
    }

    /// voices worth offering; the english list also holds other languages' packs, which are left out.
    var voices: [String] {
        switch self {
        case .english:
            return KokoroAneConstants.englishVoices.filter { $0.hasPrefix("a") || $0.hasPrefix("b") }
        case .spanish: return KokoroAneConstants.spanishVoices
        case .french: return KokoroAneConstants.frenchVoices
        case .japanese: return KokoroAneConstants.japaneseVoices
        case .mandarin: return KokoroAneConstants.mandarinVoices
        }
    }

    var defaultVoice: String { variant.defaultVoice }

    var displayName: String {
        switch self {
        case .english: return "English"
        case .spanish: return "Spanish"
        case .french: return "French"
        case .japanese: return "Japanese"
        case .mandarin: return "Mandarin"
        }
    }
}

nonisolated struct KokoroModel: Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    /// bcp-47 language prefixes this model speaks.
    let languages: [String]
    let variant: KokoroAneVariant
    let choice: KokoroModelChoice
    /// nil until the size is known; FluidAudio publishes no size for these.
    let expectedBytes: Int64?

    /// compact keeps the last stages on the cpu, standard puts them on the gpu.
    var computeUnits: KokoroAneComputeUnits {
        switch choice {
        case .compact: return .aneTailCpu
        case .standard: return .aneTailGpu
        }
    }

    var language: KokoroLanguage {
        KokoroLanguage.allCases.first { $0.variant == variant } ?? .english
    }
}

nonisolated enum KokoroModelState: Equatable, Sendable {
    case notDownloaded
    case downloading(fraction: Double?)
    case downloaded(bytesOnDisk: Int64)
    case failed(String)
}

/// what the engine needs to know about the model that speaks one language.
nonisolated struct KokoroModelPlan: Sendable {
    let model: KokoroModel
    let state: KokoroModelState
    let directory: URL
    let voice: String
}

@MainActor
@Observable
final class KokoroModelStore {

    static let shared = KokoroModelStore()

    private static let megabyte: Int64 = 1_000_000

    static let catalog: [KokoroModel] = [
        KokoroModel(
            id: "en-compact", displayName: "English, Compact", languages: ["en"], variant: .english,
            choice: .compact, expectedBytes: 149 * megabyte),
        KokoroModel(
            id: "en-standard", displayName: "English, Standard", languages: ["en"], variant: .english,
            choice: .standard, expectedBytes: 425 * megabyte),
        KokoroModel(
            id: "es", displayName: "Spanish", languages: ["es"], variant: .spanish,
            choice: .compact, expectedBytes: nil),
        KokoroModel(
            id: "fr", displayName: "French", languages: ["fr"], variant: .french,
            choice: .compact, expectedBytes: nil),
        KokoroModel(
            id: "ja", displayName: "Japanese", languages: ["ja"], variant: .japanese,
            choice: .compact, expectedBytes: nil),
        KokoroModel(
            id: "zh", displayName: "Mandarin", languages: ["zh"], variant: .mandarin,
            choice: .compact, expectedBytes: nil),
    ]

    private(set) var states: [String: KokoroModelState] = [:]

    var totalBytesOnDisk: Int64 {
        states.values.reduce(into: 0) { total, state in
            if case .downloaded(let bytes) = state { total += bytes }
        }
    }

    nonisolated private static let completeMarker = ".orbit-complete"
    private static let logger = Logger(subsystem: "com.orbit.browser", category: "KokoroModelStore")

    private struct DownloadJob {
        let token: UUID
        let task: Task<Void, Never>
    }

    private var jobs: [String: DownloadJob] = [:]
    private var hasScanned = false

    private init() {
        for model in Self.catalog { states[model.id] = .notDownloaded }
    }

    // MARK: - Lookup

    func state(of model: KokoroModel) -> KokoroModelState {
        states[model.id] ?? .notDownloaded
    }

    /// the english model follows `choice`; other languages have one model each. nil when Kokoro lacks the language.
    static func model(forLanguage language: String?, choice: KokoroModelChoice) -> KokoroModel? {
        guard let family = KokoroLanguage(bcp47: language) else { return nil }
        return catalog.first { model in
            model.variant == family.variant && (family != .english || model.choice == choice)
        }
    }

    func plan(forLanguage language: String?) async -> KokoroModelPlan? {
        guard let model = Self.model(forLanguage: language, choice: SpeechSettings.kokoroModel) else { return nil }
        await ensureScanned()
        return KokoroModelPlan(
            model: model, state: state(of: model), directory: directory(for: model),
            voice: SpeechSettings.kokoroVoice(for: language))
    }

    // MARK: - Location

    /// `<app data>/Voices/Kokoro`, kept out of iCloud and device backups.
    var rootDirectory: URL {
        OrbitDataRoot.processDefault.url
            .appendingPathComponent("Voices", isDirectory: true)
            .appendingPathComponent("Kokoro", isDirectory: true)
    }

    /// one directory per model, so deleting a model frees exactly what it added.
    func directory(for model: KokoroModel) -> URL {
        rootDirectory.appendingPathComponent(model.id, isDirectory: true)
    }

    private func prepareDirectory(_ directory: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        for url in [rootDirectory, directory] {
            var mutable = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try mutable.setResourceValues(values)
        }
    }

    // MARK: - Disk state

    /// reads which models are on disk; a directory without the completion marker is a partial download and is removed.
    func refresh() async {
        let targets = Self.catalog.map { ($0.id, directory(for: $0)) }
        let scanned = await Self.diskStates(of: targets)
        for (id, disk) in scanned {
            if case .downloading = states[id] { continue }
            states[id] = disk
        }
        hasScanned = true
    }

    private func ensureScanned() async {
        if !hasScanned { await refresh() }
    }

    @concurrent nonisolated private static func diskStates(of targets: [(String, URL)]) async -> [String: KokoroModelState] {
        var result: [String: KokoroModelState] = [:]
        for (id, directory) in targets {
            result[id] = diskState(at: directory)
        }
        return result
    }

    nonisolated private static func diskState(at directory: URL) -> KokoroModelState {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: directory.path) else { return .notDownloaded }
        let marker = directory.appendingPathComponent(completeMarker)
        guard fileManager.fileExists(atPath: marker.path) else {
            try? fileManager.removeItem(at: directory)
            return .notDownloaded
        }
        return .downloaded(bytesOnDisk: directoryBytes(directory))
    }

    @concurrent nonisolated private static func measuredBytes(_ directory: URL) async -> Int64 {
        directoryBytes(directory)
    }

    nonisolated private static func directoryBytes(_ directory: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: keys, options: []
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }

    // MARK: - Download

    /// starts the download and returns its task; await the task to wait for the end.
    @discardableResult
    func download(_ model: KokoroModel) -> Task<Void, Never> {
        if let job = jobs[model.id], case .downloading = state(of: model) { return job.task }
        let previous = jobs[model.id]?.task
        let token = UUID()
        states[model.id] = .downloading(fraction: model.expectedBytes == nil ? nil : 0)
        let task = Task { [weak self] in
            // a cancelled download may still be winding down in FluidAudio; let it finish before reusing the directory.
            await previous?.value
            await self?.runDownload(model, token: token)
        }
        jobs[model.id] = DownloadJob(token: token, task: task)
        return task
    }

    /// stops a download; the partial files are removed and the model reads as not downloaded.
    func cancelDownload(_ model: KokoroModel) {
        guard let job = jobs[model.id], case .downloading = state(of: model) else { return }
        job.task.cancel()
        states[model.id] = .notDownloaded
    }

    private func runDownload(_ model: KokoroModel, token: UUID) async {
        let directory = directory(for: model)
        defer {
            if jobs[model.id]?.token == token { jobs[model.id] = nil }
        }
        guard !Task.isCancelled else {
            await removeDirectory(directory)
            return
        }
        let poller = startProgressPolling(model, directory: directory, token: token)
        var failure: String?
        do {
            try prepareDirectory(directory)
            let manager = KokoroAneManager(
                variant: model.variant, directory: directory, computeUnits: model.computeUnits, version: .v3)
            try await manager.initialize()
            await manager.cleanup()
        } catch {
            failure = error.localizedDescription
            Self.logger.error("kokoro download \(model.id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }
        poller?.cancel()

        // FluidAudio's loader runs unstructured work, so a cancel only lands once it returns.
        if Task.isCancelled || jobs[model.id]?.token != token {
            await removeDirectory(directory)
            return
        }
        if let failure {
            await removeDirectory(directory)
            states[model.id] = .failed(failure)
            return
        }
        let marker = directory.appendingPathComponent(Self.completeMarker)
        guard FileManager.default.createFile(atPath: marker.path, contents: Data()) else {
            await removeDirectory(directory)
            states[model.id] = .failed("The voice could not be saved to disk.")
            return
        }
        let bytes = await Self.measuredBytes(directory)
        states[model.id] = .downloaded(bytesOnDisk: bytes)
    }

    /// FluidAudio reports no progress for ANE-v3 downloads, so progress is the bytes on disk against the expected size.
    private func startProgressPolling(_ model: KokoroModel, directory: URL, token: UUID) -> Task<Void, Never>? {
        guard let expected = model.expectedBytes, expected > 0 else { return nil }
        return Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                let bytes = await Self.measuredBytes(directory)
                guard !Task.isCancelled, let self, self.jobs[model.id]?.token == token,
                      case .downloading = self.state(of: model) else { return }
                self.states[model.id] = .downloading(fraction: min(Double(bytes) / Double(expected), 0.99))
            }
        }
    }

    // MARK: - Delete

    func delete(_ model: KokoroModel) async {
        cancelDownload(model)
        await KokoroSpeechEngine.shared.unload(modelID: model.id)
        if let job = jobs[model.id] { await job.task.value }
        await removeDirectory(directory(for: model))
        states[model.id] = .notDownloaded
    }

    func deleteAll() async {
        for model in Self.catalog { cancelDownload(model) }
        await KokoroSpeechEngine.shared.unload()
        for job in Array(jobs.values) { await job.task.value }
        await removeDirectory(rootDirectory)
        for model in Self.catalog { states[model.id] = .notDownloaded }
    }

    @concurrent nonisolated private func removeDirectory(_ directory: URL) async {
        try? FileManager.default.removeItem(at: directory)
    }
}
