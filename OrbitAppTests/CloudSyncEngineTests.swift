//  SyncRecordMapping once ignored Profile.isPersistent, so an Incognito Profile
//  could be pushed to iCloud. No real CloudKit; drives CloudSyncEngine against RecordingSyncTransport.

import CloudKit
import XCTest

@testable import Orbit

@MainActor
final class CloudSyncEngineTests: XCTestCase {

    private var scratch: URL!
    private var defaultsSuiteName: String!
    private var scratchDefaults: UserDefaults!

    override func setUp() {
        super.setUp()
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrbitAppTests-CloudSync-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        defaultsSuiteName = "OrbitAppTests-Sync-\(UUID().uuidString)"
        scratchDefaults = UserDefaults(suiteName: defaultsSuiteName)
        SyncPreferences.defaults = scratchDefaults
    }

    override func tearDown() {
        SyncPreferences.defaults = OrbitDefaults.standard
        scratchDefaults.removePersistentDomain(forName: defaultsSuiteName)
        scratchDefaults = nil
        defaultsSuiteName = nil
        scratch = nil
        super.tearDown()
    }

    // MARK: - Fixtures

    private struct Fixture {
        var state: OrbitState
        var realProfile: Profile
        var realSpace: Space
        var realTab: Tab
        var incognitoProfile: Profile
        var incognitoSpace: Space
        var incognitoTab: Tab
    }

    private func makeFixture(includeIncognito: Bool = true, includePersistentProfile: Bool = true) -> Fixture {
        let realProfile = Profile(name: "Personal", createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        var realSpace = Space(name: "Work", profileID: realProfile.id, createdAt: Date(timeIntervalSince1970: 1_700_000_100))
        let realTab = Tab(
            spaceID: realSpace.id, section: .pinned,
            url: URL(string: "https://swift.org")!, title: "Swift.org",
            lastAccessedAt: Date(timeIntervalSince1970: 1_700_000_200),
            createdAt: Date(timeIntervalSince1970: 1_700_000_150)
        )
        realSpace.pinned = [.tab(realTab.id)]

        let incognitoProfile = Profile(
            name: "Incognito", isPersistent: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_300)
        )
        var incognitoSpace = Space(
            name: "Incognito", icon: "eyeglasses", iconIsEmoji: false,
            profileID: incognitoProfile.id, createdAt: Date(timeIntervalSince1970: 1_700_000_310),
            isEphemeral: true
        )
        let incognitoTab = Tab(
            spaceID: incognitoSpace.id, section: .today,
            url: URL(string: "https://example.com/very-private-page")!, title: "Private",
            lastAccessedAt: Date(timeIntervalSince1970: 1_700_000_400),
            createdAt: Date(timeIntervalSince1970: 1_700_000_350)
        )
        incognitoSpace.today = [incognitoTab.id]

        var state = OrbitState()
        state.profiles = includePersistentProfile ? [realProfile] : []
        state.spaces = includePersistentProfile ? [realSpace] : []
        state.tabs = includePersistentProfile ? [realTab.id: realTab] : [:]
        if includeIncognito {
            state.profiles.append(incognitoProfile)
            state.spaces.append(incognitoSpace)
            state.tabs[incognitoTab.id] = incognitoTab
        }

        return Fixture(
            state: state, realProfile: realProfile, realSpace: realSpace, realTab: realTab,
            incognitoProfile: incognitoProfile, incognitoSpace: incognitoSpace, incognitoTab: incognitoTab
        )
    }

    private func makeEngine(
        store: any SyncableStore,
        transport: RecordingSyncTransport
    ) -> CloudSyncEngine {
        CloudSyncEngine(
            store: store,
            transport: transport,
            rootDirectory: scratch,
            pushDebounce: .milliseconds(20)
        )
    }

    // MARK: - THE PRIVACY GUARANTEE

