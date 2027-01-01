import Foundation
import Observation
import OSLog

// a delete of a boost, note or easel as iCloud sync recorded it (its tombstones)
nonisolated struct LibraryDeletion: Equatable, Sendable {
    var deletedAt: Date
    // the content of iCloud's copy when it was deleted elsewhere; nil when this device never had it to compare
    var deletedContentHash: String?
}

@MainActor
protocol LibraryDeletionSource: AnyObject {
    func libraryDeletion(forRecordName name: String) -> LibraryDeletion?
    // the claimed edit time, capped at when iCloud saved that copy, so a fast clock cannot outrank a delete
    func libraryEditTime(forRecordName name: String, claimed: Date) -> Date
}

// one item's change on one side since the two sides last agreed
nonisolated enum LibraryChange<Document: Equatable>: Equatable {
    case upsert(Document)
    case remove(UUID)
}

// what one pass of the bridge decided for a kind: the document's new list and what the store must take from it
nonisolated struct LibraryResolution<Document: Identifiable & Equatable>: Equatable where Document.ID == UUID {
    var state: [Document]
    var storeChanges: [LibraryChange<Document>]
    // what both sides hold once the changes are applied
    var agreed: [UUID: Document]
}

// boosts, notes and easels are kept in stores of their own on disk, while iCloud sync carries them in OrbitState. this
// keeps the two in step both ways, one item at a time: each pass works out what changed on each side since the two
// last agreed and carries only that across, so a stale copy of one side can never overwrite the other, and a delete
// on either side is never undone by a copy that predates it.
@MainActor
final class LibraryStateBridge {
    private static let logger = Logger(subsystem: "com.orbit.browser", category: "LibraryStateBridge")

    // the same allowance sync gives an edit racing a delete
    nonisolated static let deleteClockTolerance: TimeInterval = 2

    private let store: BrowserStore
    private let boosts: BoostStore
    private let notes: NoteStore
    private let easels: EaselStore
    private weak var deletionSource: (any LibraryDeletionSource)?
    private var isStarted = false

    // what both sides held after the last pass; nil until the first, which therefore leans on the deletion records
    private var agreedBoosts: [UUID: Boost]?
    private var agreedNotes: [UUID: Note]?
    private var agreedEasels: [UUID: Easel]?
    private var reportedUnreadable: Set<UUID> = []

    // what each side looked like at the last pass; a kind whose two sides are both unchanged is not compared again
    private var seenStateBoosts: [Boost]?
    private var seenStateNotes: [Note]?
    private var seenStateEasels: [Easel]?
    private var seenBoostRevision = -1
    private var seenNoteRevision = -1
    private var seenEaselRevision = -1
    private(set) var lastPassResolvedKinds = 0

    init(
        store: BrowserStore,
        boosts: BoostStore,
        notes: NoteStore,
        easels: EaselStore,
        deletionSource: (any LibraryDeletionSource)? = nil
    ) {
        self.store = store
        self.boosts = boosts
        self.notes = notes
        self.easels = easels
        self.deletionSource = deletionSource
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        sync()
        observeStores()
        observeState()
    }

    // MARK: one pass

