import Foundation
import OSLog

// On disk: Easels/index.json ([EaselIndexEntry]) + Easels/<easel-id>.json + Easels/<easel-id>-Images/ side-cars.

nonisolated public struct EaselIndexEntry: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var title: String
    public var updatedAt: Date
    public var itemCount: Int

    public init(id: UUID, title: String, updatedAt: Date, itemCount: Int) {
        self.id = id
        self.title = title
        self.updatedAt = updatedAt
        self.itemCount = itemCount
    }
}

@MainActor
@Observable
public final class EaselStore {

    public private(set) var index: [EaselIndexEntry] = []

    // in the index, but the document is missing or cannot be decoded; never stood in for by a blank easel
    @ObservationIgnored public private(set) var unreadableEaselIDs: Set<UUID> = []

    // bumped with every change to a document or the index, so a reader can tell nothing changed without comparing
    @ObservationIgnored public private(set) var revision = 0

    // easels a delete from sync took away this launch; an edit still on its way to one brings it back, images too
    @ObservationIgnored private var removedBySync: [UUID: Easel] = [:]

    private let directory: URL
    private let now: () -> Date
    private let indexWriter: AtomicJSONFileWriter<[EaselIndexEntry]>
    private let deletionsWriter: AtomicJSONFileWriter<LibraryDeletionLog>
    private var deletions: LibraryDeletionLog
    private var documentWriters: [UUID: AtomicJSONFileWriter<Easel>] = [:]
    @ObservationIgnored private var dirtyDocumentIDs: Set<UUID> = []
    @ObservationIgnored private var deferredCopies: [UUID: Easel] = [:]
    private var loadedDocuments: [UUID: Easel] = [:]

    public init(directory: URL = EaselStore.defaultDirectory, now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.now = now
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.indexWriter = AtomicJSONFileWriter(fileURL: directory.appendingPathComponent("index.json", isDirectory: false))
        self.deletionsWriter = AtomicJSONFileWriter(fileURL: directory.appendingPathComponent("deletions.json", isDirectory: false))
        self.index = indexWriter.loadNow(default: [])
        self.deletions = deletionsWriter.loadNow(default: LibraryDeletionLog())
        if deletions.prune(now: now()) { saveDeletionsNow() }
        finishInterruptedDeletes()
        removeImagesKeptFromAnEarlierLaunch()
    }

    public nonisolated static var defaultDirectory: URL { OrbitDataRoot.processDefault.easels }

    // MARK: - CRUD

    @discardableResult
    public func createEasel(title: String = "Untitled Easel") -> Easel {
        let stamp = now()
        let easel = Easel(title: title, createdAt: stamp, updatedAt: stamp)
        loadedDocuments[easel.id] = easel
        persistDocument(easel)
        index.insert(Self.entry(for: easel), at: 0)
        persistIndex()
        return easel
    }

    public func easel(_ id: UUID) -> Easel? {
        if let loaded = loadedDocuments[id] { return loaded }
        guard let position = index.firstIndex(where: { $0.id == id }) else { return nil }
        return readIndexedDocument(at: position)
    }

    private func readIndexedDocument(at position: Int) -> Easel? {
        let id = index[position].id
        if let loaded = loadedDocuments[id] { return loaded }
        guard !unreadableEaselIDs.contains(id) else { return nil }
        let deferred = deferredCopies.removeValue(forKey: id)
        switch writer(for: id).load() {
        case .loaded(let loaded):
            if let deferred, loaded != deferred, loaded.updatedAt <= deferred.updatedAt {
                loadedDocuments[id] = deferred
                persistDocument(deferred)
                return deferred
            }
            loadedDocuments[id] = loaded
            let entry = Self.entry(for: loaded)
            if loaded.id == id, index[position] != entry {
                revision &+= 1
                index[position] = entry
                persistIndex()
            }
            return loaded
        case .missing:
            LibraryStoreLog.logger.error("easel \(id.uuidString, privacy: .public) is in the index but its document is missing")
        case .unreadable(let error):
            LibraryStoreLog.logger.error("easel \(id.uuidString, privacy: .public) cannot be read: \(error.localizedDescription, privacy: .public)")
        }
        unreadableEaselIDs.insert(id)
        revision &+= 1
        if let deferred {
            setAsideUnreadableDocument(id)
            loadedDocuments[id] = deferred
            persistDocument(deferred)
            return deferred
        }
        return nil
    }

    // false when there is nothing to write to: the easel was deleted here or cannot be read. an easel a delete from
    // sync took away is brought back by a change to its content, so nothing drawn on it is lost; a write that only
    // keeps where it was scrolled passes restoringIfRemoved false, since panning is no reason to undo a delete.
    @discardableResult
    public func updateEasel(_ id: UUID, restoringIfRemoved: Bool = true, _ transform: (inout Easel) -> Void) -> Bool {
        let restored = easel(id) == nil && restoringIfRemoved ? removedBySync.removeValue(forKey: id) : nil
        guard var easel = easel(id) ?? restored else { return false }
        if restored != nil {
            restoreKeptImages(id)
            LibraryStoreLog.logger.notice("easel \(id.uuidString, privacy: .public) was deleted on another device while it was being edited here; keeping the edit")
        }
        transform(&easel)
        easel.updatedAt = now()
        loadedDocuments[id] = easel
        persistDocument(easel)

        if let indexPosition = index.firstIndex(where: { $0.id == id }) {
            index[indexPosition] = Self.entry(for: easel)
        } else {
            index.insert(Self.entry(for: easel), at: 0)
        }
        persistIndex()
        return true
    }