    func testSyncedContentIsWrittenOnlyToEncryptedFields() {
        let profile = Profile(name: "Work", createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        let record = SyncRecordMapping.profileRecord(from: profile, clientModifiedAt: Date(), existing: nil)

        let plaintextKeys = record.allKeys().filter { !CKRecord.isEncryptedFieldKey($0) }
        XCTAssertEqual(plaintextKeys, [], "Content left in plaintext: \(plaintextKeys)")
        XCTAssertEqual(record.encryptedValues["e_name"] as? String, "Work")
        XCTAssertEqual(SyncRecordMapping.profile(from: record)?.name, "Work")
    }

    func testARecordWrittenByAnOlderBuildInPlaintextStillDecodesAndLosesItsPlaintextOnRewrite() {
        let profile = Profile(name: "Legacy", createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        let legacy = CKRecord(
            recordType: SyncRecordType.profile,
            recordID: CloudSyncEngine.recordID(SyncRecordType.profile, name: profile.id.uuidString)
        )
        legacy["name"] = "Legacy" as CKRecordValue
        legacy["symbolName"] = profile.symbolName as CKRecordValue
        legacy["tintRed"] = profile.tint.red as CKRecordValue
        legacy["tintGreen"] = profile.tint.green as CKRecordValue
        legacy["tintBlue"] = profile.tint.blue as CKRecordValue
        legacy["tintAlpha"] = profile.tint.alpha as CKRecordValue
        legacy["isPersistent"] = true as CKRecordValue
        legacy["createdAt"] = profile.createdAt as CKRecordValue

        XCTAssertEqual(SyncRecordMapping.profile(from: legacy)?.name, "Legacy")

        let rewritten = SyncRecordMapping.profileRecord(from: profile, clientModifiedAt: Date(), existing: legacy)
        XCTAssertNil(rewritten["name"], "The plaintext copy would stay in iCloud.")
        XCTAssertEqual(rewritten.encryptedValues["e_name"] as? String, "Legacy")
    }

    func testIncognitoEntitiesAreNeverQueuedForPushWhileRealOnesAre() {
        let fixture = makeFixture()
        let store = StubSyncableStore(state: fixture.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        engine.reconcile()

        let queued = transport.savedRecordNames
        XCTAssertFalse(queued.isEmpty, "Reconcile queued nothing at all — this test would pass vacuously.")

        XCTAssertTrue(
            queued.contains(fixture.realProfile.id.uuidString),
            "The ordinary Profile was not queued, so this test proves nothing about what is being excluded. Queued: \(queued.sorted())"
        )
        XCTAssertTrue(queued.contains(fixture.realSpace.id.uuidString), "The ordinary Space was not queued.")
        XCTAssertTrue(queued.contains(fixture.realTab.id.uuidString), "The ordinary pinned Tab was not queued.")

        XCTAssertFalse(
            queued.contains(fixture.incognitoProfile.id.uuidString),
            "PRIVACY LEAK: the Incognito Profile was queued for a push to iCloud."
        )
        XCTAssertFalse(
            queued.contains(fixture.incognitoSpace.id.uuidString),
            "PRIVACY LEAK: the Incognito Space was queued for a push to iCloud."
        )
        XCTAssertFalse(
            queued.contains(fixture.incognitoTab.id.uuidString),
            "PRIVACY LEAK: a tab browsed in an Incognito window was queued for a push to iCloud."
        )
        XCTAssertFalse(
            queued.contains(TodayEntryRecordName.make(spaceID: fixture.incognitoSpace.id, tabID: fixture.incognitoTab.id)),
            "PRIVACY LEAK: an Incognito Space's Today membership row was queued for a push to iCloud."
        )
    }

    func testIncognitoIsStillExcludedWhenThereIsNoPersistentProfileToFallBackOn() {
        let fixture = makeFixture(includeIncognito: true, includePersistentProfile: false)

        let persisted = fixture.state.strippingEphemeralEntities()
        XCTAssertTrue(
            persisted.profiles.contains(where: { $0.id == fixture.incognitoProfile.id }),
            "The premise of this test is gone: strippingEphemeralEntities() no longer keeps an Incognito Profile when there is no persistent Profile to reassign to."
        )

        let names = CloudSyncEngine.syncableRecordNames(in: fixture.state)
        XCTAssertFalse(
            names.contains(fixture.incognitoProfile.id.uuidString),
            "PRIVACY LEAK: with no persistent Profile in the document, the Incognito Profile became syncable."
        )
        XCTAssertFalse(names.contains(fixture.incognitoSpace.id.uuidString), "PRIVACY LEAK: Incognito Space became syncable.")
        XCTAssertFalse(names.contains(fixture.incognitoTab.id.uuidString), "PRIVACY LEAK: Incognito tab became syncable.")
        XCTAssertTrue(names.isEmpty, "Nothing in this document may sync, but \(names.sorted()) would.")
    }

    func testRoutingRulesNamingAnIncognitoEntityAreNotSyncable() {
        var fixture = makeFixture()
        let leaky = RoutingRule(pattern: "private.example", destination: .profile(fixture.incognitoProfile.id), isEnabled: true)
        let ordinary = RoutingRule(pattern: "figma.com", destination: .space(fixture.realSpace.id), isEnabled: true)
        fixture.state.routingRules = [leaky, ordinary]

        let names = CloudSyncEngine.syncableRecordNames(in: fixture.state)
        XCTAssertTrue(names.contains(ordinary.id.uuidString), "An ordinary routing rule stopped syncing.")
        XCTAssertFalse(
            names.contains(leaky.id.uuidString),
            "PRIVACY LEAK: a routing rule naming the Incognito Profile was queued for a push."
        )
    }

    func testANonPersistentProfileArrivingFromCloudKitIsRefused() {
        let store = StubSyncableStore(state: OrbitState())
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        let hostile = Profile(name: "Incognito", isPersistent: false, createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        let record = SyncRecordMapping.profileRecord(from: hostile, clientModifiedAt: Date(), existing: nil)

        engine.absorbIncoming(modifications: [record], deletions: [])

        XCTAssertFalse(
            store.state.profiles.contains(where: { $0.id == hostile.id }),
            "A non-persistent Profile pulled from iCloud was written into the local document."
        )
    }

    // MARK: - Pull applies real changes

    func testPullingASpaceRecordCreatesItInTheDocument() {
        let store = StubSyncableStore(state: OrbitState())
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        let space = Space(name: "Design", icon: "paintbrush", profileID: UUID(), order: 3)
        let record = SyncRecordMapping.spaceRecord(
            from: SpaceScalarFields(from: space), clientModifiedAt: Date(), existing: nil
        )
        XCTAssertNotNil(record)

        engine.absorbIncoming(modifications: [record!], deletions: [])

        let landed = store.state.spaces.first(where: { $0.id == space.id })
        XCTAssertEqual(landed?.name, "Design", "The pulled Space did not reach the document.")
        XCTAssertEqual(landed?.order, 3)
        XCTAssertFalse(landed?.isEphemeral ?? true, "A Space created from a pulled record must never be ephemeral.")
    }

    func testPullingADeletionRemovesTheEntityAndTombstonesIt() {
        let fixture = makeFixture(includeIncognito: false)
        let store = StubSyncableStore(state: fixture.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        let id = CKRecord.ID(recordName: fixture.realSpace.id.uuidString, zoneID: CloudSyncEngine.zoneID)
        engine.absorbIncoming(modifications: [], deletions: [(id: id, type: SyncRecordType.space)])

        XCTAssertFalse(
            store.state.spaces.contains(where: { $0.id == fixture.realSpace.id }),
            "A deletion pulled from iCloud did not remove the Space locally."
        )
        XCTAssertTrue(
            engine._test_isTombstoned(fixture.realSpace.id.uuidString),
            "The deletion was applied but never tombstoned, so a stale copy could resurrect it."
        )
    }

    // MARK: - Fields the record schema does not carry are preserved, never clobbered

    func testPullingAProfileDoesNotResetItsSearchEngine() {
        var local = Profile(name: "Personal", createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        local.searchEngine = .duckDuckGo
        local.includesSearchSuggestions = false

        var state = OrbitState()
        state.profiles = [local]
        let store = StubSyncableStore(state: state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        var renamedRemotely = local
        renamedRemotely.name = "Work"
        let record = SyncRecordMapping.profileRecord(from: renamedRemotely, clientModifiedAt: Date(), existing: nil)

        engine.absorbIncoming(modifications: [record], deletions: [])

        let merged = store.state.profiles.first(where: { $0.id == local.id })
        XCTAssertEqual(merged?.name, "Work", "The synced field did not update, so this test proves nothing.")
        XCTAssertEqual(
            merged?.searchEngine, .duckDuckGo,
            "Pulling a Profile reset the user's chosen search engine — a field the record schema does not carry."
        )
        XCTAssertEqual(
            merged?.includesSearchSuggestions, false,
            "Pulling a Profile reset the search-suggestions preference."
        )
    }

    func testPullingATabDoesNotWipeItsPinnedOrigin() {
        let spaceID = UUID()
        var local = Tab(
            spaceID: spaceID, section: .pinned,
            url: URL(string: "https://www.nytimes.com/section/world")!, title: "World News",
            pinnedURL: URL(string: "https://www.nytimes.com/2024/02/22/an-article")!,
            pinnedTitle: "The Article I Pinned"
        )
        local.tidiedTitle = "NYT World"

        var state = OrbitState()
        state.tabs = [local.id: local]
        let store = StubSyncableStore(state: state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        var navigatedRemotely = local
        navigatedRemotely.url = URL(string: "https://www.nytimes.com/section/technology")!
        navigatedRemotely.title = "Technology"
        let record = SyncRecordMapping.tabRecord(from: navigatedRemotely, clientModifiedAt: Date(), existing: nil)

        engine.absorbIncoming(modifications: [record], deletions: [])

        let merged = store.state.tabs[local.id]
        XCTAssertEqual(merged?.title, "Technology", "The synced field did not update, so this test proves nothing.")
        XCTAssertEqual(
            merged?.pinnedURL, local.pinnedURL,
            "Pulling a Tab wiped its pinned origin — the URL clicking the favicon reverts to."
        )
        XCTAssertEqual(merged?.pinnedTitle, local.pinnedTitle, "Pulling a Tab wiped its pinned-origin title.")
        XCTAssertEqual(merged?.tidiedTitle, "NYT World", "Pulling a Tab wiped its shortened sidebar title.")
    }

    // MARK: - Conflict resolution, both directions

    func testAConflictThisDeviceWinsResubmitsItsFieldsOnTheServersRecord() {
        let store = StubSyncableStore(state: OrbitState())
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        let spaceID = UUID()
        let recordID = CKRecord.ID(recordName: spaceID.uuidString, zoneID: CloudSyncEngine.zoneID)

        let client = CKRecord(recordType: SyncRecordType.space, recordID: recordID)
        client["name"] = "Renamed Here" as CKRecordValue
        client["clientModifiedAt"] = Date(timeIntervalSince1970: 2_000) as CKRecordValue

        let server = CKRecord(recordType: SyncRecordType.space, recordID: recordID)
        server["name"] = "Renamed Elsewhere" as CKRecordValue
        server["clientModifiedAt"] = Date(timeIntervalSince1970: 1_000) as CKRecordValue

        engine.resolveConflict(clientRecord: client, serverRecord: server)

        XCTAssertEqual(
            server["name"] as? String, "Renamed Here",
            "The newer local edit was not copied onto the server's record, so the resubmitted save would carry the losing value."
        )
        XCTAssertTrue(
            transport.savedRecordNames.contains(spaceID.uuidString),
            "The winning edit was never re-queued for a save, so it would silently never reach iCloud."
        )
    }

    func testAConflictTheServerWinsAcceptsTheServersValueAndDropsTheLocalAttempt() {
        var space = Space(name: "Before", profileID: UUID())
        space.order = 0
        var state = OrbitState()
        state.spaces = [space]
        let store = StubSyncableStore(state: state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        let recordID = CKRecord.ID(recordName: space.id.uuidString, zoneID: CloudSyncEngine.zoneID)

        let client = CKRecord(recordType: SyncRecordType.space, recordID: recordID)
        client["name"] = "Loser" as CKRecordValue
        client["clientModifiedAt"] = Date(timeIntervalSince1970: 1_000) as CKRecordValue

        var winner = space
        winner.name = "Winner From Another Mac"
        let server = SyncRecordMapping.spaceRecord(
            from: SpaceScalarFields(from: winner),
            clientModifiedAt: Date(timeIntervalSince1970: 2_000),
            existing: nil
        )
        XCTAssertNotNil(server)

        engine.resolveConflict(clientRecord: client, serverRecord: server!)

        XCTAssertEqual(
            store.state.spaces.first(where: { $0.id == space.id })?.name,
            "Winner From Another Mac",
            "The newer server record was not applied to the local document."
        )
        XCTAssertTrue(
            transport.removedRecordNames.contains(space.id.uuidString),
            "The losing local save was left queued, so it would be retried and clobber the winner."
        )
    }

    // MARK: - Deletion, tombstoning and the push diff

    func testRemovingAnEntityLocallyQueuesARecordDeletionAndTombstonesIt() {
        let fixture = makeFixture(includeIncognito: false)
        let store = StubSyncableStore(state: fixture.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        engine.reconcile()
        XCTAssertTrue(
            transport.savedRecordNames.contains(fixture.realSpace.id.uuidString),
            "The Space was never queued in the first place, so its deletion below proves nothing."
        )

        acceptQueuedSaves(engine: engine, transport: transport)
        transport.reset()

        var without = fixture.state
        without.spaces.removeAll { $0.id == fixture.realSpace.id }
        store.state = without

        engine.reconcile()

        XCTAssertTrue(
            transport.deletedRecordNames.contains(fixture.realSpace.id.uuidString),
            "Deleting a Space locally did not queue its record for deletion from iCloud. Queued deletions: \(transport.deletedRecordNames.sorted())"
        )
        XCTAssertTrue(
            engine._test_isTombstoned(fixture.realSpace.id.uuidString),
            "The deletion was queued but never tombstoned, so another device's stale copy could resurrect it."
        )
    }

    // MARK: - Devices

    private func makeDevice(
        id: UUID = UUID(), spaceID: SpaceID? = nil, tabID: TabID? = nil,
        lastActiveAt: Date = Date()
    ) -> DevicePresence {
        DevicePresence(
            id: id, name: "Zak's iPhone", platform: .iPhone, model: "iPhone17,1",
            activeSpaceID: spaceID, activeTabID: tabID,
            activeURL: URL(string: "https://swift.org/install"), activeTitle: "Install Swift",
            lastActiveAt: lastActiveAt
        )
    }

    func testADeviceInTheStateIsQueuedAsADeviceRecordWithItsFields() throws {
        let fixture = makeFixture(includeIncognito: false)
        let device = makeDevice(spaceID: fixture.realSpace.id, tabID: fixture.realTab.id)
        var state = fixture.state
        state.devices = [device]
        let store = StubSyncableStore(state: state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        engine.reconcile()

        XCTAssertTrue(transport.savedRecordNames.contains(device.id.uuidString), "The device was not queued for a push.")
        let record = try XCTUnwrap(engine.buildRecordForSave(recordID: CloudSyncEngine.recordID(SyncRecordType.device, name: device.id.uuidString)))
        XCTAssertEqual(record.recordType, "Device")
        XCTAssertEqual(record.recordID.recordName, device.id.uuidString)
        XCTAssertEqual(record.encryptedValues["e_name"] as? String, "Zak's iPhone")
        XCTAssertEqual(record.encryptedValues["e_platform"] as? String, "iPhone")
        XCTAssertEqual(record.encryptedValues["e_model"] as? String, "iPhone17,1")
        XCTAssertEqual(record.encryptedValues["e_activeSpaceID"] as? String, fixture.realSpace.id.uuidString)
        XCTAssertEqual(record.encryptedValues["e_activeTabID"] as? String, fixture.realTab.id.uuidString)
        XCTAssertEqual(record.encryptedValues["e_activeURL"] as? String, "https://swift.org/install")
        XCTAssertEqual(record.encryptedValues["e_activeTitle"] as? String, "Install Swift")
        XCTAssertNotNil(record.encryptedValues["e_lastActiveAt"] as? Date)
        XCTAssertNotNil(record.encryptedValues["e_clientModifiedAt"] as? Date)
        XCTAssertEqual(record.allKeys().filter { !CKRecord.isEncryptedFieldKey($0) }, [], "Device content left in plaintext.")
    }

    func testAnUnchangedDeviceIsNotPushedAgain() {
        var state = OrbitState()
        state.devices = [makeDevice()]
        let store = StubSyncableStore(state: state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        engine.reconcile()
        XCTAssertEqual(transport.savedRecordNames.count, 1)
        acceptQueuedSaves(engine: engine, transport: transport)
        transport.reset()

        engine.reconcile()
        XCTAssertTrue(transport.savedRecordNames.isEmpty, "An unchanged device was pushed again: \(transport.savedRecordNames)")
    }

    func testADeviceSaveRefusedForAnUndeployedSchemaIsDroppedQuietlyWhileEverythingElseKeepsSyncing() async throws {
        let fixture = makeFixture(includeIncognito: false)
        var state = fixture.state
        let device = makeDevice(spaceID: fixture.realSpace.id, tabID: fixture.realTab.id)
        state.devices = [device]
        let store = StubSyncableStore(state: state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)
        engine.start()
        await engine.refreshAccountStatus()
        try await settle(milliseconds: 100)
        XCTAssertTrue(transport.savedRecordNames.contains(device.id.uuidString), "The premise is gone: the device was never queued.")

        let deviceID = CloudSyncEngine.recordID(SyncRecordType.device, name: device.id.uuidString)
        let deviceRecord = try XCTUnwrap(engine.buildRecordForSave(recordID: deviceID))
        let refusal = CKError(.serverRejectedRequest, userInfo: [
            NSLocalizedDescriptionKey: "Error saving record <CKRecordID: 0x600003d4c3a0; recordName=\(device.id.uuidString), zoneID=OrbitState:__defaultOwner__> to server: Cannot create new type Device in production schema",
        ])
        let others = transport.savedRecordNames.subtracting([device.id.uuidString]).compactMap { name in
            engine.buildRecordForSave(recordID: CKRecord.ID(recordName: name, zoneID: CloudSyncEngine.zoneID))
        }
        engine.notePushSucceeded(savedRecords: others, deletedRecordIDs: [])
        engine.handleFailedSave(record: deviceRecord, error: refusal)

        XCTAssertNil(engine.lastProblem, "A missing Device schema was shown as a sync problem.")
        switch engine.status {
        case .idle, .syncing: break
        default: XCTFail("A missing Device schema stopped sync; status is \(engine.status).")
        }
        XCTAssertTrue(transport.removedRecordNames.contains(device.id.uuidString), "The refused device save was left queued to repeat.")
        XCTAssertFalse(engine._test_pendingPushNames.contains(device.id.uuidString))
        XCTAssertEqual(engine._test_setAsideRecordTypes, [SyncRecordType.device])

        transport.reset()
        store.applySyncEngineUpdate { state in
            state.devices[0].lastActiveAt = Date().addingTimeInterval(60)
            state.tabs[fixture.realTab.id]?.title = "Swift.org, renamed"
        }
        engine.reconcile()

        XCTAssertEqual(transport.savedRecordNames, [fixture.realTab.id.uuidString], "Only the edited tab should be pushed; the set-aside device must not retry.")

        engine.handleFailedSave(record: deviceRecord, error: refusal)
        XCTAssertNil(engine.lastProblem)
    }

    // an install that first synced in the development environment keeps change tags production has never seen;
    // a save carrying one comes back unknownItem and must be recreated, not shown as a sync error.
    func testASaveWhoseChangeTagTheServerLacksIsRecreatedWithoutAnError() async throws {
        let fixture = makeFixture(includeIncognito: false)
        let store = StubSyncableStore(state: fixture.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)
        engine.start()
        await engine.refreshAccountStatus()
        try await settle(milliseconds: 100)

        let tabName = fixture.realTab.id.uuidString
        let tabID = CloudSyncEngine.recordID(SyncRecordType.tab, name: tabName)
        let saved = try XCTUnwrap(engine.buildRecordForSave(recordID: tabID))
        engine.notePushSucceeded(savedRecords: [saved], deletedRecordIDs: [])

        store.applySyncEngineUpdate { state in state.tabs[fixture.realTab.id]?.title = "Renamed after the move" }
        engine.reconcile()
        let withTag = try XCTUnwrap(engine.buildRecordForSave(recordID: tabID))
        transport.reset()

        let missing = CKError(.unknownItem, userInfo: [
            NSLocalizedDescriptionKey: "Error saving record <CKRecordID: 0x7c4c420940; recordName=\(tabName), zoneID=OrbitState:__defaultOwner__> to server: recordChangeTag specified, but record not found",
        ])
        engine.handleFailedSave(record: withTag, error: missing)

        XCTAssertNil(engine.lastProblem, "A stale change tag was shown as a sync problem.")
        if case .error = engine.status { XCTFail("A stale change tag put sync into an error state.") }
        XCTAssertTrue(transport.savedRecordNames.contains(tabName), "The tab was not queued again after its change tag was refused.")
        let retry = try XCTUnwrap(engine.buildRecordForSave(recordID: tabID))
        XCTAssertNil(retry.recordChangeTag, "The retry still carries the change tag the server does not know.")
        XCTAssertEqual(retry[secure: "title"] as? String, "Renamed after the move")
    }

    func testAnIncomingDeviceRecordRoundTripsIntoTheState() {
        let store = StubSyncableStore(state: OrbitState())
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        let device = makeDevice(spaceID: UUID(), tabID: UUID(), lastActiveAt: Date(timeIntervalSince1970: 1_700_000_000))
        let record = SyncRecordMapping.deviceRecord(from: device, clientModifiedAt: Date(), existing: nil)

        engine.absorbIncoming(modifications: [record], deletions: [])

        XCTAssertEqual(store.state.devices, [device])

        var renamed = device
        renamed.name = "Zak's other iPhone"
        renamed.activeURL = nil
        engine.absorbIncoming(
            modifications: [SyncRecordMapping.deviceRecord(from: renamed, clientModifiedAt: Date(), existing: nil)],
            deletions: []
        )
        XCTAssertEqual(store.state.devices, [renamed], "A second record for the same device must replace the first, not add a copy.")
    }

    func testAnIncomingDeviceDeletionRemovesItFromTheState() {
        let device = makeDevice()
        var state = OrbitState()
        state.devices = [device]
        let store = StubSyncableStore(state: state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        let id = CKRecord.ID(recordName: device.id.uuidString, zoneID: CloudSyncEngine.zoneID)
        engine.absorbIncoming(modifications: [], deletions: [(id: id, type: SyncRecordType.device)])

        XCTAssertTrue(store.state.devices.isEmpty, "A Device deletion pulled from iCloud did not remove the device locally.")
    }

    func testADeviceInAnIncognitoSpacePublishesNoPageSpaceOrTab() throws {
        let fixture = makeFixture()
        let device = makeDevice(spaceID: fixture.incognitoSpace.id, tabID: fixture.incognitoTab.id)
        var state = fixture.state
        state.devices = [device]

        let pushes = CloudSyncEngine.desiredPushes(from: state)
        let push = try XCTUnwrap(pushes[device.id.uuidString], "The device itself must still be published.")
        guard case .device(let published) = push.payload else { return XCTFail("Wrong payload for a device record.") }

        XCTAssertNil(published.activeURL, "PRIVACY LEAK: the Incognito page address was published.")
        XCTAssertNil(published.activeTitle, "PRIVACY LEAK: the Incognito page title was published.")
        XCTAssertNil(published.activeTabID, "PRIVACY LEAK: the Incognito tab was published.")
        XCTAssertNil(published.activeSpaceID, "PRIVACY LEAK: the Incognito space was published.")
        XCTAssertEqual(published.name, device.name)
        XCTAssertEqual(published.lastActiveAt, device.lastActiveAt)
    }

    func testADeviceInAnOrdinarySpaceKeepsItsPage() throws {
        let fixture = makeFixture()
        let device = makeDevice(spaceID: fixture.realSpace.id, tabID: fixture.realTab.id)
        var state = fixture.state
        state.devices = [device]

        let push = try XCTUnwrap(CloudSyncEngine.desiredPushes(from: state)[device.id.uuidString])
        guard case .device(let published) = push.payload else { return XCTFail("Wrong payload for a device record.") }
        XCTAssertEqual(published, device)
    }

    func testADeviceNotSeenForThirtyOneDaysIsPrunedAndItsRecordDeletedWhileAFreshOneStays() {
        let day: TimeInterval = 24 * 60 * 60
        let stale = makeDevice(lastActiveAt: Date().addingTimeInterval(-31 * day))
        let fresh = makeDevice(lastActiveAt: Date().addingTimeInterval(-29 * day))
        let store = StubSyncableStore(state: OrbitState())
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        engine.absorbIncoming(
            modifications: [
                SyncRecordMapping.deviceRecord(from: stale, clientModifiedAt: Date(), existing: nil),
                SyncRecordMapping.deviceRecord(from: fresh, clientModifiedAt: Date(), existing: nil),
            ],
            deletions: []
        )
        XCTAssertEqual(Set(store.state.devices.map(\.id)), [stale.id, fresh.id], "The premise is gone: both devices should have arrived.")
        transport.reset()

        engine.reconcile()

        XCTAssertEqual(store.state.devices.map(\.id), [fresh.id], "Only the stale device may be pruned locally.")
        XCTAssertTrue(transport.deletedRecordNames.contains(stale.id.uuidString), "The stale device's record was not queued for deletion.")
        XCTAssertFalse(transport.deletedRecordNames.contains(fresh.id.uuidString), "A device seen 29 days ago was deleted.")
    }

    func testTheLocalDeviceIsNeverPruned() {
        let local = makeDevice(id: DevicePresence.localID, lastActiveAt: Date().addingTimeInterval(-90 * 24 * 60 * 60))
        var state = OrbitState()
        state.devices = [local]
        let store = StubSyncableStore(state: state)
        let engine = makeEngine(store: store, transport: RecordingSyncTransport())

        engine.reconcile()

        XCTAssertEqual(store.state.devices.map(\.id), [local.id], "The local device was pruned for being old.")
    }

    // MARK: - Archiving a tab is not deleting it

    /// The reported data loss: the tab's id was tombstoned when it left Today, and every later
    /// ordered merge then filtered that id out of `Space.today` while `state.tabs` and
    /// `activeTabBySpace` kept it — a page the content pane restores with no sidebar row.
    func testArchivingATabNeverTombstonesIt() {
        var fixture = makeFixture(includeIncognito: false)
        var tab = fixture.realTab
        tab.section = .today
        var space = fixture.realSpace
        space.pinned = []
        space.today = [tab.id]
        fixture.state.spaces = [space]
        fixture.state.tabs = [tab.id: tab]
        fixture.state.activeTabBySpace[space.id] = tab.id

        let store = StubSyncableStore(state: fixture.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        engine.reconcile()
        XCTAssertTrue(transport.savedRecordNames.contains(tab.id.uuidString), "The tab was never pushed, so archiving it below proves nothing.")
        _ = acceptQueuedSaves(engine: engine, transport: transport)
        transport.reset()

        var archived = store.state
        archived.spaces[0].today = []
        archived.tabs[tab.id]?.section = .archived
        store.state = archived
        engine.reconcile()

        XCTAssertFalse(
            engine._test_isTombstoned(tab.id.uuidString),
            "Archiving a tab tombstoned it, so its id is censored out of Today by every future merge for 90 days."
        )
        XCTAssertFalse(
            transport.deletedRecordNames.contains(tab.id.uuidString),
            "The archived tab's record was deleted from iCloud, which destroys the Archive on every other device."
        )
        XCTAssertTrue(
            transport.deletedRecordNames.contains(TodayEntryRecordName.make(spaceID: space.id, tabID: tab.id)),
            "The Today membership row must still go: the tab is genuinely no longer in Today."
        )
    }

    func testAnInboundTodayChangeDoesNotStripATabThatWasArchivedAndRestored() {
        var fixture = makeFixture(includeIncognito: false)
        var tab = fixture.realTab
        tab.section = .today
        var space = fixture.realSpace
        space.pinned = []
        space.today = [tab.id]
        fixture.state.spaces = [space]
        fixture.state.tabs = [tab.id: tab]
        fixture.state.activeTabBySpace[space.id] = tab.id

        let store = StubSyncableStore(state: fixture.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        engine.reconcile()
        _ = acceptQueuedSaves(engine: engine, transport: transport)

        var archived = store.state
        archived.spaces[0].today = []
        archived.tabs[tab.id]?.section = .archived
        store.state = archived
        engine.reconcile()

        var restored = store.state
        restored.spaces[0].today = [tab.id]
        restored.tabs[tab.id]?.section = .today
        store.state = restored
        engine.reconcile()

        // Any inbound Today change for this Space re-runs the ordered merge, which is
        // where a stale tombstone silently deletes the row.
        let unrelated = Tab(spaceID: space.id, url: URL(string: "https://another.example.com")!)
        let entry = SyncRecordMapping.todayEntryRecord(
            from: FlatTodayEntry(spaceID: space.id, tabID: unrelated.id, order: 0),
            clientModifiedAt: Date(), existing: nil
        )
        engine.absorbIncoming(modifications: [entry], deletions: [])

        XCTAssertTrue(
            store.state.spaces[0].today.contains(tab.id),
            "An inbound Today change dropped a restored tab out of the sidebar while it stayed in state.tabs and stayed the active tab."
        )
    }

    func testDeletingATabOutrightStillTombstonesIt() {
        var fixture = makeFixture(includeIncognito: false)
        var tab = fixture.realTab
        tab.section = .today
        var space = fixture.realSpace
        space.pinned = []
        space.today = [tab.id]
        fixture.state.spaces = [space]
        fixture.state.tabs = [tab.id: tab]

        let store = StubSyncableStore(state: fixture.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        engine.reconcile()
        _ = acceptQueuedSaves(engine: engine, transport: transport)
        transport.reset()

        var cleared = store.state
        cleared.spaces[0].today = []
        cleared.tabs.removeValue(forKey: tab.id)
        store.state = cleared
        engine.reconcile()

        XCTAssertTrue(transport.deletedRecordNames.contains(tab.id.uuidString), "Clearing the Archive must still delete the record from iCloud.")
        XCTAssertTrue(
            engine._test_isTombstoned(tab.id.uuidString),
            "A genuinely deleted tab was not tombstoned, so a stale device could resurrect it."
        )
    }

    func testAnUnchangedDocumentQueuesNothingOnASecondReconcile() {
        let fixture = makeFixture(includeIncognito: false)
        let store = StubSyncableStore(state: fixture.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        engine.reconcile()
        let first = transport.savedRecordNames
        XCTAssertFalse(first.isEmpty)

        let accepted = acceptQueuedSaves(engine: engine, transport: transport)
        XCTAssertEqual(
            Set(accepted.map(\.recordID.recordName)), first,
            "Some queued record could not be built, so it was never cached and the second reconcile below would re-queue it for a reason that has nothing to do with the diff."
        )
        transport.reset()

        engine.reconcile()

        let cached = engine._test_cachedContentHashes
        let desired = CloudSyncEngine._test_desiredContentHashes(for: store.state)
        let mismatched = desired.filter { cached[$0.key] != $0.value }
            .map { "\($0.key): the diff now computes \($0.value) but the successful push cached \(cached[$0.key] ?? "<nothing>")" }
            .sorted()
        XCTAssertEqual(mismatched, [], "A record's cached content hash disagrees with the one the next diff computes.")

        XCTAssertTrue(
            transport.savedRecordNames.isEmpty,
            "An unchanged document re-queued \(transport.savedRecordNames.count) records, so every launch would push the whole document again. Names: \(transport.savedRecordNames.sorted())"
        )
        XCTAssertTrue(transport.deletedRecordNames.isEmpty, "An unchanged document queued deletions.")
    }

    // Regression guard: JSONEncoder's non-deterministic key ordering for a synthesized
    // Codable type made the themeData hash input vary between calls, so the diff saw
    // the Space as changed on every reconcile. 50 iterations because it was probabilistic.
    func testTheHashInputForAThemedSpaceIsIdenticalOnEveryCall() {
        let fixture = makeFixture(includeIncognito: false)
        let baseline = CloudSyncEngine._test_desiredHashInputs(for: fixture.state)
        XCTAssertFalse(baseline.isEmpty, "No hash inputs at all — this test would pass vacuously.")
        XCTAssertTrue(
            baseline.values.contains { $0.contains("theme=") },
            "No Space hash input was produced, and the Space's theme blob is the serialisation this test is about."
        )

        for iteration in 0..<50 {
            let again = CloudSyncEngine._test_desiredHashInputs(for: fixture.state)
            let drifted = again.filter { baseline[$0.key] != $0.value }
            XCTAssertEqual(
                drifted.keys.sorted(), [],
                "The hash input changed on iteration \(iteration) for an unchanged document. Before: \(drifted.keys.compactMap { baseline[$0] }); after: \(drifted.values)"
            )
        }
    }

    func testAPulledRecordIsNotImmediatelyPushedStraightBack() {
        let profile = Profile(name: "Personal", createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        let space = Space(name: "From Another Mac", profileID: profile.id, createdAt: Date(timeIntervalSince1970: 1_700_000_100))

        var state = OrbitState()
        state.profiles = [profile]
        let store = StubSyncableStore(state: state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        engine.reconcile()
        acceptQueuedSaves(engine: engine, transport: transport)
        transport.reset()

        let pulled = SyncRecordMapping.spaceRecord(
            from: SpaceScalarFields(from: space), clientModifiedAt: Date(), existing: nil
        )
        XCTAssertNotNil(pulled)
        engine.absorbIncoming(modifications: [pulled!], deletions: [])
        XCTAssertTrue(
            store.state.spaces.contains(where: { $0.id == space.id }),
            "The pulled Space never landed, so this test proves nothing."
        )
        transport.reset()

        engine.reconcile()

        XCTAssertFalse(
            transport.savedRecordNames.contains(space.id.uuidString),
            "A Space pulled from iCloud was immediately queued to be pushed back, which is an endless round trip between devices."
        )
    }

    // MARK: - Driven by real document changes

    func testARealBrowserStoreMutationSchedulesAPushWithNobodyAskingItTo() async throws {
        let stateStore = StateStore(rootDirectory: scratch.appendingPathComponent("State", isDirectory: true), maxBackups: 1)
        let browserStore = BrowserStore(stateStore: stateStore, autoArchiveInterval: nil)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: browserStore, transport: transport)

        engine.start()
        await engine.refreshAccountStatus()
        XCTAssertTrue(transport.isActivated, "The engine never activated its transport, so nothing below could be observed.")

        // start() reconciles asynchronously; drain it before resetting the recorder so a
        // launch-time reconcile can't be mistaken for the observation wiring under test.
        try await settle(milliseconds: 300)
        transport.reset()
        XCTAssertTrue(
            transport.savedRecordNames.isEmpty,
            "Launch-time pushes are still arriving, so anything recorded after the rename below cannot be attributed to it."
        )

        let spaceID = try XCTUnwrap(browserStore.state.spaces.first?.id)
        browserStore.renameSpace(spaceID, to: "Renamed By The User")

        await waitUntil(timeout: 3, "the renamed Space to be queued for a push") {
            transport.savedRecordNames.contains(spaceID.uuidString)
        }

        XCTAssertTrue(
            transport.savedRecordNames.contains(spaceID.uuidString),
            "Renaming a Space through BrowserStore never reached the sync engine. Queued: \(transport.savedRecordNames.sorted())"
        )
    }

    // MARK: - Honest behaviour when iCloud cannot be used

    func testAnUnentitledBuildReportsItAndNeverConstructsACloudKitContainer() {
        let probed = expectation(description: "availability probe consulted")
        let transport = CloudKitSyncTransport(
            containerIdentifier: CloudSyncEngine.containerIdentifier,
            subscriptionID: CloudSyncEngine.subscriptionID,
            availabilityProbe: { identifier in
                probed.fulfill()
                return .containerNotEntitled(containerIdentifier: identifier)
            }
        )
        let store = StubSyncableStore(state: OrbitState())
        let engine = CloudSyncEngine(store: store, transport: transport, rootDirectory: scratch)

        engine.start()

        wait(for: [probed], timeout: 1)
        XCTAssertEqual(
            engine.status, .unavailable(reason: .containerNotConfigured),
            "An unentitled build must say so rather than pretending sync is running."
        )
        XCTAssertFalse(
            transport.isActivated,
            "The transport activated without the entitlement, which is what would make CKContainer(identifier:) raise."
        )
        XCTAssertFalse(engine.status.isSynced, "An unentitled build must never report itself as synced.")
    }

    func testTurningSyncOffReportsOffAndDoesNotActivateTheTransport() {
        SyncPreferences.isEnabled = false
        let store = StubSyncableStore(state: makeFixture().state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        engine.start()

        XCTAssertEqual(engine.status, .off)
        XCTAssertFalse(transport.isActivated, "Sync is off, but the transport was activated anyway.")
        XCTAssertFalse(engine.status.isSynced)
    }

    func testTurningSyncBackOnActivatesTheTransportAndStopsSayingOff() async {
        SyncPreferences.isEnabled = false
        let store = StubSyncableStore(state: makeFixture().state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)
        engine.start()
        XCTAssertEqual(engine.status, .off)

        engine.setEnabled(true)

        XCTAssertTrue(transport.isActivated, "Re-enabling sync did not bring the transport up.")
        XCTAssertNotEqual(engine.status, .off, "Sync was re-enabled but the status still says it is off.")
        XCTAssertTrue(SyncPreferences.isEnabled, "The preference was not persisted, so the choice would not survive a relaunch.")
    }

    func testNoICloudAccountIsReportedHonestlyAndNothingClaimsToBeSynced() async {
        let store = StubSyncableStore(state: makeFixture().state)
        let transport = RecordingSyncTransport()
        transport.accountStatusResult = .success(.noAccount)
        let engine = makeEngine(store: store, transport: transport)

        engine.start()
        await engine.refreshAccountStatus()

        XCTAssertEqual(engine.status, .unavailable(reason: .noAccount))
        XCTAssertFalse(engine.status.isSynced, "Orbit claimed to be synced with no iCloud account signed in.")
        XCTAssertFalse(
            engine.status.userFacingMessage.isEmpty,
            "The status has no sentence to show the user, so the Settings pane would render a blank explanation."
        )
    }

    func testAFailingAccountCheckSurfacesAsAnErrorRatherThanSilence() async {
        struct Boom: Error {}
        let store = StubSyncableStore(state: OrbitState())
        let transport = RecordingSyncTransport()
        transport.accountStatusResult = .failure(Boom())
        let engine = makeEngine(store: store, transport: transport)

        engine.start()
        await engine.refreshAccountStatus()

        guard case .error = engine.status else {
            return XCTFail("A failed iCloud account check was swallowed; status is \(engine.status).")
        }
        XCTAssertFalse(engine.status.isSynced)
    }

    func testAFullICloudAccountIsReportedAsAnErrorNotAsSynced() {
        let store = StubSyncableStore(state: OrbitState())
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        engine.handleTopLevelError(CKError(.quotaExceeded))

        guard case .error(let message) = engine.status else {
            return XCTFail("A quota failure did not become an error status; status is \(engine.status).")
        }
        XCTAssertFalse(message.isEmpty)
        XCTAssertFalse(engine.status.isSynced, "Orbit claimed to be synced while iCloud was rejecting its writes.")
    }

    func testLosingAuthenticationMidFlightStopsClaimingSynced() {
        let store = StubSyncableStore(state: OrbitState())
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        engine.notePushSucceeded(savedRecords: [], deletedRecordIDs: [])
        XCTAssertTrue(engine.status.isSynced, "The premise is gone: a completed push no longer reports as synced.")

        engine.handleTopLevelError(CKError(.notAuthenticated))

        XCTAssertEqual(engine.status, .unavailable(reason: .noAccount))
        XCTAssertFalse(engine.status.isSynced, "Orbit kept claiming to be synced after losing the iCloud account.")
    }

    func testClearingLocalCachesLeavesNoCacheFileEvenAfterEarlierQueuedWrites() {
        let fixture = makeFixture(includeIncognito: false)
        let store = StubSyncableStore(state: fixture.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)
        engine.reconcile()
        acceptQueuedSaves(engine: engine, transport: transport)
        engine.flushPendingCacheWrites()
        let recordCache = scratch.appendingPathComponent("record-cache.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: recordCache.path), "Fixture check: the cache must have reached disk.")

        engine.reconcile()
        acceptQueuedSaves(engine: engine, transport: transport)
        engine.clearLocalCaches()
        engine.flushPendingCacheWrites()

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: recordCache.path),
            "An older queued cache write landed after the delete and brought the cache back."
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.appendingPathComponent("tombstones.json").path))
    }

    func testAFreshEngineReadsTheCachesAnEarlierEngineQueuedBeforeItWasDropped() {
        let fixture = makeFixture(includeIncognito: false)
        let store = StubSyncableStore(state: fixture.state)
        let transport = RecordingSyncTransport()
        let first = makeEngine(store: store, transport: transport)
        first.reconcile()
        acceptQueuedSaves(engine: first, transport: transport)
        let cached = first._test_cachedRecordNames
        XCTAssertFalse(cached.isEmpty)
        first.flushPendingCacheWrites()

        let second = makeEngine(store: store, transport: RecordingSyncTransport())

        XCTAssertEqual(second._test_cachedRecordNames, cached)
    }

    private func makeEngine(
        store: any SyncableStore,
        transport: RecordingSyncTransport,
        cacheWriteDelay: Duration
    ) -> CloudSyncEngine {
        CloudSyncEngine(
            store: store,
            transport: transport,
            rootDirectory: scratch,
            pushDebounce: .milliseconds(20),
            cacheWriteDelay: cacheWriteDelay
        )
    }

    func testTheCachesAreNotRewrittenForEachChangeButFlushWritesThemAtOnce() async throws {
        let fixture = makeFixture(includeIncognito: false)
        let store = StubSyncableStore(state: fixture.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(
            store: store, transport: transport, cacheWriteDelay: .seconds(3600)
        )
        engine.reconcile()
        acceptQueuedSaves(engine: engine, transport: transport)
        XCTAssertFalse(engine._test_cachedRecordNames.isEmpty, "Nothing was cached, so nothing was waiting to be written.")
        let recordCache = scratch.appendingPathComponent("record-cache.json")

        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: recordCache.path),
            "A change wrote the whole cache at once, which is what made every tab change cost a full rewrite."
        )

        engine.flushPendingCacheWrites()

        XCTAssertTrue(FileManager.default.fileExists(atPath: recordCache.path))
    }

    func testTheCachesAreWrittenOnTheirOwnOnceTheDelayHasPassed() async throws {
        let fixture = makeFixture(includeIncognito: false)
        let store = StubSyncableStore(state: fixture.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(
            store: store, transport: transport, cacheWriteDelay: .milliseconds(100)
        )
        engine.reconcile()
        acceptQueuedSaves(engine: engine, transport: transport)
        XCTAssertFalse(engine._test_cachedRecordNames.isEmpty, "Nothing was cached, so nothing was waiting to be written.")
        let recordCache = scratch.appendingPathComponent("record-cache.json")

        var waited = 0
        while !FileManager.default.fileExists(atPath: recordCache.path), waited < 100 {
            try await Task.sleep(for: .milliseconds(50))
            waited += 1
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: recordCache.path), "The delayed write never happened without a flush.")
    }

    func testOneChangedTabLeavesTheRecordCacheAloneAndSurvivesACrash() async throws {
        let store = StubSyncableStore(state: makeLargeLibrary(spaceCount: 2, tabsPerSpace: 100))
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport, cacheWriteDelay: .milliseconds(50))
        engine.reconcile()
        acceptQueuedSaves(engine: engine, transport: transport)
        engine.flushPendingCacheWrites()
        let recordCache = scratch.appendingPathComponent("record-cache.json")
        let changes = scratch.appendingPathComponent("record-cache.changes")
        func fileNumber() throws -> Int? {
            try FileManager.default.attributesOfItem(atPath: recordCache.path)[.systemFileNumber] as? Int
        }
        let whole = try fileNumber()
        let size = try Data(contentsOf: recordCache).count

        let tabID = try XCTUnwrap(store.state.tabs.keys.first)
        store.state.tabs[tabID]?.title = "Changed"
        engine.reconcile()
        engine.notePushSucceeded(savedRecords: [
            try XCTUnwrap(engine.buildRecordForSave(recordID: CKRecord.ID(recordName: tabID.uuidString, zoneID: CloudSyncEngine.zoneID))),
        ], deletedRecordIDs: [])
        var waited = 0
        while !FileManager.default.fileExists(atPath: changes.path), waited < 100 {
            try await Task.sleep(for: .milliseconds(50))
            waited += 1
        }

        XCTAssertEqual(try fileNumber(), whole, "One changed tab rewrote every record.")
        XCTAssertLessThan(try Data(contentsOf: changes).count, size / 20)
        let later = RecordingSyncTransport()
        let relaunched = makeEngine(store: store, transport: later)
        XCTAssertEqual(relaunched._test_cachedContentHashes, engine._test_cachedContentHashes)
        relaunched.reconcile()
        XCTAssertEqual(later.savedRecordNames, [], "A relaunch sent iCloud records it already has.")
        relaunched.flushPendingCacheWrites()
        XCTAssertFalse(FileManager.default.fileExists(atPath: changes.path))

        engine.clearLocalCaches()
        engine.flushPendingCacheWrites()
        XCTAssertFalse(FileManager.default.fileExists(atPath: recordCache.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: changes.path))
    }

    func testTheChangesAreFoldedInOnTheirOwnWithoutAnotherChange() async throws {
        let store = StubSyncableStore(state: makeLargeLibrary(spaceCount: 1, tabsPerSpace: 20))
        let transport = RecordingSyncTransport()
        let engine = CloudSyncEngine(
            store: store, transport: transport, rootDirectory: scratch,
            cacheWriteDelay: .milliseconds(20), cacheCompactDelay: .seconds(1)
        )
        engine.reconcile()
        acceptQueuedSaves(engine: engine, transport: transport)
        engine.flushPendingCacheWrites()
        let tabID = try XCTUnwrap(store.state.tabs.keys.first)
        store.state.tabs[tabID]?.title = "Changed"
        engine.reconcile()
        acceptQueuedSaves(engine: engine, transport: transport)

        let changes = scratch.appendingPathComponent("record-cache.changes")
        func wait(until exists: Bool) async throws {
            var waited = 0
            while FileManager.default.fileExists(atPath: changes.path) != exists, waited < 250 {
                try await Task.sleep(for: .milliseconds(20))
                waited += 1
            }
            XCTAssertEqual(FileManager.default.fileExists(atPath: changes.path), exists)
        }
        try await wait(until: true)
        try await wait(until: false)
        let relaunched = makeEngine(store: store, transport: RecordingSyncTransport())
        XCTAssertEqual(relaunched._test_cachedContentHashes, engine._test_cachedContentHashes)
    }

    func testClearingLocalCachesCancelsAWriteStillWaitingForItsDelay() {
        let fixture = makeFixture(includeIncognito: false)
        let store = StubSyncableStore(state: fixture.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(
            store: store, transport: transport, cacheWriteDelay: .seconds(3600)
        )
        engine.reconcile()
        acceptQueuedSaves(engine: engine, transport: transport)
        XCTAssertFalse(engine._test_cachedRecordNames.isEmpty, "Nothing was cached, so nothing was waiting to be written.")

        engine.clearLocalCaches()
        engine.flushPendingCacheWrites()

        XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.appendingPathComponent("record-cache.json").path))
    }

    func testSwitchingICloudAccountsClearsWhatThisDeviceThoughtItHadAlreadyPushed() {
        let fixture = makeFixture(includeIncognito: false)
        let store = StubSyncableStore(state: fixture.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        engine.reconcile()
        acceptQueuedSaves(engine: engine, transport: transport)
        XCTAssertFalse(engine._test_cachedRecordNames.isEmpty, "Nothing was cached, so clearing it below proves nothing.")

        engine.resetForAccountSwitch()

        XCTAssertTrue(
            engine._test_cachedRecordNames.isEmpty,
            "Switching accounts left \(engine._test_cachedRecordNames.count) records cached, so the new account would never receive them."
        )

        transport.reset()
        engine.reconcile()
        XCTAssertTrue(
            transport.savedRecordNames.contains(fixture.realSpace.id.uuidString),
            "After an account switch the document was not re-pushed to the new account."
        )
    }

    // MARK: - CloudKit delegate-callback context

    /// The crash this guards: CKSyncEngine delivers `.accountChange` at startup, `handleEvent` awaits
    /// `refreshAccountStatus()`, that reaches `reconcileAndPush()`, and its unstructured Task awaited
    /// `sendChanges()` while still marked as inside the callback. CloudKit trapped, about a second after launch.
    func testAPushStartedFromInsideADelegateCallbackDoesNotCarryTheCallbackIntoCloudKit() async throws {
        let store = StubSyncableStore(state: makeFixture(includeIncognito: false).state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)
        engine.start()
        await engine.refreshAccountStatus()
        try await settle(milliseconds: 300)
        transport.reset()

        await SimulatedDelegateCallback.$isActive.withValue(true) {
            await engine.refreshAccountStatus()
        }
        await waitUntil(timeout: 3, "the push started from the callback to reach the transport") {
            transport.sendCount > 0
        }

        XCTAssertFalse(transport.sendCallsInsideDelegateCallback.isEmpty, "No push was sent, so nothing was observed.")
        XCTAssertFalse(
            transport.sendCallsInsideDelegateCallback.contains(true),
            "sendChanges ran inside a task that still carried the delegate-callback context. Real CloudKit traps on that, which is a crash at launch."
        )
    }

    func testARetryScheduledFromInsideADelegateCallbackDoesNotCarryTheCallbackIntoCloudKit() async throws {
        let store = StubSyncableStore(state: makeFixture(includeIncognito: false).state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)
        engine.start()
        await engine.refreshAccountStatus()
        try await settle(milliseconds: 300)
        transport.reset()

        let rateLimited = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 1.0])
        SimulatedDelegateCallback.$isActive.withValue(true) {
            engine.handleTopLevelError(rateLimited)
        }
        await waitUntil(timeout: 4, "the scheduled retry to reach the transport") {
            transport.sendCount > 0
        }

        XCTAssertFalse(transport.sendCallsInsideDelegateCallback.isEmpty, "The retry never sent, so nothing was observed.")
        XCTAssertFalse(
            transport.sendCallsInsideDelegateCallback.contains(true),
            "A retry scheduled from a delegate callback sent while still marked as inside it, which traps in real CloudKit."
        )
    }

    func testAnEditMadeWhileAbsorbingAFetchDoesNotPushFromInsideTheDelegateCallback() async throws {
        let fixture = makeFixture(includeIncognito: false)
        let store = StubSyncableStore(state: fixture.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)
        engine.start()
        await engine.refreshAccountStatus()
        try await settle(milliseconds: 300)
        transport.reset()

        await SimulatedDelegateCallback.$isActive.withValue(true) {
            store.applySyncEngineUpdate { $0.spaces[0].name = "Renamed Elsewhere" }
            await engine.refreshNow()
        }
        await waitUntil(timeout: 3, "a push to reach the transport") { transport.sendCount > 0 }

        XCTAssertFalse(transport.fetchCallsInsideDelegateCallback.isEmpty, "refreshNow never fetched.")
        XCTAssertFalse(
            transport.fetchCallsInsideDelegateCallback.contains(true) || transport.sendCallsInsideDelegateCallback.contains(true),
            "refreshNow reached CloudKit from inside the delegate-callback context."
        )
    }

    // MARK: - A large first fetch

    func testALargeFetchReachesTheDocumentOnceWhole() throws {
        let library = makeLargeLibrary(spaceCount: 40, tabsPerSpace: 50)
        let records = recordsAsAnotherDevicePushedThem(library)
        XCTAssertEqual(library.tabs.count, 2_000)
        XCTAssertEqual(library.spaces.reduce(0) { $0 + SidebarTreeFlattening.flatten($1.pinned, spaceID: $1.id).count }, 400)
        XCTAssertGreaterThan(records.count, 4_000, "The other device pushed too little for this to be a large library.")

        let store = StubSyncableStore(state: OrbitState())
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        // every record arrives before what it belongs to: today entries and child folders before their space and parent
        let batches = Self.batches(of: records.sorted { Self.deliveryRank($0) < Self.deliveryRank($1) }, size: 200)
        let clock = ContinuousClock()
        let started = clock.now

        engine.beginFetch()
        for (index, batch) in batches.enumerated() {
            engine.absorbIncoming(modifications: batch, deletions: [])
            if index == batches.count / 2 {
                engine.reconcile()
                XCTAssertTrue(
                    transport.deletedRecordNames.isEmpty && transport.savedRecordNames.isEmpty,
                    "A reconcile halfway through the fetch queued \(transport.deletedRecordNames.count) deletions and \(transport.savedRecordNames.count) saves for records the document had not received yet."
                )
            }
        }
        XCTAssertEqual(store.applyCount, 0, "The document was updated before the fetch finished.")
        engine.finishFetch(completed: true)

        let elapsed = clock.now - started
        XCTAssertEqual(store.applyCount, 1, "A fetch of \(batches.count) batches updated the document \(store.applyCount) times.")
        XCTAssertLessThan(elapsed, .seconds(5), "Applying \(records.count) records took \(elapsed).")

        XCTAssertEqual(store.state.tabs.count, library.tabs.count)
        for space in library.spaces {
            let landed = try XCTUnwrap(store.state.spaces.first { $0.id == space.id }, "Space \(space.name) never landed.")
            XCTAssertEqual(landed.today, space.today, "Today in \(space.name) arrived out of order or incomplete.")
            XCTAssertEqual(landed.pinned, space.pinned, "The pinned folders in \(space.name) lost their nesting or order.")
            XCTAssertEqual(landed.favorites.map(\.id), space.favorites.map(\.id), "Favorites in \(space.name) arrived out of order.")
        }

        engine.reconcile()
        XCTAssertTrue(transport.savedRecordNames.isEmpty, "\(transport.savedRecordNames.count) records just pulled were queued to be pushed straight back.")
        XCTAssertTrue(transport.deletedRecordNames.isEmpty, "\(transport.deletedRecordNames.count) records just pulled were queued for deletion.")
    }

    func testARecordDeletedLaterInTheSameFetchStaysDeletedAndOneRecreatedStaysPresent() throws {
        let library = makeLargeLibrary(spaceCount: 1, tabsPerSpace: 4)
        let records = recordsAsAnotherDevicePushedThem(library)
        let tabs = records.filter { $0.recordType == SyncRecordType.tab }
        let gone = tabs[0].recordID
        let back = tabs[1].recordID

        let store = StubSyncableStore(state: OrbitState())
        let engine = makeEngine(store: store, transport: RecordingSyncTransport())

        // saved again after the deletion: a copy no newer than the deletion would only be a stale one coming back
        let savedAgain = try XCTUnwrap(records.first { $0.recordID == back })
        savedAgain[secure: "clientModifiedAt"] = Date().addingTimeInterval(60) as CKRecordValue

        engine.beginFetch()
        engine.absorbIncoming(modifications: records.filter { $0.recordID != back }, deletions: [])
        engine.absorbIncoming(modifications: [], deletions: [(id: gone, type: SyncRecordType.tab), (id: back, type: SyncRecordType.tab)])
        engine.absorbIncoming(modifications: [savedAgain], deletions: [])
        engine.finishFetch(completed: true)

        XCTAssertNil(store.state.tabs[UUID(uuidString: gone.recordName)!], "A tab deleted after it arrived in the same fetch came back.")
        XCTAssertNotNil(store.state.tabs[UUID(uuidString: back.recordName)!], "A tab saved again after its deletion in the same fetch was lost.")
        XCTAssertEqual(store.applyCount, 1)
    }

    func testTheCachesAreNotWrittenUntilTheFetchHasReachedTheDocument() {
        let library = makeLargeLibrary(spaceCount: 1, tabsPerSpace: 3)
        let records = recordsAsAnotherDevicePushedThem(library)
        let store = StubSyncableStore(state: OrbitState())
        let engine = makeEngine(store: store, transport: RecordingSyncTransport())
        let cacheURL = scratch.appendingPathComponent("record-cache.json")

        engine.beginFetch()
        engine.absorbIncoming(modifications: records, deletions: [])
        engine.flushPendingCacheWrites()
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: cacheURL.path),
            "The record cache was saved naming records the document did not have yet."
        )

        engine.finishFetch(completed: true)
        engine.flushPendingCacheWrites()
        XCTAssertTrue(FileManager.default.fileExists(atPath: cacheURL.path), "The record cache was never saved after the fetch.")
    }

    func testANewDeviceReportsItsFirstFetchAsItArrivesAndWhenItEnds() {
        let library = makeLargeLibrary(spaceCount: 2, tabsPerSpace: 3)
        let records = recordsAsAnotherDevicePushedThem(library)
        let store = StubSyncableStore(state: OrbitState())
        let engine = makeEngine(store: store, transport: RecordingSyncTransport())

        XCTAssertNil(engine.initialFetch, "Progress was reported before sync started.")
        engine.start()
        XCTAssertEqual(engine.initialFetch, InitialFetchProgress(receivedRecordCount: 0, isComplete: false))

        engine.beginFetch()
        engine.absorbIncoming(modifications: Array(records.prefix(5)), deletions: [])
        engine.absorbIncoming(modifications: Array(records.dropFirst(5)), deletions: [])
        XCTAssertEqual(engine.initialFetch, InitialFetchProgress(receivedRecordCount: records.count, isComplete: false))

        engine.finishFetch(completed: true)
        XCTAssertEqual(engine.initialFetch, InitialFetchProgress(receivedRecordCount: records.count, isComplete: true))
        XCTAssertEqual(store.state.spaces.count, library.spaces.count)

        engine.flushPendingCacheWrites()
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: scratch.appendingPathComponent("initial-fetch-pending").path),
            "The first fetch finished but the next launch would still treat this device as new."
        )
    }

    func testADeviceThatHasSyncedBeforeReportsNoFirstFetch() {
        let fixture = makeFixture(includeIncognito: false)
        let store = StubSyncableStore(state: fixture.state)
        let firstTransport = RecordingSyncTransport()
        let first = makeEngine(store: store, transport: firstTransport)
        first.reconcile()
        acceptQueuedSaves(engine: first, transport: firstTransport)
        first.flushPendingCacheWrites()
        XCTAssertFalse(first._test_cachedRecordNames.isEmpty, "Nothing was cached, so the second engine proves nothing.")

        let engine = makeEngine(store: store, transport: RecordingSyncTransport())
        engine.start()

        XCTAssertNil(engine.initialFetch, "A device with sync caches was told it is downloading iCloud for the first time.")
    }

    func testANewInstallHoldsItsDefaultSpaceUntilICloudAnswersThenDropsItForTheUsersOwn() async throws {
        let bootstrapped = makeFirstRunState()
        let firstRun = try XCTUnwrap(CloudSyncEngine.firstRunBootstrap(in: bootstrapped), "The fresh install's state was not recognised as the first-run default.")
        let library = makeLargeLibrary(spaceCount: 3, tabsPerSpace: 4)
        let records = recordsAsAnotherDevicePushedThem(library)

        let store = StubSyncableStore(state: bootstrapped)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)
        var queuedBeforeFetch: Set<String>?
        transport.onFetch = {
            if queuedBeforeFetch == nil { queuedBeforeFetch = transport.savedRecordNames }
            engine.absorbIncoming(modifications: records, deletions: [])
        }

        engine.start()
        await engine.refreshAccountStatus()
        await waitUntil(timeout: 3, "the first fetch to finish") { engine.initialFetch?.isComplete == true }
        try await settle(milliseconds: 200)

        XCTAssertEqual(queuedBeforeFetch, Set<String>(), "The default space was queued for upload before iCloud was asked what it holds.")
        XCTAssertFalse(store.state.spaces.contains { $0.id == firstRun.spaceID }, "The untouched default space survived next to the user's own.")
        XCTAssertFalse(store.state.profiles.contains { $0.id == firstRun.profileID }, "The untouched default profile survived next to the user's own.")
        XCTAssertEqual(Set(store.state.spaces.map(\.id)), Set(library.spaces.map(\.id)))
        XCTAssertEqual(store.state.activeSpaceID, library.spaces.min { $0.order < $1.order }?.id)
        XCTAssertFalse(
            transport.savedRecordNames.contains(firstRun.spaceID.uuidString) || transport.savedRecordNames.contains(firstRun.profileID.uuidString),
            "The default space or profile was uploaded and would appear as a duplicate on the user's other devices."
        )
        XCTAssertEqual(engine.initialFetch?.receivedRecordCount, records.count)
    }

    // an empty zone may be one another device is still refilling, so the untouched default waits for a real change
    func testANewInstallFacingAnEmptyICloudUploadsItsDefaultSpaceOnlyOnceItIsChanged() async throws {
        let bootstrapped = makeFirstRunState()
        let firstRun = try XCTUnwrap(CloudSyncEngine.firstRunBootstrap(in: bootstrapped))
        let store = StubSyncableStore(state: bootstrapped)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)
        var queuedBeforeFetch: Set<String>?
        transport.onFetch = {
            if queuedBeforeFetch == nil { queuedBeforeFetch = transport.savedRecordNames }
        }

        engine.start()
        await engine.refreshAccountStatus()
        await waitUntil(timeout: 3, "the first fetch to finish") { engine.initialFetch?.isComplete == true }
        try await settle(milliseconds: 200)
        engine.reconcile()

        XCTAssertEqual(queuedBeforeFetch, Set<String>(), "The default space was queued before the first fetch.")
        XCTAssertTrue(store.state.spaces.contains { $0.id == firstRun.spaceID }, "The only space this device has was dropped.")
        XCTAssertFalse(
            transport.savedRecordNames.contains(firstRun.spaceID.uuidString) || transport.savedRecordNames.contains(firstRun.profileID.uuidString),
            "An untouched first-run default went up while iCloud's real data could still be on its way."
        )

        store.applySyncEngineUpdate { $0.spaces[0].name = "Mine" }
        engine.reconcile()
        XCTAssertTrue(transport.savedRecordNames.contains(firstRun.spaceID.uuidString), "The default space never went up once it was changed.")
        XCTAssertTrue(transport.savedRecordNames.contains(firstRun.profileID.uuidString))
    }

    func testANewInstallTheUserHasAlreadyChangedIsNotHeldBack() async throws {
        var edited = makeFirstRunState()
        edited.spaces[0].name = "My Space"
        XCTAssertNil(CloudSyncEngine.firstRunBootstrap(in: edited), "A renamed default space still counted as untouched.")
        let store = StubSyncableStore(state: edited)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)

        engine.start()
        await engine.refreshAccountStatus()
        await waitUntil(timeout: 3, "the edited space to be queued") {
            transport.savedRecordNames.contains(edited.spaces[0].id.uuidString)
        }
        XCTAssertEqual(transport.fetchCount, 0, "A device with the user's own changes waited on a fetch before pushing them.")
    }

    // MARK: - Pinned tabs and their sidebar rows

    func testAFolderOfPinnedTabsRoundTripsWithSeparateTabAndRowRecords() throws {
        let library = makePinnedFolderLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)
        let zone = FakeCloudKitZone()

        engine.reconcile()
        zone.sendQueuedChanges(from: transport, to: engine)

        XCTAssertEqual(zone.records[library.folder.id.uuidString]?.recordType, SyncRecordType.sidebarNode, "The folder row was not pushed under its own id.")
        var pinnedNames: Set<String> = [library.folder.id.uuidString]
        for tab in library.tabs {
            let tabName = tab.id.uuidString
            let rowName = SidebarNodeRecordName.make(pinnedTabID: tab.id)
            pinnedNames.formUnion([tabName, rowName])
            XCTAssertNotEqual(tabName, rowName, "A pinned tab's row shares its name with the tab's own record.")
            XCTAssertEqual(zone.records[tabName]?.recordType, SyncRecordType.tab, "The pinned tab's own record is missing or has the wrong type.")
            XCTAssertEqual(zone.records[rowName]?.recordType, SyncRecordType.pinnedTabRow, "The pinned tab's sidebar row is missing or has the wrong type.")
            XCTAssertEqual(zone.records[rowName]?[secure: "parentID"] as? String, library.folder.id.uuidString, "The row does not name its folder.")
            XCTAssertEqual(engine._test_cachedRecordTypes[tabName], SyncRecordType.tab)
            XCTAssertEqual(engine._test_cachedRecordTypes[rowName], SyncRecordType.pinnedTabRow)
        }

        let receiver = StubSyncableStore(state: OrbitState())
        let receiverTransport = RecordingSyncTransport()
        let receiverEngine = CloudSyncEngine(
            store: receiver, transport: receiverTransport,
            rootDirectory: scratch.appendingPathComponent("Receiver", isDirectory: true)
        )
        receiverEngine.absorbIncoming(modifications: Array(zone.records.values), deletions: [])

        let space = try XCTUnwrap(receiver.state.spaces.first { $0.id == library.space.id }, "The space did not arrive.")
        XCTAssertEqual(space.pinned, library.space.pinned, "The folder and its pinned tabs did not survive the round trip.")
        XCTAssertEqual(Set(receiver.state.tabs.keys), Set(library.tabs.map(\.id)), "A pinned tab did not arrive.")

        receiverEngine.reconcile()
        XCTAssertTrue(
            receiverTransport.savedRecordNames.isDisjoint(with: pinnedNames),
            "Pulled pinned records were pushed straight back: \(receiverTransport.savedRecordNames.intersection(pinnedNames).sorted())"
        )
    }

    func testALegacyRowHoldingAPinnedTabsNameIsReplacedByTheTabAndItsOwnRow() throws {
        let library = makePinnedFolderLibrary()
        let legacyTab = library.tabs[0]
        let legacyName = legacyTab.id.uuidString
        let zone = FakeCloudKitZone()
        // an older build's row won the name both records shared, so iCloud has no Tab record for this tab
        let legacyRow = legacyPinnedTabRow(tabID: legacyTab.id, spaceID: library.space.id, parentID: library.folder.id, order: 0)
        zone.store(legacyRow)

        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)
        engine.absorbIncoming(modifications: [legacyRow], deletions: [])
        XCTAssertEqual(engine._test_cachedRecordTypes[legacyName], SyncRecordType.sidebarNode, "The premise is gone: the cache does not hold the legacy row.")

        engine.reconcile()
        zone.sendQueuedChanges(from: transport, to: engine)

        XCTAssertTrue(transport.deletedRecordNames.contains(legacyName), "The legacy row was never deleted, so the tab's record can never be saved.")
        XCTAssertNil(engine.lastProblem, "Healing the legacy row surfaced a sync problem.")
        for tab in library.tabs {
            let tabName = tab.id.uuidString
            let rowName = SidebarNodeRecordName.make(pinnedTabID: tab.id)
            XCTAssertEqual(zone.records[tabName]?.recordType, SyncRecordType.tab, "The tab's own record was not restored under its id.")
            XCTAssertEqual(zone.records[tabName]?[secure: "url"] as? String, tab.url.absoluteString)
            XCTAssertEqual(zone.records[rowName]?.recordType, SyncRecordType.pinnedTabRow, "The tab's row was not saved under its own name.")
            XCTAssertEqual(zone.records[rowName]?[secure: "parentID"] as? String, library.folder.id.uuidString)
            XCTAssertEqual(engine._test_cachedRecordTypes[tabName], SyncRecordType.tab)
            XCTAssertEqual(engine._test_cachedRecordTypes[rowName], SyncRecordType.pinnedTabRow)
        }
        XCTAssertEqual(store.state.spaces.first?.pinned, library.space.pinned, "The healed tab left its folder.")
        XCTAssertNotNil(store.state.tabs[legacyTab.id])
        XCTAssertFalse(engine._test_isTombstoned(legacyName), "The tab was tombstoned while its stale row was replaced.")

        // another device that held the legacy row receives the healed records and then the row's deletion
        let other = StubSyncableStore(state: OrbitState())
        let otherEngine = CloudSyncEngine(
            store: other, transport: RecordingSyncTransport(),
            rootDirectory: scratch.appendingPathComponent("OtherDevice", isDirectory: true)
        )
        otherEngine.absorbIncoming(modifications: [legacyRow], deletions: [])
        otherEngine.absorbIncoming(modifications: Array(zone.records.values), deletions: [])
        otherEngine.absorbIncoming(
            modifications: [],
            deletions: [(id: CloudSyncEngine.recordID(SyncRecordType.sidebarNode, name: legacyName), type: SyncRecordType.sidebarNode)]
        )
        let otherSpace = try XCTUnwrap(other.state.spaces.first { $0.id == library.space.id })
        XCTAssertEqual(otherSpace.pinned, library.space.pinned, "Deleting the stale row took the tab out of its folder on another device.")
        XCTAssertNotNil(other.state.tabs[legacyTab.id], "Deleting the stale row deleted the tab on another device.")
        XCTAssertEqual(otherEngine._test_cachedRecordTypes[legacyName], SyncRecordType.tab, "Deleting the stale row dropped the tab's own cached record.")
        XCTAssertFalse(otherEngine._test_isTombstoned(legacyName))
    }

    func testALegacyTabRowNamedWithTheTabsOwnIDStillPlacesTheTabInItsFolder() throws {
        let library = makePinnedFolderLibrary()
        let tab = library.tabs[1]
        var state = library.state
        state.spaces[0].pinned = []
        let store = StubSyncableStore(state: state)
        let engine = makeEngine(store: store, transport: RecordingSyncTransport())

        let legacyRow = legacyPinnedTabRow(tabID: tab.id, spaceID: library.space.id, parentID: library.folder.id, order: 0)
        let decoded = try XCTUnwrap(SyncRecordMapping.sidebarNode(from: legacyRow), "A plain-uuid tab row no longer decodes.")
        XCTAssertEqual(decoded.id, tab.id)
        XCTAssertEqual(decoded.kind, .tab)

        let folderRow = SyncRecordMapping.sidebarNodeRecord(
            from: FlatSidebarNode(
                id: library.folder.id, spaceID: library.space.id, parentID: nil, order: 0, kind: .folder,
                name: library.folder.name, isExpanded: library.folder.isExpanded, icon: nil, iconIsEmoji: false
            ),
            clientModifiedAt: Date(timeIntervalSince1970: 1_700_000_900), existing: nil
        )
        XCTAssertEqual(folderRow.recordID.recordName, library.folder.id.uuidString, "A folder row must keep its own uuid as its name.")

        engine.absorbIncoming(modifications: [folderRow, legacyRow], deletions: [])

        let space = try XCTUnwrap(store.state.spaces.first)
        guard case .folder(let folder)? = space.pinned.first else {
            return XCTFail("The folder did not arrive: \(space.pinned)")
        }
        XCTAssertEqual(folder.id, library.folder.id)
        XCTAssertEqual(folder.children, [.tab(tab.id)], "The legacy row did not place its tab in the folder.")
    }

    func testDeletingAPinnedTabRemovesBothItsRecordsAndUnpinningRemovesOnlyItsRow() {
        let library = makePinnedFolderLibrary()
        let (unpinned, deleted) = (library.tabs[0], library.tabs[1])
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store: store, transport: transport)
        let zone = FakeCloudKitZone()
        engine.reconcile()
        zone.sendQueuedChanges(from: transport, to: engine)

        store.applySyncEngineUpdate { state in
            state.spaces[0].pinned = [.folder(Folder(
                id: library.folder.id, name: library.folder.name, isExpanded: library.folder.isExpanded,
                children: [.tab(deleted.id)]
            ))]
            state.spaces[0].today = [unpinned.id]
            state.tabs[unpinned.id]?.section = .today
        }
        engine.reconcile()
        let unpinnedRow = SidebarNodeRecordName.make(pinnedTabID: unpinned.id)
        XCTAssertTrue(transport.deletedRecordNames.contains(unpinnedRow), "Unpinning did not delete the tab's row.")
        XCTAssertFalse(transport.deletedRecordNames.contains(unpinned.id.uuidString), "Unpinning deleted the tab's own record.")
        zone.sendQueuedChanges(from: transport, to: engine)
        XCTAssertNil(zone.records[unpinnedRow])
        XCTAssertEqual(zone.records[unpinned.id.uuidString]?.recordType, SyncRecordType.tab)
        XCTAssertEqual(zone.records[unpinned.id.uuidString]?[secure: "section"] as? String, TabSection.today.rawValue)
        XCTAssertTrue(engine._test_isTombstoned(unpinnedRow))
        XCTAssertFalse(engine._test_isTombstoned(unpinned.id.uuidString), "Unpinning tombstoned a tab that still exists.")

        store.applySyncEngineUpdate { state in
            state.spaces[0].pinned = [.folder(Folder(
                id: library.folder.id, name: library.folder.name, isExpanded: library.folder.isExpanded
            ))]
            state.tabs.removeValue(forKey: deleted.id)
        }
        engine.reconcile()
        let deletedRow = SidebarNodeRecordName.make(pinnedTabID: deleted.id)
        XCTAssertTrue(transport.deletedRecordNames.contains(deleted.id.uuidString), "Deleting a pinned tab left its Tab record.")
        XCTAssertTrue(transport.deletedRecordNames.contains(deletedRow), "Deleting a pinned tab left its row.")
        zone.sendQueuedChanges(from: transport, to: engine)
        XCTAssertNil(zone.records[deleted.id.uuidString])
        XCTAssertNil(zone.records[deletedRow])
        XCTAssertEqual(zone.records[library.folder.id.uuidString]?.recordType, SyncRecordType.sidebarNode, "The emptied folder was deleted with its tab.")
    }

    private struct PinnedFolderLibrary {
        var state: OrbitState
        var space: Space
        var folder: Folder
        var tabs: [Tab]
    }

    private func makePinnedFolderLibrary() -> PinnedFolderLibrary {
        let profile = Profile(name: "Personal", createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        var space = Space(name: "Work", profileID: profile.id, createdAt: Date(timeIntervalSince1970: 1_700_000_100))
        let tabs = (0..<2).map { index in
            Tab(
                spaceID: space.id, section: .pinned,
                url: URL(string: "https://example.com/pinned/\(index)")!, title: "Pinned \(index)",
                lastAccessedAt: Date(timeIntervalSince1970: 1_700_000_300 + Double(index)),
                createdAt: Date(timeIntervalSince1970: 1_700_000_200 + Double(index))
            )
        }
        let folder = Folder(name: "Reading", isExpanded: false, children: tabs.map { .tab($0.id) })
        space.pinned = [.folder(folder)]
        var state = OrbitState()
        state.profiles = [profile]
        state.spaces = [space]
        for tab in tabs { state.tabs[tab.id] = tab }
        return PinnedFolderLibrary(state: state, space: space, folder: folder, tabs: tabs)
    }

    // the row older builds wrote, named with the tab's own uuid
    private func legacyPinnedTabRow(tabID: TabID, spaceID: SpaceID, parentID: UUID, order: Int) -> CKRecord {
        let record = CKRecord(
            recordType: SyncRecordType.sidebarNode,
            recordID: CloudSyncEngine.recordID(SyncRecordType.sidebarNode, name: tabID.uuidString)
        )
        return SyncRecordMapping.sidebarNodeRecord(
            from: FlatSidebarNode(id: tabID, spaceID: spaceID, parentID: parentID, order: order, kind: .tab),
            clientModifiedAt: Date(timeIntervalSince1970: 1_700_000_900),
            existing: record
        )
    }

    // MARK: - Helpers

    @discardableResult
    private func acceptQueuedSaves(engine: CloudSyncEngine, transport: RecordingSyncTransport) -> [CKRecord] {
        let accepted = transport.savedRecordNames.compactMap { name in
            engine.buildRecordForSave(recordID: CKRecord.ID(recordName: name, zoneID: CloudSyncEngine.zoneID))
        }
        engine.notePushSucceeded(savedRecords: accepted, deletedRecordIDs: [])
        return accepted
    }

    private func makeFirstRunState() -> OrbitState {
        let stateStore = StateStore(rootDirectory: scratch.appendingPathComponent("FirstRun", isDirectory: true), maxBackups: 1)
        return BrowserStore(stateStore: stateStore, autoArchiveInterval: nil).state
    }

    private func makeLargeLibrary(spaceCount: Int, tabsPerSpace: Int) -> OrbitState {
        let profile = Profile(name: "Personal", createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        var state = OrbitState()
        state.profiles = [profile]
        for spaceIndex in 0..<spaceCount {
            var space = Space(
                name: "Space \(spaceIndex)", profileID: profile.id, order: spaceIndex,
                createdAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(spaceIndex))
            )
            for tabIndex in 0..<tabsPerSpace {
                let tab = Tab(
                    spaceID: space.id, section: .today,
                    url: URL(string: "https://example.com/\(spaceIndex)/\(tabIndex)")!, title: "Page \(tabIndex)",
                    lastAccessedAt: Date(timeIntervalSince1970: 1_700_100_000 + Double(tabIndex)),
                    createdAt: Date(timeIntervalSince1970: 1_700_000_500 + Double(tabIndex))
                )
                state.tabs[tab.id] = tab
                space.today.append(tab.id)
            }
            space.pinned = (0..<2).map { group in
                SidebarNode.folder(Folder(name: "Group \(group)", children: (0..<4).map { shelf in
                    SidebarNode.folder(Folder(name: "Shelf \(group).\(shelf)"))
                }))
            }
            space.favorites = (0..<5).map { index in
                Favorite(url: URL(string: "https://favorite\(index).example/\(spaceIndex)")!, title: "Favorite \(index)")
            }
            state.spaces.append(space)
        }
        return state
    }

    // the records another device builds when it pushes this document
    private func recordsAsAnotherDevicePushedThem(_ state: OrbitState) -> [CKRecord] {
        let store = StubSyncableStore(state: state)
        let transport = RecordingSyncTransport()
        let source = CloudSyncEngine(
            store: store, transport: transport,
            rootDirectory: scratch.appendingPathComponent("OtherDevice-\(UUID().uuidString)", isDirectory: true)
        )
        source.reconcile()
        return withExtendedLifetime(store) {
            transport.savedRecordNames.compactMap { name in
                source.buildRecordForSave(recordID: CKRecord.ID(recordName: name, zoneID: CloudSyncEngine.zoneID))
            }
        }
    }

    private static func deliveryRank(_ record: CKRecord) -> Int {
        switch record.recordType {
        case SyncRecordType.todayEntry: return 0
        case SyncRecordType.sidebarNode: return record[secure: "parentID"] == nil ? 2 : 1
        case SyncRecordType.tab: return 3
        case SyncRecordType.favorite: return 4
        case SyncRecordType.space: return 5
        default: return 6
        }
    }

    private static func batches(of records: [CKRecord], size: Int) -> [[CKRecord]] {
        stride(from: 0, to: records.count, by: size).map { Array(records[$0..<min($0 + size, records.count)]) }
    }

    private func waitUntil(
        timeout: TimeInterval,
        _ what: String,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Timed out after \(timeout)s waiting for \(what).", file: file, line: line)
    }

    private func settle(milliseconds: Int) async throws {
        try await Task.sleep(for: .milliseconds(milliseconds))
    }
}

@MainActor
final class SyncDuplicateIDMergeTests: XCTestCase {

    func testMergingFavoritesWithARepeatedIDDoesNotTrapAndKeepsTheFirst() {
        let spaceID = UUID()
        let repeated = UUID()
        let url = URL(string: "https://example.com")!
        var space = Space(
            id: spaceID, name: "S", profileID: UUID(),
            favorites: [Favorite(id: repeated, url: url, title: "first"), Favorite(id: repeated, url: url, title: "second")]
        )
        let pulled = FlatFavorite(favorite: Favorite(id: UUID(), url: url, title: "new"), spaceID: spaceID, order: 0)

        CloudSyncEngine.mergeFavorites(into: &space, pulled: [pulled], deletedIDs: [], tombstoned: [])

        XCTAssertTrue(space.favorites.contains { $0.title == "new" })
        XCTAssertTrue(space.favorites.filter { $0.id == repeated }.allSatisfy { $0.title == "first" })
    }

    func testMergingThePinnedTreeWithARepeatedIDDoesNotTrap() {
        let spaceID = UUID()
        let repeated = UUID()
        let incoming = UUID()
        var space = Space(id: spaceID, name: "S", profileID: UUID(), pinned: [.tab(repeated), .tab(repeated)])
        let node = FlatSidebarNode(id: incoming, spaceID: spaceID, parentID: nil, order: 0, kind: .tab)

        CloudSyncEngine.mergePinnedTree(into: &space, pulledNodes: [node], deletedIDs: [], tombstoned: [])

        XCTAssertTrue(space.pinned.contains { $0.id == incoming })
    }
}

@MainActor
final class SyncOrderedMergeTests: XCTestCase {

    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
    }

    func testTheLinearMergePlacesEveryIDExactlyWhereTheInsertionMergeDid() {
        var generator = SeededGenerator(state: 0x5EED)
        for round in 0..<2_000 {
            let universe = Array(0..<Int.random(in: 0...24, using: &generator))
            var remote = universe.filter { _ in Bool.random(using: &generator) }.shuffled(using: &generator)
            if let repeated = remote.randomElement(using: &generator), round % 5 == 0 {
                remote.insert(repeated, at: Int.random(in: 0...remote.count, using: &generator))
            }
            let local = universe.filter { _ in Bool.random(using: &generator) }.shuffled(using: &generator)
            let tombstoned = Set(universe.filter { _ in Int.random(in: 0..<6, using: &generator) == 0 })

            let linear = SyncMerge.mergeOrderedIDs(remoteOrder: remote, localOrder: local, tombstoned: tombstoned)
            let insertion = SyncMerge.mergeOrderedIDsByInsertion(remoteOrder: remote, localOrder: local, tombstoned: tombstoned)
            XCTAssertEqual(linear, insertion, "remote \(remote), local \(local), tombstoned \(tombstoned.sorted())")
        }
    }

    func testALocalListThatRepeatsAnIDMergesAsItAlwaysHas() {
        let remote = [1, 2, 3]
        let local = [4, 2, 4, 5]
        XCTAssertEqual(
            SyncMerge.mergeOrderedIDs(remoteOrder: remote, localOrder: local),
            SyncMerge.mergeOrderedIDsByInsertion(remoteOrder: remote, localOrder: local)
        )
    }

    func testMergingThousandsOfLocalOnlyIDsIsFast() {
        let remote = Array(stride(from: 0, to: 16_000, by: 2))
        let local = Array(0..<16_000)
        let clock = ContinuousClock()
        let started = clock.now

        let merged = SyncMerge.mergeOrderedIDs(remoteOrder: remote, localOrder: local)

        XCTAssertLessThan(clock.now - started, .seconds(1))
        XCTAssertEqual(merged, local, "Each local-only id should sit right after its local predecessor.")
    }
}

final class SyncCacheWriterTests: XCTestCase {

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.lock(); value += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    }

    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrbitAppTests-SyncCacheWriter-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
        super.tearDown()
    }

    func testWorkThatHasToComeLastFollowsASaveQueuedAfterItsFirstRequest() throws {
        let writer = SyncCacheWriter()
        let (whole, changes) = (directory.appendingPathComponent("whole"), directory.appendingPathComponent("changes"))
        let order = directory.appendingPathComponent("order")
        try Data().write(to: order)
        func note(_ text: String) -> @Sendable () -> Void {
            { try? ((String(contentsOf: order, encoding: .utf8)) + text).write(to: order, atomically: true, encoding: .utf8) }
        }
        let gate = DispatchSemaphore(value: 0)
        writer.perform(for: directory.appendingPathComponent("busy")) { gate.wait() }
        writer.perform(for: changes, last: true, note("early "))
        writer.perform(for: whole, note("save "))
        writer.perform(for: changes, last: true, note("compact"))
        gate.signal()
        writer.flush()
        XCTAssertEqual(try String(contentsOf: order, encoding: .utf8), "save compact")
    }

    /// Occupies the writer's queue until `release()` so later requests pile up behind it.
    private func blockWriter(_ writer: SyncCacheWriter) -> () -> Void {
        let started = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        writer.write(to: directory.appendingPathComponent("blocker.json")) {
            started.signal()
            gate.wait()
            return Data("blocker".utf8)
        }
        started.wait()
        return { gate.signal() }
    }

    func testAnOlderWriteNeverOvertakesALaterDelete() {
        let writer = SyncCacheWriter()
        let target = directory.appendingPathComponent("record-cache.json")
        let release = blockWriter(writer)

        writer.write(to: target) { Data("old".utf8) }
        writer.remove([target])
        release()
        writer.flush()

        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }

    func testAWriteRequestedAfterADeleteSurvivesIt() throws {
        let writer = SyncCacheWriter()
        let target = directory.appendingPathComponent("record-cache.json")
        let release = blockWriter(writer)

        writer.write(to: target) { Data("old".utf8) }
        writer.remove([target])
        writer.write(to: target) { Data("new".utf8) }
        release()
        writer.flush()

        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "new")
    }

