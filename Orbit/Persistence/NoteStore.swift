import Foundation
import OSLog

// On disk: Notes/index.json ([NoteIndexEntry]) + Notes/<note-id>.json per document.

nonisolated public struct NoteIndexEntry: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var title: String
    public var updatedAt: Date

    public init(id: UUID, title: String, updatedAt: Date) {
        self.id = id
        self.title = title
        self.updatedAt = updatedAt
    }
}

@MainActor
@Observable
public final class NoteStore {

    public private(set) var index: [NoteIndexEntry] = []

    // in the index, but the document is missing or cannot be decoded; never stood in for by a blank note
    @ObservationIgnored public private(set) var unreadableNoteIDs: Set<UUID> = []

    // bumped with every change to a document or the index, so a reader can tell nothing changed without comparing
    @ObservationIgnored public private(set) var revision = 0

    // notes a delete from sync took away this launch; an edit still on its way to one brings it back
    @ObservationIgnored private var removedBySync: [UUID: Note] = [:]

    private let directory: URL
    private let now: () -> Date
    private let indexWriter: AtomicJSONFileWriter<[NoteIndexEntry]>
    private let deletionsWriter: AtomicJSONFileWriter<LibraryDeletionLog>
    private var deletions: LibraryDeletionLog
    private var documentWriters: [UUID: AtomicJSONFileWriter<Note>] = [:]
    @ObservationIgnored private var dirtyDocumentIDs: Set<UUID> = []
    @ObservationIgnored private var deferredCopies: [UUID: Note] = [:]
    private var loadedDocuments: [UUID: Note] = [:]

    public init(directory: URL = NoteStore.defaultDirectory, now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.now = now
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.indexWriter = AtomicJSONFileWriter(fileURL: directory.appendingPathComponent("index.json", isDirectory: false))
        self.deletionsWriter = AtomicJSONFileWriter(fileURL: directory.appendingPathComponent("deletions.json", isDirectory: false))
        self.index = indexWriter.loadNow(default: [])
        self.deletions = deletionsWriter.loadNow(default: LibraryDeletionLog())
        if deletions.prune(now: now()) { saveDeletionsNow() }
        finishInterruptedDeletes()
    }

    public nonisolated static var defaultDirectory: URL { OrbitDataRoot.processDefault.notes }

    // MARK: - CRUD

    @discardableResult
    public func createNote(title: String = "Untitled Note", bodyData: Data = Data()) -> Note {
        let stamp = now()
        let note = Note(title: title, bodyData: bodyData, createdAt: stamp, updatedAt: stamp)
        loadedDocuments[note.id] = note
        persistDocument(note)
        index.insert(NoteIndexEntry(id: note.id, title: note.title, updatedAt: note.updatedAt), at: 0)
        persistIndex()
        return note
    }

    public func note(_ id: UUID) -> Note? {
        if let loaded = loadedDocuments[id] { return loaded }
        guard let position = index.firstIndex(where: { $0.id == id }) else { return nil }
        return readIndexedDocument(at: position)
    }

    private func readIndexedDocument(at position: Int) -> Note? {
        let id = index[position].id
        if let loaded = loadedDocuments[id] { return loaded }
        guard !unreadableNoteIDs.contains(id) else { return nil }
        let deferred = deferredCopies.removeValue(forKey: id)
        switch writer(for: id).load() {
        case .loaded(let loaded):
            if let deferred, loaded != deferred, loaded.updatedAt <= deferred.updatedAt {
                loadedDocuments[id] = deferred
                persistDocument(deferred)
                return deferred
            }
            loadedDocuments[id] = loaded
            let entry = NoteIndexEntry(id: id, title: loaded.title, updatedAt: loaded.updatedAt)
            if loaded.id == id, index[position] != entry {
                revision &+= 1
                index[position] = entry
                persistIndex()
            }
            return loaded
        case .missing:
            LibraryStoreLog.logger.error("note \(id.uuidString, privacy: .public) is in the index but its document is missing")
        case .unreadable(let error):
            LibraryStoreLog.logger.error("note \(id.uuidString, privacy: .public) cannot be read: \(error.localizedDescription, privacy: .public)")
        }
        unreadableNoteIDs.insert(id)
        revision &+= 1
        if let deferred {
            setAsideUnreadableDocument(id)
            loadedDocuments[id] = deferred
            persistDocument(deferred)
            return deferred
        }
        return nil
    }

    // false when there is nothing to write to: the note was deleted here or cannot be read. a note a delete from
    // sync took away is brought back by the edit, so nothing typed into it is lost.
    @discardableResult
    public func updateNote(_ id: UUID, _ transform: (inout Note) -> Void) -> Bool {
        let restored = note(id) == nil ? removedBySync.removeValue(forKey: id) : nil
        guard var note = note(id) ?? restored else { return false }
        if restored != nil {
            LibraryStoreLog.logger.notice("note \(id.uuidString, privacy: .public) was deleted on another device while it was being edited here; keeping the edit")
        }
        transform(&note)
        note.updatedAt = now()
        loadedDocuments[id] = note
        persistDocument(note)

        if let indexPosition = index.firstIndex(where: { $0.id == id }) {
            index[indexPosition].title = note.title
            index[indexPosition].updatedAt = note.updatedAt
        } else {
            index.insert(NoteIndexEntry(id: id, title: note.title, updatedAt: note.updatedAt), at: 0)
        }
        persistIndex()
        return true
    }

