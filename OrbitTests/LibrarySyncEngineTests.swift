import CloudKit
import XCTest

// how iCloud sync treats boosts, notes and easels: the first-run hold, and an easel too large for one record
@MainActor
final class LibrarySyncEngineTests: XCTestCase {

    private var scratch: URL!
    private var engines: [CloudSyncEngine] = []
    // the engine holds its store weakly; a store no test keeps would vanish and every check after it pass vacuously
    private var stores: [LibraryTestSyncableStore] = []

    private var defaultsSuiteName: String!

    override func setUp() {
        super.setUp()
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("LibrarySyncEngine-\(UUID().uuidString)", isDirectory: true)
        defaultsSuiteName = "LibrarySyncEngine-\(UUID().uuidString)"
        SyncPreferences.defaults = UserDefaults(suiteName: defaultsSuiteName)!
    }

    override func tearDown() {
        for engine in engines { engine.flushPendingCacheWrites() }
        engines = []
        stores = []
        SyncPreferences.defaults = OrbitDefaults.standard
        UserDefaults().removePersistentDomain(forName: defaultsSuiteName)
        try? FileManager.default.removeItem(at: scratch)
        scratch = nil
        super.tearDown()
    }

    private func makeEngine(_ store: LibraryTestSyncableStore, _ transport: LibraryTestTransport) -> CloudSyncEngine {
        let engine = CloudSyncEngine(
            store: store, transport: transport, rootDirectory: scratch.appendingPathComponent("Sync", isDirectory: true),
            pushDebounce: .milliseconds(20), cacheWriteDelay: .zero
        )
        engines.append(engine)
        stores.append(store)
        return engine
    }

    private func makeFirstRunState() -> OrbitState {
        let stateStore = StateStore(rootDirectory: scratch.appendingPathComponent("FirstRun-\(UUID().uuidString)", isDirectory: true), maxBackups: 1)
        return BrowserStore(stateStore: stateStore, autoArchiveInterval: nil).state
    }

    func testPartialSuccessKeepsAnotherRecordsUploadFile() throws {
        var state = makeFirstRunState()
        let notes = [Note(title: "First", bodyData: Data([1])), Note(title: "Second", bodyData: Data([2]))]
        state.notes = notes
        let engine = makeEngine(LibraryTestSyncableStore(state: state), LibraryTestTransport())
        engine.reconcile()
        let records = try notes.map { note in
            try XCTUnwrap(engine.buildRecordForSave(recordID: CloudSyncEngine.recordID(SyncRecordType.note, name: note.id.uuidString)))
        }
        defer { for record in records { removeAsset(of: record) } }
        let files = try records.map { try XCTUnwrap(SyncRecordMapping.assetFileURL(in: $0)) }
        engine.notePushSucceeded(savedRecords: [records[0]], deletedRecordIDs: [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: files[0].path))
        XCTAssertEqual(try Data(contentsOf: files[1]), notes[1].bodyData)
        engine.notePushSucceeded(savedRecords: [records[1]], deletedRecordIDs: [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: files[1].path))
    }