    func testQueuedWritesToOneFileCoalesceToTheNewestSnapshot() throws {
        let writer = SyncCacheWriter()
        let target = directory.appendingPathComponent("record-cache.json")
        let encoded = Counter()
        let release = blockWriter(writer)

        for generation in 1...5 {
            writer.write(to: target) {
                encoded.increment()
                return Data("\(generation)".utf8)
            }
        }
        release()
        writer.flush()

        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "5")
        XCTAssertEqual(encoded.count, 1, "Superseded snapshots were still encoded and written.")
    }

    func testWritesToDifferentFilesAreAllPerformed() throws {
        let writer = SyncCacheWriter()
        let first = directory.appendingPathComponent("a.json")
        let second = directory.appendingPathComponent("b.json")

        writer.write(to: first) { Data("a".utf8) }
        writer.write(to: second) { Data("b".utf8) }
        writer.flush()

        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "a")
        XCTAssertEqual(try String(contentsOf: second, encoding: .utf8), "b")
    }
}

// MARK: - Test doubles

/// Stands in for the task-local CloudKit sets while it runs a `CKSyncEngineDelegate` callback. CKSyncEngine
/// checks it on every `fetchChanges` and `sendChanges` and, finding it set, traps with "BUG IN CLIENT OF
/// CLOUDKIT: Cannot await a call into CKSyncEngine from within a delegate callback". An unstructured `Task`
/// inherits its creator's task-locals, so any push started from inside a callback carries the marker with it.
enum SimulatedDelegateCallback {
    @TaskLocal static var isActive = false
}

