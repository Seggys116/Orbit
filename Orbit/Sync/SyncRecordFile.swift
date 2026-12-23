import CryptoKit
import Foundation

/// A whole record file, plus a changes file that names the exact bytes of the whole file it applies to.
nonisolated final class SyncRecordFile<Record: Codable & Equatable & Sendable>: @unchecked Sendable {

    private struct Header: Codable {
        var base: String
    }

    private struct Batch: Codable {
        var saved: [String: Record]
        var removed: [String]
    }

    let url: URL
    let changesURL: URL
    private let changesLimit: Int
    private let lock = NSLock()
    /// What a load would return now; nil when only a whole file will do.
    private var written: [String: Record]?
    private var baseDigest: String?
    private var changesSize = 0

    init(url: URL, changesLimit: Int = 2_000_000) {
        self.url = url
        self.changesURL = url.deletingPathExtension().appendingPathExtension("changes")
        self.changesLimit = changesLimit
    }

    // the release compiler crashes on the synthesised deinit of a generic class
    deinit {}

    func load() -> [String: Record]? {
        lock.withLock {
            written = nil
            baseDigest = nil
            changesSize = 0
            guard let data = try? Data(contentsOf: url),
                  var records = try? JSONDecoder.orbitSync.decode([String: Record].self, from: data) else { return nil }
            let base = Self.digest(data)
            baseDigest = base
            if FileManager.default.fileExists(atPath: changesURL.path) {
                let changes = (try? Data(contentsOf: changesURL)) ?? Data()
                for batch in Self.batches(in: changes, base: base) {
                    records.merge(batch.saved) { _, new in new }
                    for name in batch.removed { records[name] = nil }
                }
                // Left by a session that never quit, and perhaps cut short: nothing may be added after it.
                changesSize = changesLimit
            }
            written = records
            return records
        }
    }

    func save(_ records: [String: Record]) {
        lock.withLock {
            if let written, append(from: written, to: records) {
                self.written = records
            } else {
                writeWhole(records)
            }
        }
    }

    /// Folds the changes into the whole file, which is all an older version knows how to read.
    func compact() {
        lock.withLock {
            guard changesSize > 0, let written, FileManager.default.fileExists(atPath: url.path) else { return }
            writeWhole(written)
        }
    }

    private func writeWhole(_ records: [String: Record]) {
        written = nil
        guard let data = SyncCacheWriter.encode(records), (try? data.write(to: url, options: .atomic)) != nil else { return }
        // The new file can be byte for byte the one the changes name, so until they are gone this is not saved.
        try? FileManager.default.removeItem(at: changesURL)
        guard !FileManager.default.fileExists(atPath: changesURL.path) else { return }
        written = records
        baseDigest = Self.digest(data)
        changesSize = 0
    }

    private func append(from old: [String: Record], to new: [String: Record]) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let batch = Batch(saved: new.filter { old[$0.key] != $0.value }, removed: old.keys.filter { new[$0] == nil }.sorted())
        if batch.saved.isEmpty, batch.removed.isEmpty { return true }
        guard let baseDigest, var line = SyncCacheWriter.encode(batch) else { return false }
        line.append(Self.newline)
        if changesSize == 0 {
            guard var file = SyncCacheWriter.encode(Header(base: baseDigest)) else { return false }
            file.append(Self.newline)
            file.append(line)
            guard file.count <= changesLimit, (try? file.write(to: changesURL, options: .atomic)) != nil else { return false }
            changesSize = file.count
            return true
        }
        guard changesSize + line.count <= changesLimit, let handle = try? FileHandle(forWritingTo: changesURL) else { return false }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd(), end == UInt64(changesSize), (try? handle.write(contentsOf: line)) != nil else { return false }
        changesSize += line.count
        return true
    }

    private static var newline: UInt8 { UInt8(ascii: "\n") }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Stops at the first line that was cut short, since what follows it was made on top of it.
    private static func batches(in data: Data, base: String) -> [Batch] {
        var lines = data.split(separator: newline, omittingEmptySubsequences: false)
        lines.removeLast()
        guard let first = lines.first, (try? JSONDecoder().decode(Header.self, from: first))?.base == base else { return [] }
        var batches: [Batch] = []
        for line in lines.dropFirst() {
            guard let batch = try? JSONDecoder.orbitSync.decode(Batch.self, from: line) else { break }
            batches.append(batch)
        }
        return batches
    }
}
