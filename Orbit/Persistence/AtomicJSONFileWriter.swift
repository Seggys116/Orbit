import Foundation
import OSLog

private nonisolated final class JSONWriteCoordinator: @unchecked Sendable {
    static let queue = DispatchQueue(label: "com.orbit.json-writer", qos: .default)
    private let lock = NSLock()
    private let fileLock = NSLock()
    static let logger = Logger(subsystem: "com.orbit.browser", category: "AtomicJSONFileWriter")
    private var generation: UInt64 = 0
    private var savedGeneration: UInt64 = 0

    var isDirty: Bool { lock.withLock { generation != savedGeneration } }

    func advance() -> UInt64 {
        lock.withLock {
            generation += 1
            return generation
        }
    }

    func write(_ sequence: UInt64, _ body: () throws -> Void) rethrows {
        try fileLock.withLock {
            guard lock.withLock({ sequence == generation }) else { return }
            try body()
            lock.withLock { savedGeneration = sequence }
        }
    }

    func cancel() {
        fileLock.withLock { _ = advance() }
    }
}

@MainActor
final class AtomicJSONFileWriter<Value: Codable & Sendable> {

    private let coordinator = JSONWriteCoordinator()
    var isDirty: Bool { pendingValue != nil || coordinator.isDirty }
    private let fileURL: URL
    private let debounceDuration: Duration
    private let maximumSaveDelay: Duration
    private var pendingValue: Value?
    private var pendingDeadline: ContinuousClock.Instant?
    private var debounceTask: Task<Void, Never>?

    init(fileURL: URL, debounceDuration: Duration = .milliseconds(400), maximumSaveDelay: Duration = .seconds(5)) {
        self.fileURL = fileURL
        self.debounceDuration = debounceDuration
        self.maximumSaveDelay = maximumSaveDelay
    }

    // Xcode 26.6's EarlyPerfInliner crashes on the synthesised destructor of a
    // generic class at a 14.6 deployment target. An explicit one steps around it.
    deinit {}

    enum LoadResult {
        case loaded(Value)
        case missing
        case unreadable(Error)
    }

    // tells a file that is not there from one that is there and cannot be read, which loadNow folds together
    func load() -> LoadResult {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .missing }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return .loaded(try decoder.decode(Value.self, from: data))
        } catch {
            return .unreadable(error)
        }
    }

    func loadNow(default defaultValue: Value) -> Value {
        guard let data = try? Data(contentsOf: fileURL) else { return defaultValue }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(Value.self, from: data)) ?? defaultValue
    }

    /// Capped: a source that mutates faster than the debounce (download progress, say) would otherwise starve the trailing timer and never reach disk at all.
    func scheduleSave(_ value: Value) {
        pendingValue = value
        let now = ContinuousClock.now
        let deadline = pendingDeadline ?? now.advanced(by: maximumSaveDelay)
        pendingDeadline = deadline
        let duration = min(debounceDuration, max(.zero, now.duration(to: deadline)))
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Discards any pending debounced write; this supersedes it.
    func saveNow(_ value: Value) throws {
        cancelTimer()
        try coordinator.write(coordinator.advance()) { try Self.write(value, to: fileURL) }
    }

    func cancelPendingSave() {
        cancelTimer()
        coordinator.cancel()
    }

    private func cancelTimer() {
        debounceTask?.cancel()
        debounceTask = nil
        pendingValue = nil
        pendingDeadline = nil
    }

    private func flush() {
        guard let value = pendingValue else { return }
        pendingValue = nil
        pendingDeadline = nil
        let sequence = coordinator.advance()
        JSONWriteCoordinator.queue.async { [coordinator, fileURL] in
            do {
                try coordinator.write(sequence) { try Self.write(value, to: fileURL) }
            } catch {
                JSONWriteCoordinator.logger.error("debounced file write failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private nonisolated static func write(_ value: Value, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)

        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let tempURL = directory.appendingPathComponent(".\(url.lastPathComponent)-\(UUID().uuidString).tmp", isDirectory: false)
        try data.write(to: tempURL, options: .withoutOverwriting)
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
            } else {
                try FileManager.default.moveItem(at: tempURL, to: url)
            }
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
    }
}