@MainActor
final class CloudSyncSendQueueTests: XCTestCase {
    // a launch inherits the engine's queue from the last one but not its content; those saves must not block the
    // ones that have content, and must leave the queue so a reconcile can queue them again if they still need to go.
    func testSavesWithNoContentAreSetAsideAndDoNotBlockTheRest() {
        let zone = CKRecordZone.ID(zoneName: "OrbitState")
        let stale = (0..<250).map { CKSyncEngine.PendingRecordZoneChange.saveRecord(CKRecord.ID(recordName: "stale-\($0)", zoneID: zone)) }
        let pin = CKSyncEngine.PendingRecordZoneChange.saveRecord(CKRecord.ID(recordName: "pin-\(UUID().uuidString)", zoneID: zone))
        let delete = CKSyncEngine.PendingRecordZoneChange.deleteRecord(CKRecord.ID(recordName: "gone", zoneID: zone))
        let queue = stale + [pin, delete]

        let plan = CloudSyncEngine.partitionForSend(
            queue, hasPayload: { $0.hasPrefix("pin-") }, isWanted: { _ in false }, isUploaded: { _ in false }, serverHolds: { _ in false }
        )

        XCTAssertEqual(plan.batch, [delete, pin])
        XCTAssertEqual(plan.dropped.count, 250)
        XCTAssertTrue(plan.dropped.allSatisfy { if case .saveRecord(let id) = $0 { id.recordName.hasPrefix("stale-") } else { false } })
    }
}

// the review of sync's deletes, ordering, push bookkeeping, zone loss and recovery, and the upgrade from older builds
@MainActor
final class CloudSyncReviewFixTests: XCTestCase {

    private var scratch: URL!
    private var defaultsSuiteName: String!
    private var scratchDefaults: UserDefaults!

    override func setUp() {
        super.setUp()
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrbitAppTests-SyncReview-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defaultsSuiteName = "OrbitAppTests-SyncReview-\(UUID().uuidString)"
        scratchDefaults = UserDefaults(suiteName: defaultsSuiteName)
        SyncPreferences.defaults = scratchDefaults
    }

    override func tearDown() {
        SyncPreferences.defaults = OrbitDefaults.standard
        scratchDefaults.removePersistentDomain(forName: defaultsSuiteName)
        try? FileManager.default.removeItem(at: scratch)
        scratchDefaults = nil
        defaultsSuiteName = nil
        scratch = nil
        super.tearDown()
    }

    // MARK: - Fixtures

    private struct Library {
        var state: OrbitState
        var profile: Profile
        var space: Space
        var todayTabs: [Tab]
        var folder: Folder
        var pinnedTabs: [Tab]
    }

    private func makeLibrary() -> Library {
        let profile = Profile(name: "Personal", createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        var space = Space(name: "Work", profileID: profile.id, createdAt: Date(timeIntervalSince1970: 1_700_000_100))
        let todayTabs = (0..<4).map { index in
            Tab(
                spaceID: space.id, section: .today,
                url: URL(string: "https://example.com/today/\(index)")!, title: "Today \(index)",
                lastAccessedAt: Date(timeIntervalSince1970: 1_700_000_400 + Double(index)),
                createdAt: Date(timeIntervalSince1970: 1_700_000_300 + Double(index))
            )
        }
        let pinnedTabs = (0..<2).map { index in
            Tab(
                spaceID: space.id, section: .pinned,
                url: URL(string: "https://example.com/pinned/\(index)")!, title: "Pinned \(index)",
                lastAccessedAt: Date(timeIntervalSince1970: 1_700_000_600 + Double(index)),
                createdAt: Date(timeIntervalSince1970: 1_700_000_500 + Double(index))
            )
        }
        let folder = Folder(name: "Reading", children: pinnedTabs.map { .tab($0.id) })
        space.today = todayTabs.map(\.id)
        space.pinned = [.folder(folder)]
        space.favorites = (0..<5).map { index in
            Favorite(url: URL(string: "https://favorite\(index).example")!, title: "Favorite \(index)")
        }
        var state = OrbitState()
        state.profiles = [profile]
        state.spaces = [space]
        for tab in todayTabs + pinnedTabs { state.tabs[tab.id] = tab }
        return Library(state: state, profile: profile, space: space, todayTabs: todayTabs, folder: folder, pinnedTabs: pinnedTabs)
    }

    private func makeEngine(_ store: StubSyncableStore, _ transport: RecordingSyncTransport, root: URL? = nil) -> CloudSyncEngine {
        CloudSyncEngine(store: store, transport: transport, rootDirectory: root ?? scratch, pushDebounce: .milliseconds(20))
    }

    private func startedEngine(_ store: StubSyncableStore, _ transport: RecordingSyncTransport) async throws -> CloudSyncEngine {
        let engine = makeEngine(store, transport)
        engine.start()
        await engine.refreshAccountStatus()
        try await Task.sleep(for: .milliseconds(80))
        return engine
    }

    // the records the engine has queued, built and reported saved, as if iCloud had taken them
    @discardableResult
    private func accept(_ engine: CloudSyncEngine, _ transport: RecordingSyncTransport) -> [String: CKRecord] {
        let records = transport.savedRecordNames.compactMap { name in
            engine.buildRecordForSave(recordID: CloudSyncEngine.recordID("", name: name))
        }
        engine.notePushSucceeded(savedRecords: records, deletedRecordIDs: [])
        return Dictionary(records.map { ($0.recordID.recordName, $0) }, uniquingKeysWith: { _, new in new })
    }

    // the records another device builds when it pushes this document
    private func recordsPushed(by state: OrbitState) -> [CKRecord] {
        let store = StubSyncableStore(state: state)
        let transport = RecordingSyncTransport()
        let source = CloudSyncEngine(
            store: store, transport: transport,
            rootDirectory: scratch.appendingPathComponent("Source-\(UUID().uuidString)", isDirectory: true)
        )
        source.reconcile()
        return withExtendedLifetime(store) {
            transport.savedRecordNames.compactMap { name in
                source.buildRecordForSave(recordID: CloudSyncEngine.recordID("", name: name))
            }
        }
    }

    private func id(_ name: String) -> CKRecord.ID { CloudSyncEngine.recordID("", name: name) }

    private func saveCount(of name: String, in transport: RecordingSyncTransport) -> Int {
        transport.addedRecordZoneChanges.filter { if case .saveRecord(let id) = $0 { id.recordName == name } else { false } }.count
    }

    private func deleteCount(of name: String, in transport: RecordingSyncTransport) -> Int {
        transport.addedRecordZoneChanges.filter { if case .deleteRecord(let id) = $0 { id.recordName == name } else { false } }.count
    }

    private func removeTodayTab(_ tabID: TabID, from store: StubSyncableStore) {
        store.applySyncEngineUpdate { state in
            state.tabs.removeValue(forKey: tabID)
            state.spaces[0].today.removeAll { $0 == tabID }
        }
    }

    // MARK: - 1. A local delete is not undone by a fetched copy

    func testAFetchedCopyOfARecordDeletedHereDoesNotBringItBack() {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        engine.reconcile()
        let uploaded = accept(engine, transport)
        let gone = library.todayTabs[1]
        let entryName = TodayEntryRecordName.make(spaceID: library.space.id, tabID: gone.id)
        let staleCopies = [uploaded[gone.id.uuidString], uploaded[entryName]].compactMap { $0 }
        XCTAssertEqual(staleCopies.count, 2, "The premise is gone: the tab and its Today row were not uploaded.")

        removeTodayTab(gone.id, from: store)
        engine.reconcile()
        XCTAssertTrue(transport.deletedRecordNames.contains(gone.id.uuidString))
        XCTAssertTrue(engine._test_pendingDeleteNames.contains(gone.id.uuidString))

        engine.absorbIncoming(modifications: staleCopies, deletions: [])

        XCTAssertNil(store.state.tabs[gone.id], "A fetched copy brought back a tab deleted here before the delete reached iCloud.")
        XCTAssertFalse(store.state.spaces[0].today.contains(gone.id), "The deleted tab came back into Today.")
        XCTAssertFalse(engine._test_cachedRecordNames.contains(gone.id.uuidString), "The fetched copy was recorded as uploaded again.")
        transport.reset()
        engine.reconcile()
        XCTAssertFalse(transport.savedRecordNames.contains(gone.id.uuidString), "The deleted tab was queued to be saved again.")
    }

    func testPendingDeletesSurviveARelaunchAndAreQueuedAgain() {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        engine.reconcile()
        accept(engine, transport)
        let gone = library.todayTabs[2]
        removeTodayTab(gone.id, from: store)
        engine.reconcile()
        engine.flushPendingCacheWrites()

        let relaunched = RecordingSyncTransport()
        let next = makeEngine(store, relaunched)
        XCTAssertTrue(next._test_pendingDeleteNames.contains(gone.id.uuidString), "The pending delete was not kept on disk.")
        next.start()

        XCTAssertTrue(relaunched.deletedRecordNames.contains(gone.id.uuidString), "The pending delete was not queued again at launch.")
        next.absorbIncoming(modifications: recordsPushed(by: library.state).filter { $0.recordID.recordName == gone.id.uuidString }, deletions: [])
        XCTAssertNil(store.state.tabs[gone.id], "After a relaunch a fetched copy brought back a tab whose delete was still pending.")
    }

    func testADeleteMadeWhileAFetchRunsIsNotUndoneByThatFetch() {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        engine.reconcile()
        accept(engine, transport)
        let gone = library.todayTabs[0]
        var editedElsewhere = gone
        editedElsewhere.title = "Edited on another device"
        let remoteCopy = SyncRecordMapping.tabRecord(from: editedElsewhere, clientModifiedAt: Date(), existing: nil)

        engine.beginFetch()
        engine.absorbIncoming(modifications: [remoteCopy], deletions: [])
        removeTodayTab(gone.id, from: store)
        engine.reconcile()
        engine.absorbIncoming(modifications: [remoteCopy], deletions: [])
        engine.finishFetch(completed: true)

        XCTAssertNil(store.state.tabs[gone.id], "A tab deleted while a fetch ran was brought back by that fetch.")
        XCTAssertTrue(engine._test_isTombstoned(gone.id.uuidString), "A delete made during a fetch got no tombstone.")
        XCTAssertTrue(engine._test_pendingDeleteNames.contains(gone.id.uuidString))
        transport.reset()
        engine.reconcile()
        XCTAssertTrue(transport.deletedRecordNames.contains(gone.id.uuidString), "The delete made during the fetch was never queued.")
    }

    func testAnEditMadeWhileAFetchRunsIsNotOverwrittenByAnOlderCopyInThatFetch() {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        engine.reconcile()
        accept(engine, transport)
        let tab = library.todayTabs[3]
        var editedElsewhere = tab
        editedElsewhere.title = "Older edit from another device"
        let remoteCopy = SyncRecordMapping.tabRecord(from: editedElsewhere, clientModifiedAt: Date().addingTimeInterval(-60), existing: nil)

        engine.beginFetch()
        engine.absorbIncoming(modifications: [remoteCopy], deletions: [])
        store.applySyncEngineUpdate { $0.tabs[tab.id]?.title = "Renamed here during the fetch" }
        engine.reconcile()
        engine.finishFetch(completed: true)

        XCTAssertEqual(store.state.tabs[tab.id]?.title, "Renamed here during the fetch", "An edit made during a fetch was overwritten by that fetch.")
        transport.reset()
        engine.reconcile()
        XCTAssertTrue(transport.savedRecordNames.contains(tab.id.uuidString), "The edit made during the fetch was never queued.")
    }

    func testIncomingBucketsDropEntitiesDeletedHereAfterTheyWereFetched() {
        let library = makeLibrary()
        let tab = Tab(spaceID: library.space.id, section: .today, url: URL(string: "https://example.com/late")!, title: "Late")
        let profile = Profile(name: "Deleted here")
        var buckets = CloudSyncEngine.IncomingBuckets()
        buckets.absorb(.tab(tab), recordName: tab.id.uuidString)
        buckets.absorb(.profile(profile), recordName: profile.id.uuidString)
        var state = library.state

        buckets.apply(to: &state, tombstonedUUIDs: [tab.id, profile.id])

        XCTAssertNil(state.tabs[tab.id], "A tombstoned tab was added back from the fetch.")
        XCTAssertFalse(state.profiles.contains { $0.id == profile.id }, "A tombstoned profile was added back from the fetch.")
    }

    func testThePinnedMergeDropsATombstonedRowItWasHanded() {
        let spaceID = UUID()
        let deleted = UUID()
        let kept = UUID()
        var space = Space(id: spaceID, name: "S", profileID: UUID(), pinned: [.tab(kept)])
        let node = FlatSidebarNode(id: deleted, spaceID: spaceID, parentID: nil, order: 1, kind: .tab)

        CloudSyncEngine.mergePinnedTree(into: &space, pulledNodes: [node], deletedIDs: [], tombstoned: [deleted])

        XCTAssertEqual(space.pinned, [.tab(kept)], "A pinned row deleted here came back through the fetch.")
    }

    // MARK: - 2. Deletes go out first

    func testDeletesLeadEveryBatch() {
        let queue: [CKSyncEngine.PendingRecordZoneChange] = [
            .saveRecord(id("a")), .deleteRecord(id("b")), .saveRecord(id("c")), .deleteRecord(id("d")),
        ]

        let plan = CloudSyncEngine.partitionForSend(
            queue, hasPayload: { _ in true }, isWanted: { _ in true }, isUploaded: { _ in false }, serverHolds: { _ in true }
        )

        XCTAssertEqual(plan.batch, [.deleteRecord(id("b")), .deleteRecord(id("d")), .saveRecord(id("a")), .saveRecord(id("c"))])
    }

    // MARK: - 3. A partial pull never reorders what it did not carry

    func testAPullCarryingOneFavoriteLeavesTheOthersInPlace() {
        let spaceID = UUID()
        let favorites = (0..<4).map { Favorite(url: URL(string: "https://f\($0).example")!, title: "F\($0)") }
        var space = Space(id: spaceID, name: "S", profileID: UUID(), favorites: favorites)
        var renamed = favorites[2]
        renamed.title = "F2 renamed elsewhere"

        CloudSyncEngine.mergeFavorites(
            into: &space, pulled: [FlatFavorite(favorite: renamed, spaceID: spaceID, order: 2)], deletedIDs: [], tombstoned: []
        )

        XCTAssertEqual(space.favorites.map(\.id), favorites.map(\.id), "A pull of one favorite moved the favorites it did not carry.")
        XCTAssertEqual(space.favorites[2].title, "F2 renamed elsewhere")
    }

    func testAPullCarryingOneTodayRowLeavesTheOthersInPlace() {
        let spaceID = UUID()
        let tabs = (0..<4).map { _ in UUID() }
        var space = Space(id: spaceID, name: "S", profileID: UUID(), today: tabs)

        CloudSyncEngine.mergeToday(
            into: &space, pulled: [FlatTodayEntry(spaceID: spaceID, tabID: tabs[2], order: 2)], deletedTabIDs: [], tombstoned: []
        )

        XCTAssertEqual(space.today, tabs, "A pull of one Today row moved the rows it did not carry.")
    }

    func testAPinnedRowPulledWithAnotherDevicesPositionDoesNotJumpItsSiblings() {
        let spaceID = UUID()
        let (a, b, c) = (UUID(), UUID(), UUID())
        var space = Space(id: spaceID, name: "S", profileID: UUID(), pinned: [.tab(a), .tab(b), .tab(c)])
        // another device's list was longer, so its position for this row means nothing next to this device's
        let node = FlatSidebarNode(id: a, spaceID: spaceID, parentID: nil, order: 5, kind: .tab)

        CloudSyncEngine.mergePinnedTree(into: &space, pulledNodes: [node], deletedIDs: [], tombstoned: [])

        XCTAssertEqual(space.pinned, [.tab(a), .tab(b), .tab(c)], "A pinned row pulled alone was reordered against rows it did not carry.")
    }

    func testAFavoriteMovedOnAnotherDeviceLandsWhereItWentAndTheRestStayPut() {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        engine.reconcile()
        accept(engine, transport)
        // the other device moved favorite 1 to the end and re-saved only the rows whose place changed
        let favorites = library.space.favorites
        let moved = [favorites[0], favorites[2], favorites[3], favorites[4], favorites[1]]
        let changed = moved.enumerated().dropFirst().map { index, favorite in
            SyncRecordMapping.favoriteRecord(
                from: FlatFavorite(favorite: favorite, spaceID: library.space.id, order: index), clientModifiedAt: Date(), existing: nil
            )
        }

        engine.absorbIncoming(modifications: changed, deletions: [])

        XCTAssertEqual(store.state.spaces[0].favorites.map(\.id), moved.map(\.id), "A favorite moved on another device landed in the wrong place.")
    }

    func testAFirstFetchOfListsThatAlreadyMatchMovesNothingAndQueuesNothing() {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)

        engine.beginFetch()
        engine.absorbIncoming(modifications: recordsPushed(by: library.state), deletions: [])
        engine.finishFetch(completed: true)

        XCTAssertEqual(store.state.spaces[0].favorites.map(\.id), library.space.favorites.map(\.id))
        XCTAssertEqual(store.state.spaces[0].today, library.space.today)
        XCTAssertEqual(store.state.spaces[0].pinned, library.space.pinned)
        engine.reconcile()
        XCTAssertTrue(transport.savedRecordNames.isEmpty, "Rows that already matched were pushed back: \(transport.savedRecordNames.sorted())")
        XCTAssertTrue(transport.deletedRecordNames.isEmpty)
    }

    // MARK: - 4. A save that lands after a later edit

    func testASaveThatLandsAfterALaterEditLeavesThatEditQueued() throws {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        let tab = library.todayTabs[0]
        let name = tab.id.uuidString
        engine.reconcile()
        let inFlight = try XCTUnwrap(engine.buildRecordForSave(recordID: id(name)))

        store.applySyncEngineUpdate { $0.tabs[tab.id]?.title = "Edited while the save was in flight" }
        engine.reconcile()
        transport.reset()
        engine.notePushSucceeded(savedRecords: [inFlight], deletedRecordIDs: [])

        XCTAssertTrue(engine._test_pendingPushNames.contains(name), "The newer edit was forgotten when the older save landed.")
        XCTAssertTrue(transport.savedRecordNames.contains(name), "The newer edit was not queued again.")
        XCTAssertEqual(engine._test_cachedContentHashes[name], CloudSyncEngine.cacheContentHash(for: inFlight), "The cache claims iCloud holds the newer edit.")
        let retry = try XCTUnwrap(engine.buildRecordForSave(recordID: id(name)))
        XCTAssertEqual(retry[secure: "title"] as? String, "Edited while the save was in flight")
    }

    // MARK: - 5. The zone deleted elsewhere

    func testAZoneDeletedElsewhereReplacesThisDevicesSyncedDataWithTheRebuiltOne() async throws {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = try await startedEngine(store, transport)
        accept(engine, transport)

        var rebuilt = library.state
        rebuilt.spaces[0].name = "As the Mac uploaded it"
        let localOnly = library.todayTabs[3]
        rebuilt.tabs.removeValue(forKey: localOnly.id)
        rebuilt.spaces[0].today.removeAll { $0 == localOnly.id }
        let macOnly = Tab(spaceID: library.space.id, section: .today, url: URL(string: "https://example.com/mac")!, title: "Mac")
        rebuilt.tabs[macOnly.id] = macOnly
        rebuilt.spaces[0].today.insert(macOnly.id, at: 0)
        let serverRecords = recordsPushed(by: rebuilt)
        transport.onFetch = { engine.absorbIncoming(modifications: serverRecords, deletions: []) }
        transport.reset()

        await engine.resetAfterZoneLoss(replacingLocal: true)

        XCTAssertEqual(store.state.spaces.map(\.name), ["As the Mac uploaded it"])
        XCTAssertEqual(Set(store.state.tabs.keys), Set(rebuilt.tabs.keys), "The device kept synced data the rebuilt zone does not have.")
        XCTAssertEqual(store.state.spaces[0].today, rebuilt.spaces[0].today)
        XCTAssertEqual(store.state.spaces[0].pinned, rebuilt.spaces[0].pinned)
        XCTAssertFalse(transport.savedRecordNames.contains(localOnly.id.uuidString), "The stale local copy was pushed into the rebuilt zone.")
        XCTAssertTrue(transport.deletedRecordNames.isEmpty, "Replacing local data deleted something in iCloud.")
        XCTAssertEqual(transport.deactivateCount, 1)
        XCTAssertEqual(transport.activationsHadSerialization.last, false, "The engine kept the change token from before the zone was deleted.")
        XCTAssertTrue(transport.addedDatabaseChanges.contains { if case .saveZone = $0 { true } else { false } }, "The zone was not recreated.")
        XCTAssertFalse(engine._test_replacesLocalOnNextFetch)
    }

