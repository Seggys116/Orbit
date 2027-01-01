import AppKit
import Foundation
import Observation

nonisolated public struct DownloadsFile: Codable, Sendable {

    public var nextAPIID: Int
    public var items: [DownloadItem]
    /// Not encoded: true only for a file written before the counter existed.
    public var isLegacyShape: Bool

    private enum CodingKeys: String, CodingKey {
        case nextAPIID
        case items
    }

    public init(nextAPIID: Int = 1, items: [DownloadItem] = [], isLegacyShape: Bool = false) {
        self.nextAPIID = nextAPIID
        self.items = items
        self.isLegacyShape = isLegacyShape
    }

    public init(from decoder: Decoder) throws {
        if let legacy = try? decoder.singleValueContainer().decode([DownloadItem].self) {
            self.init(nextAPIID: 1, items: legacy, isLegacyShape: true)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            nextAPIID: try container.decodeIfPresent(Int.self, forKey: .nextAPIID) ?? 1,
            items: try container.decodeIfPresent([DownloadItem].self, forKey: .items) ?? []
        )
    }
}

/// What the sidebar button and the Dock icon show about downloads in flight.
extension DownloadState {
    var isActive: Bool {
        switch self {
        case .pending, .inProgress, .paused: return true
        case .completed, .cancelled, .interrupted: return false
        }
    }
}

nonisolated public struct DownloadActivity: Equatable, Sendable {
    public var activeCount = 0
    /// Combined progress of every active download whose size is known, in whole percent steps so observers fire a hundred times a download at most; nil when none has a known size.
    public var fraction: Double?

    public init(activeCount: Int = 0, fraction: Double? = nil) {
        self.activeCount = activeCount
        self.fraction = fraction
    }

    public var isActive: Bool { activeCount > 0 }

    static func summarising(_ items: [DownloadItem], excluding excluded: Set<UUID> = []) -> DownloadActivity {
        var count = 0
        var received: Int64 = 0
        var total: Int64 = 0
        for item in items where !excluded.contains(item.id) {
            switch item.state {
            case .pending, .inProgress, .paused:
                count += 1
                if item.totalBytes > 0 {
                    received += min(max(item.receivedBytes, 0), item.totalBytes)
                    total += item.totalBytes
                }
            case .completed, .cancelled, .interrupted:
                continue
            }
        }
        guard count > 0 else { return DownloadActivity() }
        guard total > 0 else { return DownloadActivity(activeCount: count, fraction: nil) }
        return DownloadActivity(activeCount: count, fraction: (Double(received) / Double(total) * 100).rounded(.down) / 100)
    }
}

@MainActor
@Observable
public final class DownloadStore {

    public private(set) var downloads: [DownloadItem] = [] {
        didSet { mergedDownloads = nil }
    }

    private nonisolated struct Destination: Hashable, Sendable {
        let id: UUID
        let url: URL

        init(_ item: DownloadItem) {
            id = item.id
            url = item.destinationURL
        }
    }

    @ObservationIgnored private var paths: [Destination: String] = [:]
    @ObservationIgnored private var mergedDownloads: (revision: Int, items: [DownloadItem])?

    /// Updated only when it changes, so a view reading it is not redrawn for every byte of a download.
    public private(set) var activity = DownloadActivity()

    // No transfer survives a relaunch, so a record that was saved as running was cut off by the quit. It keeps its saved state but is left out of `activity`, or the sidebar button and the Dock icon would show a download that is not happening.
    @ObservationIgnored
    private var staleActiveIDs: Set<UUID> = []

    /// When a download last finished successfully; lets the sidebar button show a brief completion mark.
    public private(set) var lastCompletedAt: Date?

    private let writer: AtomicJSONFileWriter<DownloadsFile>

    private var nextAPIID: Int = 1

    /// Positions in `downloads`. Not observed: it is a cache of the array, rebuilt when the array's order changes.
    @ObservationIgnored
    private var indexByID: [UUID: Int] = [:]

    /// Nil in scratch, demo and test stores, so they never read the real Downloads folder.
    let folderIndex: DownloadsFolderIndex?