    @discardableResult
    public func renameEasel(_ id: UUID, to title: String) -> Bool {
        updateEasel(id) { $0.title = title }
    }

    // the delete is on disk before the document goes, so neither a crash nor a stale synced copy undoes it
    public func deleteEasel(_ id: UUID) {
        guard index.contains(where: { $0.id == id }) || loadedDocuments[id] != nil else { return }
        deletions.record(id, at: now())
        saveDeletionsNow()
        removeDocument(id)
    }

    public func deleteAllEasels() {
        guard !index.isEmpty else { return }
        let ids = index.map(\.id)
        for id in ids { deletions.record(id, at: now()) }
        saveDeletionsNow()
        index.removeAll()
        saveIndexNow()
        for id in ids { discardDocument(id) }
    }

    public func allEasels() -> [Easel] {
        index.indices.compactMap { readIndexedDocument(at: $0) }
    }

    // defer opening matching files until the first read. a missing or corrupt file still recovers from its synced copy.
    func initialDocuments(matching state: [Easel], editTime: (Easel) -> Date) -> [Easel] {
        let copies = Dictionary(state.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return index.indices.compactMap { position in
            let entry = index[position]
            let id = entry.id
            if let loaded = loadedDocuments[id] { return loaded }
            guard let copy = copies[id], !unreadableEaselIDs.contains(id),
                  entry.title == copy.title, entry.updatedAt == copy.updatedAt, entry.itemCount == copy.items.count,
                  editTime(copy) >= entry.updatedAt else { return readIndexedDocument(at: position) }
            deferredCopies[id] = copy
            return copy
        }
    }

    // MARK: - Changes from the synced document

    public func deletionDate(of id: UUID) -> Date? {
        deletions.deletedAt[id]
    }

    // takes a synced copy as it is, updatedAt included, so a copy from another device is not stamped as a new edit.
    // image side-cars stay on this device.
    public func applySynced(_ incoming: Easel) {
        defer { deferredCopies.removeValue(forKey: incoming.id) }
        if removedBySync.removeValue(forKey: incoming.id) != nil { restoreKeptImages(incoming.id) }
        if deletions.forget(incoming.id) { saveDeletionsNow() }
        if unreadableEaselIDs.contains(incoming.id) { setAsideUnreadableDocument(incoming.id) }
        let entry = Self.entry(for: incoming)
        let position = index.firstIndex(where: { $0.id == incoming.id })
        if let position, index[position] == entry, easel(incoming.id) == incoming { return }
        loadedDocuments[incoming.id] = incoming
        persistDocument(incoming)
        if let position {
            index[position] = entry
        } else {
            index.insert(entry, at: 0)
        }
        persistIndex()
    }

    // a delete that came from the synced document; it is already recorded there
    // the images are set aside for the rest of the launch rather than deleted, in case an edit brings it back
    public func removeSynced(_ id: UUID) {
        guard index.contains(where: { $0.id == id }) || loadedDocuments[id] != nil else { return }
        if let removed = easel(id) { removedBySync[id] = removed }
        let images = imagesDirectory(for: id)
        if FileManager.default.fileExists(atPath: images.path) {
            try? FileManager.default.removeItem(at: keptImagesDirectory(for: id))
            try? FileManager.default.moveItem(at: images, to: keptImagesDirectory(for: id))
        }
        removeDocument(id)
    }

    // MARK: - Image side-cars

    @discardableResult
    public func storeImage(_ data: Data, forEasel id: UUID, preferredFileName: String? = nil) throws -> String {
        let dir = imagesDirectory(for: id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileName = preferredFileName ?? "\(UUID().uuidString).png"
        let url = dir.appendingPathComponent(fileName, isDirectory: false)
        try data.write(to: url, options: .atomic)
        return fileName
    }

    public func imageURL(fileName: String, forEasel id: UUID) -> URL {
        imagesDirectory(for: id).appendingPathComponent(fileName, isDirectory: false)
    }

    public func loadImageData(fileName: String, forEasel id: UUID) -> Data? {
        try? Data(contentsOf: imageURL(fileName: fileName, forEasel: id))
    }

    public func deleteImage(fileName: String, forEasel id: UUID) {
        try? FileManager.default.removeItem(at: imageURL(fileName: fileName, forEasel: id))
    }

    // MARK: - Persistence

    public func saveNow() throws {
        try indexWriter.saveNow(index)
        try deletionsWriter.saveNow(deletions)
        for id in dirtyDocumentIDs {
            guard let document = loadedDocuments[id], let writer = documentWriters[id] else { continue }
            if writer.isDirty { try writer.saveNow(document) }
            dirtyDocumentIDs.remove(id)
        }
    }

    private static func entry(for easel: Easel) -> EaselIndexEntry {
        EaselIndexEntry(id: easel.id, title: easel.title, updatedAt: easel.updatedAt, itemCount: easel.items.count)
    }

    private func removeDocument(_ id: UUID) {
        index.removeAll { $0.id == id }
        saveIndexNow()
        discardDocument(id)
    }

    private func discardDocument(_ id: UUID) {
        revision &+= 1
        dirtyDocumentIDs.remove(id)
        deferredCopies.removeValue(forKey: id)
        loadedDocuments.removeValue(forKey: id)
        documentWriters.removeValue(forKey: id)?.cancelPendingSave()
        unreadableEaselIDs.remove(id)
        try? FileManager.default.removeItem(at: documentURL(for: id))
        try? FileManager.default.removeItem(at: imagesDirectory(for: id))
    }

    // a delete recorded before a crash took the index entry with it is finished here
    private func finishInterruptedDeletes() {
        let interrupted = index.map(\.id).filter { deletions.deletedAt[$0] != nil }
        for id in interrupted {
            removeDocument(id)
        }
    }

    // the unreadable file is kept beside the synced copy that replaces it, not overwritten
    private func setAsideUnreadableDocument(_ id: UUID) {
        unreadableEaselIDs.remove(id)
        documentWriters.removeValue(forKey: id)
        let source = documentURL(for: id)
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        let destination = directory.appendingPathComponent("\(id.uuidString).unreadable.json", isDirectory: false)
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: source, to: destination)
        } catch {
            LibraryStoreLog.logger.error("could not set aside unreadable easel \(id.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private func persistDocument(_ easel: Easel) {
        revision &+= 1
        dirtyDocumentIDs.insert(easel.id)
        writer(for: easel.id).scheduleSave(easel)
    }

    private func persistIndex() {
        indexWriter.scheduleSave(index)
    }

    private func saveIndexNow() {
        do {
            try indexWriter.saveNow(index)
        } catch {
            LibraryStoreLog.logger.error("easel index write failed: \(error.localizedDescription, privacy: .public)")
            indexWriter.scheduleSave(index)
        }
    }

    private func saveDeletionsNow() {
        do {
            try deletionsWriter.saveNow(deletions)
        } catch {
            LibraryStoreLog.logger.error("easel deletion log write failed: \(error.localizedDescription, privacy: .public)")
            deletionsWriter.scheduleSave(deletions)
        }
    }

    private func writer(for id: UUID) -> AtomicJSONFileWriter<Easel> {
        if let existing = documentWriters[id] { return existing }
        let created = AtomicJSONFileWriter<Easel>(fileURL: documentURL(for: id))
        documentWriters[id] = created
        return created
    }

    private func documentURL(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json", isDirectory: false)
    }

    private func imagesDirectory(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString)-Images", isDirectory: true)
    }

    private func keptImagesDirectory(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString)-Images.removed", isDirectory: true)
    }