    func testAZoneDeletedElsewhereThatIsStillEmptyKeepsLocalDataAndPushesNothing() async throws {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = try await startedEngine(store, transport)
        accept(engine, transport)
        transport.reset()

        await engine.resetAfterZoneLoss(replacingLocal: true)
        try await Task.sleep(for: .milliseconds(80))

        XCTAssertEqual(store.state.spaces.map(\.id), library.state.spaces.map(\.id), "An empty zone wiped this device.")
        XCTAssertEqual(Set(store.state.tabs.keys), Set(library.state.tabs.keys))
        XCTAssertTrue(transport.savedRecordNames.isEmpty, "The stale local copy was pushed while the zone was still empty.")
        XCTAssertTrue(engine._test_replacesLocalOnNextFetch, "The replacement was given up before the zone had content.")
        XCTAssertEqual(engine.lastProblem?.kind, .zoneMissing)

        engine.flushPendingCacheWrites()
        let next = makeEngine(store, RecordingSyncTransport())
        XCTAssertTrue(next._test_replacesLocalOnNextFetch, "A quit forgot that this device must take iCloud's copy.")
    }

    func testAnEncryptedDataResetUploadsThisDevicesDataAgain() async throws {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = try await startedEngine(store, transport)
        accept(engine, transport)
        transport.reset()

        await engine.resetAfterZoneLoss(replacingLocal: false)

        XCTAssertEqual(store.state.spaces.map(\.id), library.state.spaces.map(\.id))
        let expected = Set(library.state.tabs.keys.map(\.uuidString)).union([library.space.id.uuidString, library.profile.id.uuidString])
        XCTAssertTrue(expected.isSubset(of: transport.savedRecordNames), "Missing: \(expected.subtracting(transport.savedRecordNames))")
    }

    func testAZoneProblemFromASaveNeverWipesThisDevice() async throws {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = try await startedEngine(store, transport)
        accept(engine, transport)
        transport.reset()

        engine.handleTopLevelError(CKError(.userDeletedZone))
        engine.handleTopLevelError(CKError(.zoneNotFound))
        engine.handleTopLevelError(CKError(.networkFailure))
        try await Task.sleep(for: .milliseconds(80))

        XCTAssertEqual(transport.deactivateCount, 0, "An error, not the server's report of a deleted zone, restarted sync.")
        XCTAssertFalse(engine._test_replacesLocalOnNextFetch)
        XCTAssertEqual(Set(store.state.tabs.keys), Set(library.state.tabs.keys))
    }

    func testASaveRefusedAsMissingIsNotRecreatedWhenTheRecordWasDeleted() throws {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        let name = library.todayTabs[1].id.uuidString
        engine.reconcile()
        let record = try XCTUnwrap(engine.buildRecordForSave(recordID: id(name)))
        engine._test_recordTombstone(name)
        transport.reset()

        engine.handleFailedSave(record: record, error: CKError(.unknownItem))

        XCTAssertFalse(transport.savedRecordNames.contains(name), "A record deleted in iCloud was sent again as a new one.")
        XCTAssertFalse(engine._test_pendingPushNames.contains(name))
    }

    // MARK: - 6. Replace iCloud with This Mac

    func testReplacingICloudDeletesWhatAnotherDeviceWroteMeanwhileAndNeverTouchesTheMac() async throws {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = try await startedEngine(store, transport)
        let stray = Space(name: "Written by another device", profileID: library.profile.id, order: 4)
        let strayRecord = try XCTUnwrap(SyncRecordMapping.spaceRecord(from: SpaceScalarFields(from: stray), clientModifiedAt: Date(), existing: nil))
        var renamed = library.space
        renamed.name = "Renamed by another device"
        let renamedRecord = try XCTUnwrap(SyncRecordMapping.spaceRecord(from: SpaceScalarFields(from: renamed), clientModifiedAt: Date(), existing: nil))
        transport.onFetch = { engine.absorbIncoming(modifications: [strayRecord, renamedRecord], deletions: []) }
        transport.reset()

        await engine.replaceICloudWithThisMac()

        XCTAssertEqual(store.state.spaces.map(\.name), ["Work"], "Replacing iCloud changed what is on this Mac.")
        XCTAssertTrue(transport.deletedRecordNames.contains(stray.id.uuidString), "A record another device wrote into the rebuilt zone was left there.")
        XCTAssertGreaterThanOrEqual(saveCount(of: library.space.id.uuidString, in: transport), 2, "The other device's copy of a Mac record was not overwritten.")
        XCTAssertTrue(engine.status.isSynced, "Status is \(engine.status).")
        XCTAssertNil(engine.lastProblem)
    }

    func testReplacingICloudKeepsAnythingFetchedBeforeTheZoneIsGoneOutOfTheMac() async throws {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = try await startedEngine(store, transport)
        var renamed = library.space
        renamed.name = "Arrived while the zone was being deleted"
        let renamedRecord = try XCTUnwrap(SyncRecordMapping.spaceRecord(from: SpaceScalarFields(from: renamed), clientModifiedAt: Date(), existing: nil))
        var delivered = false
        transport.onSend = {
            guard !delivered else { return }
            delivered = true
            engine.absorbIncoming(modifications: [renamedRecord], deletions: [])
        }
        transport.reset()

        await engine.replaceICloudWithThisMac()

        XCTAssertTrue(delivered)
        XCTAssertEqual(store.state.spaces.map(\.name), ["Work"], "A change fetched mid-recovery reached the Mac and was uploaded as its own.")
    }

    func testAFailedReplaceICloudQueuesThisMacsDeletesAgain() async throws {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = try await startedEngine(store, transport)
        accept(engine, transport)
        let gone = library.todayTabs[0]
        removeTodayTab(gone.id, from: store)
        engine.reconcile()
        XCTAssertEqual(deleteCount(of: gone.id.uuidString, in: transport), 1)
        transport.sendError = CKError(.networkFailure)

        await engine.replaceICloudWithThisMac()

        XCTAssertNotNil(engine.lastProblem)
        XCTAssertTrue(engine._test_pendingDeleteNames.contains(gone.id.uuidString), "A failed recovery forgot a delete iCloud never received.")
        XCTAssertEqual(deleteCount(of: gone.id.uuidString, in: transport), 2, "The delete was not queued again after the recovery failed.")
    }

    // MARK: - 7. Legacy rows and "pin-" rows

    func testAPinRowWinsOverALegacyRowForTheSameTabInEitherOrder() {
        let spaceID = UUID()
        let folder = Folder(name: "F")
        let tabID = UUID()
        let pinRow = FlatSidebarNode(id: tabID, spaceID: spaceID, parentID: folder.id, order: 0, kind: .tab)
        let legacyRow = FlatSidebarNode(id: tabID, spaceID: spaceID, parentID: nil, order: 1, kind: .tab)
        let expected: [SidebarNode] = [.folder(Folder(id: folder.id, name: "F", children: [.tab(tabID)]))]

        for pinFirst in [true, false] {
            var buckets = CloudSyncEngine.IncomingBuckets()
            let arrivals = [
                (CloudSyncEngine.PendingPayload.sidebarNode(pinRow), SidebarNodeRecordName.make(pinnedTabID: tabID)),
                (CloudSyncEngine.PendingPayload.sidebarNode(legacyRow), tabID.uuidString),
            ]
            for (payload, name) in pinFirst ? arrivals : arrivals.reversed() {
                buckets.absorb(payload, recordName: name)
            }
            var state = OrbitState()
            state.spaces = [Space(id: spaceID, name: "S", profileID: UUID(), pinned: [.folder(folder)])]

            buckets.apply(to: &state, tombstonedUUIDs: [])

            XCTAssertEqual(state.spaces[0].pinned, expected, "With the pin- row \(pinFirst ? "first" : "last"), the legacy row placed the tab.")
        }
    }

    func testALegacyRowArrivingAfterItsPinRowIsKnownIsIgnored() throws {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let engine = makeEngine(store, RecordingSyncTransport())
        let tab = library.pinnedTabs[0]
        let pinRow = SyncRecordMapping.sidebarNodeRecord(
            from: FlatSidebarNode(id: tab.id, spaceID: library.space.id, parentID: library.folder.id, order: 0, kind: .tab),
            clientModifiedAt: Date(), existing: nil
        )
        engine.absorbIncoming(modifications: [pinRow], deletions: [])
        let legacy = CKRecord(recordType: SyncRecordType.sidebarNode, recordID: id(tab.id.uuidString))
        let legacyRow = SyncRecordMapping.sidebarNodeRecord(
            from: FlatSidebarNode(id: tab.id, spaceID: library.space.id, parentID: nil, order: 3, kind: .tab),
            clientModifiedAt: Date(), existing: legacy
        )

        engine.absorbIncoming(modifications: [legacyRow], deletions: [])

        XCTAssertEqual(store.state.spaces[0].pinned, library.space.pinned, "A stale legacy row moved a tab its pin- row had placed.")
    }

    // MARK: - 8. A conflict this device wins

    func testAConflictThisDeviceWinsIsSentAgainAfterARelaunch() throws {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        let tab = library.todayTabs[2]
        let name = tab.id.uuidString
        engine.reconcile()
        let client = try XCTUnwrap(engine.buildRecordForSave(recordID: id(name)))
        var older = tab
        older.title = "Older title in iCloud"
        let server = SyncRecordMapping.tabRecord(from: older, clientModifiedAt: Date(timeIntervalSince1970: 1_600_000_000), existing: nil)
        let serverHash = CloudSyncEngine.cacheContentHash(for: server)

        engine.resolveConflict(clientRecord: client, serverRecord: server)

        XCTAssertEqual(engine._test_cachedContentHashes[name], serverHash, "The cache recorded the resubmitted content before iCloud took it.")
        engine.flushPendingCacheWrites()
        let relaunched = RecordingSyncTransport()
        let next = makeEngine(store, relaunched)
        next.reconcile()
        XCTAssertTrue(relaunched.savedRecordNames.contains(name), "After a quit the resubmitted save was taken as already in iCloud.")
    }

    // MARK: - 9. Saves kept from an earlier launch

    func testAQueuedSaveFromAnEarlierLaunchIsRebuiltDeletedOrDropped() {
        let queue: [CKSyncEngine.PendingRecordZoneChange] = [
            .saveRecord(id("edited")), .saveRecord(id("uploaded")), .saveRecord(id("gone")), .saveRecord(id("never")),
        ]

        let plan = CloudSyncEngine.partitionForSend(
            queue,
            hasPayload: { _ in false },
            isWanted: { ["edited", "uploaded"].contains($0) },
            isUploaded: { $0 == "uploaded" },
            serverHolds: { ["uploaded", "gone"].contains($0) }
        )

        XCTAssertEqual(plan.rebuilt, ["edited"])
        XCTAssertEqual(plan.convertedToDeletes, [id("gone")])
        XCTAssertEqual(plan.batch, [.deleteRecord(id("gone")), .saveRecord(id("edited"))])
        XCTAssertEqual(plan.dropped, [.saveRecord(id("uploaded")), .saveRecord(id("never"))], "An already uploaded save would be sent again.")
    }

    func testASaveWithNoContentInThisLaunchIsBuiltFromTheDocument() throws {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let engine = makeEngine(store, RecordingSyncTransport())
        let tab = library.todayTabs[0]

        let record = try XCTUnwrap(engine.buildRecordForSave(recordID: id(tab.id.uuidString)), "A queued save with no content was not rebuilt.")

        XCTAssertEqual(record[secure: "title"] as? String, tab.title)
        XCTAssertNil(engine.buildRecordForSave(recordID: id(UUID().uuidString)), "A save for a record the document lacks was built.")
    }

    // MARK: - 10. Turning sync off

    func testTurningSyncOffStopsTheEngineAndIgnoresWhatItStillDelivers() async throws {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = try await startedEngine(store, transport)
        var renamed = library.space
        renamed.name = "Renamed after sync was turned off"
        let record = try XCTUnwrap(SyncRecordMapping.spaceRecord(from: SpaceScalarFields(from: renamed), clientModifiedAt: Date(), existing: nil))

        engine.setEnabled(false)
        engine.absorbIncoming(modifications: [record], deletions: [])

        XCTAssertFalse(transport.isActivated, "Turning sync off left the engine running.")
        XCTAssertEqual(store.state.spaces.map(\.name), ["Work"], "A change arrived after sync was turned off.")
        XCTAssertEqual(engine.status, .off)

        engine.setEnabled(true)
        XCTAssertTrue(transport.isActivated, "Turning sync back on did not start the engine again.")
    }

    // MARK: - Upgrading from an older build

    // the five fields every build so far has written for each cached record
    private nonisolated struct OlderBuildCachedRecord: Codable {
        var recordType: String
        var systemFieldsData: Data
        var contentHash: String
        var clientModifiedAt: Date
        var groupingKey: String?
    }

    // the hash 2.6.7 gave each payload, copied from its CloudSyncEngine.hashInput
    private func hash267(_ payload: CloudSyncEngine.PendingPayload) -> String {
        let input: String
        switch payload {
        case .profile(let p):
            input = "name=\(p.name)|symbol=\(p.symbolName)|tint=\(p.tint.red),\(p.tint.green),\(p.tint.blue),\(p.tint.alpha)|persistent=\(p.isPersistent)|created=\(p.createdAt.timeIntervalSinceReferenceDate)|policy=\(p.archivePolicy.rawValue)"
        case .space(let s):
            let theme = (try? JSONEncoder.orbitSync.encode(s.theme))?.base64EncodedString() ?? ""
            input = "name=\(s.name)|icon=\(s.icon)|emoji=\(s.iconIsEmoji)|iconKind=\(s.iconKind?.rawValue ?? "")|iconImage=\(s.iconImageID?.uuidString ?? "")|theme=\(theme)|profile=\(s.profileID)|order=\(s.order)|created=\(s.createdAt.timeIntervalSinceReferenceDate)"
        case .favorite(let f):
            input = "space=\(f.spaceID)|order=\(f.order)|url=\(f.favorite.url.absoluteString)|title=\(f.favorite.title)|icon=\(f.favorite.customIcon ?? "")|emoji=\(f.favorite.customIconIsEmoji)|live=\(f.favorite.liveTabID?.uuidString ?? "")"
        case .sidebarNode(let n):
            input = "space=\(n.spaceID)|parent=\(n.parentID?.uuidString ?? "")|order=\(n.order)|kind=\(n.kind.rawValue)|name=\(n.name ?? "")|expanded=\(n.isExpanded.map(String.init) ?? "")|icon=\(n.icon ?? "")|emoji=\(n.iconIsEmoji.map(String.init) ?? "")"
        case .todayEntry(let e):
            input = "space=\(e.spaceID)|tab=\(e.tabID)|order=\(e.order)"
        case .tab(let t):
            input = "space=\(t.spaceID)|section=\(t.section.rawValue)|url=\(t.url.absoluteString)|title=\(t.title)|custom=\(t.customTitle ?? "")|favicon=\(t.faviconURL?.absoluteString ?? "")|lastAccessed=\(t.lastAccessedAt.timeIntervalSinceReferenceDate)|created=\(t.createdAt.timeIntervalSinceReferenceDate)|archived=\(t.archivedAt?.timeIntervalSinceReferenceDate ?? 0)|unloaded=\(t.isUnloaded)|muted=\(t.isMuted)|zoom=\(t.zoomFactor ?? -1)|splitGroup=\(t.splitGroupID?.uuidString ?? "")|splitIndex=\(t.splitIndex)"
        default:
            XCTFail("2.6.7 fixtures here hold only list and tab records")
            input = ""
        }
        return StableHash.hex(input)
    }

    // the record cache as 2.6.7 wrote it for a document it had fully uploaded: five fields per record, every pinned
    // tab under its own uuid as a Tab (2.6.7 gave its row the same name, and the Tab won), and no row for it at all
    private func recordCache267(for state: OrbitState, clock: Date) -> [String: OlderBuildCachedRecord] {
        func entry(_ type: String, _ name: String, _ payload: CloudSyncEngine.PendingPayload, space: SpaceID?) -> OlderBuildCachedRecord {
            let archiver = NSKeyedArchiver(requiringSecureCoding: true)
            CKRecord(recordType: type, recordID: id(name)).encodeSystemFields(with: archiver)
            archiver.finishEncoding()
            return OlderBuildCachedRecord(
                recordType: type, systemFieldsData: archiver.encodedData, contentHash: hash267(payload),
                clientModifiedAt: clock, groupingKey: space?.uuidString
            )
        }
        var cache: [String: OlderBuildCachedRecord] = [:]
        for profile in state.profiles {
            cache[profile.id.uuidString] = entry(SyncRecordType.profile, profile.id.uuidString, .profile(profile), space: nil)
        }
        for space in state.spaces {
            cache[space.id.uuidString] = entry(SyncRecordType.space, space.id.uuidString, .space(SpaceScalarFields(from: space)), space: nil)
            for (order, favorite) in space.favorites.enumerated() {
                let flat = FlatFavorite(favorite: favorite, spaceID: space.id, order: order)
                cache[favorite.id.uuidString] = entry(SyncRecordType.favorite, favorite.id.uuidString, .favorite(flat), space: space.id)
            }
            for node in SidebarTreeFlattening.flatten(space.pinned, spaceID: space.id) where node.kind == .folder {
                cache[node.id.uuidString] = entry(SyncRecordType.sidebarNode, node.id.uuidString, .sidebarNode(node), space: space.id)
            }
            for (order, tabID) in space.today.enumerated() {
                let name = TodayEntryRecordName.make(spaceID: space.id, tabID: tabID)
                let flat = FlatTodayEntry(spaceID: space.id, tabID: tabID, order: order)
                cache[name] = entry(SyncRecordType.todayEntry, name, .todayEntry(flat), space: space.id)
            }
        }
        for tab in state.tabs.values {
            cache[tab.id.uuidString] = entry(SyncRecordType.tab, tab.id.uuidString, .tab(tab), space: tab.spaceID)
        }
        return cache
    }