    func testARebuiltOrFailedSaveLeavesNoUploadFileBehind() throws {
        var state = OrbitState()
        let note = Note(title: "x", bodyData: Data([1]))
        state.notes = [note]
        let engine = makeEngine(LibraryTestSyncableStore(state: state), LibraryTestTransport())
        engine.reconcile()
        let id = CloudSyncEngine.recordID(SyncRecordType.note, name: note.id.uuidString)
        let first = try XCTUnwrap(engine.buildRecordForSave(recordID: id))
        defer { removeAsset(of: first) }
        let firstFile = try XCTUnwrap(SyncRecordMapping.assetFileURL(in: first))

        let second = try XCTUnwrap(engine.buildRecordForSave(recordID: id))
        defer { removeAsset(of: second) }
        let secondFile = try XCTUnwrap(SyncRecordMapping.assetFileURL(in: second))
        XCTAssertFalse(FileManager.default.fileExists(atPath: firstFile.path), "the replaced file was kept")
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondFile.path))

        engine.handleFailedSave(record: second, error: CKError(.networkFailure))
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondFile.path), "the failed save's file was kept")
    }

    // MARK: first run

    func testLibraryContentLeavesTheFirstRunDefaultUntouched() throws {
        var state = makeFirstRunState()
        let fresh = try XCTUnwrap(CloudSyncEngine.firstRunBootstrap(in: state))
        state.notes = [Note(title: "Local")]
        state.easels = [Easel(title: "Local")]
        state.boosts = [Boost(name: "Local", host: "example.com")]
        XCTAssertEqual(CloudSyncEngine.firstRunBootstrap(in: state), fresh, "local library content made the untouched Home count as the person's own")
    }

    // a Mac whose only space is the untouched Home, with notes of its own, sends the notes and holds the Home back
    func testAnUntouchedHomeStaysBackWhileLocalNotesGoUp() throws {
        var state = makeFirstRunState()
        let fresh = try XCTUnwrap(CloudSyncEngine.firstRunBootstrap(in: state))
        let note = Note(title: "Mine", bodyData: Data("text".utf8))
        let easel = Easel(title: "Board")
        state.notes = [note]
        state.easels = [easel]
        let store = LibraryTestSyncableStore(state: state)
        let transport = LibraryTestTransport()
        let engine = makeEngine(store, transport)

        engine.reconcile()

        let queued = transport.pendingSaveNames
        XCTAssertTrue(queued.contains(note.id.uuidString), "the local note was held back with the default space")
        XCTAssertTrue(queued.contains(easel.id.uuidString))
        XCTAssertFalse(queued.contains(fresh.spaceID.uuidString), "the untouched Home went up and would duplicate on other devices")
        XCTAssertFalse(queued.contains(fresh.profileID.uuidString), "the untouched default profile went up")
        for tab in state.tabs.values {
            XCTAssertFalse(queued.contains(tab.id.uuidString), "the untouched Home's tab went up")
        }
        XCTAssertTrue(store.state.spaces.contains { $0.id == fresh.spaceID }, "holding the Home back must not remove it here")

        store.applySyncEngineUpdate { $0.spaces[0].name = "Mine" }
        engine.reconcile()
        XCTAssertTrue(transport.pendingSaveNames.contains(fresh.spaceID.uuidString), "the Home never went up once it was changed")
        XCTAssertTrue(transport.pendingSaveNames.contains(fresh.profileID.uuidString))
    }

    // MARK: default profiles left by other installs

    // one profile with a space of the person's own, as every other device already holds it
    private func makeOwnLibrary() -> (state: OrbitState, profileID: ProfileID) {
        var state = OrbitState()
        let profile = Profile(name: "default", createdAt: Date(timeIntervalSince1970: 1_000))
        var space = Space(name: "Mine", profileID: profile.id)
        space.createdAt = Date(timeIntervalSince1970: 1_000)
        state.profiles = [profile]
        state.spaces = [space]
        state.activeSpaceID = space.id
        return (state, profile.id)
    }

    private func records(of state: OrbitState) -> [CKRecord] {
        CloudSyncEngine.desiredPushes(from: state).values.compactMap { push in
            switch push.payload {
            case .profile(let model): return SyncRecordMapping.profileRecord(from: model, clientModifiedAt: Date(), existing: nil)
            case .space(let model): return SyncRecordMapping.spaceRecord(from: model, clientModifiedAt: Date(), existing: nil)
            default: return nil
            }
        }
    }

    // a new iphone has the untouched Home and a temporary space on the same default profile when icloud first answers
    func testAFreshInstallWithATemporarySpaceLeavesNoSecondDefaultProfile() async throws {
        let stateStore = StateStore(rootDirectory: scratch.appendingPathComponent("Phone", isDirectory: true), maxBackups: 1)
        let phone = BrowserStore(stateStore: stateStore, autoArchiveInterval: nil)
        let temporaryID = phone.ensureTemporarySpace()
        let fresh = try XCTUnwrap(CloudSyncEngine.firstRunBootstrap(in: phone.state))
        XCTAssertEqual(phone.space(temporaryID)?.profileID, fresh.profileID, "the premise is gone: the temporary space is not on the default")
        let store = LibraryTestSyncableStore(state: phone.state)
        let transport = LibraryTestTransport()
        let engine = makeEngine(store, transport)
        var moves: [[ProfileID]] = []
        engine.onTemporarySpaceMoved = { moves.append([$0, $1]) }
        let own = makeOwnLibrary()

        engine.start()
        engine.reconcile()
        engine.beginFetch()
        engine.absorbIncoming(modifications: records(of: own.state), deletions: [])
        engine.finishFetch(completed: true)
        engine.reconcile()

        XCTAssertEqual(store.state.profiles.map(\.id), [own.profileID], "the install's own default stayed next to the person's")
        XCTAssertFalse(store.state.spaces.contains { $0.id == fresh.spaceID }, "the untouched Home stayed")
        XCTAssertEqual(store.state.spaces.first { $0.id == temporaryID }?.profileID, own.profileID, "the temporary space was left on a profile that is gone")
        XCTAssertEqual(moves, [[fresh.profileID, own.profileID]])
        XCTAssertFalse(transport.pendingSaveNames.contains(fresh.profileID.uuidString), "the install's default went up to icloud")
    }

    func testDefaultProfilesNoSpaceUsesAreRemovedHereAndFromICloud() throws {
        var (state, ownID) = makeOwnLibrary()
        let leftovers = (0..<4).map { Profile(name: "default", createdAt: Date(timeIntervalSince1970: 2_000 + Double($0))) }
        var renamed = Profile(name: "Work")
        renamed.createdAt = Date(timeIntervalSince1970: 3_000)
        var recoloured = Profile(name: "default")
        recoloured.tint = ThemeColor(red: 1, green: 0, blue: 0)
        var ruled = Profile(name: "default")
        ruled.createdAt = Date(timeIntervalSince1970: 3_100)
        state.profiles += leftovers + [renamed, recoloured, ruled]
        var temporary = Space(name: "Temporary", profileID: leftovers[0].id)
        temporary.isTemporary = true
        state.spaces.append(temporary)
        state.routingRules = [RoutingRule(pattern: "example.com", destination: .profile(ruled.id))]

        XCTAssertEqual(CloudSyncEngine.emptyDefaultProfiles(in: state, settling: []), Set(leftovers.map(\.id)))
        XCTAssertEqual(
            CloudSyncEngine.emptyDefaultProfiles(in: state, settling: [leftovers[1].id.uuidString]), Set(leftovers.map(\.id)).subtracting([leftovers[1].id]),
            "a default whose spaces may still be arriving was taken for an empty one"
        )

        let store = LibraryTestSyncableStore(state: state)
        let engine = makeEngine(store, LibraryTestTransport())
        engine.reconcile()
        XCTAssertEqual(Set(store.state.profiles.map(\.id)), [ownID, renamed.id, recoloured.id, ruled.id])
        XCTAssertEqual(store.state.spaces.first(where: \.isTemporary)?.profileID, ownID)
    }

    func testADefaultWithNoSpacesStaysWhileNothingElseHoldsTheSpaces() {
        var state = OrbitState()
        state.profiles = [Profile(name: "default"), Profile(name: "default")]
        XCTAssertTrue(CloudSyncEngine.emptyDefaultProfiles(in: state, settling: []).isEmpty)
    }

    func testAProfileDeletedElsewhereTakesTheTemporarySpaceToTheOneInUse() throws {
        var (state, ownID) = makeOwnLibrary()
        let gone = Profile(name: "Old", createdAt: Date(timeIntervalSince1970: 500))
        state.profiles.append(gone)
        var temporary = Space(name: "Temporary", profileID: gone.id)
        temporary.isTemporary = true
        state.spaces.append(temporary)
        let store = LibraryTestSyncableStore(state: state)
        let engine = makeEngine(store, LibraryTestTransport())
        engine.reconcile()

        engine.absorbIncoming(modifications: [], deletions: [(CloudSyncEngine.recordID(SyncRecordType.profile, name: gone.id.uuidString), SyncRecordType.profile)])

        XCTAssertEqual(store.state.profiles.map(\.id), [ownID])
        XCTAssertEqual(store.state.spaces.first(where: \.isTemporary)?.profileID, ownID)
    }

    func testATemporarySpaceStrandedByAnEarlierBuildIsRepairedAtLaunch() throws {
        var (state, ownID) = makeOwnLibrary()
        let goneID = ProfileID()
        var temporary = Space(name: "Temporary", profileID: goneID)
        temporary.isTemporary = true
        state.spaces.append(temporary)
        let stateStore = StateStore(rootDirectory: scratch.appendingPathComponent("Stranded", isDirectory: true), maxBackups: 1)
        try stateStore.saveNow(state)

        let store = BrowserStore(stateStore: stateStore, autoArchiveInterval: nil)

        XCTAssertEqual(store.temporarySpace?.profileID, ownID)
        XCTAssertEqual(store.strandedTemporaryProfileID, goneID)
    }

    // MARK: an easel too large for one record

    private func hugeDrawingEasel() -> Easel {
        let points = (0..<60_000).map { CGPoint(x: Double($0) * 0.731, y: Double($0 % 977) * 1.37) }
        let item = EaselItem(frame: CGRect(x: 0, y: 0, width: 4_000, height: 4_000), content: .drawing(points: points, color: ThemeColor(red: 0.1, green: 0.2, blue: 0.3), width: 3))
        return Easel(title: "Huge", items: [item], createdAt: Date(timeIntervalSince1970: 10), updatedAt: Date(timeIntervalSince1970: 20))
    }

    // what a 2.6.7 build requires to read an Easel record; one it cannot read, it deletes from iCloud
    private func readAsShippedBuild(_ record: CKRecord) -> [EaselItem]? {
        guard record[secure: "title"] is String, record[secure: "createdAt"] is Date, record[secure: "updatedAt"] is Date,
              record[secure: "viewportOriginX"] is Double, record[secure: "viewportOriginY"] is Double,
              record[secure: "viewportZoom"] is Double,
              let itemsData = record[secure: "itemsData"] as? Data
        else { return nil }
        return try? JSONDecoder.orbitSync.decode([EaselItem].self, from: itemsData)
    }

    private func removeAsset(of record: CKRecord) {
        if let url = SyncRecordMapping.assetFileURL(in: record) { try? FileManager.default.removeItem(at: url) }
    }

    // every easel goes as a file, images included, whatever its size
    func testEveryEaselTravelsAsAFileWithItsImages() throws {
        let small = Easel(title: "Small", items: [EaselItem(frame: .zero, content: .image(fileName: "a.png"))])
        let record = try XCTUnwrap(SyncRecordMapping.easelRecord(from: small, images: ["a.png": Data([7, 8, 9])], existing: nil))
        defer { removeAsset(of: record) }
        XCTAssertNotNil(record["documentAsset"] as? CKAsset, "a small easel was not sent as a file")
        let document = try XCTUnwrap(SyncRecordMapping.easelDocument(from: record))
        XCTAssertEqual(document.easel, small)
        XCTAssertEqual(document.images, ["a.png": Data([7, 8, 9])])
    }

    // what comes back from iCloud hashes as what went up, or every reconcile would send the easel again
    func testAnEaselReadBackHashesAsTheOneSent() throws {
        let easel = Easel(title: "Now", items: [EaselItem(frame: CGRect(x: 1.5, y: 2.25, width: 3, height: 4), content: .text("a"))])
        let record = try XCTUnwrap(SyncRecordMapping.easelRecord(from: easel, existing: nil))
        defer { removeAsset(of: record) }
        XCTAssertEqual(CloudSyncEngine.cacheContentHash(for: record), CloudSyncEngine.libraryContentHash(of: easel))
    }

    func testAHugeEaselHasNoCapAndStaysReadableByShippedBuilds() throws {
        let easel = hugeDrawingEasel()
        let small = EaselItem(frame: .zero, content: .text("note beside it"))
        var board = easel
        board.items.append(small)
        XCTAssertGreaterThan(try JSONEncoder.orbitSync.encode(board.items).count, 1_000_000, "the premise needs items past a record's 1 MB")

        let record = try XCTUnwrap(SyncRecordMapping.easelRecord(from: board, existing: nil))
        defer { removeAsset(of: record) }
        XCTAssertEqual(SyncRecordMapping.easel(from: record), board, "the whole easel did not come back from its file")

        let shipped = try XCTUnwrap(readAsShippedBuild(record), "a 2.6.7 build could not read the record and would delete it")
        XCTAssertEqual(shipped.map(\.id), [small.id], "the inline copy should hold what fits")
        XCTAssertLessThanOrEqual((record[secure: "itemsData"] as? Data)?.count ?? .max, SyncRecordMapping.easelLegacyItemsLimit)
    }

    // a shipped build saves the record over: its items win, and the ones it never had come back from the file
    func testAnEditByAShippedBuildIsTakenWithoutLosingWhatItNeverHad() throws {
        var board = hugeDrawingEasel()
        let note = EaselItem(frame: .zero, content: .text("old"))
        board.items.append(note)
        let record = try XCTUnwrap(SyncRecordMapping.easelRecord(from: board, existing: nil))
        defer { removeAsset(of: record) }

        var edited = note
        edited.content = .text("edited on a 2.6 Mac")
        let added = EaselItem(frame: .zero, content: .text("added on a 2.6 Mac"))
        record[secure: "itemsData"] = try JSONEncoder.orbitSync.encode([edited, added]) as CKRecordValue
        record[secure: "title"] = "Retitled" as CKRecordValue
        record[secure: "updatedAt"] = Date(timeIntervalSince1970: 99) as CKRecordValue

        let read = try XCTUnwrap(SyncRecordMapping.easel(from: record))
        XCTAssertEqual(read.title, "Retitled")
        // the drawing it never had goes back where it stood, ahead of the item that followed it
        XCTAssertEqual(read.items.map(\.id), [board.items[0].id, edited.id, added.id])
        XCTAssertEqual(read.items[1].content, .text("edited on a 2.6 Mac"))
    }

    func testAnEaselWhoseFileDidNotArriveIsUnreadableNotEmpty() throws {
        let record = try XCTUnwrap(SyncRecordMapping.easelRecord(from: Easel(title: "x", items: [EaselItem(frame: .zero, content: .text("a"))]), existing: nil))
        removeAsset(of: record)
        XCTAssertNil(SyncRecordMapping.easel(from: record))
    }

    func testANoteWhoseBodyDidNotArriveIsUnreadableNotBlank() throws {
        let note = Note(title: "Body", bodyData: Data("text".utf8))
        let url = try SyncRecordMapping.writeNoteAssetFile(note.bodyData, noteID: note.id)
        let record = SyncRecordMapping.noteRecord(from: note, assetFileURL: url, existing: nil)
        XCTAssertEqual(SyncRecordMapping.note(from: record), note)
        try FileManager.default.removeItem(at: url)
        XCTAssertNil(SyncRecordMapping.note(from: record), "an unreadable body became an empty note")
        record["bodyAsset"] = nil
        XCTAssertNil(SyncRecordMapping.note(from: record))
    }

    // MARK: records this build cannot read

    func testARecordThisBuildCannotReadIsKeptAndReportedNeverDeleted() throws {
        let store = LibraryTestSyncableStore(state: OrbitState())
        let transport = LibraryTestTransport()
        let engine = makeEngine(store, transport)
        let record = try XCTUnwrap(SyncRecordMapping.easelRecord(from: Easel(title: "x", items: [EaselItem(frame: .zero, content: .text("a"))]), existing: nil))
        removeAsset(of: record)
        let future = CKRecord(recordType: "FutureType", recordID: CloudSyncEngine.recordID("FutureType", name: UUID().uuidString))

        engine.absorbIncoming(modifications: [record, future], deletions: [])
        engine.reconcile()

        XCTAssertFalse(transport.pendingDeleteNames.contains(record.recordID.recordName), "an unreadable easel was deleted from iCloud")
        XCTAssertFalse(transport.pendingDeleteNames.contains(future.recordID.recordName), "a record of a newer type was deleted from iCloud")
        XCTAssertEqual(engine.lastProblem?.kind, .unreadableRemoteData(count: 1))
    }

    // MARK: remote deletes

    func testARemoteDeleteRemembersWhatTheDeletedCopyHeld() throws {
        let store = LibraryTestSyncableStore(state: OrbitState())
        let transport = LibraryTestTransport()
        let engine = makeEngine(store, transport)
        let note = Note(title: "Shared", bodyData: Data("v1".utf8), createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 2))
        let url = try SyncRecordMapping.writeNoteAssetFile(note.bodyData, noteID: note.id)
        defer { try? FileManager.default.removeItem(at: url) }
        let record = SyncRecordMapping.noteRecord(from: note, assetFileURL: url, existing: nil)

        engine.absorbIncoming(modifications: [record], deletions: [])
        XCTAssertEqual(store.state.notes, [note])
        engine.absorbIncoming(modifications: [], deletions: [(record.recordID, SyncRecordType.note)])

        let deletion = try XCTUnwrap(engine.libraryDeletion(forRecordName: note.id.uuidString))
        XCTAssertEqual(deletion.deletedContentHash, CloudSyncEngine.libraryContentHash(of: note))
        XCTAssertTrue(store.state.notes.isEmpty)
    }

    func testATombstoneLogFromAnOlderBuildStillLoads() throws {
        let old = #"{"deletedAt":{"ABC":0}}"#
        let log = try JSONDecoder().decode(SyncTombstoneLog.self, from: Data(old.utf8))
        XCTAssertTrue(log.contains("ABC"))
        XCTAssertTrue(log.deletedContentHash.isEmpty)
    }

    // a single record refused for size is that record's problem: it leaves the queue and stays out until it changes
    func testARecordRefusedAsTooLargeIsNotRetriedInEveryBatch() throws {
        var state = OrbitState()
        let easel = Easel(title: "Board", items: [EaselItem(frame: .zero, content: .text("a"))])
        let other = Note(title: "Other")
        state.easels = [easel]
        state.notes = [other]
        let store = LibraryTestSyncableStore(state: state)
        let transport = LibraryTestTransport()
        let engine = makeEngine(store, transport)
        engine.reconcile()
        XCTAssertTrue(transport.pendingSaveNames.contains(easel.id.uuidString))

        let record = try XCTUnwrap(engine.buildRecordForSave(recordID: CloudSyncEngine.recordID(SyncRecordType.easel, name: easel.id.uuidString)))
        defer { removeAsset(of: record) }
        inflate(record)
        engine.handleFailedSave(record: record, error: CKError(.limitExceeded))

        XCTAssertFalse(transport.pendingSaveNames.contains(easel.id.uuidString), "the refused record stayed queued for every batch")
        XCTAssertTrue(transport.pendingSaveNames.contains(other.id.uuidString), "the rest of the queue was dropped with it")
        XCTAssertEqual(engine.lastProblem?.kind, .recordTooLarge(recordType: SyncRecordType.easel))
        XCTAssertTrue(engine.lastProblem?.isPermanent == true)

        engine.reconcile()
        XCTAssertFalse(transport.pendingSaveNames.contains(easel.id.uuidString), "the same refused content was queued again")

        store.applySyncEngineUpdate { $0.easels[0].title = "Smaller" }
        engine.reconcile()
        XCTAssertTrue(transport.pendingSaveNames.contains(easel.id.uuidString), "a changed easel never went up again")
    }

    // MARK: refused saves

    private func refusedEaselEngine() throws -> (CloudSyncEngine, LibraryTestSyncableStore, LibraryTestTransport, Easel) {
        var state = OrbitState()
        let easel = Easel(title: "Board", items: [EaselItem(frame: .zero, content: .text("a"))])
        state.easels = [easel]
        let store = LibraryTestSyncableStore(state: state)
        let transport = LibraryTestTransport()
        let engine = makeEngine(store, transport)
        engine.start()
        engine.reconcile()
        let record = try XCTUnwrap(engine.buildRecordForSave(recordID: CloudSyncEngine.recordID(SyncRecordType.easel, name: easel.id.uuidString)))
        removeAsset(of: record)
        engine.handleFailedSave(record: record, error: CKError(.invalidArguments, userInfo: [
            NSLocalizedDescriptionKey: "Cannot create or modify field 'documentAsset' in record 'Easel' in production schema",
        ]))
        XCTAssertFalse(transport.pendingSaveNames.contains(easel.id.uuidString), "the premise: the refused save left the queue")
        return (engine, store, transport, easel)
    }

    // the schema was deployed after the refusal: Try Again sends it
    func testTryAgainSendsARefusedSaveAgain() async throws {
        let (engine, _, transport, easel) = try refusedEaselEngine()
        await engine.refreshNow()
        XCTAssertTrue(transport.pendingSaveNames.contains(easel.id.uuidString), "Try Again left the refused save out")
        XCTAssertTrue(engine._test_refusedSaveNames.isEmpty)
    }

    func testAnAccountChangeForgetsRefusals() async throws {
        let (engine, _, _, easel) = try refusedEaselEngine()
        await engine.refreshAccountStatus()
        XCTAssertFalse(engine._test_refusedSaveNames.contains(easel.id.uuidString))
    }

    // another device saving the new fields proves production has them
    func testAnEaselArrivingWithItsFileLiftsASchemaRefusal() throws {
        let (engine, _, _, easel) = try refusedEaselEngine()
        let other = Easel(title: "From iPhone", items: [EaselItem(frame: .zero, content: .text("b"))])
        let arriving = try XCTUnwrap(SyncRecordMapping.easelRecord(from: other, existing: nil))
        defer { removeAsset(of: arriving) }
        engine.absorbIncoming(modifications: [arriving], deletions: [])
        XCTAssertFalse(engine._test_refusedSaveNames.contains(easel.id.uuidString))
    }

    func testARefusedSaveKeepsTheProblemShowingAfterTheRestIsSent() throws {
        let (engine, _, _, _) = try refusedEaselEngine()
        engine.notePushSucceeded(savedRecords: [], deletedRecordIDs: [])
        XCTAssertEqual(engine.lastProblem?.kind, .schemaNotDeployed(recordType: SyncRecordType.easel), "the status read as synced while the easel stayed local")
        if case .idle = engine.status { XCTFail("the status read as synced while a refused save waits") }
    }

    // a code folded into unknown, a closed tab's save say, goes again with the next reconcile
    func testAnUnknownFailureIsNotARefusal() throws {
        var state = OrbitState()
        let note = Note(title: "x")
        state.notes = [note]
        let store = LibraryTestSyncableStore(state: state)
        let transport = LibraryTestTransport()
        let engine = makeEngine(store, transport)
        engine.reconcile()
        let record = try XCTUnwrap(engine.buildRecordForSave(recordID: CloudSyncEngine.recordID(SyncRecordType.note, name: note.id.uuidString)))
        removeAsset(of: record)
        let error = CKError(.internalError)
        XCTAssertEqual(SyncProblem.classify(error).kind, .unknown(codeName: "internalError"), "the premise: the code is folded into unknown")

        engine.handleFailedSave(record: record, error: error)
        XCTAssertTrue(engine._test_refusedSaveNames.isEmpty, "an unknown failure was set aside for the whole launch")
        engine.reconcile()
        XCTAssertTrue(transport.pendingSaveNames.contains(note.id.uuidString), "the failed save never went again")
    }

    // MARK: a pre-2.7 replacement

    func testAnInlineOnlyCopyKeepsItemsItCouldNeverCarryInTheirPlace() throws {
        let big = hugeDrawingEasel().items[0]
        let first = EaselItem(frame: .zero, content: .text("first"))
        let last = EaselItem(frame: .zero, content: .text("last"))
        let local = Easel(title: "Board", items: [first, big, last], createdAt: Date(timeIntervalSince1970: 10), updatedAt: Date(timeIntervalSince1970: 20))
        var state = OrbitState()
        state.easels = [local]
        let store = LibraryTestSyncableStore(state: state)
        let engine = makeEngine(store, LibraryTestTransport())

        // what a 2.6.7 "Replace iCloud with This Mac" uploads: inline fields only, the big drawing missing
        var editedFirst = first
        editedFirst.content = .text("first, edited on 2.6")
        let record = try XCTUnwrap(SyncRecordMapping.easelRecord(from: local, existing: nil))
        removeAsset(of: record)
        record["documentAsset"] = nil
        record[secure: "documentClock"] = nil
        record[secure: "itemsData"] = try JSONEncoder.orbitSync.encode([editedFirst, last]) as CKRecordValue
        record[secure: "updatedAt"] = Date(timeIntervalSince1970: 30) as CKRecordValue
        XCTAssertTrue(SyncRecordMapping.isInlineOnlyEasel(record))

        engine.absorbIncoming(modifications: [record], deletions: [])

        let arrived = try XCTUnwrap(store.state.easels.first)
        XCTAssertEqual(arrived.items.map(\.id), [first.id, big.id, last.id], "the drawing the older build never carried was dropped or moved")
        XCTAssertEqual(arrived.items.first?.content, .text("first, edited on 2.6"))
    }

    func testOmittedItemsReturnAfterTheItemTheyFollowed() {
        let a = EaselItem(frame: .zero, content: .text("a"))
        let big = EaselItem(frame: .zero, content: .text("big"))
        let b = EaselItem(frame: .zero, content: .text("b"))
        let new = EaselItem(frame: .zero, content: .text("new"))
        XCTAssertEqual(SyncRecordMapping.mergedLegacyItems(inline: [a, b, new], full: [a, big, b], omitted: [big.id]).map(\.id), [a.id, big.id, b.id, new.id])
        // the item it followed was deleted by the older build: it follows the one before that
        XCTAssertEqual(SyncRecordMapping.mergedLegacyItems(inline: [b], full: [a, big, b], omitted: [big.id]).map(\.id), [big.id, b.id])
    }

    // MARK: precision-stable hashes

    func testAHashSurvivesTheWholeSecondsTheFilesKeep() {
        let fractional = Date(timeIntervalSince1970: 1_800_000_000.734)
        let truncated = Date(timeIntervalSince1970: 1_800_000_000)
        let note = Note(title: "x", createdAt: fractional, updatedAt: fractional)
        var reread = note
        reread.createdAt = truncated
        reread.updatedAt = truncated
        XCTAssertEqual(CloudSyncEngine.libraryContentHash(of: note), CloudSyncEngine.libraryContentHash(of: reread))
    }

    private nonisolated struct OlderCachedRecord: Codable {
        var recordType: String
        var systemFieldsData: Data
        var contentHash: String
        var clientModifiedAt: Date
        var groupingKey: String?
    }

    // a record cache hashed the old way by 2.6 for the same content sends nothing on the first 2.7 launch
    func testACacheHashedByAnOlderBuildSendsNothingOnUpgrade() throws {
        let created = Date(timeIntervalSince1970: 1_700_000_000.5)
        let note = Note(title: "Synced long ago", createdAt: created, updatedAt: created)
        var state = OrbitState()
        state.notes = [note]
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        CKRecord(recordType: SyncRecordType.note, recordID: CloudSyncEngine.recordID(SyncRecordType.note, name: note.id.uuidString)).encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        let old = OlderCachedRecord(
            recordType: SyncRecordType.note, systemFieldsData: archiver.encodedData,
            contentHash: StableHash.hex(CloudSyncEngine.legacyHashInput(for: .note(note))), clientModifiedAt: created, groupingKey: nil
        )
        let root = scratch.appendingPathComponent("Sync", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder.orbitSync.encode([note.id.uuidString: old]).write(to: root.appendingPathComponent("record-cache.json"))
        XCTAssertNotEqual(old.contentHash, CloudSyncEngine.libraryContentHash(of: note), "the premise: the two hashes differ")

        let transport = LibraryTestTransport()
        let engine = makeEngine(LibraryTestSyncableStore(state: state), transport)
        engine.reconcile()

        XCTAssertTrue(transport.pendingSaveNames.isEmpty, "an unchanged record was uploaded again because its hash changed form")
    }

    // MARK: bounded inline part

    func testAnEaselOfAnySizeKeepsItsRecordFieldsUnderTheLimit() throws {
        let big = (0..<8).map { _ in hugeDrawingEasel().items[0] }
        let many = (0..<20_000).map { EaselItem(frame: CGRect(x: $0, y: 0, width: 1, height: 1), content: .text("item \($0)")) }
        let easel = Easel(title: "Enormous", items: big + many)
        let record = try XCTUnwrap(SyncRecordMapping.easelRecord(from: easel, existing: nil))
        defer { removeAsset(of: record) }

        XCTAssertNil(record[secure: "legacyOmittedIDs"], "the omitted list rides in the record and grows with the easel")
        let inline = try XCTUnwrap(record[secure: "itemsData"] as? Data)
        XCTAssertLessThanOrEqual(inline.count, SyncRecordMapping.easelLegacyItemsLimit)
        let document = try XCTUnwrap(SyncRecordMapping.easelDocument(from: record))
        XCTAssertEqual(document.easel.items.count, easel.items.count)
        XCTAssertEqual(document.legacyOmittedIDs.count, easel.items.count - (readAsShippedBuild(record)?.count ?? 0))
    }

    // MARK: unreadable incoming copies

    func testAnUnreadableIncomingCopyIsNotOverwrittenByTheOlderLocalOne() throws {
        let note = Note(title: "Local", bodyData: Data("old".utf8), createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 2))
        var state = OrbitState()
        state.notes = [note]
        let store = LibraryTestSyncableStore(state: state)
        let transport = LibraryTestTransport()
        let engine = makeEngine(store, transport)

        var newer = note
        newer.bodyData = Data("newer on iPhone".utf8)
        newer.updatedAt = Date(timeIntervalSince1970: 100)
        let url = try SyncRecordMapping.writeNoteAssetFile(newer.bodyData, noteID: note.id)
        let record = SyncRecordMapping.noteRecord(from: newer, assetFileURL: url, existing: nil)
        try FileManager.default.removeItem(at: url)

        engine.absorbIncoming(modifications: [record], deletions: [])
        engine.reconcile()
        XCTAssertFalse(transport.pendingSaveNames.contains(note.id.uuidString), "the older local copy was sent over iCloud's unreadable newer one")
        XCTAssertNil(engine.buildRecordForSave(recordID: record.recordID), "a queued save from an earlier launch was rebuilt over it")

        store.applySyncEngineUpdate { $0.notes[0].bodyData = Data("edited here".utf8) }
        engine.reconcile()
        XCTAssertTrue(transport.pendingSaveNames.contains(note.id.uuidString), "an edit made here never went up")
    }

    // a record whose own fields pass CloudKit's limit, as one that is genuinely too large comes back
    private func inflate(_ record: CKRecord) {
        record[secure: "title"] = String(repeating: "x", count: SyncRecordMapping.recordFieldLimit + 1) as CKRecordValue
    }

    // a batch too large as a whole reports limitExceeded against its ordinary records too; they are not set aside
    func testAnOrdinaryRecordInATooLargeBatchIsNotSetAside() throws {
        var state = OrbitState()
        let note = Note(title: "Ordinary")
        state.notes = [note]
        let store = LibraryTestSyncableStore(state: state)
        let transport = LibraryTestTransport()
        let engine = makeEngine(store, transport)
        engine.reconcile()
        let record = try XCTUnwrap(engine.buildRecordForSave(recordID: CloudSyncEngine.recordID(SyncRecordType.note, name: note.id.uuidString)))
        removeAsset(of: record)
        XCTAssertLessThan(SyncRecordMapping.estimatedFieldBytes(of: record), SyncRecordMapping.recordFieldLimit)

        engine.handleFailedSave(record: record, error: CKError(.limitExceeded))

        XCTAssertTrue(engine._test_refusedSaveNames.isEmpty, "an ordinary record was set aside as too large")
        XCTAssertEqual(engine.lastProblem?.kind, .batchTooLarge)
        engine.reconcile()
        XCTAssertTrue(transport.pendingSaveNames.contains(note.id.uuidString))
    }

    // MARK: refusals that outlive their record

    func testARefusalEndsWhenItsRecordLeavesTheDocument() throws {
        var state = OrbitState()
        let easel = Easel(title: "Huge", items: [EaselItem(frame: .zero, content: .text("a"))])
        state.easels = [easel]
        let store = LibraryTestSyncableStore(state: state)
        let transport = LibraryTestTransport()
        let engine = makeEngine(store, transport)
        engine.reconcile()
        let record = try XCTUnwrap(engine.buildRecordForSave(recordID: CloudSyncEngine.recordID(SyncRecordType.easel, name: easel.id.uuidString)))
        removeAsset(of: record)
        inflate(record)
        engine.handleFailedSave(record: record, error: CKError(.limitExceeded))
        XCTAssertFalse(engine._test_refusedSaveNames.isEmpty, "the premise: the save was refused")

        store.applySyncEngineUpdate { $0.easels = [] }
        engine.reconcile()
        XCTAssertTrue(engine._test_refusedSaveNames.isEmpty, "a refusal outlived the easel it was for")
        engine.notePushSucceeded(savedRecords: [], deletedRecordIDs: [])
        if case .idle = engine.status {} else { XCTFail("a deleted easel's refusal kept the error showing: \(engine.status)") }
    }

    func testARefusalEndsWhenItsRecordIsDeletedElsewhere() throws {
        var state = OrbitState()
        let easel = Easel(title: "Huge", items: [EaselItem(frame: .zero, content: .text("a"))])
        state.easels = [easel]
        let store = LibraryTestSyncableStore(state: state)
        let engine = makeEngine(store, LibraryTestTransport())
        engine.reconcile()
        let id = CloudSyncEngine.recordID(SyncRecordType.easel, name: easel.id.uuidString)
        let record = try XCTUnwrap(engine.buildRecordForSave(recordID: id))
        removeAsset(of: record)
        inflate(record)
        engine.handleFailedSave(record: record, error: CKError(.limitExceeded))

        engine.absorbIncoming(modifications: [], deletions: [(id, SyncRecordType.easel)])
        XCTAssertTrue(engine._test_refusedSaveNames.isEmpty)
    }

    // MARK: deleting what arrived unreadable

    // the document held the note when iCloud's unreadable copy came; deleting it here still deletes it everywhere
    func testDeletingARecordThatArrivedUnreadableStillDeletesIt() throws {
        let note = Note(title: "Here", createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 2))
        var state = OrbitState()
        state.notes = [note]
        let store = LibraryTestSyncableStore(state: state)
        let transport = LibraryTestTransport()
        let engine = makeEngine(store, transport)
        let url = try SyncRecordMapping.writeNoteAssetFile(Data("x".utf8), noteID: note.id)
        let record = SyncRecordMapping.noteRecord(from: note, assetFileURL: url, existing: nil)
        try FileManager.default.removeItem(at: url)
        engine.absorbIncoming(modifications: [record], deletions: [])

        store.applySyncEngineUpdate { $0.notes = [] }
        engine.reconcile()

        XCTAssertTrue(transport.pendingDeleteNames.contains(note.id.uuidString), "the person's delete never went to iCloud")
        XCTAssertTrue(engine._test_isTombstoned(note.id.uuidString), "no tombstone: a readable copy from elsewhere would bring it back")
    }

    // MARK: upgrading from 2.6.7

    private func writeOlderBuildCache(_ entries: [String: (type: String, payload: CloudSyncEngine.PendingPayload, clock: Date)]) throws {
        var cache: [String: OlderCachedRecord] = [:]
        for (name, entry) in entries {
            let archiver = NSKeyedArchiver(requiringSecureCoding: true)
            CKRecord(recordType: entry.type, recordID: CloudSyncEngine.recordID(entry.type, name: name)).encodeSystemFields(with: archiver)
            archiver.finishEncoding()
            cache[name] = OlderCachedRecord(
                recordType: entry.type, systemFieldsData: archiver.encodedData,
                contentHash: StableHash.hex(CloudSyncEngine.legacyHashInput(for: entry.payload)), clientModifiedAt: entry.clock, groupingKey: nil
            )
        }
        let root = scratch.appendingPathComponent("Sync", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder.orbitSync.encode(cache).write(to: root.appendingPathComponent("record-cache.json"))
    }

    // 2.6.7 synced the tab with sub-second dates; the document 2.7 reloads keeps whole seconds. the dates are in the
    // past, so a copy stamped now would beat the close and the test fails against that
    private func upgradedTabFixture() throws -> (state: OrbitState, tab: Tab, syncedAt: Date) {
        let profile = Profile(name: "Personal", createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        var space = Space(name: "Work", profileID: profile.id, order: 0, createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        let fractional = Date(timeIntervalSince1970: 1_700_000_000.437)
        let synced = Tab(spaceID: space.id, url: URL(string: "https://example.com/open")!, title: "Open", lastAccessedAt: fractional, createdAt: fractional)
        space.today = [synced.id]
        var reloaded = synced
        reloaded.lastAccessedAt = Date(timeIntervalSince1970: 1_700_000_000)
        reloaded.createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        var state = OrbitState()
        state.profiles = [profile]
        state.spaces = [space]
        state.tabs[reloaded.id] = reloaded
        let syncedAt = Date(timeIntervalSince1970: 1_700_000_100)
        try writeOlderBuildCache([synced.id.uuidString: (SyncRecordType.tab, .tab(synced), syncedAt)])
        return (state, reloaded, syncedAt)
    }

    private func archivedElsewhere(_ tab: Tab, at date: Date) -> CKRecord {
        var closed = tab
        closed.section = .archived
        closed.archivedAt = date
        return SyncRecordMapping.tabRecord(from: closed, clientModifiedAt: date, existing: nil)
    }

    func testATabArchivedElsewhereWhileThisMacWasOn267StaysClosedAfterTheFirst27Launch() throws {
        let (state, tab, syncedAt) = try upgradedTabFixture()
        let store = LibraryTestSyncableStore(state: state)
        let engine = makeEngine(store, LibraryTestTransport())

        engine.reconcile()
        if let clock = engine._test_pendingClock(tab.id.uuidString) {
            XCTAssertEqual(clock, syncedAt, "a copy that differs only in date precision was stamped as a new edit")
        }
        let closedAt = syncedAt.addingTimeInterval(3_600)
        engine.absorbIncoming(modifications: [archivedElsewhere(tab, at: closedAt)], deletions: [])

        XCTAssertEqual(store.state.tabs[tab.id]?.section, .archived, "the tab closed on another device reopened on this Mac")
    }

    func testATabArchivedElsewhereStaysClosedWhenItArrivesInTheFirstFetch() throws {
        let (state, tab, syncedAt) = try upgradedTabFixture()
        let store = LibraryTestSyncableStore(state: state)
        let engine = makeEngine(store, LibraryTestTransport())

        engine.beginFetch()
        engine.absorbIncoming(modifications: [archivedElsewhere(tab, at: syncedAt.addingTimeInterval(3_600))], deletions: [])
        engine.finishFetch(completed: true)

        XCTAssertEqual(store.state.tabs[tab.id]?.section, .archived, "the fetch took the precision difference for an edit and threw the close away")
    }

    // a real edit made on 2.7 to such a record is still an edit
    func testAnEditOnTheFirst27LaunchStillCountsAsAnEdit() throws {
        let (state, tab, syncedAt) = try upgradedTabFixture()
        let store = LibraryTestSyncableStore(state: state)
        let engine = makeEngine(store, LibraryTestTransport())
        engine.reconcile()
        store.applySyncEngineUpdate { $0.tabs[tab.id]?.title = "Renamed on 2.7" }
        engine.reconcile()
        let clock = try XCTUnwrap(engine._test_pendingClock(tab.id.uuidString))
        XCTAssertGreaterThan(clock, syncedAt, "a real edit kept the old clock and would lose to older remote changes")
    }

    func testABatchRefusedAsAWholeIsStillABatchProblem() {
        XCTAssertEqual(SyncProblem.classify(CKError(.limitExceeded)).kind, .batchTooLarge)
    }

    // an edit queued after the refused send is not the content that was refused, and goes up
    func testAnEditQueuedAfterARefusedSendIsNotRefusedWithIt() throws {
        var state = OrbitState()
        let easel = Easel(title: "Huge", items: [EaselItem(frame: .zero, content: .text("a"))])
        state.easels = [easel]
        let store = LibraryTestSyncableStore(state: state)
        let transport = LibraryTestTransport()
        let engine = makeEngine(store, transport)
        engine.reconcile()
        let id = CloudSyncEngine.recordID(SyncRecordType.easel, name: easel.id.uuidString)
        let record = try XCTUnwrap(engine.buildRecordForSave(recordID: id))
        defer { removeAsset(of: record) }

        store.applySyncEngineUpdate { $0.easels[0].items = [] }
        engine.reconcile()
        inflate(record)
        engine.handleFailedSave(record: record, error: CKError(.limitExceeded))

        XCTAssertTrue(transport.pendingSaveNames.contains(easel.id.uuidString), "the trimmed easel was taken for the refused one")
        engine.reconcile()
        XCTAssertTrue(transport.pendingSaveNames.contains(easel.id.uuidString))
    }

    // production without the new fields refuses every easel save; that is reported once, not retried every reconcile
    func testASaveRefusedForAMissingSchemaFieldIsRememberedNotLooped() throws {
        var state = OrbitState()
        let easel = Easel(title: "Board", items: [EaselItem(frame: .zero, content: .text("a"))])
        state.easels = [easel]
        let store = LibraryTestSyncableStore(state: state)
        let transport = LibraryTestTransport()
        let engine = makeEngine(store, transport)
        engine.reconcile()
        let id = CloudSyncEngine.recordID(SyncRecordType.easel, name: easel.id.uuidString)
        let record = try XCTUnwrap(engine.buildRecordForSave(recordID: id))
        defer { removeAsset(of: record) }
        let error = CKError(.invalidArguments, userInfo: [
            NSLocalizedDescriptionKey: "Cannot create or modify field 'documentAsset' in record 'Easel' in production schema",
        ])

        engine.handleFailedSave(record: record, error: error)

        XCTAssertEqual(engine.lastProblem?.kind, .schemaNotDeployed(recordType: SyncRecordType.easel))
        XCTAssertFalse(transport.pendingSaveNames.contains(easel.id.uuidString))
        engine.reconcile()
        engine.reconcile()
        XCTAssertFalse(transport.pendingSaveNames.contains(easel.id.uuidString), "the refused easel was queued again on reconcile")
        XCTAssertTrue(engine._test_refusedSaveNames.contains(easel.id.uuidString))
    }
}

@MainActor
final class LibraryTestSyncableStore: SyncableStore {
    var state: OrbitState

    init(state: OrbitState) {
        self.state = state
    }

    var syncSnapshot: OrbitState { state }

    func applySyncEngineUpdate(_ mutate: (inout OrbitState) -> Void) {
        var next = state
        mutate(&next)
        state = next
    }
}

// records what the engine queues; nothing is ever sent
@MainActor
final class LibraryTestTransport: SyncTransport {
    private(set) var isActivated = false
    private var pendingZone: [CKSyncEngine.PendingRecordZoneChange] = []
    private var pendingDatabase: [CKSyncEngine.PendingDatabaseChange] = []

    var pendingDeleteNames: Set<String> {
        Set(pendingZone.compactMap { change in
            if case .deleteRecord(let id) = change { return id.recordName }
            return nil
        })
    }

    var pendingSaveNames: Set<String> {
        Set(pendingZone.compactMap { change in
            if case .saveRecord(let id) = change { return id.recordName }
            return nil
        })
    }

    func activate(delegate: any CKSyncEngineDelegate, stateSerialization: CKSyncEngine.State.Serialization?) throws {
        isActivated = true
    }

    func accountStatus() async throws -> CKAccountStatus { .available }

    var pendingRecordZoneChanges: [CKSyncEngine.PendingRecordZoneChange] { pendingZone }
    var pendingDatabaseChanges: [CKSyncEngine.PendingDatabaseChange] { pendingDatabase }

    func add(pendingRecordZoneChanges changes: [CKSyncEngine.PendingRecordZoneChange]) {
        for change in changes {
            let key = Self.key(of: change)
            if !pendingZone.contains(where: { Self.key(of: $0) == key }) { pendingZone.append(change) }
        }
    }

    func remove(pendingRecordZoneChanges changes: [CKSyncEngine.PendingRecordZoneChange]) {
        let removed = Set(changes.map(Self.key(of:)))
        pendingZone.removeAll { removed.contains(Self.key(of: $0)) }
    }

    func add(pendingDatabaseChanges changes: [CKSyncEngine.PendingDatabaseChange]) {
        pendingDatabase.append(contentsOf: changes)
    }

    func remove(pendingDatabaseChanges changes: [CKSyncEngine.PendingDatabaseChange]) {
        let removed = Set(changes.map(Self.key(of:)))
        pendingDatabase.removeAll { removed.contains(Self.key(of: $0)) }
    }

    private static func key(of change: CKSyncEngine.PendingRecordZoneChange) -> String {
        switch change {
        case .saveRecord(let id): return "save:\(id.recordName)"
        case .deleteRecord(let id): return "delete:\(id.recordName)"
        @unknown default: return ""
        }
    }

    private static func key(of change: CKSyncEngine.PendingDatabaseChange) -> String {
        switch change {
        case .saveZone(let zone): return "save:\(zone.zoneID.zoneName)"
        case .deleteZone(let id): return "delete:\(id.zoneName)"
        @unknown default: return ""
        }
    }

    func deactivate() {
        isActivated = false
    }

    func isCurrent(_ engine: CKSyncEngine) -> Bool { isActivated }

    func fetchChanges() async throws {}
    func sendChanges() async throws {}
}