    // reads both sides as they are now, so it does not matter how many observation hops queued it or in what order.
    // a kind is only compared when its list in the document or its store changed since the last pass.
    func sync(force: Bool = false) {
        let state = store.state
        let source = deletionSource
        let deletion: (UUID) -> LibraryDeletion? = { source?.libraryDeletion(forRecordName: $0.uuidString) }
        lastPassResolvedKinds = 0
        var next = state

        if force || seenStateBoosts != state.boosts || seenBoostRevision != boosts.revision {
            let result = Self.resolve(
                state: state.boosts, store: boosts.boosts, agreed: agreedBoosts, unreadable: [],
                storeDeletion: boosts.deletionDate(of:), stateDeletion: deletion,
                contentHash: CloudSyncEngine.libraryContentHash(of:),
                stateEditTime: { source?.libraryEditTime(forRecordName: $0.id.uuidString, claimed: $0.updatedAt) ?? $0.updatedAt },
                updatedAt: \.updatedAt
            )
            for change in result.storeChanges {
                switch change {
                case .upsert(let boost): boosts.applySynced(boost)
                case .remove(let id): boosts.removeSynced(id)
                }
            }
            agreedBoosts = result.agreed
            next.boosts = result.state
            seenBoostRevision = boosts.revision
            lastPassResolvedKinds += 1
        }
        if force || seenStateNotes != state.notes || seenNoteRevision != notes.revision {
            let editTime: (Note) -> Date = {
                source?.libraryEditTime(forRecordName: $0.id.uuidString, claimed: $0.updatedAt) ?? $0.updatedAt
            }
            let documents = agreedNotes == nil && !force
                ? notes.initialDocuments(matching: state.notes, editTime: editTime)
                : notes.allNotes()
            let result = Self.resolve(
                state: state.notes, store: documents, agreed: agreedNotes, unreadable: notes.unreadableNoteIDs,
                storeDeletion: notes.deletionDate(of:), stateDeletion: deletion,
                contentHash: CloudSyncEngine.libraryContentHash(of:),
                stateEditTime: editTime,
                updatedAt: \.updatedAt
            )
            for change in result.storeChanges {
                switch change {
                case .upsert(let note): notes.applySynced(note)
                case .remove(let id): notes.removeSynced(id)
                }
            }
            agreedNotes = result.agreed
            next.notes = result.state
            seenNoteRevision = notes.revision
            lastPassResolvedKinds += 1
        }
        if force || seenStateEasels != state.easels || seenEaselRevision != easels.revision {
            let editTime: (Easel) -> Date = {
                source?.libraryEditTime(forRecordName: $0.id.uuidString, claimed: $0.updatedAt) ?? $0.updatedAt
            }
            let documents = agreedEasels == nil && !force
                ? easels.initialDocuments(matching: state.easels, editTime: editTime)
                : easels.allEasels()
            let result = Self.resolve(
                state: state.easels, store: documents, agreed: agreedEasels, unreadable: easels.unreadableEaselIDs,
                storeDeletion: easels.deletionDate(of:), stateDeletion: deletion,
                contentHash: CloudSyncEngine.libraryContentHash(of:),
                stateEditTime: editTime,
                updatedAt: \.updatedAt
            )
            for change in result.storeChanges {
                switch change {
                case .upsert(let easel): easels.applySynced(easel)
                case .remove(let id): easels.removeSynced(id)
                }
            }
            agreedEasels = result.agreed
            next.easels = result.state
            seenEaselRevision = easels.revision
            lastPassResolvedKinds += 1
        }
        guard lastPassResolvedKinds > 0 else { return }
        reportUnreadable()

        let current = store.state
        if current.boosts != next.boosts || current.notes != next.notes || current.easels != next.easels {
            var written = current
            written.boosts = next.boosts
            written.notes = next.notes
            written.easels = next.easels
            store.state = written
        }
        seenStateBoosts = store.state.boosts
        seenStateNotes = store.state.notes
        seenStateEasels = store.state.easels
    }

    private func reportUnreadable() {
        let unreadable = notes.unreadableNoteIDs.union(easels.unreadableEaselIDs)
        let kept = unreadable.subtracting(Set((agreedNotes ?? [:]).keys)).subtracting(Set((agreedEasels ?? [:]).keys))
        for id in kept.subtracting(reportedUnreadable) {
            Self.logger.error("library document \(id.uuidString, privacy: .public) cannot be read and has no synced copy; it is left as it is on disk and not uploaded")
        }
        reportedUnreadable = kept
    }

    // MARK: resolving one kind