    func testUpgradingFromA267CacheQueuesOnlyThePinnedRowsWhileTheCacheStaysReadableBy267() throws {
        let library = makeLibrary()
        let fixture = recordCache267(for: library.state, clock: Date(timeIntervalSince1970: 1_700_001_000))
        XCTAssertFalse(fixture.keys.contains { $0.hasPrefix("pin") }, "The 2.6.7 fixture holds a name 2.6.7 never wrote.")
        try XCTUnwrap(SyncCacheWriter.encode(fixture)).write(to: scratch.appendingPathComponent("record-cache.json"))
        let closedTabName = UUID().uuidString
        let deletedAt = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-3600))
        let tombstones267 = "{\"deletedAt\":{\"\(closedTabName)\":\"\(deletedAt)\"}}"
        try Data(tombstones267.utf8).write(to: scratch.appendingPathComponent("tombstones.json"))

        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let upgraded = makeEngine(store, transport)
        XCTAssertEqual(upgraded._test_cachedRecordNames, Set(fixture.keys), "The 2.6.7 cache did not load.")
        XCTAssertTrue(upgraded._test_isTombstoned(closedTabName), "The 2.6.7 tombstones did not load.")

        upgraded.reconcile()

        let pinnedRows = Set(library.pinnedTabs.map { SidebarNodeRecordName.make(pinnedTabID: $0.id) })
        XCTAssertEqual(transport.savedRecordNames, pinnedRows, "The upgrade queued more than the pinned tabs' rows: \(transport.savedRecordNames.subtracting(pinnedRows).sorted())")
        XCTAssertTrue(transport.deletedRecordNames.isEmpty, "The upgrade deleted records the user still has: \(transport.deletedRecordNames.sorted())")
        XCTAssertEqual(store.state.spaces[0].pinned, library.space.pinned)
        XCTAssertNil(upgraded.lastProblem)

        // a downgrade to 2.6.7 reads what this build writes
        accept(upgraded, transport)
        upgraded.flushPendingCacheWrites()
        let written = try Data(contentsOf: scratch.appendingPathComponent("record-cache.json"))
        let olderReading = try JSONDecoder.orbitSync.decode([String: OlderBuildCachedRecord].self, from: written)
        XCTAssertEqual(Set(olderReading.keys), upgraded._test_cachedRecordNames, "2.6.7 could not read the cache this build writes.")
        let tombstonesWritten = try Data(contentsOf: scratch.appendingPathComponent("tombstones.json"))
        XCTAssertNoThrow(try JSONDecoder.orbitSync.decode(SyncTombstoneLog.self, from: tombstonesWritten))

        // the places it learned are the ones a partial pull is merged against
        let favorites = library.space.favorites
        let moved = [favorites[0], favorites[2], favorites[3], favorites[4], favorites[1]]
        let changed = moved.enumerated().dropFirst().map { index, favorite in
            SyncRecordMapping.favoriteRecord(
                from: FlatFavorite(favorite: favorite, spaceID: library.space.id, order: index), clientModifiedAt: Date(), existing: nil
            )
        }
        upgraded.absorbIncoming(modifications: changed, deletions: [])
        XCTAssertEqual(store.state.spaces[0].favorites.map(\.id), moved.map(\.id))
    }

    // MARK: - Mixed versions

    func testAPinRowDeletedByABuildThatCannotReadItKeepsTheTabPinnedAndIsNotUploadedAgainThisLaunch() {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        let zone = FakeCloudKitZone()
        engine.reconcile()
        zone.sendQueuedChanges(from: transport, to: engine)
        let tab = library.pinnedTabs[0]
        let rowName = SidebarNodeRecordName.make(pinnedTabID: tab.id)
        XCTAssertTrue(engine._test_cachedRecordNames.contains(rowName), "The premise is gone: the pin- row was not uploaded.")

        engine.absorbIncoming(modifications: [], deletions: [(id: id(rowName), type: SyncRecordType.pinnedTabRow)])

        XCTAssertEqual(store.state.spaces[0].pinned, library.space.pinned, "An older build's delete of a row it cannot read unpinned the tab.")
        XCTAssertFalse(engine._test_isTombstoned(rowName))
        transport.reset()
        engine.reconcile()
        XCTAssertFalse(transport.savedRecordNames.contains(rowName), "The row was uploaded again at once for the older build to delete again.")
        XCTAssertFalse(engine._test_cachedRecordNames.contains(rowName), "A row iCloud no longer has was recorded as still there.")
    }

    func testARealUnpinFromAnotherDeviceStillUnpinsEvenWhenTheRowsDeleteArrivesFirst() {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        let zone = FakeCloudKitZone()
        engine.reconcile()
        zone.sendQueuedChanges(from: transport, to: engine)
        let tab = library.pinnedTabs[1]
        let rowName = SidebarNodeRecordName.make(pinnedTabID: tab.id)
        var unpinned = tab
        unpinned.section = .today
        let tabRecord = SyncRecordMapping.tabRecord(from: unpinned, clientModifiedAt: Date(), existing: nil)

        engine.absorbIncoming(modifications: [], deletions: [(id: id(rowName), type: SyncRecordType.pinnedTabRow)])
        engine.absorbIncoming(modifications: [tabRecord], deletions: [])

        let pinned = store.state.spaces[0].pinned.flatMap(\.allTabIDs)
        XCTAssertFalse(pinned.contains(tab.id), "A tab unpinned on another device stayed pinned here.")
        XCTAssertTrue(store.state.spaces[0].today.contains(tab.id), "The unpinned tab did not land in Today.")
    }

    // MARK: - Save order and children that arrive before their parent

    // a second space, as another device holds it: today tabs, favorites, and a folder with a pinned tab in it
    private struct SecondSpace {
        var state: OrbitState
        var space: Space
        var folder: Folder
        var pinned: Tab
    }

    private func addSecondSpace(to library: Library) -> SecondSpace {
        var state = library.state
        var space = Space(name: "Home", profileID: library.profile.id, order: 1, createdAt: Date(timeIntervalSince1970: 1_700_001_000))
        let today = (0..<3).map { index in
            Tab(
                spaceID: space.id, section: .today,
                url: URL(string: "https://example.com/home/\(index)")!, title: "Home \(index)",
                lastAccessedAt: Date(timeIntervalSince1970: 1_700_001_200 + Double(index)),
                createdAt: Date(timeIntervalSince1970: 1_700_001_100 + Double(index))
            )
        }
        let pinned = Tab(
            spaceID: space.id, section: .pinned,
            url: URL(string: "https://example.com/home/pinned")!, title: "Home pinned",
            lastAccessedAt: Date(timeIntervalSince1970: 1_700_001_300), createdAt: Date(timeIntervalSince1970: 1_700_001_150)
        )
        let folder = Folder(name: "Home folder", children: [.tab(pinned.id)])
        space.today = today.map(\.id)
        space.pinned = [.folder(folder)]
        space.favorites = (0..<2).map { index in
            Favorite(url: URL(string: "https://home\(index).example")!, title: "Home \(index)")
        }
        state.spaces.append(space)
        for tab in today + [pinned] { state.tabs[tab.id] = tab }
        return SecondSpace(state: state, space: space, folder: folder, pinned: pinned)
    }

    private func savedOrder(in transport: RecordingSyncTransport) -> [String] {
        transport.addedRecordZoneChanges.compactMap { change in
            if case .saveRecord(let id) = change { return id.recordName }
            return nil
        }
    }

    func testSavesGoOutProfileFirstThenSpaceThenOuterFoldersThenWhatTheyHold() {
        var library = makeLibrary()
        let inner = Folder(name: "Inner", children: [.tab(library.pinnedTabs[1].id)])
        let outer = Folder(id: library.folder.id, name: library.folder.name, children: [.tab(library.pinnedTabs[0].id), .folder(inner)])
        library.state.spaces[0].pinned = [.folder(outer)]
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)

        engine.reconcile()

        let order = savedOrder(in: transport)
        let structure = [library.profile.id.uuidString, library.space.id.uuidString, outer.id.uuidString, inner.id.uuidString]
        let positions = structure.map { order.firstIndex(of: $0) ?? -1 }
        XCTAssertFalse(positions.contains(-1), "A profile, space or folder was not queued at all.")
        XCTAssertEqual(positions, positions.sorted(), "The profile, space and folders went up out of order: \(positions)")
        let lastStructure = positions.max() ?? 0
        for (index, name) in order.enumerated() where !structure.contains(name) {
            XCTAssertGreaterThan(index, lastStructure, "\(name) went up before the space or folder it belongs to.")
        }
    }

    func testASendBatchPutsWhatRowsBelongToBeforeTheRowsAndKeepsDeletesFirst() {
        let queue: [CKSyncEngine.PendingRecordZoneChange] = [
            .saveRecord(id("row")), .deleteRecord(id("gone")), .saveRecord(id("tab")), .saveRecord(id("space")),
        ]
        let ranks = ["space": 1, "tab": 100, "row": 200]

        let plan = CloudSyncEngine.partitionForSend(
            queue,
            hasPayload: { _ in true }, isWanted: { _ in true }, isUploaded: { _ in false }, serverHolds: { _ in false },
            rank: { ranks[$0] ?? 0 }
        )

        XCTAssertEqual(plan.batch, [.deleteRecord(id("gone")), .saveRecord(id("space")), .saveRecord(id("tab")), .saveRecord(id("row"))])
    }

    func testChildrenOfASpaceNotFetchedYetAreNotDeletedAndLandWithIt() throws {
        let library = makeLibrary()
        let second = addSecondSpace(to: library)
        let records = recordsPushed(by: second.state)
        let spaceRecord = try XCTUnwrap(records.first { $0.recordID.recordName == second.space.id.uuidString })
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        engine.reconcile()
        accept(engine, transport)
        transport.reset()

        engine.absorbIncoming(modifications: records.filter { $0 !== spaceRecord }, deletions: [])
        engine.reconcile()

        let childNames = Set(records.filter { ($0[secure: "spaceID"] as? String) == second.space.id.uuidString }.map(\.recordID.recordName))
        XCTAssertGreaterThan(childNames.count, 5, "The premise is gone: the second space has too little in it.")
        XCTAssertTrue(
            transport.deletedRecordNames.isDisjoint(with: childNames),
            "Rows and tabs of a space still on its way were deleted: \(transport.deletedRecordNames.intersection(childNames).sorted())"
        )
        XCTAssertFalse(engine._test_parkedRowNames.isEmpty, "The space's rows were not kept for it.")

        engine.absorbIncoming(modifications: [spaceRecord], deletions: [])

        let landed = try XCTUnwrap(store.state.spaces.first { $0.id == second.space.id }, "The space never landed.")
        XCTAssertEqual(landed.today, second.space.today, "Today rows that came before their space were lost.")
        XCTAssertEqual(landed.pinned, second.space.pinned, "Pinned rows that came before their space were lost.")
        XCTAssertEqual(landed.favorites.map(\.id), second.space.favorites.map(\.id), "Favorites that came before their space were lost.")
        XCTAssertTrue(engine._test_parkedRowNames.isEmpty)
        transport.reset()
        engine.reconcile()
        XCTAssertTrue(
            transport.savedRecordNames.isEmpty && transport.deletedRecordNames.isEmpty,
            "Rows that waited for their space were pushed back: saves \(transport.savedRecordNames.sorted()), deletes \(transport.deletedRecordNames.sorted())"
        )
    }

    func testAPinnedRowWhoseFolderHasNotArrivedIsNeitherPlacedLooseNorSavedLoose() throws {
        let library = makeLibrary()
        let second = addSecondSpace(to: library)
        let records = recordsPushed(by: second.state)
        let folderRecord = try XCTUnwrap(records.first { $0.recordID.recordName == second.folder.id.uuidString })
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        engine.reconcile()
        accept(engine, transport)
        transport.reset()
        let rowName = SidebarNodeRecordName.make(pinnedTabID: second.pinned.id)

        engine.absorbIncoming(modifications: records.filter { $0 !== folderRecord }, deletions: [])

        let space = try XCTUnwrap(store.state.spaces.first { $0.id == second.space.id })
        XCTAssertFalse(space.pinned.contains(.tab(second.pinned.id)), "A row whose folder had not arrived was placed at the top level.")
        engine.reconcile()
        XCTAssertFalse(transport.savedRecordNames.contains(rowName), "The row was saved back without its folder.")
        XCTAssertFalse(transport.deletedRecordNames.contains(rowName), "The row was deleted while its folder was on its way.")

        engine.absorbIncoming(modifications: [folderRecord], deletions: [])
        XCTAssertEqual(store.state.spaces.first { $0.id == second.space.id }?.pinned, second.space.pinned, "The row did not land in its folder.")
    }

    func testADeviceTakingTheRebuiltCopyMidUploadDeletesNoneOfItAndTakesTheRestWhenItLands() async throws {
        let library = makeLibrary()
        let second = addSecondSpace(to: library)
        let store = StubSyncableStore(state: second.state)
        let transport = RecordingSyncTransport()
        let engine = try await startedEngine(store, transport)
        accept(engine, transport)
        let records = recordsPushed(by: second.state)
        let spaceRecord = try XCTUnwrap(records.first { $0.recordID.recordName == second.space.id.uuidString })
        let arrived = records.filter { $0 !== spaceRecord }
        transport.onFetch = { engine.absorbIncoming(modifications: arrived, deletions: []) }
        transport.reset()

        await engine.resetAfterZoneLoss(replacingLocal: true)
        engine.reconcile()

        XCTAssertFalse(engine._test_replacesLocalOnNextFetch, "The premise is gone: the device did not take iCloud's copy.")
        XCTAssertTrue(
            transport.deletedRecordNames.isEmpty,
            "The device deleted from the rebuilt zone what had not finished arriving: \(transport.deletedRecordNames.sorted())"
        )
        transport.onFetch = nil
        engine.absorbIncoming(modifications: [spaceRecord], deletions: [])
        let landed = try XCTUnwrap(store.state.spaces.first { $0.id == second.space.id }, "The space never landed.")
        XCTAssertEqual(landed.today, second.space.today)
        XCTAssertEqual(landed.pinned, second.space.pinned)
        XCTAssertEqual(landed.favorites.map(\.id), second.space.favorites.map(\.id))
    }

    // MARK: - Pinned tab rows as PinnedTabRow records

    // the row the unreleased build wrote: a SidebarNode named "pin-<tabID>", which 2.6.7 reports as unreadable
    private func supersededPinRow(tabID: TabID, spaceID: SpaceID, parentID: UUID?, order: Int) -> CKRecord {
        let record = CKRecord(recordType: SyncRecordType.sidebarNode, recordID: id(SidebarNodeRecordName.supersededPinRow(pinnedTabID: tabID)))
        return SyncRecordMapping.sidebarNodeRecord(
            from: FlatSidebarNode(id: tabID, spaceID: spaceID, parentID: parentID, order: order, kind: .tab),
            clientModifiedAt: Date(timeIntervalSince1970: 1_700_000_900), existing: record
        )
    }

    func testAPinnedTabsRowGoesUpAsAPinnedTabRowAndComesBackWhole() throws {
        let library = makeLibrary()
        let records = recordsPushed(by: library.state)

        for tab in library.pinnedTabs {
            let rowName = SidebarNodeRecordName.make(pinnedTabID: tab.id)
            let row = try XCTUnwrap(records.first { $0.recordID.recordName == rowName }, "A pinned tab's row was not pushed.")
            XCTAssertEqual(row.recordType, SyncRecordType.pinnedTabRow)
            XCTAssertEqual(rowName, "pinned-\(tab.id.uuidString)")
        }
        XCTAssertFalse(
            records.contains { $0.recordType == SyncRecordType.sidebarNode && UUID(uuidString: $0.recordID.recordName) == nil },
            "A SidebarNode went up under a name builds up to 2.6.7 cannot read."
        )

        let receiver = StubSyncableStore(state: OrbitState())
        let engine = makeEngine(receiver, RecordingSyncTransport())
        engine.absorbIncoming(modifications: records, deletions: [])
        XCTAssertEqual(receiver.state.spaces.first?.pinned, library.space.pinned, "The pinned folder and its tabs did not come back whole.")
        XCTAssertNil(engine.lastProblem)
    }

    func testPinRowsMoveToPinnedTabRowsOnceInPlaceAndGoOnlyAfterTheNewRowsAreSaved() throws {
        let library = makeLibrary()
        let zone = FakeCloudKitZone()
        var uploaded = recordsPushed(by: library.state).filter { $0.recordType != SyncRecordType.pinnedTabRow }
        for (order, tab) in library.pinnedTabs.enumerated() {
            uploaded.append(supersededPinRow(tabID: tab.id, spaceID: library.space.id, parentID: library.folder.id, order: order))
        }
        for record in uploaded { zone.store(record) }
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        engine.absorbIncoming(modifications: uploaded, deletions: [])
        XCTAssertEqual(store.state.spaces[0].pinned, library.space.pinned, "The premise is gone: the pin- rows did not place the tabs.")
        let oldNames = Set(library.pinnedTabs.map { SidebarNodeRecordName.supersededPinRow(pinnedTabID: $0.id) })
        let newNames = Set(library.pinnedTabs.map { SidebarNodeRecordName.make(pinnedTabID: $0.id) })

        engine.reconcile()

        XCTAssertEqual(transport.savedRecordNames, newNames, "The move queued something besides the new rows: \(transport.savedRecordNames.sorted())")
        XCTAssertTrue(transport.deletedRecordNames.isDisjoint(with: oldNames), "A pin- row was queued for deletion before its replacement was saved.")

        zone.sendQueuedChanges(from: transport, to: engine)

        for (order, tab) in library.pinnedTabs.enumerated() {
            let row = try XCTUnwrap(zone.records[SidebarNodeRecordName.make(pinnedTabID: tab.id)], "The new row never reached iCloud.")
            XCTAssertEqual(row.recordType, SyncRecordType.pinnedTabRow)
            XCTAssertEqual(row[secure: "parentID"] as? String, library.folder.id.uuidString, "The move took the tab out of its folder.")
            XCTAssertEqual(row[secure: "order"] as? Int, order, "The move reordered the folder.")
            XCTAssertNil(zone.records[SidebarNodeRecordName.supersededPinRow(pinnedTabID: tab.id)], "The pin- row stayed in iCloud after its replacement landed.")
        }
        XCTAssertEqual(store.state.spaces[0].pinned, library.space.pinned)
        XCTAssertNil(engine.lastProblem)
        transport.reset()
        engine.reconcile()
        XCTAssertTrue(
            transport.savedRecordNames.isEmpty && transport.deletedRecordNames.isEmpty,
            "The move ran again: saves \(transport.savedRecordNames.sorted()), deletes \(transport.deletedRecordNames.sorted())"
        )
    }

    func testAPinnedTabRowSpeaksForItsTabOverAPinRowInEitherOrderAndThePinRowsDeleteMovesNothing() {
        let library = makeLibrary()
        let tab = library.pinnedTabs[0]
        let newRow = SyncRecordMapping.sidebarNodeRecord(
            from: FlatSidebarNode(id: tab.id, spaceID: library.space.id, parentID: library.folder.id, order: 0, kind: .tab),
            clientModifiedAt: Date(), existing: nil
        )
        let oldRow = supersededPinRow(tabID: tab.id, spaceID: library.space.id, parentID: nil, order: 5)

        for newFirst in [true, false] {
            let store = StubSyncableStore(state: library.state)
            let engine = makeEngine(store, RecordingSyncTransport(), root: scratch.appendingPathComponent(UUID().uuidString, isDirectory: true))
            engine.beginFetch()
            for record in newFirst ? [newRow, oldRow] : [oldRow, newRow] {
                engine.absorbIncoming(modifications: [record], deletions: [])
            }
            engine.finishFetch(completed: true)
            XCTAssertEqual(store.state.spaces[0].pinned, library.space.pinned, "With the new row \(newFirst ? "first" : "last"), the pin- row placed the tab.")

            engine.absorbIncoming(modifications: [], deletions: [(id: oldRow.recordID, type: SyncRecordType.sidebarNode)])
            XCTAssertEqual(store.state.spaces[0].pinned, library.space.pinned, "Deleting the replaced pin- row unpinned the tab.")
        }
    }

    func testALegacyRowIsReplacedByItsTabOnlyAfterTheTabsPinnedTabRowIsSaved() throws {
        let library = makeLibrary()
        let tab = library.pinnedTabs[0]
        let legacy = CKRecord(recordType: SyncRecordType.sidebarNode, recordID: id(tab.id.uuidString))
        let legacyRow = SyncRecordMapping.sidebarNodeRecord(
            from: FlatSidebarNode(id: tab.id, spaceID: library.space.id, parentID: library.folder.id, order: 0, kind: .tab),
            clientModifiedAt: Date(timeIntervalSince1970: 1_700_000_900), existing: legacy
        )
        let zone = FakeCloudKitZone()
        zone.store(legacyRow)
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        engine.absorbIncoming(modifications: [legacyRow], deletions: [])

        engine.reconcile()

        let rowName = SidebarNodeRecordName.make(pinnedTabID: tab.id)
        XCTAssertTrue(transport.savedRecordNames.contains(rowName))
        XCTAssertFalse(transport.savedRecordNames.contains(tab.id.uuidString), "The tab was saved over its legacy row before the row's replacement was in iCloud.")
        zone.sendQueuedChanges(from: transport, to: engine)
        XCTAssertEqual(zone.records[rowName]?.recordType, SyncRecordType.pinnedTabRow)
        XCTAssertEqual(zone.records[tab.id.uuidString]?.recordType, SyncRecordType.tab, "The tab never replaced its legacy row.")
        XCTAssertEqual(store.state.spaces[0].pinned, library.space.pinned)
    }

    func testWithoutAPinnedTabRowSchemaNoOlderRowIsDeletedOrOverwrittenAndFoldersStillReachOtherDevices() throws {
        let library = makeLibrary()
        let (pinRowTab, legacyTab) = (library.pinnedTabs[0], library.pinnedTabs[1])
        let zone = FakeCloudKitZone()
        zone.undeployedRecordTypes = [SyncRecordType.pinnedTabRow]
        // what earlier builds left: one tab's row as a pin- row, the other's as a bare-uuid row holding its tab's name
        var uploaded = recordsPushed(by: library.state).filter {
            $0.recordType != SyncRecordType.pinnedTabRow && $0.recordID.recordName != legacyTab.id.uuidString
        }
        uploaded.append(supersededPinRow(tabID: pinRowTab.id, spaceID: library.space.id, parentID: library.folder.id, order: 0))
        let legacyRow = SyncRecordMapping.sidebarNodeRecord(
            from: FlatSidebarNode(id: legacyTab.id, spaceID: library.space.id, parentID: library.folder.id, order: 1, kind: .tab),
            clientModifiedAt: Date(timeIntervalSince1970: 1_700_000_900),
            existing: CKRecord(recordType: SyncRecordType.sidebarNode, recordID: id(legacyTab.id.uuidString))
        )
        uploaded.append(legacyRow)
        for record in uploaded { zone.store(record) }
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        engine.absorbIncoming(modifications: uploaded, deletions: [])
        XCTAssertEqual(store.state.spaces[0].pinned, library.space.pinned, "The premise is gone: the older rows did not place the tabs.")

        engine.reconcile()
        zone.sendQueuedChanges(from: transport, to: engine)
        XCTAssertEqual(engine._test_setAsideRecordTypes, [SyncRecordType.pinnedTabRow], "The premise is gone: the new type was not set aside.")
        engine.reconcile()
        zone.sendQueuedChanges(from: transport, to: engine)

        let pinRowName = SidebarNodeRecordName.supersededPinRow(pinnedTabID: pinRowTab.id)
        XCTAssertFalse(transport.deletedRecordNames.contains(pinRowName), "A pin- row was deleted with nothing in iCloud to take its place.")
        XCTAssertEqual(zone.records[pinRowName]?.recordType, SyncRecordType.sidebarNode)
        XCTAssertEqual(zone.records[legacyTab.id.uuidString]?.recordType, SyncRecordType.sidebarNode, "A bare-uuid row was overwritten with nothing in iCloud to take its place.")
        let olderForm = try XCTUnwrap(zone.records[SidebarNodeRecordName.supersededPinRow(pinnedTabID: legacyTab.id)], "The tab's place did not go up in the form iCloud takes.")
        XCTAssertEqual(olderForm.recordType, SyncRecordType.sidebarNode)
        XCTAssertEqual(olderForm[secure: "parentID"] as? String, library.folder.id.uuidString)
        XCTAssertEqual(olderForm[secure: "order"] as? Int, 1)
        XCTAssertNil(engine.lastProblem)

        let other = StubSyncableStore(state: OrbitState())
        makeEngine(other, RecordingSyncTransport(), root: scratch.appendingPathComponent("Other", isDirectory: true))
            .absorbIncoming(modifications: Array(zone.records.values), deletions: [])
        XCTAssertEqual(other.state.spaces.first?.pinned, library.space.pinned, "Another device lost the pinned folder.")
    }

    // the iCloud an older build left, and a device that cannot write PinnedTabRow yet, writing its rows the older way
    private func deviceWritingTheOlderForm(_ library: Library, zone: FakeCloudKitZone, root: URL? = nil) -> (StubSyncableStore, RecordingSyncTransport, CloudSyncEngine) {
        let (pinRowTab, legacyTab) = (library.pinnedTabs[0], library.pinnedTabs[1])
        var uploaded = recordsPushed(by: library.state).filter {
            $0.recordType != SyncRecordType.pinnedTabRow && $0.recordID.recordName != legacyTab.id.uuidString
        }
        uploaded.append(supersededPinRow(tabID: pinRowTab.id, spaceID: library.space.id, parentID: library.folder.id, order: 0))
        uploaded.append(SyncRecordMapping.sidebarNodeRecord(
            from: FlatSidebarNode(id: legacyTab.id, spaceID: library.space.id, parentID: library.folder.id, order: 1, kind: .tab),
            clientModifiedAt: Date(timeIntervalSince1970: 1_700_000_900),
            existing: CKRecord(recordType: SyncRecordType.sidebarNode, recordID: id(legacyTab.id.uuidString))
        ))
        for record in uploaded where zone.records[record.recordID.recordName] == nil { zone.store(record) }
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport, root: root)
        engine.absorbIncoming(modifications: uploaded, deletions: [])
        zone.undeployedRecordTypes = [SyncRecordType.pinnedTabRow]
        engine.reconcile()
        zone.sendQueuedChanges(from: transport, to: engine)
        engine.reconcile()
        zone.sendQueuedChanges(from: transport, to: engine)
        return (store, transport, engine)
    }

    func testAPinRowAnOlderBuildDeletesWhileTheNewTypeIsSetAsideGoesUpAgainOnlyOnTheNextLaunchWithItsClock() throws {
        let library = makeLibrary()
        let zone = FakeCloudKitZone()
        let (store, transport, engine) = deviceWritingTheOlderForm(library, zone: zone)
        let tab = library.pinnedTabs[1]
        let pinName = SidebarNodeRecordName.supersededPinRow(pinnedTabID: tab.id)
        let savedClock = try XCTUnwrap(zone.records[pinName]?[secure: "clientModifiedAt"] as? Date, "The premise is gone: the older-form row was not written.")

        engine.absorbIncoming(modifications: [], deletions: [(id: id(pinName), type: SyncRecordType.sidebarNode)])
        transport.reset()
        engine.reconcile()

        XCTAssertFalse(transport.savedRecordNames.contains(pinName), "The row went straight back up for the older build to delete again.")
        XCTAssertTrue(engine._test_keptPinnedRowNames.contains(pinName))
        XCTAssertEqual(store.state.spaces[0].pinned, library.space.pinned)
        engine.flushPendingCacheWrites()

        let relaunched = RecordingSyncTransport()
        let next = makeEngine(store, relaunched)
        let nextZone = FakeCloudKitZone()
        nextZone.undeployedRecordTypes = [SyncRecordType.pinnedTabRow]
        next.reconcile()
        nextZone.sendQueuedChanges(from: relaunched, to: next)
        next.reconcile()

        XCTAssertTrue(relaunched.savedRecordNames.contains(pinName), "The kept row never went up again.")
        let clock = try XCTUnwrap(next._test_pendingClock(pinName))
        XCTAssertEqual(clock.timeIntervalSince1970, savedClock.timeIntervalSince1970, accuracy: 1, "The kept row went up claiming to be a new edit.")
        nextZone.sendQueuedChanges(from: relaunched, to: next)
        XCTAssertFalse(next._test_keptPinnedRowNames.contains(pinName), "A kept row saved again in the older form stayed in the ledger, so later edits would go up with its old clock.")
    }

    func testAfterTheSchemaIsDeployedTheNextLaunchMovesTheOlderRowsOverKeepingOrderAndFolders() throws {
        let library = makeLibrary()
        let zone = FakeCloudKitZone()
        let (store, _, engine) = deviceWritingTheOlderForm(library, zone: zone)
        engine.flushPendingCacheWrites()
        zone.undeployedRecordTypes = []

        let relaunched = RecordingSyncTransport()
        let next = makeEngine(store, relaunched)
        next.reconcile()
        zone.sendQueuedChanges(from: relaunched, to: next)

        for (order, tab) in library.pinnedTabs.enumerated() {
            let row = try XCTUnwrap(zone.records[SidebarNodeRecordName.make(pinnedTabID: tab.id)], "A tab's new row never reached iCloud.")
            XCTAssertEqual(row.recordType, SyncRecordType.pinnedTabRow)
            XCTAssertEqual(row[secure: "parentID"] as? String, library.folder.id.uuidString, "The move took a tab out of its folder.")
            XCTAssertEqual(row[secure: "order"] as? Int, order, "The move reordered the folder.")
            XCTAssertNil(zone.records[SidebarNodeRecordName.supersededPinRow(pinnedTabID: tab.id)], "A pin- row stayed after its replacement landed.")
        }
        XCTAssertEqual(zone.records[library.pinnedTabs[1].id.uuidString]?.recordType, SyncRecordType.tab, "The bare-uuid row was never replaced by its tab.")
        XCTAssertEqual(store.state.spaces[0].pinned, library.space.pinned)
        XCTAssertNil(next.lastProblem)
    }

    func testADeviceStillWritingTheOlderFormTakesUpPinnedTabRowsAnotherDeviceSavesAndDeletesNoneOfThem() throws {
        let library = makeLibrary()
        let zone = FakeCloudKitZone()
        let (store, transport, engine) = deviceWritingTheOlderForm(library, zone: zone)
        XCTAssertEqual(engine._test_setAsideRecordTypes, [SyncRecordType.pinnedTabRow], "The premise is gone: the type is not set aside.")
        zone.undeployedRecordTypes = []
        let newRows = recordsPushed(by: library.state).filter { $0.recordType == SyncRecordType.pinnedTabRow }
        for row in newRows { zone.store(row) }
        let newNames = Set(newRows.map(\.recordID.recordName))

        engine.absorbIncoming(modifications: newRows, deletions: [])
        XCTAssertTrue(engine._test_setAsideRecordTypes.isEmpty, "Seeing the new type in iCloud did not end the set-aside.")
        engine.reconcile()
        zone.sendQueuedChanges(from: transport, to: engine)

        XCTAssertTrue(transport.deletedRecordNames.isDisjoint(with: newNames), "The device deleted rows another device saved in the new form.")
        for name in newNames { XCTAssertEqual(zone.records[name]?.recordType, SyncRecordType.pinnedTabRow) }
        for tab in library.pinnedTabs {
            XCTAssertNil(zone.records[SidebarNodeRecordName.supersededPinRow(pinnedTabID: tab.id)], "A pin- row stayed once its replacement was in iCloud.")
        }
        XCTAssertEqual(store.state.spaces[0].pinned, library.space.pinned)
    }

    func testATabWhoseRowIsHeldForItsLaggingRecordIsNotAddedToTodayMeanwhile() throws {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        let zone = FakeCloudKitZone()
        engine.reconcile()
        zone.sendQueuedChanges(from: transport, to: engine)
        let tab = library.todayTabs[1]
        let todayName = TodayEntryRecordName.make(spaceID: library.space.id, tabID: tab.id)
        // another device pinned it: its row and its Today row's delete came, its Tab save did not yet
        let pinnedRow = SyncRecordMapping.sidebarNodeRecord(
            from: FlatSidebarNode(id: tab.id, spaceID: library.space.id, parentID: nil, order: 1, kind: .tab),
            clientModifiedAt: Date().addingTimeInterval(30), existing: nil
        )

        engine.absorbIncoming(modifications: [pinnedRow], deletions: [(id: id(todayName), type: SyncRecordType.todayEntry)])

        XCTAssertTrue(engine._test_parkedRowNames.contains(tab.id.uuidString), "The premise is gone: the row was not held.")
        XCTAssertFalse(store.state.spaces[0].today.contains(tab.id), "A tab whose pinned row is held was added back to the bottom of Today.")
        transport.reset()
        engine.reconcile()
        XCTAssertFalse(transport.savedRecordNames.contains(todayName), "A Today row deleted elsewhere was pushed back.")

        var pinned = tab
        pinned.section = .pinned
        engine.absorbIncoming(modifications: [SyncRecordMapping.tabRecord(from: pinned, clientModifiedAt: Date().addingTimeInterval(60), existing: nil)], deletions: [])
        XCTAssertTrue(store.state.spaces[0].pinned.contains(.tab(tab.id)), "The held row did not land once its tab's record came.")
        XCTAssertFalse(store.state.spaces[0].today.contains(tab.id))
    }

    // a second space whose folder has not come: its pinned tab's row is shown loose after one complete fetch
    private func looseRowDevice(pinRowName olderName: Bool = false) throws -> (SecondSpace, StubSyncableStore, RecordingSyncTransport, CloudSyncEngine, CKRecord, CKRecord) {
        let library = makeLibrary()
        let second = addSecondSpace(to: library)
        var records = recordsPushed(by: second.state)
        let folderRecord = try XCTUnwrap(records.first { $0.recordID.recordName == second.folder.id.uuidString })
        records.removeAll { $0 === folderRecord }
        var rowRecord = try XCTUnwrap(records.first { $0.recordID.recordName == SidebarNodeRecordName.make(pinnedTabID: second.pinned.id) })
        if olderName {
            records.removeAll { $0 === rowRecord }
            rowRecord = supersededPinRow(tabID: second.pinned.id, spaceID: second.space.id, parentID: second.folder.id, order: 0)
            records.append(rowRecord)
        }
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        engine.absorbIncoming(modifications: records, deletions: [])
        engine.beginFetch()
        engine.finishFetch(completed: true)
        XCTAssertEqual(store.state.spaces.first { $0.id == second.space.id }?.pinned, [.tab(second.pinned.id)], "The premise is gone: the row is not shown loose.")
        engine.reconcile()
        transport.reset()
        return (second, store, transport, engine, folderRecord, rowRecord)
    }

    func testALooseRowFetchedUnderAnOlderNameGoesUpOnlyInItsFolderAndAMoveIntoAnotherFolderSticks() throws {
        let (second, store, _, engine, folderRecord, _) = try looseRowDevice(pinRowName: true)
        let newName = SidebarNodeRecordName.make(pinnedTabID: second.pinned.id)
        XCTAssertTrue(engine._test_pendingPushNames.contains(newName), "The row fetched under its pin- name was never queued under its new name.")
        let built = try XCTUnwrap(engine.buildRecordForSave(recordID: id(newName)))
        XCTAssertEqual(built[secure: "parentID"] as? String, second.folder.id.uuidString, "A loose row fetched under its pin- name went up without its folder.")

        let other = Folder(name: "Elsewhere", children: [.tab(second.pinned.id)])
        store.applySyncEngineUpdate { state in
            guard let index = state.spaces.firstIndex(where: { $0.id == second.space.id }) else { return }
            state.spaces[index].pinned = [.folder(other)]
        }
        engine.reconcile()
        let moved = try XCTUnwrap(engine.buildRecordForSave(recordID: id(newName)), "The person's move was not saved.")
        XCTAssertEqual(moved[secure: "parentID"] as? String, other.id.uuidString)
        XCTAssertFalse(engine._test_parkedRowNames.contains(second.pinned.id.uuidString), "The moved row still waits for its old folder.")

        engine.absorbIncoming(modifications: [folderRecord], deletions: [])
        let pinned = store.state.spaces.first { $0.id == second.space.id }?.pinned ?? []
        XCTAssertTrue(pinned.contains(.folder(other)), "The late folder's arrival undid the person's move: \(pinned)")
    }

    func testAFetchCarryingALooseRowAgainDoesNotTakeItForALocalEdit() throws {
        let (second, store, transport, engine, _, rowRecord) = try looseRowDevice()
        let rowName = rowRecord.recordID.recordName

        engine.beginFetch()
        engine.absorbIncoming(modifications: [rowRecord], deletions: [])
        engine.finishFetch(completed: true)
        engine.reconcile()

        XCTAssertFalse(transport.savedRecordNames.contains(rowName), "A loose row was saved without its folder after a fetch carried it again.")
        XCTAssertTrue(engine._test_parkedRowNames.contains(second.pinned.id.uuidString), "The row stopped waiting for its folder.")
        XCTAssertEqual(store.state.spaces.first { $0.id == second.space.id }?.pinned, [.tab(second.pinned.id)])
    }

    func testUnpinningALooseRowSendsItsDeleteAndPinningItAgainIsSaved() throws {
        let (second, store, transport, engine, _, rowRecord) = try looseRowDevice()
        let rowName = rowRecord.recordID.recordName
        let spaceIndex = try XCTUnwrap(store.state.spaces.firstIndex { $0.id == second.space.id })

        store.applySyncEngineUpdate { state in
            state.spaces[spaceIndex].pinned = []
            state.spaces[spaceIndex].today.append(second.pinned.id)
            state.tabs[second.pinned.id]?.section = .today
        }
        engine.reconcile()
        XCTAssertTrue(transport.deletedRecordNames.contains(rowName), "Unpinning a loose row never sent its delete.")
        XCTAssertTrue(engine._test_parkedRowNames.isEmpty)

        store.applySyncEngineUpdate { state in
            state.spaces[spaceIndex].today.removeAll { $0 == second.pinned.id }
            state.spaces[spaceIndex].pinned = [.tab(second.pinned.id)]
            state.tabs[second.pinned.id]?.section = .pinned
        }
        engine.reconcile()
        XCTAssertTrue(transport.savedRecordNames.contains(rowName), "Pinning the tab again was not saved.")
        let built = try XCTUnwrap(engine.buildRecordForSave(recordID: id(rowName)))
        XCTAssertNil(built[secure: "parentID"] as? String)
    }

    func testAKeptRowThePersonMovesGoesUpAtOnceAsANewEdit() throws {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        let zone = FakeCloudKitZone()
        engine.reconcile()
        zone.sendQueuedChanges(from: transport, to: engine)
        let tab = library.pinnedTabs[0]
        let rowName = SidebarNodeRecordName.make(pinnedTabID: tab.id)
        // the row as iCloud last held it, from long ago
        let oldRow = SyncRecordMapping.sidebarNodeRecord(
            from: FlatSidebarNode(id: tab.id, spaceID: library.space.id, parentID: library.folder.id, order: 0, kind: .tab),
            clientModifiedAt: Date(timeIntervalSince1970: 1_600_000_000), existing: nil
        )
        engine.absorbIncoming(modifications: [oldRow], deletions: [])
        engine.absorbIncoming(modifications: [], deletions: [(id: id(rowName), type: SyncRecordType.pinnedTabRow)])
        XCTAssertTrue(engine._test_keptPinnedRowNames.contains(rowName), "The premise is gone: the row was not kept.")
        transport.reset()

        store.applySyncEngineUpdate { state in
            state.spaces[0].pinned = [.tab(tab.id), .folder(Folder(id: library.folder.id, name: library.folder.name, children: [.tab(library.pinnedTabs[1].id)]))]
        }
        engine.reconcile()

        XCTAssertTrue(transport.savedRecordNames.contains(rowName), "The person's move of a kept row was held back.")
        let clock = try XCTUnwrap(engine._test_pendingClock(rowName))
        XCTAssertGreaterThan(clock, Date(timeIntervalSince1970: 1_700_000_000), "The person's move went up with the kept row's old clock.")
        XCTAssertFalse(engine._test_keptPinnedRowNames.contains(rowName))
    }

    func testTheSidebarRepairNeverTurnsAnActivePinnedTabIntoATodayTab() {
        let library = makeLibrary()
        let tab = library.pinnedTabs[0]
        var state = library.state
        // its row is parked, so it is in no list yet
        state.spaces[0].pinned = [.folder(Folder(id: library.folder.id, name: library.folder.name, children: [.tab(library.pinnedTabs[1].id)]))]
        state.activeTabBySpace[library.space.id] = tab.id

        let repaired = state.repairingSidebarMembership() ?? state

        XCTAssertEqual(repaired.tabs[tab.id]?.section, .pinned, "The repair unpinned the active pinned tab.")
        XCTAssertFalse(repaired.spaces[0].today.contains(tab.id))
    }

    func testAFetchTakesNoOlderRowStillAwaitingItsReplacementForALocalDelete() {
        let library = makeLibrary()
        var uploaded = recordsPushed(by: library.state).filter { $0.recordType != SyncRecordType.pinnedTabRow }
        for (order, tab) in library.pinnedTabs.enumerated() {
            uploaded.append(supersededPinRow(tabID: tab.id, spaceID: library.space.id, parentID: library.folder.id, order: order))
        }
        let store = StubSyncableStore(state: library.state)
        let engine = makeEngine(store, RecordingSyncTransport())
        engine.absorbIncoming(modifications: uploaded, deletions: [])

        engine.beginFetch()
        engine.finishFetch(completed: true)

        for tab in library.pinnedTabs {
            let pinName = SidebarNodeRecordName.supersededPinRow(pinnedTabID: tab.id)
            XCTAssertFalse(engine._test_isTombstoned(pinName), "A fetch took a pin- row awaiting its replacement for a local delete.")
            XCTAssertFalse(engine._test_pendingDeleteNames.contains(pinName))
        }
        XCTAssertEqual(store.state.spaces[0].pinned, library.space.pinned)
    }

    func testALooseRowThePersonMovesWhileAFetchRunsStaysWhereTheyPutIt() throws {
        let (second, store, _, engine, _, rowRecord) = try looseRowDevice()
        let other = Folder(name: "Elsewhere", children: [.tab(second.pinned.id)])
        let favorite = try XCTUnwrap(store.state.spaces.first?.favorites.first)
        var renamed = favorite
        renamed.title = "Renamed elsewhere"
        let favoriteRecord = SyncRecordMapping.favoriteRecord(
            from: FlatFavorite(favorite: renamed, spaceID: store.state.spaces[0].id, order: 0), clientModifiedAt: Date().addingTimeInterval(60), existing: nil
        )

        engine.beginFetch()
        store.applySyncEngineUpdate { state in
            guard let index = state.spaces.firstIndex(where: { $0.id == second.space.id }) else { return }
            state.spaces[index].pinned = [.folder(other)]
        }
        engine.absorbIncoming(modifications: [rowRecord, favoriteRecord], deletions: [])
        engine.finishFetch(completed: true)

        let pinned = store.state.spaces.first { $0.id == second.space.id }?.pinned ?? []
        XCTAssertEqual(pinned, [.folder(other)], "A move made while a fetch ran was put back: \(pinned)")
        engine.reconcile()
        let saved = try XCTUnwrap(engine.buildRecordForSave(recordID: id(rowRecord.recordID.recordName)), "The move was not saved.")
        XCTAssertEqual(saved[secure: "parentID"] as? String, other.id.uuidString)
    }

    func testDeletingALooseRowsOlderNameKeepsItWaitingForItsFolder() throws {
        let (second, _, transport, engine, _, _) = try looseRowDevice(pinRowName: true)
        let newName = SidebarNodeRecordName.make(pinnedTabID: second.pinned.id)
        let oldName = SidebarNodeRecordName.supersededPinRow(pinnedTabID: second.pinned.id)
        let built = try XCTUnwrap(engine.buildRecordForSave(recordID: id(newName)), "The premise is gone: the row's new name was not queued.")
        engine.notePushSucceeded(savedRecords: [built], deletedRecordIDs: [])

        engine.absorbIncoming(modifications: [], deletions: [(id: id(oldName), type: SyncRecordType.sidebarNode)])
        transport.reset()
        engine.reconcile()

        XCTAssertTrue(engine._test_parkedRowNames.contains(second.pinned.id.uuidString), "Deleting the row's older name stopped it waiting for its folder.")
        XCTAssertFalse(transport.savedRecordNames.contains(newName), "The row went up without its folder after its older name was deleted.")
        XCTAssertFalse(transport.deletedRecordNames.contains(newName))
    }

    func testAPinnedRowMovedToItsNewNameKeepsTheOldRowsClock() {
        let library = makeLibrary()
        var uploaded = recordsPushed(by: library.state).filter { $0.recordType != SyncRecordType.pinnedTabRow }
        for (order, tab) in library.pinnedTabs.enumerated() {
            uploaded.append(supersededPinRow(tabID: tab.id, spaceID: library.space.id, parentID: library.folder.id, order: order))
        }
        let store = StubSyncableStore(state: library.state)
        let engine = makeEngine(store, RecordingSyncTransport())
        engine.absorbIncoming(modifications: uploaded, deletions: [])

        engine.reconcile()

        for tab in library.pinnedTabs {
            XCTAssertEqual(
                engine._test_pendingClock(SidebarNodeRecordName.make(pinnedTabID: tab.id)), Date(timeIntervalSince1970: 1_700_000_900),
                "A row moved to its new name went up as a new edit, so a stale device could outrank moves made since."
            )
        }
    }

    func testAnUnreadableParkedRowsFileHoldsEverythingBackUntilAFullFetchPutsTheRowsBack() async throws {
        let library = makeLibrary()
        let second = addSecondSpace(to: library)
        let records = recordsPushed(by: second.state).filter { $0.recordID.recordName != second.folder.id.uuidString }
        let store = StubSyncableStore(state: library.state)
        let first = makeEngine(store, RecordingSyncTransport())
        first.absorbIncoming(modifications: records, deletions: [])
        XCTAssertTrue(first._test_parkedRowNames.contains(second.pinned.id.uuidString), "The premise is gone: nothing was parked.")
        first.flushPendingCacheWrites()
        try Data("rows parked by another build".utf8).write(to: scratch.appendingPathComponent("parked-rows.json"))
        let rowName = SidebarNodeRecordName.make(pinnedTabID: second.pinned.id)

        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        transport.onFetch = { engine.absorbIncoming(modifications: records, deletions: []) }
        engine.reconcile()
        XCTAssertTrue(
            transport.savedRecordNames.isEmpty && transport.deletedRecordNames.isEmpty,
            "With the parked rows lost, something went up before iCloud was read again: saves \(transport.savedRecordNames.sorted()), deletes \(transport.deletedRecordNames.sorted())"
        )

        engine.start()
        await engine.refreshAccountStatus()
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertGreaterThan(transport.fetchCount, 0, "Losing the parked rows did not fetch iCloud again.")
        XCTAssertTrue(engine._test_parkedRowNames.contains(second.pinned.id.uuidString), "The full fetch did not park the row again.")
        XCTAssertFalse(transport.deletedRecordNames.contains(rowName), "A row whose folder is late was deleted after the parked rows were lost.")
        XCTAssertFalse(transport.savedRecordNames.contains(rowName), "A row whose folder is late was saved without it.")
    }

    // a device whose synced document is uploaded and whose parked-rows file a relaunch will not be able to read
    private func deviceWithUnreadableParkedRows(_ library: Library) throws -> StubSyncableStore {
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let first = makeEngine(store, transport)
        first.reconcile()
        accept(first, transport)
        first.flushPendingCacheWrites()
        try Data("rows parked by another build".utf8).write(to: scratch.appendingPathComponent("parked-rows.json"))
        return store
    }

    func testAnEditMadeBeforeTheParkedRowsWereLostSurvivesTheRefetchAndIsSent() async throws {
        let library = makeLibrary()
        let store = try deviceWithUnreadableParkedRows(library)
        store.applySyncEngineUpdate { $0.spaces[0].name = "Renamed before the relaunch" }
        let serverCopies = recordsPushed(by: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        transport.onFetch = { engine.absorbIncoming(modifications: serverCopies, deletions: []) }
        XCTAssertTrue(engine._test_refetchesForLostParkedRows, "The premise is gone: the unreadable file did not start a refetch.")

        engine.start()
        await engine.refreshAccountStatus()
        try await Task.sleep(for: .milliseconds(250))

        XCTAssertFalse(engine._test_refetchesForLostParkedRows, "The refetch never finished.")
        XCTAssertEqual(store.state.spaces[0].name, "Renamed before the relaunch", "The refetch put iCloud's older copy over an edit iCloud did not have yet.")
        XCTAssertTrue(transport.savedRecordNames.contains(library.space.id.uuidString), "The edit was not sent once the refetch finished.")
    }

    func testARefetchThatFailsFirstIsRetriedInFullAndPushesResume() async throws {
        let library = makeLibrary()
        let store = try deviceWithUnreadableParkedRows(library)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        transport.fetchError = CKError(.networkFailure)

        engine.start()
        await engine.refreshAccountStatus()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(engine._test_refetchesForLostParkedRows, "The premise is gone: the failed refetch left lost mode.")
        XCTAssertNotNil(engine.lastProblem, "Sync stayed held back without saying so.")

        transport.fetchError = nil
        store.applySyncEngineUpdate { $0.spaces[0].name = "Renamed while offline" }
        await engine.refreshNow()
        try await Task.sleep(for: .milliseconds(250))

        XCTAssertFalse(engine._test_refetchesForLostParkedRows, "A later complete fetch did not end the refetch, so nothing would ever be sent again.")
        XCTAssertTrue(transport.savedRecordNames.contains(library.space.id.uuidString), "Pushes did not resume after the refetch.")
        XCTAssertNil(engine.lastProblem)
    }

    func testALooseRowAnOlderBuildDeletesIsKeptInItsFolderAndGoesUpThereLater() throws {
        let (second, store, transport, engine, _, rowRecord) = try looseRowDevice()
        let rowName = rowRecord.recordID.recordName
        let savedClock = try XCTUnwrap(rowRecord[secure: "clientModifiedAt"] as? Date)

        engine.absorbIncoming(modifications: [], deletions: [(id: id(rowName), type: SyncRecordType.pinnedTabRow)])
        engine.reconcile()

        XCTAssertTrue(engine._test_parkedRowNames.contains(second.pinned.id.uuidString), "The row stopped waiting for its folder.")
        XCTAssertTrue(engine._test_keptPinnedRowNames.contains(rowName), "The premise is gone: the row was not kept.")
        XCTAssertFalse(transport.savedRecordNames.contains(rowName), "The kept loose row went up at once, at the top level.")
        engine.flushPendingCacheWrites()

        let relaunched = RecordingSyncTransport()
        let next = makeEngine(store, relaunched)
        next.reconcile()
        XCTAssertTrue(relaunched.savedRecordNames.contains(rowName), "The kept row never went up again.")
        let built = try XCTUnwrap(next.buildRecordForSave(recordID: id(rowName)))
        XCTAssertEqual(built[secure: "parentID"] as? String, second.folder.id.uuidString, "The kept row went up without its folder.")
        let clock = try XCTUnwrap(next._test_pendingClock(rowName))
        XCTAssertEqual(clock.timeIntervalSince1970, savedClock.timeIntervalSince1970, accuracy: 1, "The kept row went up as a new edit.")
    }

    func testAMacUpgradingFrom267GivesItsPinnedRowsTheirTabsClock() throws {
        let library = makeLibrary()
        let tabClock = Date(timeIntervalSince1970: 1_700_001_000)
        try XCTUnwrap(SyncCacheWriter.encode(recordCache267(for: library.state, clock: tabClock)))
            .write(to: scratch.appendingPathComponent("record-cache.json"))
        let store = StubSyncableStore(state: library.state)
        let engine = makeEngine(store, RecordingSyncTransport())

        engine.reconcile()

        for tab in library.pinnedTabs {
            XCTAssertEqual(
                engine._test_pendingClock(SidebarNodeRecordName.make(pinnedTabID: tab.id)), tabClock,
                "A pinned row a 2.6.7 Mac never uploaded went up as a new edit, so a later upgrader's stale tree would win."
            )
        }
    }

    // MARK: - List rows that run ahead of their tab's record

    // another device unpinned a tab into Today: its Today row and its row's delete came, its Tab save did not yet
    private func unpinIntoTodayRow(_ library: Library, tab: Tab) -> (todayRow: CKRecord, rowDeletion: (id: CKRecord.ID, type: String)) {
        let todayRow = SyncRecordMapping.todayEntryRecord(
            from: FlatTodayEntry(spaceID: library.space.id, tabID: tab.id, order: 1), clientModifiedAt: Date().addingTimeInterval(30), existing: nil
        )
        return (todayRow, (id: id(SidebarNodeRecordName.make(pinnedTabID: tab.id)), type: SyncRecordType.pinnedTabRow))
    }

    func testATodayRowAheadOfItsTabsRecordWaitsForItInsteadOfBeingDeleted() throws {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        let zone = FakeCloudKitZone()
        engine.reconcile()
        zone.sendQueuedChanges(from: transport, to: engine)
        let tab = library.pinnedTabs[0]
        let (todayRow, rowDeletion) = unpinIntoTodayRow(library, tab: tab)
        let todayName = todayRow.recordID.recordName
        transport.reset()

        engine.absorbIncoming(modifications: [todayRow], deletions: [rowDeletion])
        engine.reconcile()

        XCTAssertFalse(transport.deletedRecordNames.contains(todayName), "A Today row that ran ahead of its tab's record was deleted from iCloud.")
        XCTAssertTrue(engine._test_parkedRowNames.contains(todayName), "The row was not kept for its tab's record.")

        var unpinned = tab
        unpinned.section = .today
        engine.absorbIncoming(modifications: [SyncRecordMapping.tabRecord(from: unpinned, clientModifiedAt: Date().addingTimeInterval(60), existing: nil)], deletions: [])

        let today = library.todayTabs.map(\.id)
        XCTAssertEqual(store.state.spaces[0].today, [today[0], tab.id] + today.dropFirst(), "The tab did not land where its Today row put it.")
        XCTAssertFalse(store.state.spaces[0].pinned.flatMap(\.allTabIDs).contains(tab.id))
        XCTAssertTrue(engine._test_parkedRowNames.isEmpty)
    }

    func testATodayRowWhoseTabRecordNeverCatchesUpGoesAfterAFurtherCompleteFetch() {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        let zone = FakeCloudKitZone()
        engine.reconcile()
        zone.sendQueuedChanges(from: transport, to: engine)
        let tab = library.pinnedTabs[0]
        let (todayRow, rowDeletion) = unpinIntoTodayRow(library, tab: tab)
        engine.absorbIncoming(modifications: [todayRow], deletions: [rowDeletion])
        XCTAssertTrue(engine._test_parkedRowNames.contains(todayRow.recordID.recordName), "The premise is gone: the row was not held.")

        engine.beginFetch()
        engine.finishFetch(completed: true)
        transport.reset()
        engine.reconcile()

        XCTAssertTrue(engine._test_parkedRowNames.isEmpty, "A row waited past a complete fetch that still did not bring its tab's record.")
        XCTAssertTrue(transport.deletedRecordNames.contains(todayRow.recordID.recordName), "The row the tab's record contradicts was left in iCloud.")
        XCTAssertTrue(store.state.spaces[0].pinned.flatMap(\.allTabIDs).contains(tab.id), "The tab left Pinned though its record still says pinned.")
        XCTAssertFalse(store.state.spaces[0].today.contains(tab.id))
    }

    func testARowWhoseFolderIsLateIsShownAtTheTopAfterItsWaitButNeverSavedThereAndGoesBackWhenTheFolderComes() throws {
        let library = makeLibrary()
        let second = addSecondSpace(to: library)
        let all = recordsPushed(by: second.state)
        let folderRecord = try XCTUnwrap(all.first { $0.recordID.recordName == second.folder.id.uuidString })
        let records = all.filter { $0 !== folderRecord }
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        engine.absorbIncoming(modifications: records, deletions: [])
        XCTAssertFalse(engine._test_parkedRowNames.isEmpty, "The premise is gone: the row was not parked.")

        engine.beginFetch()
        engine.finishFetch(completed: true)

        let space = try XCTUnwrap(store.state.spaces.first { $0.id == second.space.id })
        XCTAssertEqual(space.pinned, [.tab(second.pinned.id)], "A row whose folder never came stayed out of the sidebar.")
        let rowName = SidebarNodeRecordName.make(pinnedTabID: second.pinned.id)
        transport.reset()
        engine.reconcile()
        XCTAssertFalse(transport.savedRecordNames.contains(rowName), "Showing the row at the top level saved it to iCloud without its folder.")
        XCTAssertFalse(transport.deletedRecordNames.contains(rowName))

        // after a relaunch it is still only shown loose
        engine.flushPendingCacheWrites()
        let relaunched = RecordingSyncTransport()
        let next = makeEngine(store, relaunched)
        next.reconcile()
        XCTAssertFalse(relaunched.savedRecordNames.contains(rowName), "After a relaunch the loose row was saved without its folder.")

        // the folder was only late: the row goes back into it, and nothing about the row goes up
        next.absorbIncoming(modifications: [folderRecord], deletions: [])
        XCTAssertEqual(store.state.spaces.first { $0.id == second.space.id }?.pinned, second.space.pinned, "The row did not go back into its late folder.")
        next.reconcile()
        XCTAssertFalse(relaunched.savedRecordNames.contains(rowName), "The row was saved though iCloud already holds it in its folder.")
        XCTAssertTrue(next._test_parkedRowNames.isEmpty)
    }

    func testReplacingThisMacWithICloudShowsARowWhoseFolderICloudLacksAtOnce() async throws {
        let library = makeLibrary()
        let second = addSecondSpace(to: library)
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = try await startedEngine(store, transport)
        let records = recordsPushed(by: second.state).filter { $0.recordID.recordName != second.folder.id.uuidString }
        transport.onFetch = { engine.absorbIncoming(modifications: records, deletions: []) }

        await engine.replaceThisMacWithICloud()

        let space = try XCTUnwrap(store.state.spaces.first { $0.id == second.space.id }, "The space did not arrive.")
        XCTAssertEqual(space.pinned, [.tab(second.pinned.id)], "A complete download left a pinned tab out of the sidebar waiting for a folder iCloud does not have.")
        let rowName = SidebarNodeRecordName.make(pinnedTabID: second.pinned.id)
        XCTAssertTrue(engine._test_parkedRowNames.contains(second.pinned.id.uuidString), "The row no longer waits for the folder iCloud names for it.")
        XCTAssertFalse(transport.savedRecordNames.contains(rowName), "The row was saved without its folder.")
    }

    // MARK: - Pinned rows an older build deletes, and pinned tabs that arrive without one

    func testAPinnedRowAnOlderBuildDeletedGoesUpAgainOnTheNextLaunchWithTheClockItHad() throws {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        let zone = FakeCloudKitZone()
        engine.reconcile()
        zone.sendQueuedChanges(from: transport, to: engine)
        let tab = library.pinnedTabs[0]
        let rowName = SidebarNodeRecordName.make(pinnedTabID: tab.id)
        let savedClock = try XCTUnwrap(zone.records[rowName]?[secure: "clientModifiedAt"] as? Date)

        engine.absorbIncoming(modifications: [], deletions: [(id: id(rowName), type: SyncRecordType.pinnedTabRow)])
        XCTAssertEqual(engine._test_keptPinnedRowNames, [rowName], "The premise is gone: the row was not kept.")
        engine.flushPendingCacheWrites()

        let relaunched = RecordingSyncTransport()
        let next = makeEngine(store, relaunched)
        next.reconcile()

        XCTAssertEqual(relaunched.savedRecordNames, [rowName], "The next launch did not upload the kept row again, or uploaded more.")
        let clock = try XCTUnwrap(next._test_pendingClock(rowName))
        XCTAssertEqual(clock.timeIntervalSince1970, savedClock.timeIntervalSince1970, accuracy: 1, "The row went up claiming to be a new edit.")
        XCTAssertEqual(store.state.spaces[0].pinned, library.space.pinned)
    }

    func testANewDeviceGivesAPinnedTabThatCameWithoutARowOneThatTheRealRowOutranks() throws {
        let library = makeLibrary()
        let records = recordsPushed(by: library.state)
        let tab = library.pinnedTabs[1]
        let rowName = SidebarNodeRecordName.make(pinnedTabID: tab.id)
        let realRow = try XCTUnwrap(records.first { $0.recordID.recordName == rowName })
        let receiver = StubSyncableStore(state: OrbitState())
        let transport = RecordingSyncTransport()
        let engine = makeEngine(receiver, transport)

        engine.absorbIncoming(modifications: records.filter { $0 !== realRow }, deletions: [])

        let space = try XCTUnwrap(receiver.state.spaces.first)
        XCTAssertTrue(space.pinned.flatMap(\.allTabIDs).contains(tab.id), "A pinned tab that arrived without its row is nowhere in the sidebar.")
        engine.reconcile()
        XCTAssertTrue(transport.savedRecordNames.contains(rowName), "The made-up row was not uploaded for other new devices.")
        XCTAssertEqual(engine._test_pendingClock(rowName), tab.createdAt, "The made-up row claims to be newer than the real one.")

        engine.absorbIncoming(modifications: [realRow], deletions: [])
        XCTAssertEqual(receiver.state.spaces.first?.pinned, library.space.pinned, "The real row did not put the tab back in its folder.")
    }

    func testARowSavedAgainFromAStaleCopyDoesNotPinBackATabUnpinnedSince() throws {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        let zone = FakeCloudKitZone()
        engine.reconcile()
        zone.sendQueuedChanges(from: transport, to: engine)
        let tab = library.pinnedTabs[0]
        let rowName = SidebarNodeRecordName.make(pinnedTabID: tab.id)
        let savedClock = try XCTUnwrap(zone.records[rowName]?[secure: "clientModifiedAt"] as? Date)
        var unpinned = tab
        unpinned.section = .today
        let unpinnedRecord = SyncRecordMapping.tabRecord(from: unpinned, clientModifiedAt: Date().addingTimeInterval(30), existing: nil)

        // another device unpinned it; its row's delete came first, so it was held as an older build's delete
        engine.absorbIncoming(modifications: [], deletions: [(id: id(rowName), type: SyncRecordType.pinnedTabRow)])
        engine.absorbIncoming(modifications: [unpinnedRecord], deletions: [])
        engine.reconcile()
        XCTAssertFalse(engine._test_keptPinnedRowNames.contains(rowName), "A row for a tab unpinned since was still held for upload.")

        // a device that kept the row saves it again with the clock it had
        let resaved = SyncRecordMapping.sidebarNodeRecord(
            from: FlatSidebarNode(id: tab.id, spaceID: library.space.id, parentID: library.folder.id, order: 0, kind: .tab),
            clientModifiedAt: savedClock, existing: nil
        )
        engine.absorbIncoming(modifications: [resaved], deletions: [])

        XCTAssertFalse(store.state.spaces[0].pinned.flatMap(\.allTabIDs).contains(tab.id), "A stale row pinned back a tab unpinned since.")
        XCTAssertTrue(store.state.spaces[0].today.contains(tab.id))
        transport.reset()
        engine.reconcile()
        XCTAssertTrue(transport.deletedRecordNames.contains(rowName), "The stale row was left in iCloud.")
    }

    // MARK: - Device presence

    func testThisDevicesOwnPresenceDeletedByAnOlderBuildStaysAndGoesUpWithItsNextUpdate() {
        var state = makeLibrary().state
        let presence = DevicePresence(id: DevicePresence.localID, name: "This Mac", platform: .mac, model: "Mac15,3", lastActiveAt: Date())
        state.devices = [presence]
        let store = StubSyncableStore(state: state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        engine.reconcile()
        accept(engine, transport)
        let name = presence.id.uuidString

        engine.absorbIncoming(modifications: [], deletions: [(id: id(name), type: SyncRecordType.device)])

        XCTAssertEqual(store.state.devices.map(\.id), [presence.id], "This device's own presence left its document.")
        XCTAssertFalse(engine._test_isTombstoned(name))
        transport.reset()
        engine.reconcile()
        XCTAssertFalse(transport.savedRecordNames.contains(name), "The presence went straight back up for the older build to delete again.")
        store.applySyncEngineUpdate { $0.devices[0].lastActiveAt = Date().addingTimeInterval(60) }
        engine.reconcile()
        XCTAssertTrue(transport.savedRecordNames.contains(name), "The presence did not go up with its next update.")
    }

    // MARK: - A launch with sync paused

    func testAPausedLaunchNeitherFetchesNorSendsOnItsOwnYetReplaceICloudDoesBoth() async throws {
        setenv(SyncPreferences.pausedEnvironmentName, "1", 1)
        defer { unsetenv(SyncPreferences.pausedEnvironmentName) }
        XCTAssertTrue(SyncPreferences.isPausedForThisLaunch, "The premise is gone: the pause is not on.")
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = try await startedEngine(store, transport)

        store.applySyncEngineUpdate { $0.spaces[0].name = "Edited while paused" }
        engine.reconcile()
        await engine.refreshNow()
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(transport.fetchCount, 0, "A paused launch fetched on its own.")
        XCTAssertEqual(transport.sendCount, 0, "A paused launch sent on its own.")
        XCTAssertFalse(engine.status.isActivelyWorking, "A paused launch says it is syncing: \(engine.status)")

        await engine.replaceICloudWithThisMac()

        XCTAssertGreaterThan(transport.fetchCount, 0, "Replace iCloud did not fetch while paused.")
        XCTAssertGreaterThan(transport.sendCount, 0, "Replace iCloud did not send while paused.")
        XCTAssertFalse(engine.status.isActivelyWorking, "Status stayed on syncing after the replace: \(engine.status)")
        XCTAssertNil(engine.lastProblem)
    }

    // MARK: - Deletes and closes win over older copies

    func testACopyOfADeletedRecordSavedAgainUneditedIsDeletedAgainEvenAfterTheDeleteLanded() throws {
        var library = makeLibrary()
        let extraSpace = Space(name: "Spare", profileID: library.profile.id, order: 2, createdAt: Date(timeIntervalSince1970: 1_700_002_000))
        library.state.spaces.append(extraSpace)
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        let zone = FakeCloudKitZone()
        engine.reconcile()
        zone.sendQueuedChanges(from: transport, to: engine)
        let tab = library.todayTabs[0]
        let favorite = library.space.favorites[0]
        let names = [tab.id.uuidString, favorite.id.uuidString, extraSpace.id.uuidString]
        let copies = try names.map { name in try XCTUnwrap(zone.records[name], "\(name) never reached iCloud.") }

        removeTodayTab(tab.id, from: store)
        store.applySyncEngineUpdate { state in
            state.spaces[0].favorites.removeAll { $0.id == favorite.id }
            state.spaces.removeAll { $0.id == extraSpace.id }
        }
        engine.reconcile()
        zone.sendQueuedChanges(from: transport, to: engine)
        XCTAssertTrue(engine._test_pendingDeleteNames.isEmpty, "The premise is gone: the deletes did not land.")
        transport.reset()

        // a device that never heard of the deletes saves its unedited copies again
        engine.absorbIncoming(modifications: copies, deletions: [])

        XCTAssertNil(store.state.tabs[tab.id], "A closed-for-good tab came back from a stale copy.")
        XCTAssertFalse(store.state.spaces[0].favorites.contains { $0.id == favorite.id }, "A removed favorite came back from a stale copy.")
        XCTAssertFalse(store.state.spaces.contains { $0.id == extraSpace.id }, "A removed space came back from a stale copy.")
        XCTAssertEqual(transport.deletedRecordNames, Set(names), "The deletes were not sent again.")

        // an edit made after the delete brings the record back
        var reopened = tab
        reopened.title = "Opened again on purpose"
        let newer = SyncRecordMapping.tabRecord(from: reopened, clientModifiedAt: Date().addingTimeInterval(60), existing: nil)
        engine.absorbIncoming(modifications: [newer], deletions: [])
        XCTAssertEqual(store.state.tabs[tab.id]?.title, "Opened again on purpose", "An edit made after the delete was refused.")
    }

    func testATabClosedHereIsNotReopenedByAnOlderCopyOfItOrOfItsTodayRow() throws {
        let library = makeLibrary()
        let tab = library.todayTabs[1]
        let closedAt = Date()
        var closed = library.state
        closed.spaces[0].today.removeAll { $0 == tab.id }
        closed.tabs[tab.id]?.section = .archived
        closed.tabs[tab.id]?.archivedAt = closedAt
        closed.tabs[tab.id]?.isUnloaded = true
        let store = StubSyncableStore(state: closed)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        let todayName = TodayEntryRecordName.make(spaceID: library.space.id, tabID: tab.id)
        let openCopy = SyncRecordMapping.tabRecord(from: tab, clientModifiedAt: closedAt.addingTimeInterval(-60), existing: nil)
        let rowCopy = SyncRecordMapping.todayEntryRecord(
            from: FlatTodayEntry(spaceID: library.space.id, tabID: tab.id, order: 1), clientModifiedAt: closedAt.addingTimeInterval(-60), existing: nil
        )

        engine.absorbIncoming(modifications: [openCopy, rowCopy], deletions: [])

        XCTAssertEqual(store.state.tabs[tab.id]?.section, .archived, "An older open copy reopened a closed tab.")
        XCTAssertFalse(store.state.spaces[0].today.contains(tab.id), "An older Today row put a closed tab back in Today.")
        XCTAssertTrue(transport.deletedRecordNames.contains(todayName), "The older Today row was left in iCloud.")
        engine.reconcile()
        XCTAssertTrue(transport.savedRecordNames.contains(tab.id.uuidString), "The close was not saved over the older open copy.")

        var restored = tab
        restored.title = "Restored on purpose"
        let restore = SyncRecordMapping.tabRecord(from: restored, clientModifiedAt: closedAt.addingTimeInterval(60), existing: nil)
        engine.absorbIncoming(modifications: [restore], deletions: [])
        XCTAssertEqual(store.state.tabs[tab.id]?.section, .today, "A restore made after the close was refused.")
        XCTAssertTrue(store.state.spaces[0].today.contains(tab.id), "The restored tab is not in Today.")
    }

    func testAnEditOnlyBeatsADeleteWhenItWasMadeAfterIt() {
        let deletedAt = Date()
        func copy(editedAt offset: TimeInterval) -> CKRecord {
            SyncRecordMapping.tabRecord(from: makeLibrary().todayTabs[0], clientModifiedAt: deletedAt.addingTimeInterval(offset), existing: nil)
        }
        XCTAssertFalse(CloudSyncEngine.editTime(of: copy(editedAt: -30), isAfter: deletedAt))
        XCTAssertFalse(CloudSyncEngine.editTime(of: copy(editedAt: 1), isAfter: deletedAt), "Ordinary clock skew let an edit beat the delete.")
        XCTAssertTrue(CloudSyncEngine.editTime(of: copy(editedAt: 10), isAfter: deletedAt))
    }

    // MARK: - Healing what an earlier sync left contradictory

    func testATodayListHoldingClosedPinnedOrRepeatedTabsIsHealedAndOnlyItsRowsArePushed() {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        engine.reconcile()
        accept(engine, transport)
        let closed = library.todayTabs[0]
        let pinned = library.pinnedTabs[0]
        store.applySyncEngineUpdate { state in
            state.tabs[closed.id]?.section = .archived
            state.tabs[closed.id]?.archivedAt = Date()
            state.spaces[0].today.append(pinned.id)
            state.spaces[0].today.append(library.todayTabs[2].id)
        }
        transport.reset()

        engine.reconcile()

        XCTAssertEqual(store.state.spaces[0].today, library.todayTabs.dropFirst().map(\.id), "Today still holds a closed, pinned or repeated tab.")
        XCTAssertEqual(store.state.spaces[0].pinned, library.space.pinned, "Healing Today moved a pinned tab.")
        XCTAssertEqual(Set(store.state.tabs.keys), Set(library.state.tabs.keys), "Healing removed a tab.")
        XCTAssertEqual(transport.deletedRecordNames, [TodayEntryRecordName.make(spaceID: library.space.id, tabID: closed.id)])
        let allowed = Set(library.todayTabs.map { TodayEntryRecordName.make(spaceID: library.space.id, tabID: $0.id) }).union([closed.id.uuidString])
        XCTAssertTrue(transport.savedRecordNames.isSubset(of: allowed), "Healing pushed more than Today's rows: \(transport.savedRecordNames.subtracting(allowed).sorted())")
    }

    private func makeFirstRunState() -> OrbitState {
        let stateStore = StateStore(rootDirectory: scratch.appendingPathComponent("FirstRun-\(UUID().uuidString)", isDirectory: true), maxBackups: 1)
        return BrowserStore(stateStore: stateStore, autoArchiveInterval: nil).state
    }

    // the records a build that uploads an untouched first-run default straight away pushes for it
    private func recordsAnOlderBuildPushed(_ state: OrbitState) -> [CKRecord] {
        let clock = Date()
        return CloudSyncEngine.desiredPushes(from: state).values.compactMap { push -> CKRecord? in
            switch push.payload {
            case .profile(let model): return SyncRecordMapping.profileRecord(from: model, clientModifiedAt: clock, existing: nil)
            case .space(let model): return SyncRecordMapping.spaceRecord(from: model, clientModifiedAt: clock, existing: nil)
            case .favorite(let model): return SyncRecordMapping.favoriteRecord(from: model, clientModifiedAt: clock, existing: nil)
            case .sidebarNode(let model): return SyncRecordMapping.sidebarNodeRecord(from: model, clientModifiedAt: clock, existing: nil)
            case .todayEntry(let model): return SyncRecordMapping.todayEntryRecord(from: model, clientModifiedAt: clock, existing: nil)
            case .tab(let model): return SyncRecordMapping.tabRecord(from: model, clientModifiedAt: clock, existing: nil)
            case .boost, .easel, .note, .routingRule, .device: return nil
            }
        }
    }

    func testAFirstRunSpaceAnotherDeviceUploadedNextToTheUsersOwnIsRemovedAndDeleted() throws {
        let library = makeLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        engine.reconcile()
        accept(engine, transport)
        let bootstrap = makeFirstRunState()
        let firstRun = try XCTUnwrap(CloudSyncEngine.firstRunBootstrap(in: bootstrap))

        engine.absorbIncoming(modifications: recordsAnOlderBuildPushed(bootstrap), deletions: [])
        XCTAssertTrue(store.state.spaces.contains { $0.id == firstRun.spaceID }, "The premise is gone: the stray space did not arrive.")
        transport.reset()
        engine.reconcile()

        XCTAssertFalse(store.state.spaces.contains { $0.id == firstRun.spaceID }, "The stray first-run space stayed next to the user's own.")
        XCTAssertFalse(store.state.profiles.contains { $0.id == firstRun.profileID })
        XCTAssertTrue(transport.deletedRecordNames.isSuperset(of: [firstRun.spaceID.uuidString, firstRun.profileID.uuidString]), "The stray stayed in iCloud.")
        XCTAssertEqual(store.state.spaces.map(\.id), [library.space.id])
        XCTAssertEqual(Set(store.state.tabs.keys), Set(library.state.tabs.keys), "Removing the stray touched the user's own tabs.")
    }

    func testADefaultProfileMadeHereOrOlderThanTheUsersSpacesIsKept() throws {
        let library = makeLibrary()
        let local = makeFirstRunState()
        let localRun = try XCTUnwrap(CloudSyncEngine.firstRunBootstrap(in: local))
        var state = library.state
        state.profiles += local.profiles.filter { $0.id == localRun.profileID }
        state.spaces += local.spaces.filter { $0.id == localRun.spaceID }
        for tab in local.tabs.values where tab.spaceID == localRun.spaceID { state.tabs[tab.id] = tab }
        let store = StubSyncableStore(state: state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)

        engine.reconcile()
        XCTAssertTrue(store.state.spaces.contains { $0.id == localRun.spaceID }, "A default profile made on this device was removed as a stray.")
        XCTAssertFalse(transport.deletedRecordNames.contains(localRun.spaceID.uuidString))
        accept(engine, transport)

        var older = makeFirstRunState()
        let olderRun = try XCTUnwrap(CloudSyncEngine.firstRunBootstrap(in: older))
        let index = try XCTUnwrap(older.spaces.firstIndex { $0.id == olderRun.spaceID })
        older.spaces[index].createdAt = Date(timeIntervalSince1970: 1_600_000_000)
        engine.absorbIncoming(modifications: recordsAnOlderBuildPushed(older), deletions: [])
        transport.reset()
        engine.reconcile()

        XCTAssertTrue(store.state.spaces.contains { $0.id == olderRun.spaceID }, "A default that predates the user's own spaces was removed as a stray.")
        XCTAssertTrue(store.state.profiles.contains { $0.id == olderRun.profileID })
        XCTAssertTrue(transport.deletedRecordNames.isEmpty, "Keeping the defaults still deleted \(transport.deletedRecordNames.sorted())")
    }

    func testAFirstRunSpaceWhoseLookWasChangedIsNotUntouched() throws {
        let fresh = makeFirstRunState()
        let firstRun = try XCTUnwrap(CloudSyncEngine.firstRunBootstrap(in: fresh), "A fresh first-run space is not recognised.")
        let index = try XCTUnwrap(fresh.spaces.firstIndex { $0.id == firstRun.spaceID })
        let changes: [(String, (inout Space) -> Void)] = [
            ("icon", { $0.icon = "star" }),
            ("emoji", { $0.iconIsEmoji = true }),
            ("icon kind", { $0.iconKind = .emoji }),
            ("icon image", { $0.iconImageID = UUID() }),
            ("theme", { $0.theme.angle = 90 }),
        ]
        for (what, change) in changes {
            var state = fresh
            change(&state.spaces[index])
            XCTAssertNil(CloudSyncEngine.firstRunBootstrap(in: state), "A first-run space with its \(what) changed still counts as untouched.")
        }
    }

    func testAFirstRunSpaceWithChangedFavoritesTodayOrPageIsNotUntouched() throws {
        let fresh = makeFirstRunState()
        let firstRun = try XCTUnwrap(CloudSyncEngine.firstRunBootstrap(in: fresh))
        let index = try XCTUnwrap(fresh.spaces.firstIndex { $0.id == firstRun.spaceID })
        let tabID = try XCTUnwrap(fresh.spaces[index].today.first)
        let changes: [(String, (inout OrbitState) -> Void)] = [
            ("favorite title", { $0.spaces[index].favorites[0].title = "Mine" }),
            ("favorite icon", { $0.spaces[index].favorites[0].customIcon = "star" }),
            ("favorite emoji", { $0.spaces[index].favorites[0].customIconIsEmoji = true }),
            ("today", { $0.spaces[index].today = [] }),
            ("page host", { $0.tabs[tabID]?.url = URL(string: "https://elsewhere.orbit-browser.app")! }),
        ]
        for (what, change) in changes {
            var state = fresh
            change(&state)
            XCTAssertNil(CloudSyncEngine.firstRunBootstrap(in: state), "A first-run space with its \(what) changed still counts as untouched.")
        }
    }

    // MARK: - Split views

    private func makeSplitLibrary() -> (library: Library, group: SplitGroup) {
        var library = makeLibrary()
        let panes = [library.todayTabs[0].id, library.todayTabs[1].id]
        let group = SplitGroup(tabIDs: panes, fractions: [0.3, 0.7], axis: .vertical)
        for (index, tabID) in panes.enumerated() {
            library.state.tabs[tabID]?.splitGroupID = group.id
            library.state.tabs[tabID]?.splitIndex = index
        }
        library.state.splitGroups = [group.id: group]
        return (library, group)
    }

    private func sidebarRows(_ state: OrbitState) -> [SidebarSplitRowGroup<Tab>] {
        groupedSidebarRows(
            state.spaces[0].today.compactMap { state.tabs[$0] },
            splitGroup: { tabID in state.tabs[tabID]?.splitGroupID.flatMap { state.splitGroups[$0] } }
        )
    }

    func testASplitSurvivesAnOlderCopyOfOnePaneSavedWithoutIt() throws {
        let (library, group) = makeSplitLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        let zone = FakeCloudKitZone()
        engine.reconcile()
        zone.sendQueuedChanges(from: transport, to: engine)
        var pane = try XCTUnwrap(library.state.tabs[group.tabIDs[1]])
        pane.splitGroupID = nil
        pane.splitIndex = 0
        let stale = SyncRecordMapping.tabRecord(from: pane, clientModifiedAt: Date().addingTimeInterval(-3600), existing: nil)

        engine.absorbIncoming(modifications: [stale], deletions: [])

        XCTAssertEqual(store.state.tabs[pane.id]?.splitGroupID, group.id, "An older copy pulled a pane out of the split.")
        XCTAssertEqual(store.state.splitGroups[group.id], group, "The split lost its fractions or axis.")
        XCTAssertEqual(sidebarRows(store.state).filter { if case .split = $0 { true } else { false } }.count, 1)
        transport.reset()
        engine.reconcile()
        XCTAssertTrue(transport.savedRecordNames.contains(pane.id.uuidString), "The split was not saved back over the older copy.")
    }

    func testPanesReorderedOnAnotherDeviceKeepTheirSizes() throws {
        let space = Space(name: "Work", profileID: UUID())
        let tabs = (0..<2).map { Tab(spaceID: space.id, section: .today, url: URL(string: "https://example.com/\($0)")!, title: "\($0)") }
        var state = OrbitState()
        state.spaces = [space]
        let group = SplitGroup(tabIDs: tabs.map(\.id), fractions: [0.3, 0.7])
        state.splitGroups[group.id] = group
        for (index, tab) in tabs.enumerated() {
            state.tabs[tab.id] = tab
            state.tabs[tab.id]?.splitGroupID = group.id
            state.tabs[tab.id]?.splitIndex = 1 - index
        }

        XCTAssertTrue(CloudSyncEngine.healSplitGroups(&state))

        let healed = try XCTUnwrap(state.splitGroups[group.id])
        XCTAssertEqual(healed.tabIDs, [tabs[1].id, tabs[0].id])
        XCTAssertEqual(healed.fractions[0], 0.7, accuracy: 0.0001)
        XCTAssertEqual(healed.fractions[1], 0.3, accuracy: 0.0001)
    }

    func testATabShownAsAPaneAndAgainOnItsOwnHealsToOneSplitRow() {
        let (library, group) = makeSplitLibrary()
        var broken = library.state
        // a pane listed twice, the panes apart, and the group entry lost
        broken.spaces[0].today = [group.tabIDs[0], library.todayTabs[2].id, group.tabIDs[1], library.todayTabs[3].id, group.tabIDs[0]]
        broken.splitGroups = [:]
        let store = StubSyncableStore(state: broken)
        let engine = makeEngine(store, RecordingSyncTransport())

        engine.reconcile()

        let today = store.state.spaces[0].today
        XCTAssertEqual(Set(today).count, today.count, "A tab still shows twice: \(today)")
        XCTAssertEqual(store.state.splitGroups[group.id]?.tabIDs, group.tabIDs, "The split was not rebuilt from its panes.")
        let rows = sidebarRows(store.state)
        let splitRows = rows.compactMap { row -> [TabID]? in if case .split(_, let tabs) = row { return tabs.map(\.id) } else { return nil } }
        XCTAssertEqual(splitRows, [group.tabIDs], "The panes do not render as one split row.")
        XCTAssertFalse(
            rows.contains { if case .single(let tab) = $0 { return group.tabIDs.contains(tab.id) } else { return false } },
            "A pane also shows as a row of its own."
        )
    }

    func testASplitTheOtherDeviceSeparatedAfterwardsComesApart() throws {
        let (library, group) = makeSplitLibrary()
        let store = StubSyncableStore(state: library.state)
        let transport = RecordingSyncTransport()
        let engine = makeEngine(store, transport)
        engine.reconcile()
        accept(engine, transport)
        let separated = try group.tabIDs.map { tabID -> CKRecord in
            var tab = try XCTUnwrap(library.state.tabs[tabID])
            tab.splitGroupID = nil
            tab.splitIndex = 0
            return SyncRecordMapping.tabRecord(from: tab, clientModifiedAt: Date().addingTimeInterval(60), existing: nil)
        }

        engine.absorbIncoming(modifications: separated, deletions: [])

        for tabID in group.tabIDs {
            XCTAssertNil(store.state.tabs[tabID]?.splitGroupID, "A pane separated later on another device stayed in the split.")
        }
        XCTAssertNil(store.state.splitGroups[group.id], "The separated split's group stayed.")
        XCTAssertFalse(sidebarRows(store.state).contains { if case .split = $0 { true } else { false } })
        XCTAssertEqual(store.state.spaces[0].today, library.space.today)
    }
}

final class StubSyncableStore: SyncableStore {
    var state: OrbitState
    private(set) var applyCount = 0

    init(state: OrbitState) {
        self.state = state
    }

    var syncSnapshot: OrbitState { state }

    func applySyncEngineUpdate(_ mutate: (inout OrbitState) -> Void) {
        applyCount += 1
        var newState = state
        mutate(&newState)
        state = newState
    }
}

@MainActor
final class RecordingSyncTransport: SyncTransport {

    private(set) var isActivated = false
    private(set) var activateCount = 0
    private(set) var fetchCount = 0
    private(set) var sendCount = 0

    var accountStatusResult: Result<CKAccountStatus, Error> = .success(.available)

    var activateError: Error?

    private(set) var addedRecordZoneChanges: [CKSyncEngine.PendingRecordZoneChange] = []
    private(set) var removedRecordZoneChanges: [CKSyncEngine.PendingRecordZoneChange] = []
    private(set) var addedDatabaseChanges: [CKSyncEngine.PendingDatabaseChange] = []
    private var pendingDatabase: [CKSyncEngine.PendingDatabaseChange] = []

    private(set) var sentDatabaseChangeBatches: [[CKSyncEngine.PendingDatabaseChange]] = []
    private(set) var deactivateCount = 0
    private(set) var activationsHadSerialization: [Bool] = []

    var sendError: Error?
    var sendErrorQueue: [Error?] = []
    var onSend: (@MainActor () -> Void)?
    var fetchError: Error?
    var onFetch: (@MainActor () -> Void)?
    /// Models a transient failure: the send returns normally but the zone deletion stays queued.
    var keepsDatabaseChangesPendingOnSend = false

    func activate(delegate: any CKSyncEngineDelegate, stateSerialization: CKSyncEngine.State.Serialization?) throws {
        activateCount += 1
        if let activateError { throw activateError }
        activationsHadSerialization.append(stateSerialization != nil)
        isActivated = true
    }

    func deactivate() {
        deactivateCount += 1
        isActivated = false
    }

    func isCurrent(_ engine: CKSyncEngine) -> Bool { isActivated }

    func accountStatus() async throws -> CKAccountStatus {
        try accountStatusResult.get()
    }

    var pendingRecordZoneChanges: [CKSyncEngine.PendingRecordZoneChange] {
        let removedNames = Set(removedRecordZoneChanges.map(Self.recordName(of:)))
        return addedRecordZoneChanges.filter { !removedNames.contains(Self.recordName(of: $0)) }
    }

    var pendingDatabaseChanges: [CKSyncEngine.PendingDatabaseChange] { pendingDatabase }

    func add(pendingRecordZoneChanges changes: [CKSyncEngine.PendingRecordZoneChange]) {
        addedRecordZoneChanges.append(contentsOf: changes)
    }

    func remove(pendingRecordZoneChanges changes: [CKSyncEngine.PendingRecordZoneChange]) {
        removedRecordZoneChanges.append(contentsOf: changes)
    }

    func add(pendingDatabaseChanges changes: [CKSyncEngine.PendingDatabaseChange]) {
        addedDatabaseChanges.append(contentsOf: changes)
        pendingDatabase.append(contentsOf: changes)
    }

    func remove(pendingDatabaseChanges changes: [CKSyncEngine.PendingDatabaseChange]) {
        let removed = Set(changes.map(Self.zoneKey(of:)))
        pendingDatabase.removeAll { removed.contains(Self.zoneKey(of: $0)) }
    }

    /// Whether each call arrived with `SimulatedDelegateCallback` set, in call order.
    private(set) var fetchCallsInsideDelegateCallback: [Bool] = []
    private(set) var sendCallsInsideDelegateCallback: [Bool] = []

    func fetchChanges() async throws {
        fetchCount += 1
        fetchCallsInsideDelegateCallback.append(SimulatedDelegateCallback.isActive)
        onFetch?()
        if let fetchError { throw fetchError }
    }

    func sendChanges() async throws {
        sendCount += 1
        sendCallsInsideDelegateCallback.append(SimulatedDelegateCallback.isActive)
        sentDatabaseChangeBatches.append(pendingDatabase)
        onSend?()
        if !sendErrorQueue.isEmpty, let queued = sendErrorQueue.removeFirst() { throw queued }
        if let sendError { throw sendError }
        if !keepsDatabaseChangesPendingOnSend { pendingDatabase.removeAll() }
    }

    // MARK: Assertions

    var savedRecordNames: Set<String> {
        Set(addedRecordZoneChanges.compactMap { change in
            if case .saveRecord(let id) = change { return id.recordName }
            return nil
        })
    }

    var deletedRecordNames: Set<String> {
        Set(addedRecordZoneChanges.compactMap { change in
            if case .deleteRecord(let id) = change { return id.recordName }
            return nil
        })
    }

    var removedRecordNames: Set<String> {
        Set(removedRecordZoneChanges.map(Self.recordName(of:)))
    }

    func reset() {
        addedRecordZoneChanges.removeAll()
        removedRecordZoneChanges.removeAll()
        addedDatabaseChanges.removeAll()
        pendingDatabase.removeAll()
        sentDatabaseChangeBatches.removeAll()
        deactivateCount = 0
        activationsHadSerialization.removeAll()
        fetchCount = 0
        sendCount = 0
        fetchCallsInsideDelegateCallback.removeAll()
        sendCallsInsideDelegateCallback.removeAll()
    }

    private static func zoneKey(of change: CKSyncEngine.PendingDatabaseChange) -> String {
        switch change {
        case .saveZone(let zone): return "save:\(zone.zoneID.zoneName)"
        case .deleteZone(let id): return "delete:\(id.zoneName)"
        @unknown default: return ""
        }
    }

    private static func recordName(of change: CKSyncEngine.PendingRecordZoneChange) -> String {
        switch change {
        case .saveRecord(let id): return id.recordName
        case .deleteRecord(let id): return id.recordName
        @unknown default: return ""
        }
    }
}

// a server zone that keeps the records the engine sends and, like cloudkit, refuses to change a record's type
@MainActor
final class FakeCloudKitZone {
    private(set) var records: [String: CKRecord] = [:]
    // how far each device's queue has been sent, so one zone can serve several devices and relaunches
    private var sentChangeCounts: [ObjectIdentifier: Int] = [:]
    // types the production schema lacks: every save of one is refused as cloudkit refuses it
    var undeployedRecordTypes: Set<String> = []

    func store(_ record: CKRecord) {
        records[record.recordID.recordName] = record
    }

    func sendQueuedChanges(from transport: RecordingSyncTransport, to engine: CloudSyncEngine) {
        let device = ObjectIdentifier(transport)
        for _ in 0..<10 {
            let changes = Array(transport.addedRecordZoneChanges.dropFirst(sentChangeCounts[device] ?? 0))
            sentChangeCounts[device] = transport.addedRecordZoneChanges.count
            guard !changes.isEmpty else { return }

            var saved: [CKRecord] = []
            var deleted: [CKRecord.ID] = []
            var failedSaves: [(CKRecord, CKError)] = []
            var failedDeletes: [(CKRecord.ID, CKError)] = []
            for change in changes {
                switch change {
                case .saveRecord(let id):
                    guard let record = engine.buildRecordForSave(recordID: id) else { continue }
                    if undeployedRecordTypes.contains(record.recordType) {
                        failedSaves.append((record, CKError(.serverRejectedRequest, userInfo: [
                            NSLocalizedDescriptionKey: "Error saving record <CKRecordID: 0x1; recordName=\(id.recordName), zoneID=OrbitState:__defaultOwner__> to server: Cannot create new type \(record.recordType) in production schema",
                        ])))
                    } else if let existing = records[id.recordName], existing.recordType != record.recordType {
                        failedSaves.append((record, CKError(.serverRecordChanged, userInfo: [
                            CKRecordChangedErrorServerRecordKey: existing,
                            CKRecordChangedErrorClientRecordKey: record,
                        ])))
                    } else {
                        records[id.recordName] = record
                        saved.append(record)
                    }
                case .deleteRecord(let id):
                    if records.removeValue(forKey: id.recordName) != nil {
                        deleted.append(id)
                    } else {
                        failedDeletes.append((id, CKError(.unknownItem)))
                    }
                @unknown default:
                    continue
                }
            }
            engine.notePushSucceeded(savedRecords: saved, deletedRecordIDs: deleted)
            for (record, error) in failedSaves { engine.handleFailedSave(record: record, error: error) }
            for (id, error) in failedDeletes { engine.handleFailedDelete(recordID: id, error: error) }
        }
    }
}