    @discardableResult
    public func renameNote(_ id: UUID, to title: String) -> Bool {
        updateNote(id) { $0.title = title }
    }

    @discardableResult
    public func setBody(_ data: Data, forNote id: UUID) -> Bool {
        updateNote(id) { $0.bodyData = data }
    }

    // the delete is on disk before the document goes, so neither a crash nor a stale synced copy undoes it
    public func deleteNote(_ id: UUID) {
        guard index.contains(where: { $0.id == id }) || loadedDocuments[id] != nil else { return }
        deletions.record(id, at: now())
        saveDeletionsNow()
        removeDocument(id)
    }

    public func deleteAllNotes() {
        guard !index.isEmpty else { return }
        let ids = index.map(\.id)
        for id in ids { deletions.record(id, at: now()) }
        saveDeletionsNow()
        index.removeAll()
        saveIndexNow()
        for id in ids { discardDocument(id) }
    }

    public func allNotes() -> [Note] {
        index.indices.compactMap { readIndexedDocument(at: $0) }
    }

    // defer opening matching files until the first read. a missing or corrupt file still recovers from its synced copy.
    func initialDocuments(matching state: [Note], editTime: (Note) -> Date) -> [Note] {
        let copies = Dictionary(state.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return index.indices.compactMap { position in
            let entry = index[position]
            let id = entry.id
            if let loaded = loadedDocuments[id] { return loaded }
            guard let copy = copies[id], !unreadableNoteIDs.contains(id),
                  entry.title == copy.title, entry.updatedAt == copy.updatedAt,
                  editTime(copy) >= entry.updatedAt else { return readIndexedDocument(at: position) }
            deferredCopies[id] = copy
            return copy
        }
    }

    // MARK: - Changes from the synced document

    public func deletionDate(of id: UUID) -> Date? {
        deletions.deletedAt[id]
    }

    // takes a synced copy as it is, updatedAt included, so a copy from another device is not stamped as a new edit
    public func applySynced(_ incoming: Note) {
        defer { deferredCopies.removeValue(forKey: incoming.id) }
        removedBySync.removeValue(forKey: incoming.id)
        if deletions.forget(incoming.id) { saveDeletionsNow() }
        if unreadableNoteIDs.contains(incoming.id) { setAsideUnreadableDocument(incoming.id) }
        let entry = NoteIndexEntry(id: incoming.id, title: incoming.title, updatedAt: incoming.updatedAt)
        let position = index.firstIndex(where: { $0.id == incoming.id })
        if let position, index[position] == entry, note(incoming.id) == incoming { return }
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
    public func removeSynced(_ id: UUID) {
        guard index.contains(where: { $0.id == id }) || loadedDocuments[id] != nil else { return }
        if let removed = note(id) { removedBySync[id] = removed }
        removeDocument(id)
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
        unreadableNoteIDs.remove(id)
        try? FileManager.default.removeItem(at: documentURL(for: id))
    }

    // a delete recorded before a crash took the index entry with it is finished here
    private func finishInterruptedDeletes() {
        let interrupted = index.map(\.id).filter { deletions.deletedAt[$0] != nil }
        guard !interrupted.isEmpty else { return }
        for id in interrupted {
            removeDocument(id)
        }
    }

    // the unreadable file is kept beside the synced copy that replaces it, not overwritten
    private func setAsideUnreadableDocument(_ id: UUID) {
        unreadableNoteIDs.remove(id)
        documentWriters.removeValue(forKey: id)
        let source = documentURL(for: id)
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        let destination = directory.appendingPathComponent("\(id.uuidString).unreadable.json", isDirectory: false)
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: source, to: destination)
        } catch {
            LibraryStoreLog.logger.error("could not set aside unreadable note \(id.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private func persistDocument(_ note: Note) {
        revision &+= 1
        dirtyDocumentIDs.insert(note.id)
        writer(for: note.id).scheduleSave(note)
    }

    private func persistIndex() {
        indexWriter.scheduleSave(index)
    }

    private func saveIndexNow() {
        do {
            try indexWriter.saveNow(index)
        } catch {
            LibraryStoreLog.logger.error("note index write failed: \(error.localizedDescription, privacy: .public)")
            indexWriter.scheduleSave(index)
        }
    }

    private func saveDeletionsNow() {
        do {
            try deletionsWriter.saveNow(deletions)
        } catch {
            LibraryStoreLog.logger.error("note deletion log write failed: \(error.localizedDescription, privacy: .public)")
            deletionsWriter.scheduleSave(deletions)
        }
    }

    private func writer(for id: UUID) -> AtomicJSONFileWriter<Note> {
        if let existing = documentWriters[id] { return existing }
        let created = AtomicJSONFileWriter<Note>(fileURL: documentURL(for: id))
        documentWriters[id] = created
        return created
    }

    private func documentURL(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json", isDirectory: false)
    }
}
