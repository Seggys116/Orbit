import Foundation
import OSLog

// when each boost, note or easel was deleted on this device. it is written to disk before the document goes, so a
// crash between the two cannot bring the document back, and the bridge to the synced document can tell a delete made
// here from a document it has not seen yet.
nonisolated struct LibraryDeletionLog: Codable, Sendable, Equatable {
    private(set) var deletedAt: [UUID: Date] = [:]

    // as long as sync keeps its tombstones, so a stale copy is outranked for as long as one can come back
    static let retention: TimeInterval = 365 * 24 * 3600

    init() {}

    mutating func record(_ id: UUID, at date: Date) {
        deletedAt[id] = date
    }

    @discardableResult
    mutating func forget(_ id: UUID) -> Bool {
        deletedAt.removeValue(forKey: id) != nil
    }

    mutating func prune(now: Date) -> Bool {
        let kept = deletedAt.filter { now.timeIntervalSince($0.value) < Self.retention }
        guard kept.count != deletedAt.count else { return false }
        deletedAt = kept
        return true
    }
}

enum LibraryStoreLog {
    static let logger = Logger(subsystem: "com.orbit.browser", category: "LibraryStore")
}