    @ObservationIgnored
    var trashItem: (URL) throws -> Void = { url in
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    public init(fileURL: URL = DownloadStore.defaultFileURL, indexedFolder: URL? = nil) {
        self.folderIndex = indexedFolder.map { DownloadsFolderIndex(directory: $0) }
        self.writer = AtomicJSONFileWriter(fileURL: fileURL)
        let file = writer.loadNow(default: DownloadsFile())
        self.downloads = file.items
        self.staleActiveIDs = Set(file.items.filter { $0.state.isActive }.map(\.id))
        // max, not the stored counter alone: a hand-edited or restored-from-backup file must skip ids, never reuse one.
        self.nextAPIID = max(file.nextAPIID, (file.items.compactMap(\.apiID).max() ?? 0) + 1)
        if !backfillAPIIDsOnLoad(), file.isLegacyShape {
            saveNowIgnoringFailure()
        }
        reindex(resolvingPaths: false)
        refreshActivity()
        let indexed = folderIndex != nil
        if !downloads.isEmpty, indexed || downloads.contains(where: { $0.state == .completed }) {
            let verification = Task { [weak self, downloads] in
                let result = await Self.verifyFilesExistOnLoad(downloads, indexed: indexed)
                guard let self else { return }
                for (key, path) in result.paths where self.paths[key] == nil {
                    guard let index = self.indexByID[key.id], self.downloads[index].destinationURL == key.url else { continue }
                    self.paths[key] = path
                }
                self.applyMissingFiles(result.missing)
            }
            folderIndex?.initialPathResolution = verification
        }
    }

    public nonisolated static var defaultFileURL: URL { OrbitDataRoot.processDefault.downloadsFile }

    // Scanned files are already symlink-resolved; a tracked destination may not be, so it is resolved here and then standardized the same way.
    private nonisolated static func canonicalPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else {
            return url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent).standardizedFileURL.path
        }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved)).standardizedFileURL.path
    }

    public var allDownloads: [DownloadItem] {
        guard let folderIndex, !folderIndex.items.isEmpty else { return downloads }
        access(keyPath: \.downloads)
        if let mergedDownloads, mergedDownloads.revision == folderIndex.revision { return mergedDownloads.items }
        let trackedPaths = Set(downloads.map { item in
            if let cached = paths[Destination(item)] { return cached }
            return item.destinationURL.standardizedFileURL.path
        })
        let folderOnly = folderIndex.items.filter { !trackedPaths.contains($0.destinationURL.standardizedFileURL.path) }
        guard !folderOnly.isEmpty else {
            mergedDownloads = (folderIndex.revision, downloads)
            return downloads
        }
        let result = (downloads + folderOnly)
            .enumerated()
            .sorted { lhs, rhs in
                if lhs.element.startedAt != rhs.element.startedAt { return lhs.element.startedAt > rhs.element.startedAt }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
        mergedDownloads = (folderIndex.revision, result)
        return result
    }

    public func item(id: UUID) -> DownloadItem? {
        if let index = indexOfDownload(id) { return downloads[index] }
        return folderIndex?.item(id: id)
    }

    public func isFolderOnly(_ id: UUID) -> Bool {
        indexOfDownload(id) == nil && folderIndex?.item(id: id) != nil
    }

    public func startWatchingFolder() {
        folderIndex?.startWatching()
    }

    public func stopWatchingFolder() {
        folderIndex?.stopWatching()
    }

    @discardableResult
    public func moveToTrash(_ id: UUID) -> Bool {
        guard indexOfDownload(id) == nil, let folderIndex, let item = folderIndex.item(id: id) else { return false }
        do {
            try trashItem(item.destinationURL)
        } catch {
            return false
        }
        folderIndex.forget(id)
        folderIndex.requestRescan()
        return true
    }

    // MARK: - Lifecycle

    @discardableResult
    public func beginDownload(
        id: UUID = UUID(),
        sourceURL: URL,
        destinationURL: URL,
        suggestedFileName: String,
        mimeType: String = "",
        totalBytes: Int64 = 0
    ) -> DownloadItem {
        let item = DownloadItem(
            id: id,
            sourceURL: sourceURL,
            destinationURL: destinationURL,
            suggestedFileName: suggestedFileName,
            mimeType: mimeType,
            totalBytes: totalBytes,
            receivedBytes: 0,
            state: .inProgress,
            apiID: allocateAPIID()
        )
        downloads.insert(item, at: 0)
        reindex()
        refreshActivity()
        persist()
        NotificationCenter.default.post(name: .orbitDownloadCreated, object: self, userInfo: ["item": item])
        return item
    }

    private func allocateAPIID() -> Int {
        let id = nextAPIID
        nextAPIID += 1
        return id
    }

    private func backfillAPIIDsOnLoad() -> Bool {
        let unassigned = downloads.indices
            .filter { downloads[$0].apiID == nil }
            .sorted {
                let left = downloads[$0], right = downloads[$1]
                if left.startedAt != right.startedAt { return left.startedAt < right.startedAt }
                return left.id.uuidString < right.id.uuidString
            }
        guard !unassigned.isEmpty else { return false }
        for index in unassigned {
            downloads[index].apiID = allocateAPIID()
        }
        saveNowIgnoringFailure()
        return true
    }

    public func updateProgress(id: UUID, progress: DownloadProgress) {
        guard let index = indexOfDownload(id) else { return }
        staleActiveIDs.remove(id)
        let nextTotal = progress.totalBytes > 0 ? progress.totalBytes : downloads[index].totalBytes
        // Byte ticks that change nothing still copied the whole list into the debounced snapshot.
        switch progress.state {
        case .pending, .inProgress, .paused:
            if downloads[index].receivedBytes == progress.receivedBytes,
               downloads[index].totalBytes == nextTotal,
               downloads[index].state == progress.state,
               downloads[index].finishedAt == nil {
                return
            }
        case .completed, .cancelled, .interrupted:
            break
        }
        downloads[index].receivedBytes = progress.receivedBytes
        downloads[index].totalBytes = nextTotal
        let previous = downloads[index].state
        downloads[index].state = progress.state
        switch progress.state {
        case .completed, .cancelled, .interrupted:
            downloads[index].finishedAt = Date()
        case .pending, .inProgress, .paused:
            downloads[index].finishedAt = nil
        }
        refreshActivity()
        persist()
        if previous != .completed, downloads[index].state == .completed {
            lastCompletedAt = Date()
            NotificationCenter.default.post(name: .orbitDownloadFinished, object: self, userInfo: ["item": downloads[index]])
        }
        if previous != downloads[index].state, let apiID = downloads[index].apiID {
            let chromeState = DownloadItemProjection.chromeState(for: downloads[index].state)
            NotificationCenter.default.post(
                name: .orbitDownloadChanged,
                object: self,
                userInfo: ["delta": ["id": apiID, "state": ["current": chromeState]] as [String: Any]]
            )
        }
    }

    public func cancel(_ id: UUID) {
        guard let index = indexOfDownload(id) else { return }
        let previous = downloads[index].state
        downloads[index].state = .cancelled
        downloads[index].finishedAt = Date()
        refreshActivity()
        persist()
        if previous != .cancelled, let apiID = downloads[index].apiID {
            let chromeState = DownloadItemProjection.chromeState(for: .cancelled)
            NotificationCenter.default.post(
                name: .orbitDownloadChanged,
                object: self,
                userInfo: ["delta": ["id": apiID, "state": ["current": chromeState]] as [String: Any]]
            )
        }
    }

    public func remove(_ id: UUID) {
        let apiID = indexOfDownload(id).flatMap { downloads[$0].apiID }
        downloads.removeAll { $0.id == id }
        reindex()
        refreshActivity()
        persist()
        if let apiID {
            NotificationCenter.default.post(name: .orbitDownloadErased, object: self, userInfo: ["id": apiID])
        }
    }

    public func clearList() {
        downloads.removeAll { item in
            switch item.state {
            case .completed, .cancelled, .interrupted: return true
            case .pending, .inProgress, .paused: return false
            }
        }
        reindex()
        refreshActivity()
        persist()
    }

    // Drops every record, including in-progress ones. The files on disk are left alone.
    public func removeAllRecords() {
        guard !downloads.isEmpty else { return }
        downloads.removeAll()
        indexByID.removeAll()
        paths.removeAll()
        refreshActivity()
        persist()
    }

    // MARK: - Renaming (Assist, Tidy Downloads)

    @discardableResult
    public func renameFile(id: UUID, to newFileName: String) -> URL? {
        guard let index = indexOfDownload(id) else { return nil }
        guard downloads[index].state == .completed else { return nil }

        let current = downloads[index].destinationURL
        let trimmed = newFileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/") else { return nil }

        let directory = current.deletingLastPathComponent()
        let proposed = directory.appendingPathComponent(trimmed)
        guard proposed != current else { return nil }
        guard FileManager.default.fileExists(atPath: current.path) else { return nil }

        let target = DownloadStore.uniqueDestination(in: directory, suggestedName: trimmed)
        do {
            try FileManager.default.moveItem(at: current, to: target)
        } catch {
            return nil
        }
        paths[Destination(downloads[index])] = nil
        downloads[index].destinationURL = target
        if folderIndex != nil { paths[Destination(downloads[index])] = Self.canonicalPath(target) }
        persist()
        return target
    }

    // MARK: - Deleting the file on disk

    /// Deletes the file only: a completed download whose file is gone stays completed, exactly as it does after a Finder delete.
    @discardableResult
    public func removeFile(_ id: UUID) -> Bool {
        guard let index = indexOfDownload(id) else { return false }
        guard downloads[index].state == .completed else { return false }
        do {
            try FileManager.default.removeItem(at: downloads[index].destinationURL)
        } catch {
            return false
        }
        return true
    }

    // suggestedName is untrusted (page-controlled); must be sanitized before appendingPathComponent to prevent path traversal outside directory.
    static func uniqueDestination(in directory: URL, suggestedName: String) -> URL {
        var candidate = directory.appendingPathComponent(sanitizedFileName(suggestedName))
        if !isContained(candidate.standardizedFileURL, in: directory.standardizedFileURL) {
            candidate = directory.appendingPathComponent("download")
        }
        guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }
        let ext = candidate.pathExtension
        let base = candidate.deletingPathExtension().lastPathComponent
        var counter = 1
        repeat {
            let name = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            candidate = directory.appendingPathComponent(name)
            counter += 1
        } while FileManager.default.fileExists(atPath: candidate.path)
        return candidate
    }

    private static func sanitizedFileName(_ suggestedName: String) -> String {
        let leaf = (suggestedName as NSString).lastPathComponent
        guard !leaf.isEmpty, leaf != ".", leaf != ".." else { return "download" }
        return leaf
    }

    private static func isContained(_ url: URL, in directory: URL) -> Bool {
        let candidate = url.pathComponents
        let root = directory.pathComponents
        guard candidate.count > root.count else { return false }
        return Array(candidate.prefix(root.count)) == root
    }

    // MARK: - Finder integration

    public func revealInFinder(_ id: UUID) {
        guard let item = self.item(id: id) else { return }
        if FileManager.default.fileExists(atPath: item.destinationURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([item.destinationURL])
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([item.destinationURL.deletingLastPathComponent()])
        }
    }

    public func fileStillExists(_ id: UUID) -> Bool {
        guard let item = self.item(id: id) else { return false }
        return FileManager.default.fileExists(atPath: item.destinationURL.path)
    }

    private func indexOfDownload(_ id: UUID) -> Int? {
        if let index = indexByID[id], downloads.indices.contains(index), downloads[index].id == id {
            return index
        }
        guard let index = downloads.firstIndex(where: { $0.id == id }) else {
            indexByID[id] = nil
            return nil
        }
        indexByID[id] = index
        return index
    }

    private func refreshActivity() {
        let next = DownloadActivity.summarising(downloads, excluding: staleActiveIDs)
        guard next != activity else { return }
        activity = next
        NotificationCenter.default.post(name: .orbitDownloadActivityChanged, object: self)
    }

    /// First match wins, matching `firstIndex`.
    private func reindex(resolvingPaths: Bool = true) {
        var index: [UUID: Int] = [:]
        index.reserveCapacity(downloads.count)
        for (offset, item) in downloads.enumerated() where index[item.id] == nil {
            index[item.id] = offset
        }
        indexByID = index
        guard resolvingPaths, folderIndex != nil else { return }
        var current: [Destination: String] = [:]
        current.reserveCapacity(downloads.count)
        for item in downloads {
            let key = Destination(item)
            current[key] = paths[key] ?? Self.canonicalPath(item.destinationURL)
        }
        paths = current
    }

    @concurrent private nonisolated static func verifyFilesExistOnLoad(
        _ downloads: [DownloadItem], indexed: Bool
    ) async -> (missing: [DownloadItem], paths: [Destination: String]) {
        var missing: [DownloadItem] = []
        var paths: [Destination: String] = [:]
        for item in downloads {
            if indexed { paths[Destination(item)] = canonicalPath(item.destinationURL) }
            if item.state == .completed, !FileManager.default.fileExists(atPath: item.destinationURL.path) {
                missing.append(item)
            }
        }
        return (missing, paths)
    }

    private func applyMissingFiles(_ missing: [DownloadItem]) {
        var changed = false
        for item in missing {
            guard let index = indexOfDownload(item.id), downloads[index] == item else { continue }
            downloads[index].state = .interrupted
            changed = true
        }
        if changed { persist() }
    }

    public func saveNow() throws {
        try writer.saveNow(currentFile)
    }

    private var currentFile: DownloadsFile {
        DownloadsFile(nextAPIID: nextAPIID, items: downloads)
    }

    private func saveNowIgnoringFailure() {
        try? writer.saveNow(currentFile)
    }

    private func persist() {
        writer.scheduleSave(currentFile)
    }
}

extension Notification.Name {
    static let orbitDownloadCreated = Notification.Name("orbit.download.created")
    static let orbitDownloadActivityChanged = Notification.Name("orbit.download.activityChanged")
    static let orbitDownloadFinished = Notification.Name("orbit.download.finished")
    static let orbitDownloadChanged = Notification.Name("orbit.download.changed")
    static let orbitDownloadErased = Notification.Name("orbit.download.erased")
}