    private func restoreKeptImages(_ id: UUID) {
        let kept = keptImagesDirectory(for: id)
        guard FileManager.default.fileExists(atPath: kept.path) else { return }
        let images = imagesDirectory(for: id)
        if FileManager.default.fileExists(atPath: images.path) {
            // images that arrived with the synced copy meanwhile stay; the kept ones fill in the rest
            let names = (try? FileManager.default.contentsOfDirectory(atPath: kept.path)) ?? []
            for name in names where !FileManager.default.fileExists(atPath: images.appendingPathComponent(name).path) {
                try? FileManager.default.moveItem(at: kept.appendingPathComponent(name), to: images.appendingPathComponent(name))
            }
            try? FileManager.default.removeItem(at: kept)
        } else {
            try? FileManager.default.moveItem(at: kept, to: images)
        }
    }

    private func removeImagesKeptFromAnEarlierLaunch() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasSuffix("-Images.removed") {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name, isDirectory: true))
        }
    }
}

extension EaselStore: EaselImageProvider {
    public func syncedImageData(fileName: String, forEasel id: UUID) -> Data? {
        guard Self.isPlainFileName(fileName) else { return nil }
        return loadImageData(fileName: fileName, forEasel: id)
    }

    // the name comes from another device, so only a plain file name inside the easel's own folder is written
    public func storeSyncedImage(_ data: Data, fileName: String, forEasel id: UUID) {
        guard Self.isPlainFileName(fileName) else {
            LibraryStoreLog.logger.error("ignored a synced easel image with an unsafe name")
            return
        }
        do {
            try storeImage(data, forEasel: id, preferredFileName: fileName)
        } catch {
            LibraryStoreLog.logger.error("could not write a synced easel image: \(error.localizedDescription, privacy: .public)")
        }
    }

    nonisolated static func isPlainFileName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\\") && name != ".."
    }
}
