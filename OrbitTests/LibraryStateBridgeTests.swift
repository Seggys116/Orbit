import XCTest

// boosts, notes and easels live in their own stores; sync carries them in OrbitState. the bridge keeps both in step.
@MainActor
final class LibraryStateBridgeTests: XCTestCase {

    private var scratch: URL!

    override func setUp() {
        super.setUp()
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryStateBridge-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: scratch)
        scratch = nil
        super.tearDown()
    }

    private func makeStores() -> (BrowserStore, BoostStore, NoteStore, EaselStore) {
        (
            BrowserStore(stateStore: StateStore(rootDirectory: scratch.appendingPathComponent("State")), autoArchiveInterval: nil),
            BoostStore(fileURL: scratch.appendingPathComponent("Boosts/boosts.json")),
            NoteStore(directory: scratch.appendingPathComponent("Notes")),
            EaselStore(directory: scratch.appendingPathComponent("Easels"))
        )
    }

    private var notesDirectory: URL { scratch.appendingPathComponent("Notes") }
    private var easelsDirectory: URL { scratch.appendingPathComponent("Easels") }

    private func makeStores(clock: TestClock) -> (BrowserStore, BoostStore, NoteStore, EaselStore) {
        (
            BrowserStore(stateStore: StateStore(rootDirectory: scratch.appendingPathComponent("State")), autoArchiveInterval: nil),
            BoostStore(fileURL: scratch.appendingPathComponent("Boosts/boosts.json"), now: { clock.now }),
            NoteStore(directory: notesDirectory, now: { clock.now }),
            EaselStore(directory: easelsDirectory, now: { clock.now })
        )
    }

    private func noteFile(_ id: UUID) -> URL {
        notesDirectory.appendingPathComponent("\(id.uuidString).json")
    }

    // the one write CloudSyncEngine makes for what it fetched (BrowserStore.applySyncEngineUpdate).
    private func applyAsSync(_ store: BrowserStore, _ mutate: (inout OrbitState) -> Void) {
        var next = store.state
        mutate(&next)
        store.state = next
    }

    private func eventually(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("condition never held", file: file, line: line)
    }

    func testNewerCopyWinsAndBothSidesSurvive() {
        let old = Date(timeIntervalSince1970: 100)
        let new = Date(timeIntervalSince1970: 200)
        let shared = UUID()
        let stateOnly = Boost(name: "state", host: "a.com", createdAt: old, updatedAt: old)
        let storeOnly = Boost(name: "store", host: "b.com", createdAt: old, updatedAt: old)
        let stateCopy = Boost(id: shared, name: "older", host: "c.com", createdAt: old, updatedAt: old)
        let storeCopy = Boost(id: shared, name: "newer", host: "c.com", createdAt: old, updatedAt: new)

        let merged = LibraryStateBridge.merged(state: [stateOnly, stateCopy], store: [storeCopy, storeOnly], updatedAt: \.updatedAt)
        XCTAssertEqual(merged.map(\.name), ["state", "newer", "store"])

        let tie = LibraryStateBridge.merged(state: [stateCopy], store: [Boost(id: shared, name: "tie", host: "c.com", createdAt: old, updatedAt: old)], updatedAt: \.updatedAt)
        XCTAssertEqual(tie.map(\.name), ["older"], "a tie keeps what sync last wrote")
    }

    func testStartMergesStoresIntoTheSyncedDocument() {
        let (store, boosts, notes, easels) = makeStores()
        let boost = boosts.createBoost(name: "Local", host: "example.com")
        let note = notes.createNote(title: "Ideas", bodyData: Data("body".utf8))
        let easel = easels.createEasel(title: "Board")
        let remoteNote = Note(title: "From iPhone", bodyData: Data([1, 2, 3]), createdAt: Date(timeIntervalSince1970: 5), updatedAt: Date(timeIntervalSince1970: 6))
        var state = store.state
        state.notes = [remoteNote]
        store.state = state

        let bridge = LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels)
        bridge.start()

        XCTAssertEqual(store.state.boosts.map(\.id), [boost.id])
        XCTAssertEqual(Set(store.state.notes.map(\.id)), [note.id, remoteNote.id])
        XCTAssertEqual(store.state.easels.map(\.id), [easel.id])
        XCTAssertEqual(notes.note(remoteNote.id), remoteNote, "the synced note reaches the store with its own clock")
    }

    func testLocalEditsReachTheDocument() async {
        let (store, boosts, notes, easels) = makeStores()
        let bridge = LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels)
        bridge.start()

        let boost = boosts.createBoost(name: "Zap", host: "example.com")
        await eventually { store.state.boosts.map(\.id) == [boost.id] }
        boosts.updateBoost(boost.id) { $0.zappedSelectors = [".ad"] }
        await eventually { store.state.boosts.first?.zappedSelectors == [".ad"] }

        let note = notes.createNote(title: "Draft")
        notes.setBody(Data("rich".utf8), forNote: note.id)
        await eventually { store.state.notes.first?.bodyData == Data("rich".utf8) }

        let easel = easels.createEasel()
        easels.updateEasel(easel.id) { $0.items = [EaselItem(frame: CGRect(x: 1, y: 2, width: 3, height: 4), content: .text("hi"))] }
        await eventually { store.state.easels.first?.items.count == 1 }

        boosts.deleteBoost(boost.id)
        await eventually { store.state.boosts.isEmpty }
    }

    func testChangesFromSyncReachTheStores() async {
        let (store, boosts, notes, easels) = makeStores()
        let bridge = LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels)
        bridge.start()

        let remoteBoost = Boost(name: "Mac Boost", host: "news.ycombinator.com", zappedSelectors: [".nav"])
        let remoteNote = Note(title: "Mac Note", bodyData: Data([9]))
        let remoteEasel = Easel(title: "Mac Easel", items: [EaselItem(frame: .zero, content: .link(url: URL(string: "https://example.com")!, title: "x"))])
        applyAsSync(store) { state in
            state.boosts = [remoteBoost]
            state.notes = [remoteNote]
            state.easels = [remoteEasel]
        }
        await eventually { boosts.boosts == [remoteBoost] && notes.note(remoteNote.id) == remoteNote && easels.easel(remoteEasel.id) == remoteEasel }
        XCTAssertEqual(notes.index.first?.title, "Mac Note")

        applyAsSync(store) { state in
            state.notes = []
            state.boosts = []
        }
        await eventually { boosts.boosts.isEmpty && notes.index.isEmpty }
        XCTAssertEqual(store.state.easels, [remoteEasel], "a deletion of one kind leaves the others")
    }

    // MARK: interleaving

    // a store change and a fetched delete both queue a pass; whichever runs first, the delete stands and the edit lands
    func testAStaleStoreCopyNeverUndoesAFetchedDelete() throws {
        let clock = TestClock()
        let (store, boosts, notes, easels) = makeStores(clock: clock)
        let deletions = FakeDeletionSource()
        let doomed = notes.createNote(title: "Doomed")
        let kept = notes.createNote(title: "Kept")
        let bridge = LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels, deletionSource: deletions)
        bridge.start()
        XCTAssertEqual(Set(store.state.notes.map(\.id)), [doomed.id, kept.id])

        clock.advance(10)
        notes.setBody(Data("edited here".utf8), forNote: kept.id)
        clock.advance(1)
        deletions.recordDelete(doomed.id, at: clock.now, of: notes.note(doomed.id))
        applyAsSync(store) { $0.notes.removeAll { $0.id == doomed.id } }

        bridge.sync()
        bridge.sync()

        XCTAssertNil(notes.note(doomed.id), "the stale store copy brought back a note iCloud deleted")
        XCTAssertFalse(store.state.notes.contains { $0.id == doomed.id }, "the deleted note went back into the synced document")
        XCTAssertEqual(store.state.notes.first { $0.id == kept.id }?.bodyData, Data("edited here".utf8), "the local edit was lost")
    }

    func testADeleteFromSyncWithoutATombstoneStillWinsOverAnUnchangedStoreCopy() {
        let (store, boosts, notes, easels) = makeStores(clock: TestClock())
        let note = notes.createNote(title: "Gone")
        let bridge = LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels)
        bridge.start()

        applyAsSync(store) { $0.notes = [] }
        bridge.sync()

        XCTAssertNil(notes.note(note.id))
        XCTAssertTrue(store.state.notes.isEmpty)
    }

    // the reverse: a snapshot of the document taken before a local edit cannot overwrite it
    func testALocalEditSurvivesAnUnrelatedSyncWrite() {
        let clock = TestClock()
        let (store, boosts, notes, easels) = makeStores(clock: clock)
        let note = notes.createNote(title: "Draft")
        let bridge = LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels)
        bridge.start()
        let before = store.state

        clock.advance(5)
        notes.setBody(Data("typed".utf8), forNote: note.id)
        let remoteBoost = Boost(name: "Remote", host: "example.org", createdAt: clock.now, updatedAt: clock.now)
        applyAsSync(store) { state in
            state = before
            state.boosts = [remoteBoost]
        }
        bridge.sync()

        XCTAssertEqual(notes.note(note.id)?.bodyData, Data("typed".utf8), "the store was overwritten by the document's older copy")
        XCTAssertEqual(store.state.notes.first?.bodyData, Data("typed".utf8))
        XCTAssertEqual(boosts.boosts, [remoteBoost])
    }

    func testAnEditMadeAfterAFetchedDeleteKeepsTheDocument() {
        let clock = TestClock()
        let (store, boosts, notes, easels) = makeStores(clock: clock)
        let deletions = FakeDeletionSource()
        let note = notes.createNote(title: "Busy")
        let bridge = LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels, deletionSource: deletions)
        bridge.start()

        deletions.recordDelete(note.id, at: clock.now, of: notes.note(note.id))
        applyAsSync(store) { $0.notes = [] }
        clock.advance(30)
        notes.setBody(Data("after".utf8), forNote: note.id)
        bridge.sync()

        XCTAssertEqual(store.state.notes.map(\.id), [note.id], "an edit made after the delete was thrown away")
    }

    // MARK: deletes across a launch

    func testADeleteHereSurvivesARelaunchWhoseDocumentStillHasTheNote() {
        let clock = TestClock()
        var (store, boosts, notes, easels) = makeStores(clock: clock)
        let note = notes.createNote(title: "Delete me")
        let boost = boosts.createBoost(name: "Delete me", host: "example.com")
        let easel = easels.createEasel(title: "Delete me")
        LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels).sync()
        let documentBeforeTheDelete = store.state
        XCTAssertEqual(documentBeforeTheDelete.notes.map(\.id), [note.id])

        clock.advance(10)
        notes.deleteNote(note.id)
        boosts.deleteBoost(boost.id)
        easels.deleteEasel(easel.id)

        // the document write never landed: the next launch reads the stores again beside the older document
        (store, boosts, notes, easels) = makeStores(clock: clock)
        applyAsSync(store) { $0 = documentBeforeTheDelete }
        LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels).start()

        XCTAssertTrue(store.state.notes.isEmpty, "a note deleted here came back at launch")
        XCTAssertTrue(store.state.boosts.isEmpty, "a boost deleted here came back at launch")
        XCTAssertTrue(store.state.easels.isEmpty, "an easel deleted here came back at launch")
        XCTAssertNil(notes.note(note.id))
    }

    func testASyncedDeleteSurvivesALaunchWhoseStoreStillHasTheNote() {
        let clock = TestClock(Date(timeIntervalSince1970: 1_000))
        let (store, boosts, notes, easels) = makeStores(clock: clock)
        let deleted = notes.createNote(title: "Deleted elsewhere")
        clock.advance(100)
        let deletions = FakeDeletionSource()
        deletions.recordDelete(deleted.id, at: clock.now, of: deleted)
        clock.advance(100)
        let editedSince = notes.createNote(title: "Edited since")
        deletions.recordDelete(editedSince.id, at: clock.now, of: editedSince)
        clock.advance(10)
        notes.setBody(Data("offline edit".utf8), forNote: editedSince.id)

        LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels, deletionSource: deletions).start()

        XCTAssertNil(notes.note(deleted.id), "the launch merge brought back a note sync had deleted")
        XCTAssertEqual(store.state.notes.map(\.id), [editedSince.id], "a note edited after its delete must stay")
    }

    func testADeleteInterruptedBetweenItsRecordAndTheIndexIsFinishedAtLaunch() throws {
        let clock = TestClock()
        let first = NoteStore(directory: notesDirectory, now: { clock.now })
        let note = first.createNote(title: "Half deleted")
        try first.saveNow()
        var log = LibraryDeletionLog()
        log.record(note.id, at: clock.now)
        try AtomicJSONFileWriter<LibraryDeletionLog>(fileURL: notesDirectory.appendingPathComponent("deletions.json")).saveNow(log)

        let reopened = NoteStore(directory: notesDirectory, now: { clock.now })

        XCTAssertTrue(reopened.index.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: noteFile(note.id).path))
        XCTAssertNotNil(reopened.deletionDate(of: note.id))
    }

    func testADeleteIsOnDiskBeforeTheDocumentGoes() throws {
        let clock = TestClock()
        let first = NoteStore(directory: notesDirectory, now: { clock.now })
        let note = first.createNote(title: "Gone")
        try first.saveNow()
        first.deleteNote(note.id)

        // nothing debounced is flushed: a crash now must still leave the delete in place
        let reopened = NoteStore(directory: notesDirectory, now: { clock.now })
        XCTAssertTrue(reopened.index.isEmpty)
        XCTAssertEqual(reopened.deletionDate(of: note.id), first.deletionDate(of: note.id))
        XCTAssertNil(reopened.note(note.id))
    }

    // MARK: missing and unreadable documents

    func testAMissingOrCorruptDocumentIsNeverFabricatedOrUploaded() throws {
        let clock = TestClock()
        var (store, boosts, notes, easels) = makeStores(clock: clock)
        let corrupt = notes.createNote(title: "Corrupt", bodyData: Data("precious".utf8))
        let missing = notes.createNote(title: "Missing")
        try notes.saveNow()
        try Data("{ not json".utf8).write(to: noteFile(corrupt.id))
        try FileManager.default.removeItem(at: noteFile(missing.id))

        clock.advance(60)
        (store, boosts, notes, easels) = makeStores(clock: clock)
        XCTAssertNil(notes.note(corrupt.id), "an unreadable note was replaced by a blank one")
        XCTAssertNil(notes.note(missing.id), "a missing note was replaced by a blank one")
        XCTAssertEqual(notes.unreadableNoteIDs, [corrupt.id, missing.id])

        let bridge = LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels)
        bridge.start()
        notes.renameNote(corrupt.id, to: "Typed over")
        bridge.sync()

        XCTAssertTrue(store.state.notes.isEmpty, "a note that cannot be read reached the synced document")
        XCTAssertEqual(try Data(contentsOf: noteFile(corrupt.id)), Data("{ not json".utf8), "the unreadable file was overwritten")
        XCTAssertEqual(Set(notes.index.map(\.id)), [corrupt.id, missing.id], "the store forgot documents it could not read")
    }

    func testAnUnreadableDocumentTakesTheSyncedCopyAndKeepsTheBadFile() throws {
        let clock = TestClock()
        var (store, boosts, notes, easels) = makeStores(clock: clock)
        let note = notes.createNote(title: "Synced", bodyData: Data("good".utf8))
        let bridge = LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels)
        bridge.start()
        let syncedCopy = try XCTUnwrap(store.state.notes.first)
        try notes.saveNow()
        try store.saveNow()
        try Data("garbage".utf8).write(to: noteFile(note.id))

        clock.advance(60)
        let document = store.state
        (store, boosts, notes, easels) = makeStores(clock: clock)
        applyAsSync(store) { $0 = document }
        LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels).start()

        XCTAssertEqual(store.state.notes, [syncedCopy], "the synced copy was replaced or restamped")
        XCTAssertEqual(notes.note(note.id), syncedCopy)
        let aside = notesDirectory.appendingPathComponent("\(note.id.uuidString).unreadable.json")
        XCTAssertEqual(try Data(contentsOf: aside), Data("garbage".utf8), "the unreadable file was not kept")
    }

    func testAnUnreadableEaselIsNotUploaded() throws {
        let clock = TestClock()
        var (store, boosts, notes, easels) = makeStores(clock: clock)
        let easel = easels.createEasel(title: "Board")
        try easels.saveNow()
        try Data("[".utf8).write(to: easelsDirectory.appendingPathComponent("\(easel.id.uuidString).json"))

        (store, boosts, notes, easels) = makeStores(clock: clock)
        LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels).start()

        XCTAssertNil(easels.easel(easel.id))
        XCTAssertTrue(store.state.easels.isEmpty)
    }

    // MARK: replacement from another device

    func testAReplacementWithoutLibraryRecordsLeavesTheLibraryOnDisk() throws {
        let (store, boosts, notes, easels) = makeStores()
        let note = notes.createNote(title: "Only here", bodyData: Data("keep".utf8))
        let easel = easels.createEasel(title: "Only here")
        let boost = boosts.createBoost(name: "Only here", host: "example.com")
        let bridge = LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels)
        bridge.start()
        try notes.saveNow()

        // a 2.6 Mac rebuilt the zone: spaces and profiles, and not one boost, note or easel
        var buckets = CloudSyncEngine.IncomingBuckets()
        let profile = Profile(name: "Rebuilt")
        buckets.profiles = [profile]
        let prepared = CloudSyncEngine.preparedForReplacement(store.state, by: buckets)
        applyAsSync(store) { $0 = prepared }
        bridge.sync()

        XCTAssertEqual(notes.note(note.id)?.bodyData, Data("keep".utf8))
        XCTAssertNotNil(easels.easel(easel.id))
        XCTAssertNotNil(boosts.boost(boost.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: noteFile(note.id).path), "the replacement deleted the note's file")
        XCTAssertEqual(store.state.notes.map(\.id), [note.id], "the note must stay in the document so it goes up again")
        XCTAssertEqual(store.state.easels.map(\.id), [easel.id])
        XCTAssertEqual(store.state.boosts.map(\.id), [boost.id])
    }

    func testAReplacementTakesICloudsCopyOfALibraryItemItHas() {
        let (store, boosts, notes, easels) = makeStores()
        let note = notes.createNote(title: "Here")
        let bridge = LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels)
        bridge.start()

        var buckets = CloudSyncEngine.IncomingBuckets()
        var theirs = note
        theirs.title = "iCloud's"
        buckets.notes = [theirs]
        let prepared = CloudSyncEngine.preparedForReplacement(store.state, by: buckets)
        applyAsSync(store) { state in
            state = prepared
            state.notes = [theirs]
        }
        bridge.sync()

        XCTAssertEqual(notes.note(note.id)?.title, "iCloud's")
    }

    // MARK: a remote delete against an older local edit

    // the iPhone deletes at 09:00, this Mac edits offline at 10:00 and fetches at 11:00: the edit is never destroyed
    func testARemoteDeleteNeverDestroysALocalEditWhateverTheClocks() {
        let nine = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = TestClock(nine.addingTimeInterval(-3600))
        let (store, boosts, notes, easels) = makeStores(clock: clock)
        let deletions = FakeDeletionSource()
        let note = notes.createNote(title: "Shared", bodyData: Data("v1".utf8))
        let bridge = LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels, deletionSource: deletions)
        bridge.start()
        let syncedCopy = notes.note(note.id)

        clock.now = nine.addingTimeInterval(3600)
        notes.setBody(Data("edited offline at ten".utf8), forNote: note.id)
        clock.now = nine.addingTimeInterval(7200)
        deletions.recordDelete(note.id, at: clock.now, of: syncedCopy)
        applyAsSync(store) { $0.notes = [] }
        bridge.sync()

        XCTAssertEqual(notes.note(note.id)?.bodyData, Data("edited offline at ten".utf8), "a remote delete destroyed an edit it never saw")
        XCTAssertEqual(store.state.notes.map(\.id), [note.id], "the kept note must go back into the document to be uploaded again")
    }

    func testARemoteDeleteOfACopyThisDeviceNeverReadKeepsTheLocalDocument() {
        let clock = TestClock()
        let (store, boosts, notes, easels) = makeStores(clock: clock)
        let deletions = FakeDeletionSource()
        let note = notes.createNote(title: "Unknown to iCloud")
        let bridge = LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels, deletionSource: deletions)
        bridge.start()

        deletions.recordDelete(note.id, at: clock.now, of: nil)
        applyAsSync(store) { $0.notes = [] }
        bridge.sync()

        XCTAssertNotNil(notes.note(note.id))
        XCTAssertEqual(store.state.notes.map(\.id), [note.id])
    }

    // MARK: clock skew

    // a device whose clock runs a day fast cannot bring back a note deleted here after its real edit
    func testAFastClockCannotOutrankADeleteMadeHere() {
        let clock = TestClock()
        let (store, boosts, notes, easels) = makeStores(clock: clock)
        let deletions = FakeDeletionSource()
        let note = notes.createNote(title: "Shared")
        let bridge = LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels, deletionSource: deletions)
        bridge.start()

        var fromFastDevice = note
        fromFastDevice.title = "edited on a fast clock"
        fromFastDevice.updatedAt = clock.now.addingTimeInterval(86_400)
        deletions.savedAt[note.id.uuidString] = clock.now.addingTimeInterval(5)
        clock.advance(60)
        notes.deleteNote(note.id)
        applyAsSync(store) { $0.notes = [fromFastDevice] }
        bridge.sync()

        XCTAssertNil(notes.note(note.id), "a stale copy stamped in the future brought back a delete made after it was saved")
        XCTAssertTrue(store.state.notes.isEmpty)
    }

    func testAFastClockCannotOutrankANewerLocalEditAtLaunch() {
        let clock = TestClock()
        let (store, boosts, notes, easels) = makeStores(clock: clock)
        let deletions = FakeDeletionSource()
        let note = notes.createNote(title: "Local", bodyData: Data("old".utf8))
        clock.advance(60)
        notes.setBody(Data("newest, typed here".utf8), forNote: note.id)

        var fromFastDevice = note
        fromFastDevice.bodyData = Data("stale".utf8)
        fromFastDevice.updatedAt = clock.now.addingTimeInterval(86_400)
        deletions.savedAt[note.id.uuidString] = clock.now.addingTimeInterval(-30)
        applyAsSync(store) { $0.notes = [fromFastDevice] }
        LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels, deletionSource: deletions).start()

        XCTAssertEqual(notes.note(note.id)?.bodyData, Data("newest, typed here".utf8))
        XCTAssertEqual(store.state.notes.first?.bodyData, Data("newest, typed here".utf8))
    }

    // MARK: typing into a note sync deleted

    func testTypingIntoANoteSyncDeletedBringsItBack() {
        let clock = TestClock()
        let (store, boosts, notes, easels) = makeStores(clock: clock)
        let deletions = FakeDeletionSource()
        let note = notes.createNote(title: "Open in an editor", bodyData: Data("v1".utf8))
        let bridge = LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels, deletionSource: deletions)
        bridge.start()

        deletions.recordDelete(note.id, at: clock.now, of: notes.note(note.id))
        applyAsSync(store) { $0.notes = [] }
        bridge.sync()
        XCTAssertNil(notes.note(note.id), "the premise: an unedited note goes with the remote delete")

        clock.advance(1)
        XCTAssertTrue(notes.setBody(Data("still typing".utf8), forNote: note.id), "a keystroke into the deleted note was dropped")
        bridge.sync()

        XCTAssertEqual(notes.note(note.id)?.bodyData, Data("still typing".utf8))
        XCTAssertEqual(store.state.notes.map(\.id), [note.id], "the restored note never went back to the document")
    }

    func testAnEditToANoteDeletedHereIsReportedNotSaved() {
        let (_, _, notes, _) = makeStores(clock: TestClock())
        let note = notes.createNote(title: "Gone")
        notes.deleteNote(note.id)
        XCTAssertFalse(notes.setBody(Data("late".utf8), forNote: note.id))
        XCTAssertNil(notes.note(note.id))
    }

    func testTypingIntoAnEaselSyncDeletedBringsItBackWithItsImages() throws {
        let clock = TestClock()
        let (store, boosts, notes, easels) = makeStores(clock: clock)
        let easel = easels.createEasel(title: "Board")
        let fileName = try easels.storeImage(Data([1, 2, 3]), forEasel: easel.id)
        easels.updateEasel(easel.id) { $0.items = [EaselItem(frame: .zero, content: .image(fileName: fileName))] }
        let bridge = LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels)
        bridge.start()

        applyAsSync(store) { $0.easels = [] }
        bridge.sync()
        XCTAssertNil(easels.easel(easel.id))

        XCTAssertTrue(easels.updateEasel(easel.id) { $0.title = "Still drawing" })
        bridge.sync()

        XCTAssertEqual(easels.easel(easel.id)?.title, "Still drawing")
        XCTAssertEqual(easels.loadImageData(fileName: fileName, forEasel: easel.id), Data([1, 2, 3]), "the restored easel lost its images")
        XCTAssertEqual(store.state.easels.map(\.id), [easel.id])
    }

    // panning a canvas whose easel sync deleted is no reason to bring it back everywhere
    func testScrollingASyncDeletedEaselDoesNotBringItBack() throws {
        let clock = TestClock()
        let (store, boosts, notes, easels) = makeStores(clock: clock)
        let easel = easels.createEasel(title: "Board")
        let bridge = LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels)
        bridge.start()
        let model = EaselCanvasModel(easelID: easel.id, store: easels)

        applyAsSync(store) { $0.easels = [] }
        bridge.sync()
        model.viewportOrigin = CGPoint(x: 300, y: 120)
        model.viewportZoom = 2
        model.persistViewport()
        bridge.sync()

        XCTAssertNil(easels.easel(easel.id), "a viewport write brought the deleted easel back")
        XCTAssertTrue(store.state.easels.isEmpty)

        model.addItem(.text("drawn after the delete"), frame: .zero)
        bridge.sync()
        XCTAssertEqual(store.state.easels.map(\.id), [easel.id], "a real edit to the open easel was lost")
    }

    // a relaunch keeps whole seconds; the delete's record of the deleted copy still matches it
    func testADeleteDoesNotBounceAfterARelaunchTruncatesTheClock() throws {
        let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000.618))
        var (store, boosts, notes, easels) = makeStores(clock: clock)
        let note = notes.createNote(title: "Deleted on iPhone")
        let syncedCopy = try XCTUnwrap(notes.note(note.id))
        try notes.saveNow()

        (store, boosts, notes, easels) = makeStores(clock: clock)
        XCTAssertNotEqual(notes.note(note.id)?.createdAt, syncedCopy.createdAt, "the premise: the file keeps whole seconds")
        let deletions = FakeDeletionSource()
        deletions.recordDelete(note.id, at: clock.now, of: syncedCopy)
        LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels, deletionSource: deletions).start()

        XCTAssertNil(notes.note(note.id), "the deleted note came back because its clock lost its fraction")
        XCTAssertTrue(store.state.notes.isEmpty)
    }

    // MARK: cost of a pass

    // a change to the document that touches no boost, note or easel must not load and compare the whole library
    func testAPassAfterAnUnrelatedChangeComparesNothing() throws {
        let clock = TestClock()
        let (store, boosts, notes, easels) = makeStores(clock: clock)
        for index in 0..<200 {
            notes.createNote(title: "Note \(index)", bodyData: Data(repeating: UInt8(index % 251), count: 4_000))
        }
        for index in 0..<50 {
            let easel = easels.createEasel(title: "Easel \(index)")
            easels.updateEasel(easel.id) { board in
                board.items = (0..<40).map { EaselItem(frame: CGRect(x: $0, y: $0, width: 10, height: 10), content: .text("item \($0)")) }
            }
        }
        let bridge = LibraryStateBridge(store: store, boosts: boosts, notes: notes, easels: easels)
        bridge.start()

        let timer = ContinuousClock()
        let full = timer.measure { bridge.sync(force: true) }
        XCTAssertEqual(bridge.lastPassResolvedKinds, 3)

        applyAsSync(store) { $0.activeSpaceID = UUID() }
        let unrelated = timer.measure { bridge.sync() }
        XCTAssertEqual(bridge.lastPassResolvedKinds, 0, "an unrelated document change compared the whole library")

        let first = try XCTUnwrap(store.state.notes.first)
        notes.renameNote(first.id, to: "Renamed")
        let oneNote = timer.measure { bridge.sync() }
        XCTAssertEqual(bridge.lastPassResolvedKinds, 1, "one note's change compared every kind")
        XCTAssertEqual(store.state.notes.first { $0.id == first.id }?.title, "Renamed")

        print("library bridge pass, 200 notes and 50 easels: full \(full), unrelated change \(unrelated), one note renamed \(oneNote)")
    }
}

@MainActor
final class TestClock {
    var now: Date

    init(_ now: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        self.now = now
    }

    func advance(_ seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
    }
}

@MainActor
final class FakeDeletionSource: LibraryDeletionSource {
    var deletions: [String: LibraryDeletion] = [:]
    // when iCloud saved each copy, capping the clock its device claimed
    var savedAt: [String: Date] = [:]

    func recordDelete(_ id: UUID, at date: Date, of deletedCopy: Note?) {
        deletions[id.uuidString] = LibraryDeletion(deletedAt: date, deletedContentHash: deletedCopy.map(CloudSyncEngine.libraryContentHash(of:)))
    }

    func libraryDeletion(forRecordName name: String) -> LibraryDeletion? {
        deletions[name]
    }

    func libraryEditTime(forRecordName name: String, claimed: Date) -> Date {
        savedAt[name].map { min($0, claimed) } ?? claimed
    }
}