    // per id: S is the document's copy, T the store's, A what both held after the last pass. S's time is capped at
    // iCloud's save time, since it may come from another device's clock; T's is this device's own.
    // - both present: the side that changed since A wins; when both did, or there is no A, the later edit (a tie
    //   keeps the document's).
    // - S only: a delete here (the store's deletion log) stands unless S was edited after it. with no record, A
    //   showing an untouched S means the store let it go; otherwise S is new and is copied across.
    // - T only: a delete sync took from another device removes T only when T is exactly the copy that delete saw;
    //   a T with edits iCloud never had, or one whose deleted copy this device never read, is kept and goes up again,
    //   since the delete carries no time to weigh against them. with no tombstone, A showing an untouched T means the
    //   document let it go; otherwise T is new.
    // - a store document that cannot be read takes the document's copy if there is one; otherwise it is left alone and
    //   never reaches the document.
    nonisolated static func resolve<Document: Identifiable & Equatable>(
        state: [Document],
        store: [Document],
        agreed: [UUID: Document]?,
        unreadable: Set<UUID>,
        storeDeletion: (UUID) -> Date?,
        stateDeletion: (UUID) -> LibraryDeletion?,
        contentHash: (Document) -> String,
        stateEditTime: (Document) -> Date,
        updatedAt: (Document) -> Date
    ) -> LibraryResolution<Document> where Document.ID == UUID {
        let storeByID = Dictionary(store.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let stateIDs = Set(state.map(\.id))
        var seen = Set<UUID>()
        var resultState: [Document] = []
        var changes: [LibraryChange<Document>] = []
        var newAgreed: [UUID: Document] = [:]


        for documentInState in state where seen.insert(documentInState.id).inserted {
            let id = documentInState.id
            let base = agreed?[id]
            if let documentInStore = storeByID[id] {
                let winner: Document
                if documentInState == documentInStore {
                    winner = documentInState
                } else if let base, documentInState == base {
                    winner = documentInStore
                } else if let base, documentInStore == base {
                    winner = documentInState
                } else {
                    winner = updatedAt(documentInStore) > stateEditTime(documentInState) ? documentInStore : documentInState
                }
                if winner != documentInStore { changes.append(.upsert(winner)) }
                resultState.append(winner)
                newAgreed[id] = winner
                continue
            }
            if unreadable.contains(id) {
                changes.append(.upsert(documentInState))
                resultState.append(documentInState)
                newAgreed[id] = documentInState
                continue
            }
            if let deletedAt = storeDeletion(id) {
                if stateEditTime(documentInState) > deletedAt.addingTimeInterval(deleteClockTolerance) {
                    changes.append(.upsert(documentInState))
                    resultState.append(documentInState)
                    newAgreed[id] = documentInState
                }
                continue
            }
            if let base, documentInState == base {
                // the store let it go without a record of when; nothing here was edited since, so the delete stands
                continue
            }
            changes.append(.upsert(documentInState))
            resultState.append(documentInState)
            newAgreed[id] = documentInState
        }

        for documentInStore in store where !stateIDs.contains(documentInStore.id) && seen.insert(documentInStore.id).inserted {
            let id = documentInStore.id
            if let deletion = stateDeletion(id) {
                if let deletedHash = deletion.deletedContentHash, contentHash(documentInStore) == deletedHash {
                    changes.append(.remove(id))
                } else {
                    resultState.append(documentInStore)
                    newAgreed[id] = documentInStore
                }
                continue
            }
            if let base = agreed?[id], documentInStore == base {
                changes.append(.remove(id))
                continue
            }
            resultState.append(documentInStore)
            newAgreed[id] = documentInStore
        }

        return LibraryResolution(state: resultState, storeChanges: changes, agreed: newAgreed)
    }

    // the launch merge with nothing deleted on either side: the newer copy of each document wins and both sides survive
    nonisolated static func merged<Document: Identifiable & Equatable>(
        state: [Document],
        store: [Document],
        updatedAt: (Document) -> Date
    ) -> [Document] where Document.ID == UUID {
        resolve(
            state: state, store: store, agreed: nil, unreadable: [],
            storeDeletion: { _ in nil }, stateDeletion: { _ in nil }, contentHash: { _ in "" },
            stateEditTime: updatedAt, updatedAt: updatedAt
        ).state
    }

    // MARK: observing both sides

    private func observeStores() {
        withObservationTracking {
            _ = boosts.boosts
            _ = notes.index
            _ = easels.index
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.sync()
                self.observeStores()
            }
        }
    }

    private func observeState() {
        withObservationTracking {
            _ = store.libraryRevision
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.sync()
                self.observeState()
            }
        }
    }
}
