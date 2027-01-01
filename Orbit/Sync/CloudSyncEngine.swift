import CloudKit
import CryptoKit
import Foundation
import Observation
import OSLog

// MARK: - Integration seam

@MainActor
public protocol SyncableStore: AnyObject {
    var syncSnapshot: OrbitState { get }

    func applySyncEngineUpdate(_ mutate: (inout OrbitState) -> Void)
}

extension BrowserStore: SyncableStore {
    public var syncSnapshot: OrbitState { state }

    public func applySyncEngineUpdate(_ mutate: (inout OrbitState) -> Void) {
        var newState = state
        mutate(&newState)
        state = newState
    }
}

extension CloudSyncEngine: LibraryDeletionSource {
    func libraryDeletion(forRecordName name: String) -> LibraryDeletion? {
        guard let deletedAt = tombstones.deletedAt[name] else { return nil }
        return LibraryDeletion(deletedAt: deletedAt, deletedContentHash: tombstones.deletedContentHash[name])
    }

    // a device's clock cannot place an edit after the moment iCloud saved it
    func libraryEditTime(forRecordName name: String, claimed: Date) -> Date {
        guard let cached = recordCache[name] else { return claimed }
        let saved = cached.serverModifiedAt ?? decodeSystemFields(cached.systemFieldsData)?.modificationDate
        return saved.map { min($0, claimed) } ?? claimed
    }

    static func libraryContentHash(of boost: Boost) -> String { contentHash(for: .boost(boost)) }
    static func libraryContentHash(of note: Note) -> String { contentHash(for: .note(note)) }
    static func libraryContentHash(of easel: Easel) -> String { contentHash(for: .easel(easel)) }
}

// where easel images are read from for an upload and written to when they arrive
@MainActor
public protocol EaselImageProvider: AnyObject {
    func syncedImageData(fileName: String, forEasel id: UUID) -> Data?
    func storeSyncedImage(_ data: Data, fileName: String, forEasel id: UUID)
}

// MARK: - Initial fetch progress

/// The first complete download from iCloud on a device whose sync caches are new (a fresh install, or sync turned on for the first time).
public struct InitialFetchProgress: Equatable, Sendable {
    /// Records and deletions received from iCloud so far in this download.
    public var receivedRecordCount: Int
    /// True once the download has finished and everything received is in the document.
    public var isComplete: Bool

    public init(receivedRecordCount: Int = 0, isComplete: Bool = false) {
        self.receivedRecordCount = receivedRecordCount
        self.isComplete = isComplete
    }
}

// MARK: - CloudSyncEngine

@MainActor
@Observable
public final class CloudSyncEngine {

    public static let containerIdentifier = "iCloud.com.zak-noble-clarke.Orbit"

    private static let logger = Logger(subsystem: "com.orbit.browser", category: "CloudSyncEngine")

    // types the rest of sync must not wait on; one the server has no schema for is set aside until the next launch.
    static let optionalRecordTypes: Set<String> = [SyncRecordType.device, SyncRecordType.pinnedTabRow]

    // an edit beats a delete only when it was made after it. the editing device's clock is capped by the server's
    // save time, so a fast clock cannot stamp the future and win for good; an edit within two seconds of the delete
    // still loses, which covers ordinary skew between synced clocks without holding back a close undone moments later.
    static let deleteClockTolerance: TimeInterval = 2

    // a pinned row an older build deleted is uploaded again on the next launch, or after a day with no new deletion
    static let keptPinnedRowQuietPeriod: TimeInterval = 24 * 3600

    public static let zoneID = CKRecordZone.ID(zoneName: SyncRecordType.zoneName, ownerName: CKCurrentUserDefaultName)

    static let subscriptionID: CKSubscription.ID = "orbit-state-changes"

    public private(set) var status: SyncStatus = .disabled {
        didSet { if case .idle(let syncedAt?) = status { lastSyncedAt = syncedAt } }
    }

    // outlives the idle status that carried it, so a sync in progress or an error can still say when the last one finished
    public private(set) var lastSyncedAt: Date?

    public private(set) var isRecovering = false

    private var storedProblem: SyncProblem?
    private var unreadableRemoteRecordCount = 0
    private var needsReconcileAfterRecovery = false

    public var lastProblem: SyncProblem? {
        guard case .error(let message) = status, let problem = storedProblem, problem.message == message else { return nil }
        return problem
    }

    public private(set) var isStarted = false

    public private(set) var isEnabled: Bool = SyncPreferences.isEnabled

    /// Non-nil from the moment a device with new sync caches starts its first download until the end of the session.
    public private(set) var initialFetch: InitialFetchProgress?

    private weak var store: (any SyncableStore)?
    private let transport: any SyncTransport
    private let rootDirectory: URL
    private let cacheWriter = SyncCacheWriter()
    @ObservationIgnored private lazy var recordFile = SyncRecordFile<CachedRecord>(url: recordCacheURL)
    private let hashMemo = ContentHashMemo()

    private var recordCache: [String: CachedRecord] = [:]
    @ObservationIgnored private var dirtyCaches: Set<URL> = []
    @ObservationIgnored private var needsInitialCacheWrite = true
    private var tombstones = SyncTombstoneLog() {
        didSet { dirtyCaches.insert(tombstoneLogURL) }
    }

    private var pendingPush: [String: PendingPush] = [:]
    private var pendingLocalModifiedAt: [String: Date] = [:]
    // local deletes iCloud has not confirmed, by record type; kept on disk so a fetched copy cannot bring one back
    private var pendingDeletes: [String: String] = [:] {
        didSet { dirtyCaches.insert(pendingDeletesURL) }
    }
    // what each save in flight was built from, so its success is not mistaken for a later edit's
    private var sentSaves: [String: SentSave] = [:]
    private var pendingAssetFiles: [String: [URL]] = [:]
    private var setAsideRecordTypes: Set<String> = []
    // content hashes of saves iCloud refused for good (too large, no schema for a field); the same content is not
    // sent again this launch, so a refusal is reported once rather than retried with every reconcile
    private var refusedSaves: [String: RefusedSave] = [:]

    private struct RefusedSave {
        var contentHash: String
        var recordType: String
        var problem: SyncProblem
    }
    public weak var easelImages: (any EaselImageProvider)?
    // names whose server record has the wrong type: it is deleted first, then the pending save goes out as a create
    private var mistypedRecordRepairs: Set<String> = []
    // list rows fetched before the space or folder they belong to; they reach the document when it arrives
    private var parkedRows: [String: ParkedEntry] = [:] {
        didSet { dirtyCaches.insert(parkedRowsURL) }
    }
    // the fetch each parked row was parked in; -1 for one parked in an earlier launch
    private var parkedRowGenerations: [String: Int] = [:]
    private var fetchGeneration = 0
    private var currentFetchIsFull = false
    // the next fetch starts from no change token, so it brings everything iCloud holds
    private var nextFetchIsFull = false
    // the parked rows on disk could not be read: everything is fetched again from scratch, and nothing goes up until
    // that fetch has put back what was parked
    private var refetchesForLostParkedRows = false
    // "default" profiles that arrived from icloud, by when; see strayFirstRunBootstraps
    private var arrivedDefaultProfiles: [String: Date] = [:] {
        didSet { dirtyCaches.insert(arrivedDefaultProfilesURL) }
    }
    /// the temporary space was moved off a profile that went away; its website data is on this device only
    @ObservationIgnored public var onTemporarySpaceMoved: ((_ from: ProfileID, _ to: ProfileID) -> Void)?
    private var pinnedRowLedger = PinnedRowLedger() {
        didSet { dirtyCaches.insert(pinnedRowLedgerURL) }
    }
    private let launchedAt = Date()

    // a fetch arrives as many batches; they are gathered here and reach the document once, when the fetch ends
    @ObservationIgnored private var pendingIncoming = IncomingBuckets()
    private var isFetching = false
    private var needsReconcileAfterFetch = false
    // hashes of what the document and iCloud held when the running fetch began; edits are measured against it
    @ObservationIgnored private var fetchBaseline: [String: String]?
    // bumped whenever the CKSyncEngine is replaced, so work begun on the old one cannot finish on the new one
    private var engineGeneration = 0
    private var recoveryPhase: RecoveryPhase?
    // iCloud's zone was deleted elsewhere: the next complete fetch replaces this device's synced data, and nothing is pushed before it
    private var replacesLocalOnNextFetch = false
    private var zoneResetInFlight = false
    private var latestSerialization: CKSyncEngine.State.Serialization?
    private var serializationCleared = false
    private var deferredStateSerialization: CKSyncEngine.State.Serialization?
    private var cachePersistDeferred = false

    private var awaitingFirstFetch = false
    private var heldFirstRun: FirstRunBootstrap?
    private var firstFetchInFlight = false

    private let pushDebounce: Duration
    private let cacheWriteDelay: Duration
    private let compactDelay: Duration
    private let fetchStallTimeout: Duration
    private var cachePersistTask: Task<Void, Never>?
    @ObservationIgnored private var isObservingStore = false

    nonisolated(unsafe) private var accountChangeObservationTask: Task<Void, Never>?
    nonisolated(unsafe) private var retryTask: Task<Void, Never>?
    nonisolated(unsafe) private var debounceTask: Task<Void, Never>?
    nonisolated(unsafe) private var fetchStallTask: Task<Void, Never>?
    nonisolated(unsafe) private var compactTask: Task<Void, Never>?

    // MARK: Init

    public init(
        store: (any SyncableStore)? = nil,
        transport: (any SyncTransport)? = nil,
        rootDirectory: URL? = nil,
        pushDebounce: Duration = .milliseconds(750),
        cacheWriteDelay: Duration = .seconds(2),
        cacheCompactDelay: Duration = .seconds(3600),
        fetchStallTimeout: Duration = .seconds(30)
    ) {
        self.compactDelay = cacheCompactDelay
        self.cacheWriteDelay = cacheWriteDelay
        self.fetchStallTimeout = fetchStallTimeout
        self.transport = transport ?? CloudKitSyncTransport(
            containerIdentifier: Self.containerIdentifier,
            subscriptionID: Self.subscriptionID
        )
        self.rootDirectory = rootDirectory ?? Self.defaultRootDirectory()
        self.pushDebounce = pushDebounce
        self.store = store
        self.isEnabled = SyncPreferences.isEnabled
        loadCaches()
    }

    deinit {
        accountChangeObservationTask?.cancel()
        retryTask?.cancel()
        debounceTask?.cancel()
        fetchStallTask?.cancel()
        compactTask?.cancel()
    }

    // MARK: Public API

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        guard isEnabled else {
            status = .off
            return
        }

        // a replacement interrupted by a quit starts over from a complete fetch, not from the token it reached
        let stateSerialization = replacesLocalOnNextFetch || refetchesForLostParkedRows ? nil : loadStateSerialization()
        do {
            try transport.activate(delegate: self, stateSerialization: stateSerialization)
        } catch SyncTransportError.containerNotEntitled {
            status = .unavailable(reason: .containerNotConfigured)
            return
        } catch {
            status = .error(message: "Orbit couldn't start iCloud sync: \(error.localizedDescription)")
            return
        }
        engineGeneration += 1
        nextFetchIsFull = stateSerialization == nil

        if !awaitingFirstFetch,
           FileManager.default.fileExists(atPath: initialFetchMarkerURL.path)
            || (stateSerialization == nil && recordCache.isEmpty) {
            beginAwaitingFirstFetch()
        }

        transport.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
        requeuePendingDeletes()

        accountChangeObservationTask?.cancel()
        accountChangeObservationTask = Task { [weak self] in
            let changes = NotificationCenter.default.notifications(named: .CKAccountChanged)
            for await _ in changes {
                await self?.refreshAccountStatus()
            }
        }

        if let store, !isObservingStore { observeStoreChanges(store) }

        Task { [weak self] in
            await self?.refreshAccountStatus()
        }
    }

    public func attach(store: any SyncableStore) {
        self.store = store
        guard isStarted else { return }
        observeStoreChanges(store)
        reconcileAndPush()
    }

    public func setEnabled(_ enabled: Bool) {
        SyncPreferences.isEnabled = enabled
        isEnabled = enabled
        guard enabled else {
            // what a running fetch already delivered is in the record cache, so it must reach the document
            if isFetching { finishFetch(completed: false) }
            debounceTask?.cancel()
            retryTask?.cancel()
            status = .off
            if transport.isActivated {
                transport.deactivate()
                engineGeneration += 1
            }
            return
        }
        guard isStarted else {
            status = .disabled
            start()
            return
        }
        if transport.isActivated {
            status = .idle(lastSyncedAt: nil)
            Task { [weak self] in await self?.refreshNow() }
        } else {
            isStarted = false
            status = .disabled
            start()
        }
    }

    public func refreshNow() async {
        guard transport.isActivated, isEnabled, !isRecovering else { return }
        // try again means everything, including what iCloud refused before: the cause may be fixed by now
        forgetRefusedSaves()
        await refreshAccountStatus()
        guard isEligibleToSync else { return }
        reconcile()
        do {
            try await fetchChangesOutsideDelegateCallback()
            try await sendChangesOutsideDelegateCallback()
        } catch {
            handleTopLevelError(error)
        }
    }

    // MARK: Calling into CKSyncEngine

    // CKSyncEngine traps ("BUG IN CLIENT OF CLOUDKIT: Cannot await a call into CKSyncEngine from within a
    // delegate callback") when fetchChanges or sendChanges is awaited by a task it has marked as running
    // inside one of its callbacks. The mark is a task-local, and an unstructured Task copies its creator's
    // task-locals. So a push started from handleEvent carried it: .accountChange (delivered at startup) ->
    // refreshAccountStatus -> reconcileAndPush, a failed save -> scheduleRetry, or a store edit made while
    // absorbing a fetch -> debounceReconcile. Every call into the engine goes through here, in a detached
    // task that starts with no inherited task-locals.

    // a launch with sync paused only talks to iCloud for a recovery the person started.
    private var isHeldByPause: Bool { SyncPreferences.isPausedForThisLaunch && !isRecovering }

    private func fetchChangesOutsideDelegateCallback() async throws {
        guard !isHeldByPause else { return }
        let transport = self.transport
        let generation = engineGeneration
        beginFetch()
        do {
            try await Self.runOutsideDelegateCallback { try await transport.fetchChanges() }
        } catch {
            if generation == engineGeneration { finishFetch(completed: false) }
            throw error
        }
        if generation == engineGeneration { finishFetch(completed: true) }
    }

    private func sendChangesOutsideDelegateCallback() async throws {
        guard !isHeldByPause else { return }
        let transport = self.transport
        try await Self.runOutsideDelegateCallback { try await transport.sendChanges() }
    }

    private static func runOutsideDelegateCallback(
        _ operation: @escaping @MainActor @Sendable () async throws -> Void
    ) async throws {
        let detached = Task.detached { @MainActor in try await operation() }
        try await withTaskCancellationHandler {
            try await detached.value
        } onCancel: {
            detached.cancel()
        }
    }

    private var isEligibleToSync: Bool {
        guard transport.isActivated else { return false }
        switch status {
        case .idle, .syncing: return true
        case .disabled, .off, .unavailable, .error: return false
        }
    }

    // MARK: Account status

    func refreshAccountStatus() async {
        guard transport.isActivated else { return }
        do {
            let accountStatus = try await transport.accountStatus()
            applyAccountStatus(accountStatus)
        } catch {
            status = .error(message: "Couldn't determine iCloud account status: \(error.localizedDescription)")
        }
    }

    private func applyAccountStatus(_ accountStatus: CKAccountStatus) {
        forgetRefusedSaves()
        if let reason = SyncStatus.UnavailableReason(accountStatus: accountStatus) {
            status = .unavailable(reason: reason)
            return
        }
        switch status {
        case .unavailable, .disabled, .error: status = .idle(lastSyncedAt: nil)
        case .off, .idle, .syncing: break
        }
        reconcileAndPush()
    }

    // MARK: Observing local edits

    private func observeStoreChanges(_ store: any SyncableStore) {
        isObservingStore = true
        withObservationTracking {
            _ = store.syncSnapshot
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.debounceReconcile()
                if let store = self.store {
                    self.observeStoreChanges(store)
                }
            }
        }
    }

    private func debounceReconcile() {
        debounceTask?.cancel()
        let debounce = pushDebounce
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled, let self else { return }
            if self.isRecovering {
                self.needsReconcileAfterRecovery = true
                return
            }
            self.reconcileAndPush()
        }
    }

    // MARK: Reconcile (local -> desired CKRecord set -> diff -> push)

    private func reconcileAndPush() {
        guard isEligibleToSync, !isRecovering else { return }
        reconcile()
        if heldFirstRun != nil || replacesLocalOnNextFetch || refetchesForLostParkedRows, !isFetching { fetchFirstChanges() }
        guard !transport.pendingRecordZoneChanges.isEmpty || !transport.pendingDatabaseChanges.isEmpty else { return }
        guard !isHeldByPause else { return }
        status = .syncing
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.sendChangesOutsideDelegateCallback()
            } catch {
                self.handleTopLevelError(error)
            }
        }
    }

    func reconcile() {
        guard let store else { return }
        var firstFetchScope: OrbitState?
        if !isRecovering, holdsPushes(for: store.syncSnapshot, firstFetchScope: &firstFetchScope) {
            needsReconcileAfterFetch = true
            return
        }
        let now = Date()
        if Self.retainedDevices(store.syncSnapshot.devices, now: now).count != store.syncSnapshot.devices.count {
            store.applySyncEngineUpdate { $0.devices = Self.retainedDevices($0.devices, now: now) }
            if let devices = firstFetchScope?.devices {
                firstFetchScope?.devices = Self.retainedDevices(devices, now: now)
            }
        }
        if healDocument(store) { firstFetchScope = nil }
        var pushed = firstFetchScope ?? SyncScope.syncable(store.syncSnapshot)
        removeStrayFirstRunBootstraps(store, scoped: &pushed)
        removeEmptyDefaultProfiles(store, scoped: &pushed, now: now)
        if !isRecovering, let held = untouchedFirstRunToHold(in: pushed) {
            Self.remove(held, from: &pushed)
        }
        var desired = Self.desiredPushes(scoped: pushed, pinnedRowsAsSidebarNodes: writesPinnedRowsAsSidebarNodes)
        pushingLooseRowsAsICloudHoldsThem(&desired)
        diffAndQueue(desired: desired)
    }

    // what an earlier sync left contradictory in the document is put right before it is pushed
    private func healDocument(_ store: any SyncableStore) -> Bool {
        var healed = store.syncSnapshot
        let result = Self.healSidebar(&healed, rowsOnTheirWay: pinnedRowsOnTheirWay())
        guard result.changed else { return false }
        recordRepairedPinnedRows(result.pinnedWithoutRow, in: healed)
        let held = rowsAheadOfTheirTabs(result.misplaced, expired: { _ in false })
        if !held.isEmpty { setParkedRows(parkedRows.merging(held) { parked, _ in parked }) }
        store.applySyncEngineUpdate { $0 = healed }
        return true
    }

    // a first-run default another device uploaded after a zone was emptied is only a duplicate next to the user's own
    private func removeStrayFirstRunBootstraps(_ store: any SyncableStore, scoped: inout OrbitState) {
        let strays = Self.strayFirstRunBootstraps(scoped: scoped, arrivedProfiles: Set(arrivedDefaultProfiles.keys))
        guard !strays.isEmpty else { return }
        Self.logger.notice("removing \(strays.count, privacy: .public) untouched first-run spaces left next to the user's own")
        updateFollowingTemporarySpace(store) { state in
            for stray in strays { Self.remove(stray, from: &state) }
        }
        for stray in strays { Self.remove(stray, from: &scoped) }
    }

    // a first-run default whose Home was deleted leaves its profile behind, one for every install there ever was
    private func removeEmptyDefaultProfiles(_ store: any SyncableStore, scoped: inout OrbitState, now: Date) {
        // part of a full fetch may still be missing, and with it the spaces that use a profile
        guard !awaitingFirstFetch, !nextFetchIsFull else { return }
        let settling = arrivedDefaultProfiles.filter { now.timeIntervalSince($0.value) < Self.defaultProfileSettleTime }
        let empty = Self.emptyDefaultProfiles(scoped: scoped, settling: Set(settling.keys))
        guard !empty.isEmpty else { return }
        Self.logger.notice("removing \(empty.count, privacy: .public) default profiles no space uses")
        updateFollowingTemporarySpace(store) { state in
            state.profiles.removeAll { empty.contains($0.id) }
            state.moveSpaces(fromMissing: empty)
        }
        scoped.profiles.removeAll { empty.contains($0.id) }
    }

    private func updateFollowingTemporarySpace(_ store: any SyncableStore, _ mutate: (inout OrbitState) -> Void) {
        let before = store.syncSnapshot.temporarySpaceProfileID
        store.applySyncEngineUpdate { state in
            mutate(&state)
            state.rehomeTemporarySpaces()
        }
        guard let before, let after = store.syncSnapshot.temporarySpaceProfileID, before != after else { return }
        onTemporarySpaceMoved?(before, after)
    }

    private func diffAndQueue(desired: [String: PendingPush]) {
        let queuedSaveNames = queuedSaveRecordNames()
        var toSave: [(rank: Int, name: String)] = []
        var toDelete: [CKSyncEngine.PendingRecordZoneChange] = []
        var withdrawn: [CKSyncEngine.PendingRecordZoneChange] = []
        let now = Date()

        var cacheChanged = false
        for (name, push) in desired {
            // A record that exists again is not deleted; leaving the tombstone would keep censoring its id out of every ordered merge until it is pruned.
            if tombstones.contains(name) {
                tombstones.forget(name)
                cacheChanged = true
            }
            if pendingDeletes[name] != nil {
                pendingDeletes.removeValue(forKey: name)
                withdrawn.append(.deleteRecord(Self.recordID(push.recordType, name: name)))
                cacheChanged = true
            }
            if setAsideRecordTypes.contains(push.recordType) { continue }
            let hash = hashMemo.hash(of: push.payload, name: name)
            if let refused = refusedSaves[name] {
                if refused.contentHash == hash { continue }
                refusedSaves.removeValue(forKey: name)
            }
            if let cached = recordCache[name], cached.recordType == push.recordType, cached.hashVersion == nil {
                if cached.contentHash == hash || cached.contentHash == Self.legacyContentHash(for: push.payload) {
                    // hashed by a build before 2.7 from the same content; the new hash is recorded, nothing is sent
                    recordCache[name]?.contentHash = hash
                    recordCache[name]?.hashVersion = Self.hashVersion
                    recordCache[name]?.upgradeDocumentHash = nil
                    cacheChanged = true
                } else if cached.upgradeDocumentHash == nil {
                    recordCache[name]?.upgradeDocumentHash = hash
                    cacheChanged = true
                }
            }
            // iCloud holds a copy this build cannot read: nothing from here goes over it unless the person edits it
            if let cached = recordCache[name], cached.isUnreadable == true, cached.recordType == push.recordType,
               cached.unreadableLocalHash == hash {
                continue
            }
            if let cached = recordCache[name], cached.recordType == push.recordType, cached.contentHash == hash {
                if cached.listOrder == nil, backfillListSlot(name: name, push: push) { cacheChanged = true }
                if pendingPush[name] != nil, !mistypedRecordRepairs.contains(name) {
                    // back to what iCloud already holds: the queued save would only send the edit that was undone
                    pendingPush.removeValue(forKey: name)
                    pendingLocalModifiedAt.removeValue(forKey: name)
                    withdrawn.append(.saveRecord(Self.recordID(push.recordType, name: name)))
                }
                continue
            }
            guard let clock = precisionOnlyClock(name: name, hash: hash, queued: queuedSaveNames)
                ?? ledgerClock(for: name, contentHash: hash, now: now, desired: desired) else { continue }
            if awaitsPinnedRowMigration(name: name, push: push, desired: desired) { continue }
            stagePendingPush(push, name: name, contentHash: hash, at: clock)
            toSave.append((Self.saveRank(of: push, parent: { desired[$0] }), name))
        }
        hashMemo.forget(notIn: desired)
        // a refused record that has left the document is not waiting to go up any more
        refusedSaves = refusedSaves.filter { desired[$0.key] != nil }
        if !pinnedRowLedger.rows.isEmpty, pinnedRowLedger.forgetRows(notIn: desired) { cacheChanged = true }
        if releaseLooseRowsThePersonChanged(desired: desired) { cacheChanged = true }

        for (name, cached) in recordCache where desired[name] == nil {
            guard isDeletion(name: name, cached: cached, desired: desired) else { continue }
            toDelete.append(.deleteRecord(Self.recordID(cached.recordType, name: name)))
            tombstones.record(name, at: now)
            pendingDeletes[name] = cached.recordType
        }
        for change in toDelete {
            if case .deleteRecord(let id) = change {
                recordCache.removeValue(forKey: id.recordName)
                pendingPush.removeValue(forKey: id.recordName)
                pendingLocalModifiedAt.removeValue(forKey: id.recordName)
            }
        }
        toDelete.append(contentsOf: unqueuedPendingDeletes(besides: toDelete))

        // what things belong to goes first, so a device that fetches between batches never holds a row without its space or folder
        let orderedSaves: [CKSyncEngine.PendingRecordZoneChange] = toSave
            .sorted { ($0.rank, $0.name) < ($1.rank, $1.name) }
            .compactMap { entry in desired[entry.name].map { .saveRecord(Self.recordID($0.recordType, name: entry.name)) } }

        if !withdrawn.isEmpty { transport.remove(pendingRecordZoneChanges: withdrawn) }
        if !orderedSaves.isEmpty { transport.add(pendingRecordZoneChanges: orderedSaves) }
        if !toDelete.isEmpty { transport.add(pendingRecordZoneChanges: toDelete) }
        if !orderedSaves.isEmpty || !toDelete.isEmpty || cacheChanged { persistCaches() }
    }

    // a record iCloud holds that the document lacks is a deletion, unless it is still on its way here or waits on a
    // replacement. the one rule for a reconcile and for a change made while a fetch runs.
    private func isDeletion(name: String, cached: CachedRecord, desired: [String: PendingPush]) -> Bool {
        // the document cannot hold what this build could not read, so its absence there says nothing; one the
        // document did hold when the unreadable copy came is the person's to delete
        if cached.isUnreadable == true, cached.unreadableLocalHash == nil { return false }
        if isUnarrivedChild(name: name, cached: cached, desired: desired) { return false }
        // a row another device wrote in the new form is not this device's to remove while it cannot write that form
        if cached.recordType == SyncRecordType.pinnedTabRow, writesPinnedRowsAsSidebarNodes { return false }
        if SidebarNodeRecordName.isSupersededTabRow(name: name, recordType: cached.recordType),
           let tabID = SidebarNodeRecordName.supersededPinRowTabID(in: name),
           awaitsPinnedRow(tabID: tabID, desired: desired) { return false }
        return true
    }

    // a list row or tab of a space this device has never held, and has no record of deleting, came in a fetch that
    // has not delivered its space yet; a row parked for its folder is waiting too. neither is a deletion.
    private func isUnarrivedChild(name: String, cached: CachedRecord, desired: [String: PendingPush]) -> Bool {
        if let key = Self.parkKey(recordName: name, recordType: cached.recordType), parkedRows[key] != nil { return true }
        func isUnknown(_ parent: String) -> Bool {
            desired[parent] == nil && recordCache[parent] == nil && !tombstones.contains(parent) && pendingDeletes[parent] == nil
        }
        switch cached.recordType {
        case SyncRecordType.tab, SyncRecordType.favorite, SyncRecordType.todayEntry:
            return cached.groupingKey.map(isUnknown) ?? false
        case SyncRecordType.sidebarNode, SyncRecordType.pinnedTabRow:
            return cached.groupingKey.map(isUnknown) ?? false
        default:
            return false
        }
    }

    // a pinned tab's row moves to a PinnedTabRow; what it replaces stays in icloud until the new row is confirmed there
    private func awaitsPinnedRow(tabID: TabID, desired: [String: PendingPush]) -> Bool {
        // without the new type the tab's row stays in the older form for as long as the tab is pinned
        if writesPinnedRowsAsSidebarNodes { return desired[SidebarNodeRecordName.supersededPinRow(pinnedTabID: tabID)] != nil }
        let name = SidebarNodeRecordName.make(pinnedTabID: tabID)
        return desired[name] != nil && recordCache[name]?.recordType != SyncRecordType.pinnedTabRow
    }

    // a tab whose name icloud still gives to an older build's row replaces that row only once the tab's new row is saved
    private func awaitsPinnedRowMigration(name: String, push: PendingPush, desired: [String: PendingPush]) -> Bool {
        guard push.recordType == SyncRecordType.tab, recordCache[name]?.recordType == SyncRecordType.sidebarNode,
              let tabID = UUID(uuidString: name) else { return false }
        return awaitsPinnedRow(tabID: tabID, desired: desired)
    }

    // the clock a save goes up with, or nil while it waits. a row made up here, or one an older build deleted, goes
    // up with the clock it had while it still holds the content it had then, so any real edit outranks it; an
    // older build's delete is kept until the next launch or a quiet day. once the person changes the row it is an
    // ordinary edit.
    private func ledgerClock(
        for name: String, contentHash hash: String, now: Date = Date(), desired: [String: PendingPush]? = nil
    ) -> Date? {
        guard var row = pinnedRowLedger.rows[name] else {
            return migratedRowClock(name, contentHash: hash) ?? alreadyPinnedTabClock(name, desired: desired) ?? now
        }
        if row.contentHash == nil {
            row.contentHash = hash
            pinnedRowLedger.rows[name] = row
        }
        guard row.contentHash == hash else {
            pinnedRowLedger.rows.removeValue(forKey: name)
            return now
        }
        if let keptAt = row.keptAt, keptAt >= launchedAt, now.timeIntervalSince(keptAt) < Self.keptPinnedRowQuietPeriod { return nil }
        return row.clock
    }

    // a tab row going up under its newer name, exactly as it stood under an older one, is no new edit: it keeps the
    // old row's clock, so a device that upgrades later cannot outrank moves made since with its own stale tree
    private func migratedRowClock(_ name: String, contentHash hash: String) -> Date? {
        guard let tabID = SidebarNodeRecordName.nodeID(in: name) else { return nil }
        let generation = SidebarNodeRecordName.generation(of: name)
        return [SidebarNodeRecordName.supersededPinRow(pinnedTabID: tabID), tabID.uuidString]
            .filter { SidebarNodeRecordName.generation(of: $0) < generation }
            .compactMap { recordCache[$0] }
            .filter { $0.recordType == SyncRecordType.sidebarNode && $0.contentHash == hash }
            .map(\.clientModifiedAt)
            .max()
    }

    // 2.6.7 never uploaded a pinned tab's row. the first row a device writes for a tab iCloud already holds, unchanged,
    // as pinned is no new edit either: it carries the tab's clock, so a device that upgrades later with a stale tree
    // cannot outrank rows moved since
    private func alreadyPinnedTabClock(_ name: String, desired: [String: PendingPush]?) -> Date? {
        guard let desired, let tabID = SidebarNodeRecordName.nodeID(in: name), SidebarNodeRecordName.generation(of: name) > 0,
              recordCache[name] == nil, !hasNamedTabRow(tabID),
              let cached = recordCache[tabID.uuidString], cached.recordType == SyncRecordType.tab,
              let push = desired[tabID.uuidString], case .tab(let tab) = push.payload, tab.section == .pinned,
              cached.contentHash == hashMemo.hash(of: push.payload, name: tabID.uuidString)
        else { return nil }
        return cached.clientModifiedAt
    }

    static func saveRank(of push: PendingPush, parent: (String) -> PendingPush?) -> Int {
        switch push.payload {
        case .profile: return 0
        case .space: return 1
        case .sidebarNode(let node) where node.kind == .folder:
            var depth = 0
            var parentID = node.parentID
            while let id = parentID, depth < 32, case .sidebarNode(let folder)? = parent(id.uuidString)?.payload {
                depth += 1
                parentID = folder.parentID
            }
            return 10 + depth
        case .tab: return 100
        case .sidebarNode, .favorite, .todayEntry: return 200
        case .boost, .easel, .note, .routingRule, .device: return 300
        }
    }

    // caches written before rows kept their place: a row iCloud holds exactly as the document has it sits where it sits here
    private func backfillListSlot(name: String, push: PendingPush) -> Bool {
        guard var cached = recordCache[name], cached.listOrder == nil, let slot = Self.listSlot(for: push.payload) else { return false }
        cached.listOrder = slot.order
        cached.listParent = slot.parent
        recordCache[name] = cached
        return true
    }

    private func backfillListSlots(from desired: [String: PendingPush]) {
        var changed = false
        for (name, push) in desired where Self.listSlot(for: push.payload) != nil {
            guard let cached = recordCache[name], cached.listOrder == nil, cached.recordType == push.recordType,
                  cached.contentHash == hashMemo.hash(of: push.payload, name: name) else { continue }
            if backfillListSlot(name: name, push: push) { changed = true }
        }
        if changed { persistCaches() }
    }

    private func stagePendingPush(_ push: PendingPush, name: String, contentHash: String? = nil, at date: Date = Date()) {
        var stamped = push
        stamped.clientModifiedAt = date
        stamped.contentHash = contentHash ?? hashMemo.hash(of: push.payload, name: name)
        pendingPush[name] = stamped
        pendingLocalModifiedAt[name] = date
    }

    // deletes recorded while a fetch held pushes, or kept from an earlier launch, that are not in the engine's queue
    private func unqueuedPendingDeletes(besides queued: [CKSyncEngine.PendingRecordZoneChange]) -> [CKSyncEngine.PendingRecordZoneChange] {
        guard !pendingDeletes.isEmpty else { return [] }
        var queuedNames = Set(queued.compactMap(Self.deletedRecordName(of:)))
        queuedNames.formUnion(transport.pendingRecordZoneChanges.compactMap(Self.deletedRecordName(of:)))
        return pendingDeletes.keys.filter { !queuedNames.contains($0) }.sorted().map { name in
            .deleteRecord(Self.recordID(pendingDeletes[name] ?? "", name: name))
        }
    }

    private func requeuePendingDeletes() {
        guard !pendingDeletes.isEmpty else { return }
        transport.add(pendingRecordZoneChanges: pendingDeletes.keys.sorted().map { name in
            .deleteRecord(Self.recordID(pendingDeletes[name] ?? "", name: name))
        })
    }

    private static func deletedRecordName(of change: CKSyncEngine.PendingRecordZoneChange) -> String? {
        if case .deleteRecord(let id) = change { return id.recordName }
        return nil
    }

    // MARK: Fetches (one document update per fetch) and the first fetch

    // mid-fetch the record cache already holds records the document does not, so a diff would delete them from iCloud.
    // an edit made meanwhile is still marked, so neither this fetch nor a later batch of it undoes it.
    private func holdsPushes(for state: OrbitState, firstFetchScope: inout OrbitState?) -> Bool {
        if replacesLocalOnNextFetch { return true }
        if isFetching {
            markLocalChangesDuringFetch(in: state)
            return true
        }
        if refetchesForLostParkedRows { return true }
        guard awaitingFirstFetch else { return false }
        let scoped = SyncScope.syncable(state)
        firstFetchScope = scoped
        heldFirstRun = Self.firstRunBootstrap(scoped: scoped)
        return heldFirstRun != nil
    }

    // an untouched first-run default never goes up on its own: an empty zone may be one another device is still
    // refilling. it goes up with the first change the person makes to it. only the default itself waits; boosts,
    // notes and easels beside it go up as usual.
    private func untouchedFirstRunToHold(in state: OrbitState) -> FirstRunBootstrap? {
        guard let bootstrap = Self.firstRunBootstrap(scoped: state),
              recordCache[bootstrap.profileID.uuidString] == nil, recordCache[bootstrap.spaceID.uuidString] == nil
        else { return nil }
        return bootstrap
    }

    // compares the document with what it and iCloud held when the fetch began. a change gets the tombstone or the
    // pending clock a reconcile would give it, and the fetched copy of that record is set aside; nothing is queued.
    @discardableResult
    private func markLocalChangesDuringFetch(in state: OrbitState) -> Bool {
        guard let baseline = fetchBaseline else { return false }
        let desired = desiredPushes(for: state)
        let queuedSaves = queuedSaveRecordNames()
        var current: [String: String] = [:]
        current.reserveCapacity(desired.count)
        var marked = false
        let now = Date()
        for (name, push) in desired {
            let hash = hashMemo.hash(of: push.payload, name: name)
            current[name] = hash
            guard baseline[name] != hash, !setAsideRecordTypes.contains(push.recordType) else { continue }
            if let cached = recordCache[name], cached.isUnreadable == true, cached.unreadableLocalHash == hash { continue }
            // a pre-2.7 entry differing only in date precision is no edit made during the fetch
            if pendingPush[name] == nil, isPrecisionOnlyDifference(name: name, hash: hash, queued: queuedSaves) { continue }
            tombstones.forget(name)
            pendingDeletes.removeValue(forKey: name)
            stagePendingPush(push, name: name, contentHash: hash, at: now)
            pendingIncoming.discardModification(named: name)
            marked = true
        }
        for name in baseline.keys where desired[name] == nil {
            if let cached = recordCache[name], !isDeletion(name: name, cached: cached, desired: desired) { continue }
            pendingIncoming.discardModification(named: name)
            pendingPush.removeValue(forKey: name)
            pendingLocalModifiedAt.removeValue(forKey: name)
            tombstones.record(name, at: now)
            if let cached = recordCache[name] { pendingDeletes[name] = cached.recordType }
            marked = true
        }
        fetchBaseline = current
        if marked { persistCaches() }
        return marked
    }

    // a record iCloud holds counts at its cached content, one queued here at its pending content
    private func makeFetchBaseline(
        desired: [String: PendingPush], cache: [String: CachedRecord], pending: [String: PendingPush], includingCacheOnly: Bool
    ) -> [String: String] {
        var baseline: [String: String] = [:]
        baseline.reserveCapacity(desired.count)
        for (name, push) in desired {
            if let staged = pending[name], staged.recordType == push.recordType {
                baseline[name] = staged.contentHash
            } else if let cached = cache[name], cached.recordType == push.recordType {
                baseline[name] = cached.contentHash
            } else {
                baseline[name] = hashMemo.hash(of: push.payload, name: name)
            }
        }
        if includingCacheOnly {
            for (name, cached) in cache where baseline[name] == nil {
                baseline[name] = cached.contentHash
            }
        }
        return baseline
    }

    // top-level rows in the document that iCloud holds inside a folder the document does not have
    private func lostLooseRowNames(in desired: [String: PendingPush]) -> [String] {
        desired.compactMap { name, push -> String? in
            guard case .sidebarNode(let node) = push.payload, node.parentID == nil else { return nil }
            var names = [name]
            if node.kind == .tab {
                names += [SidebarNodeRecordName.supersededPinRow(pinnedTabID: node.id), node.id.uuidString]
            }
            let parents = names.compactMap { recordCache[$0] }
                .filter { $0.recordType == SyncRecordType.sidebarNode || $0.recordType == SyncRecordType.pinnedTabRow }
                .compactMap(\.listParent)
            return parents.contains { !$0.isEmpty && desired[$0] == nil } ? name : nil
        }
    }

    private func beginAwaitingFirstFetch() {
        awaitingFirstFetch = true
        initialFetch = InitialFetchProgress()
        cacheWriter.write(to: initialFetchMarkerURL) { Data() }
    }

    private func fetchFirstChanges() {
        guard !firstFetchInFlight else { return }
        firstFetchInFlight = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.firstFetchInFlight = false }
            do {
                try await self.fetchChangesOutsideDelegateCallback()
            } catch {
                self.handleTopLevelError(error)
            }
        }
    }

    func beginFetch() {
        if !isFetching {
            fetchGeneration += 1
            currentFetchIsFull = nextFetchIsFull
            nextFetchIsFull = false
        }
        if !isFetching, fetchBaseline == nil, !isRecovering, !replacesLocalOnNextFetch, let store {
            let desired = desiredPushes(for: store.syncSnapshot)
            backfillListSlots(from: desired)
            if refetchesForLostParkedRows {
                // what the document holds that iCloud does not is still this device's own edit, but nothing cached is
                // taken for a delete, and a row shown loose before its parked entry was lost is not taken for a move
                var baseline = makeFetchBaseline(desired: desired, cache: recordCache, pending: pendingPush, includingCacheOnly: false)
                for name in lostLooseRowNames(in: desired) {
                    if let push = desired[name] { baseline[name] = hashMemo.hash(of: push.payload, name: name) }
                }
                fetchBaseline = baseline
            } else {
                fetchBaseline = makeFetchBaseline(desired: desired, cache: recordCache, pending: pendingPush, includingCacheOnly: true)
            }
            // a pre-2.7 entry differing only in date precision starts from the document as it is, so the copy this
            // fetch brings is not measured against a hash the document can no longer produce
            let queued = queuedSaveRecordNames()
            for (name, push) in desired where pendingPush[name] == nil {
                guard let cached = recordCache[name], cached.hashVersion == nil, !queued.contains(name) else { continue }
                let hash = hashMemo.hash(of: push.payload, name: name)
                if isPrecisionOnlyDifference(name: name, hash: hash, queued: queued) { fetchBaseline?[name] = hash }
            }
        }
        isFetching = true
        armFetchStallWatchdog()
    }

    func finishFetch(completed: Bool) {
        isFetching = false
        fetchStallTask?.cancel()
        fetchStallTask = nil
        if !isRecovering, !replacesLocalOnNextFetch, let store, markLocalChangesDuringFetch(in: store.syncSnapshot) {
            needsReconcileAfterFetch = true
        }
        fetchBaseline = nil
        applyPendingIncoming(fetchCompleted: completed)
        // the engine goes on from where an interrupted fetch stopped, so together they still cover the whole zone
        if !completed, currentFetchIsFull { nextFetchIsFull = true }
        if refetchesForLostParkedRows {
            if completed, currentFetchIsFull {
                refetchesForLostParkedRows = false
                cacheWriter.remove([lostParkedRowsMarkerURL])
                needsReconcileAfterFetch = true
                if case .error(let message) = status, message == SyncProblem.rereadingICloud().message { status = .idle(lastSyncedAt: Date()) }
            } else if !completed {
                surface(.rereadingICloud())
            }
        }
        if !holdsIncomingForRecovery, let serialization = deferredStateSerialization {
            deferredStateSerialization = nil
            persistStateSerialization(serialization)
        }
        if cachePersistDeferred {
            cachePersistDeferred = false
            persistCaches()
        }
        if completed, awaitingFirstFetch { completeFirstFetch() }
        if needsReconcileAfterFetch {
            needsReconcileAfterFetch = false
            debounceReconcile()
        }
    }

    // a fetch CloudKit never reports finished must not hold the document and every push back for good
    private func armFetchStallWatchdog() {
        fetchStallTask?.cancel()
        let timeout = fetchStallTimeout
        fetchStallTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let self, self.isFetching else { return }
            Self.logger.notice("an iCloud fetch reported no progress for \(timeout.components.seconds, privacy: .public)s; applying what it delivered")
            self.finishFetch(completed: false)
        }
    }

    private func applyPendingIncoming(fetchCompleted: Bool = false) {
        guard !holdsIncomingForRecovery else { return }
        if replacesLocalOnNextFetch {
            replaceSyncedContentIfComplete(fetchCompleted: fetchCompleted)
            return
        }
        var buckets = pendingIncoming
        pendingIncoming = IncomingBuckets()
        let expired = parkedRowExpiry(fetchCompleted: fetchCompleted)
        let anyExpiring = parkedRows.contains { expired($0.key) && !$0.value.shownLoose }
        guard buckets.hasChanges || anyExpiring, let store else { return }
        noteArrivingDefaultProfiles(buckets, state: store.syncSnapshot)
        releaseLooseRowsThePersonChanged()
        keepPinRowsDeletedByOlderBuilds(&buckets, state: store.syncSnapshot)
        buckets.absorbParked(parkedRows)
        dropPinnedRowsOlderThanAnUnpin(&buckets, state: store.syncSnapshot)
        let tombstonedUUIDs = Set(tombstones.deletedAt.keys.compactMap(UUID.init(uuidString:)))
        let tombstonedPinnedTabIDs = Set(tombstones.deletedAt.keys.compactMap(SidebarNodeRecordName.pinnedTabID(in:)))
        let orphans = buckets.takeOrphans(in: store.syncSnapshot, tombstoned: tombstonedUUIDs, expired: expired)
        let slots = knownListSlots()
        let rowsOnTheirWay = pinnedRowsOnTheirWay(besides: orphans)
        var healed = HealResult()
        var parked = orphans
        updateFollowingTemporarySpace(store) { state in
            buckets.apply(
                to: &state, tombstonedUUIDs: tombstonedUUIDs, tombstonedPinnedTabIDs: tombstonedPinnedTabIDs, knownSlots: slots
            )
            healed = Self.healSidebar(&state, rowsOnTheirWay: rowsOnTheirWay)
            parked.merge(rowsAheadOfTheirTabs(healed.misplaced, expired: expired)) { orphan, _ in orphan }
            if let repaired = state.repairingSidebarMembership(placedElsewhere: Self.tabIDs(waitingIn: parked)) { state = repaired }
        }
        setParkedRows(parked)
        if healed.changed {
            recordRepairedPinnedRows(healed.pinnedWithoutRow, in: store.syncSnapshot)
            needsReconcileAfterFetch = true
            if !isFetching { debounceReconcile() }
        }
    }

    // a parked row waits through the rest of the fetch it came in and one more complete fetch. a complete fetch from no
    // change token holds all iCloud has, so nothing parked waits past it.
    private func parkedRowExpiry(fetchCompleted: Bool) -> (String) -> Bool {
        let shown = Set(parkedRows.filter { $0.value.shownLoose }.keys)
        guard fetchCompleted else { return { shown.contains($0) } }
        let full = currentFetchIsFull
        let generation = fetchGeneration
        let parkedIn = parkedRowGenerations
        return { key in shown.contains(key) || full || parkedIn[key].map { generation > $0 } ?? false }
    }

    // a Today or pinned row newer than the record of the tab it names says where the tab is going, not where it was:
    // the tab record is on its way (cloudkit saves a batch record by record), so the row waits for it rather than being
    // deleted. once it has waited out its fetches the tab's record is what iCloud holds, and the row goes.
    private func rowsAheadOfTheirTabs(_ misplaced: [MisplacedRow], expired: (String) -> Bool) -> [String: ParkedEntry] {
        var held: [String: ParkedEntry] = [:]
        for row in misplaced {
            let tabName = row.tabID.uuidString
            let tabClock = pendingLocalModifiedAt[tabName]
                ?? recordCache[tabName].flatMap { $0.recordType == SyncRecordType.tab ? $0.clientModifiedAt : nil }
                ?? .distantPast
            let names = row.isPinned
                ? [SidebarNodeRecordName.make(pinnedTabID: row.tabID), SidebarNodeRecordName.supersededPinRow(pinnedTabID: row.tabID)]
                : [TodayEntryRecordName.make(spaceID: row.spaceID, tabID: row.tabID)]
            guard let name = names.first(where: { recordCache[$0] != nil }), let cached = recordCache[name],
                  cached.clientModifiedAt > tabClock else { continue }
            let order = cached.listOrder ?? 0
            let waiting: ParkedRow
            if row.isPinned {
                let parent = cached.listParent.flatMap { $0.isEmpty ? nil : UUID(uuidString: $0) }
                waiting = .sidebarNode(FlatSidebarNode(id: row.tabID, spaceID: row.spaceID, parentID: parent, order: order, kind: .tab))
            } else {
                waiting = .todayEntry(FlatTodayEntry(spaceID: row.spaceID, tabID: row.tabID, order: order))
            }
            let key = Self.parkKey(for: waiting)
            guard !expired(key) else { continue }
            held[key] = ParkedEntry(row: waiting)
        }
        return held
    }

    // pinned tabs whose row icloud has but the document has not placed yet: parked, or held back from a stale unpin
    private func pinnedRowsOnTheirWay(besides parked: [String: ParkedEntry]? = nil) -> Set<TabID> {
        var tabIDs = Set<TabID>()
        for entry in (parked ?? parkedRows).values {
            if case .sidebarNode(let node) = entry.row, node.kind == .tab { tabIDs.insert(node.id) }
        }
        for (name, cached) in recordCache
        where cached.recordType == SyncRecordType.pinnedTabRow || SidebarNodeRecordName.isSupersededTabRow(name: name, recordType: cached.recordType) {
            if let tabID = SidebarNodeRecordName.nodeID(in: name) { tabIDs.insert(tabID) }
        }
        return tabIDs
    }

    // tabs whose Today or pinned row is held here and not shown: the sidebar repair must not add them elsewhere
    static func tabIDs(waitingIn rows: [String: ParkedEntry]) -> Set<TabID> {
        var tabIDs = Set<TabID>()
        for entry in rows.values where !entry.shownLoose {
            switch entry.row {
            case .todayEntry(let row): tabIDs.insert(row.tabID)
            case .sidebarNode(let node) where node.kind == .tab: tabIDs.insert(node.id)
            case .sidebarNode, .favorite: continue
            }
        }
        return tabIDs
    }

    // parked rows are kept by what they place, not by the name they came under: a tab's row has had three names
    static func parkKey(for row: ParkedRow) -> String {
        switch row {
        case .favorite(let favorite): return favorite.favorite.id.uuidString
        case .todayEntry(let entry): return TodayEntryRecordName.make(spaceID: entry.spaceID, tabID: entry.tabID)
        case .sidebarNode(let node): return node.id.uuidString
        }
    }

    static func parkKey(recordName: String, recordType: String) -> String? {
        switch recordType {
        case SyncRecordType.favorite, SyncRecordType.todayEntry: return recordName
        case SyncRecordType.sidebarNode, SyncRecordType.pinnedTabRow: return SidebarNodeRecordName.nodeID(in: recordName)?.uuidString
        default: return nil
        }
    }

    // the name this device writes a pinned-tree row under
    private func rowName(for node: FlatSidebarNode) -> String {
        node.kind == .tab && writesPinnedRowsAsSidebarNodes
            ? SidebarNodeRecordName.supersededPinRow(pinnedTabID: node.id) : SidebarNodeRecordName.make(for: node)
    }

    // a row shown at the top level only because its folder is late is pushed as iCloud holds it, in that folder.
    // used everywhere the document is compared with iCloud, so the loose placement is never an edit.
    private func pushingLooseRowsAsICloudHoldsThem(_ desired: inout [String: PendingPush]) {
        for entry in parkedRows.values where entry.shownLoose {
            guard case .sidebarNode(let waiting) = entry.row else { continue }
            let name = rowName(for: waiting)
            guard var push = desired[name], case .sidebarNode(let shown) = push.payload, shown.parentID == nil else { continue }
            push.payload = .sidebarNode(waiting)
            desired[name] = push
        }
    }

    // checked before a fetch's rows are applied too, so a move made while it ran is not put back
    private func releaseLooseRowsThePersonChanged() {
        guard let store, parkedRows.values.contains(where: \.shownLoose) else { return }
        _ = releaseLooseRowsThePersonChanged(desired: desiredPushes(for: store.syncSnapshot))
    }

    // a loose row the person put in a folder, or unpinned, stops waiting: that edit, or its delete, goes up
    private func releaseLooseRowsThePersonChanged(desired: [String: PendingPush]) -> Bool {
        let released = parkedRows.filter { _, entry in
            guard entry.shownLoose, case .sidebarNode(let waiting) = entry.row else { return false }
            guard case .sidebarNode(let shown)? = desired[rowName(for: waiting)]?.payload else { return true }
            return shown != waiting
        }
        guard !released.isEmpty else { return false }
        setParkedRows(parkedRows.filter { released[$0.key] == nil })
        return true
    }

    // a "default" profile this document did not have before icloud delivered it
    private func noteArrivingDefaultProfiles(_ buckets: IncomingBuckets, state: OrbitState) {
        let known = Set(state.profiles.map(\.id))
        let arriving = buckets.profiles.filter { $0.name == "default" && !known.contains($0.id) && arrivedDefaultProfiles[$0.id.uuidString] == nil }
        guard !arriving.isEmpty else { return }
        for profile in arriving { arrivedDefaultProfiles[profile.id.uuidString] = Date() }
        persistCaches()
    }

    // a row keeps the fetch it was first parked in, so waiting again does not restart its wait
    private func setParkedRows(_ rows: [String: ParkedEntry]) {
        var generations = parkedRowGenerations.filter { rows[$0.key] != nil }
        for name in rows.keys where generations[name] == nil { generations[name] = fetchGeneration }
        parkedRowGenerations = generations
        guard rows != parkedRows else { return }
        parkedRows = rows
        persistCaches()
    }

    // a row made here for a pinned tab that came without one claims no more than the tab's own age, so the real row,
    // wherever it is, wins over it in icloud and on every device
    private func recordRepairedPinnedRows(_ tabIDs: [TabID], in state: OrbitState) {
        guard !tabIDs.isEmpty else { return }
        for tabID in tabIDs {
            guard let tab = state.tabs[tabID] else { continue }
            let row = FlatSidebarNode(id: tabID, spaceID: tab.spaceID, parentID: nil, order: 0, kind: .tab)
            pinnedRowLedger.rows[rowName(for: row)] = LedgerRow(keptAt: nil, clock: tab.createdAt, contentHash: nil)
        }
        persistCaches()
        Self.logger.notice("gave \(tabIDs.count, privacy: .public) pinned tabs that arrived without a row one of their own")
    }

    // builds up to 2.6.7 delete every record of a type they do not know, PinnedTabRow included, and every "pin-"
    // row, whose name they cannot read. while the tab's own record still says it is pinned the row was not unpinned:
    // it stays here, is not counted as in icloud, and goes up again on a later launch (or after a quiet day) with
    // the clock it had, so a real unpin made since still wins. a "pin-" row is only kept while it is the form this
    // device writes.
    private func keepPinRowsDeletedByOlderBuilds(_ buckets: inout IncomingBuckets, state: OrbitState) {
        var kept: Set<String> = []
        let now = Date()
        for (name, deletion) in buckets.pinRowDeletions {
            let tabID = deletion.tabID
            let isOlderForm = SidebarNodeRecordName.supersededPinRowTabID(in: name) != nil
            guard !isOlderForm || writesPinnedRowsAsSidebarNodes,
                  !buckets.deletedTabIDs.contains(tabID),
                  let tab = buckets.latestTab(tabID) ?? state.tabs[tabID], tab.section == .pinned,
                  let space = state.spaces.first(where: { $0.id == deletion.spaceID }),
                  parkedRows[tabID.uuidString] != nil
                      || SidebarTreeFlattening.flatten(space.pinned, spaceID: deletion.spaceID)
                          .contains(where: { $0.id == tabID && $0.kind == .tab })
            else { continue }
            pinnedRowLedger.rows[name] = LedgerRow(keptAt: now, clock: deletion.clock ?? tab.createdAt, contentHash: deletion.contentHash)
            tombstones.forget(name)
            kept.insert(name)
        }
        // a row deleted for good no longer waits for its folder
        let gone = buckets.pinRowDeletions.filter { !kept.contains($0.key) && !hasNewerTabRowName(than: $0.key) }
        if !gone.isEmpty { setParkedRows(parkedRows.filter { key, _ in !gone.values.contains { $0.tabID.uuidString == key } }) }
        guard !kept.isEmpty else { return }
        buckets.keepPinnedRows(kept)
        persistCaches()
        Self.logger.notice("kept \(kept.count, privacy: .public) pinned rows another device deleted while their tabs are still pinned")
    }

    // a row saved again from a stale copy after the tab was unpinned does not pin it back
    private func dropPinnedRowsOlderThanAnUnpin(_ buckets: inout IncomingBuckets, state: OrbitState) {
        for tabID in buckets.pinnedTabRowIDs {
            guard let tab = buckets.latestTab(tabID) ?? state.tabs[tabID], tab.section != .pinned else { continue }
            let tabName = tabID.uuidString
            let rowClock = recordCache[SidebarNodeRecordName.make(pinnedTabID: tabID)]?.clientModifiedAt ?? .distantPast
            let tabClock = pendingLocalModifiedAt[tabName]
                ?? recordCache[tabName].flatMap { $0.recordType == SyncRecordType.tab ? $0.clientModifiedAt : nil }
                ?? .distantPast
            if tabClock > rowClock { buckets.dropPinnedTabRow(tabID) }
        }
    }

    // where iCloud last held each row of an ordered list. a row with an edit of its own waiting here is left out:
    // the local merge places it by its neighbours, so a pull cannot undo a move this device has not sent yet.
    private func knownListSlots() -> KnownListSlots {
        var slots = KnownListSlots()
        var rowGenerations: [SpaceID: [UUID: Int]] = [:]
        for (name, cached) in recordCache where pendingLocalModifiedAt[name] == nil {
            guard let order = cached.listOrder,
                  let spaceID = cached.groupingKey.flatMap(UUID.init(uuidString:)) else { continue }
            switch cached.recordType {
            case SyncRecordType.favorite:
                guard let id = UUID(uuidString: name) else { continue }
                slots.favorites[spaceID, default: [:]][id] = order
            case SyncRecordType.todayEntry:
                guard let (entrySpaceID, tabID) = TodayEntryRecordName.parse(name), entrySpaceID == spaceID else { continue }
                slots.today[spaceID, default: [:]][tabID] = order
            case SyncRecordType.sidebarNode, SyncRecordType.pinnedTabRow:
                guard let id = SidebarNodeRecordName.nodeID(in: name), let parent = cached.listParent else { continue }
                let generation = SidebarNodeRecordName.generation(of: name)
                if let known = rowGenerations[spaceID]?[id], known > generation { continue }
                rowGenerations[spaceID, default: [:]][id] = generation
                slots.pinned[spaceID, default: [:]][id] = PinnedSlot(parentID: parent.isEmpty ? nil : UUID(uuidString: parent), order: order)
            default:
                continue
            }
        }
        return slots
    }

    // a zone another device is still rebuilding can be empty when fetched, so the document waits for one that has spaces
    private func replaceSyncedContentIfComplete(fetchCompleted: Bool) {
        guard fetchCompleted, let store else { return }
        guard !pendingIncoming.profiles.isEmpty, !pendingIncoming.spaceFields.isEmpty else {
            surface(SyncProblem.classify(CKError(.userDeletedZone)))
            return
        }
        var buckets = pendingIncoming
        pendingIncoming = IncomingBuckets()
        replacesLocalOnNextFetch = false
        cacheWriter.remove([zoneResetMarkerURL])
        Self.logger.notice("replaced this device's synced data with the rebuilt iCloud copy")
        noteArrivingDefaultProfiles(buckets, state: store.syncSnapshot)
        releaseLooseRowsThePersonChanged()
        buckets.absorbParked(parkedRows)
        // a rebuild still uploading can deliver a space's rows before the space; they wait for it, not land loose
        let prepared = Self.preparedForReplacement(store.syncSnapshot, by: buckets)
        let expired = parkedRowExpiry(fetchCompleted: fetchCompleted)
        let orphans = buckets.takeOrphans(in: prepared, tombstoned: [], expired: expired)
        let rowsOnTheirWay = pinnedRowsOnTheirWay(besides: orphans)
        var healed = HealResult()
        var parked = orphans
        store.applySyncEngineUpdate { state in
            state = prepared
            buckets.apply(to: &state, tombstonedUUIDs: [])
            Self.repairAfterReplacement(&state)
            healed = Self.healSidebar(&state, rowsOnTheirWay: rowsOnTheirWay)
            parked.merge(rowsAheadOfTheirTabs(healed.misplaced, expired: expired)) { orphan, _ in orphan }
            if let repaired = state.repairingSidebarMembership(placedElsewhere: Self.tabIDs(waitingIn: parked)) { state = repaired }
        }
        setParkedRows(parked)
        recordRepairedPinnedRows(healed.pinnedWithoutRow, in: store.syncSnapshot)
        if case .error = status, storedProblem?.kind == .zoneMissing { status = .idle(lastSyncedAt: Date()) }
        needsReconcileAfterFetch = true
    }

    // what sync carries and iCloud no longer has leaves the document, and every synced list is emptied for iCloud's to
    // fill; what iCloud still has stays so its device-only fields survive the merge. incognito and temporary spaces
    // and this device's presence are never touched. boosts, notes and easels are documents in stores of their own:
    // one iCloud lacks stays and goes up again, since a device that rebuilt the zone may never have synced them (a
    // 2.6 Mac uploads none), and dropping it here would delete the file on this device for good.
    static func preparedForReplacement(_ state: OrbitState, by buckets: IncomingBuckets) -> OrbitState {
        let keptProfiles = SyncScope.ephemeralProfileIDs(in: state)
        let keptSpaces = SyncScope.ephemeralSpaceIDs(in: state)
        let syncedRules = Set(SyncScope.syncable(state).routingRules.map(\.id))
        let profileIDs = Set(buckets.profiles.map(\.id))
        let spaceIDs = Set(buckets.spaceFields.map(\.id))
        let tabIDs = Set(buckets.tabs.map(\.id))
        let ruleIDs = Set(buckets.routingRules.map(\.id))
        let deviceIDs = Set(buckets.devices.map(\.id))
        var result = state
        result.profiles.removeAll { !keptProfiles.contains($0.id) && !profileIDs.contains($0.id) }
        result.spaces.removeAll { !keptSpaces.contains($0.id) && !spaceIDs.contains($0.id) }
        for index in result.spaces.indices where !keptSpaces.contains(result.spaces[index].id) {
            result.spaces[index].favorites = []
            result.spaces[index].pinned = []
            result.spaces[index].today = []
        }
        result.tabs = result.tabs.filter { keptSpaces.contains($0.value.spaceID) || tabIDs.contains($0.key) }
        result.routingRules.removeAll { syncedRules.contains($0.id) && !ruleIDs.contains($0.id) }
        result.devices.removeAll { $0.id != DevicePresence.localID && !deviceIDs.contains($0.id) }
        return result
    }

    private static func repairAfterReplacement(_ state: inout OrbitState) {
        let profileIDs = Set(state.profiles.map(\.id))
        if let fallback = state.profiles.first(where: { SyncScope.isSyncable($0) })?.id {
            for index in state.spaces.indices where !profileIDs.contains(state.spaces[index].profileID) {
                state.spaces[index].profileID = fallback
            }
        }
        let spaceIDs = Set(state.spaces.map(\.id))
        let tabs = state.tabs
        state.activeTabBySpace = state.activeTabBySpace.filter { spaceIDs.contains($0.key) && tabs[$0.value]?.spaceID == $0.key }
        let usedSplitGroups = Set(tabs.values.compactMap(\.splitGroupID))
        state.splitGroups = state.splitGroups.filter { usedSplitGroups.contains($0.key) }
        if state.activeSpaceID.map(spaceIDs.contains) != true {
            state.activeSpaceID = state.spaces
                .filter { !$0.isEphemeral && !$0.isTemporary }
                .min { $0.order < $1.order }?.id ?? state.spaces.first?.id
        }
    }

    private func completeFirstFetch() {
        awaitingFirstFetch = false
        initialFetch = InitialFetchProgress(receivedRecordCount: initialFetch?.receivedRecordCount ?? 0, isComplete: true)
        cacheWriter.remove([initialFetchMarkerURL])
        guard let held = heldFirstRun else { return }
        heldFirstRun = nil
        dropFirstRunBootstrapIfReplaced(held)
        needsReconcileAfterFetch = true
    }

    struct FirstRunBootstrap: Equatable {
        var profileID: ProfileID
        var spaceID: SpaceID
    }

    // what BrowserStore.bootstrapIfNeeded makes on a new install, while it is all there is and holds nothing the user
    // added. boosts, notes and easels live beside the spaces rather than in them, so they leave it untouched.
    static func firstRunBootstrap(in rawState: OrbitState) -> FirstRunBootstrap? {
        firstRunBootstrap(scoped: SyncScope.syncable(rawState))
    }

    private static func firstRunBootstrap(scoped state: OrbitState) -> FirstRunBootstrap? {
        guard state.profiles.count == 1, state.spaces.count == 1,
              let profile = state.profiles.first, let space = state.spaces.first,
              profile.name == "default", space.profileID == profile.id,
              isUntouchedFirstRunSpace(space, in: state),
              state.tabs.values.allSatisfy({ $0.spaceID == space.id }),
              state.routingRules.isEmpty
        else { return nil }
        return FirstRunBootstrap(profileID: profile.id, spaceID: space.id)
    }

    // how BrowserStore.bootstrapIfNeeded dresses the first-run space; anything else is the person's doing
    static let firstRunSpaceTheme = SpaceTheme(style: .mesh, colors: SpaceTheme.defaultPalette, angle: 18, grain: 0.35)

    private static func isUntouchedFirstRunSpace(_ space: Space, in state: OrbitState) -> Bool {
        let tabs = state.tabs.values.filter { $0.spaceID == space.id }
        func look(_ favorite: Favorite) -> [String?] {
            [favorite.url.absoluteString, favorite.title, favorite.customIcon, String(favorite.customIconIsEmoji), favorite.liveTabID?.uuidString]
        }
        guard tabs.count == 1, let tab = tabs.first else { return false }
        return space.name == "Home" && space.pinned.isEmpty
            && space.icon == "house" && !space.iconIsEmoji && (space.iconKind == nil || space.iconKind == .symbol)
            && space.iconImageID == nil && space.theme == firstRunSpaceTheme
            && space.favorites.map(look) == BrowserStore.defaultFavorites().map(look)
            && space.today == [tab.id] && tab.section == .today
            && tab.url.host() == BrowserStore.firstRunTabURL.host()
    }

    // a profile that is nothing but an untouched first-run default, that came from icloud rather than being made or
    // held here, and whose space is newer than every other: a device that started over after the zone was emptied
    static func strayFirstRunBootstraps(in rawState: OrbitState, arrivedProfiles: Set<String>) -> [FirstRunBootstrap] {
        strayFirstRunBootstraps(scoped: SyncScope.syncable(rawState), arrivedProfiles: arrivedProfiles)
    }

    private static func strayFirstRunBootstraps(scoped state: OrbitState, arrivedProfiles: Set<String>) -> [FirstRunBootstrap] {
        guard state.spaces.count > 1, !arrivedProfiles.isEmpty else { return [] }
        var strays: [FirstRunBootstrap] = []
        for profile in state.profiles where profile.name == "default" && arrivedProfiles.contains(profile.id.uuidString) {
            let spaces = state.spaces.filter { $0.profileID == profile.id }
            let others = state.spaces.filter { $0.profileID != profile.id }
            guard spaces.count == 1, let space = spaces.first,
                  isUntouchedFirstRunSpace(space, in: state),
                  !others.isEmpty, others.allSatisfy({ $0.createdAt < space.createdAt }),
                  !state.routingRules.contains(where: { rule in
                      switch rule.destination {
                      case .space(let id): return id == space.id
                      case .profile(let id): return id == profile.id
                      case .application, .littleOrbit, .mostRecentSpace: return false
                      }
                  })
            else { continue }
            strays.append(FirstRunBootstrap(profileID: profile.id, spaceID: space.id))
        }
        return strays
    }

    // how long a default profile from iCloud is given for the spaces on it to follow
    static let defaultProfileSettleTime: TimeInterval = 10 * 60

    // defaults nobody changed and no synced space or rule uses, next to a profile the person's spaces do use. search
    // settings are left out of it: they stay on each device, so devices would disagree about the same profile.
    static func emptyDefaultProfiles(in rawState: OrbitState, settling: Set<String>) -> Set<ProfileID> {
        emptyDefaultProfiles(scoped: SyncScope.syncable(rawState), settling: settling)
    }

    private static func emptyDefaultProfiles(scoped state: OrbitState, settling: Set<String>) -> Set<ProfileID> {
        let used = Set(state.spaces.map(\.profileID))
        guard state.profiles.contains(where: { $0.isPersistent && used.contains($0.id) }) else { return [] }
        let ruled = Set(state.routingRules.compactMap { rule -> ProfileID? in
            if case .profile(let id) = rule.destination { return id }
            return nil
        })
        let fresh = Profile(name: "default")
        return Set(state.profiles.filter { profile in
            profile.name == fresh.name && profile.symbolName == fresh.symbolName && profile.tint == fresh.tint
                && profile.isPersistent && profile.archivePolicy == fresh.archivePolicy
                && !used.contains(profile.id) && !ruled.contains(profile.id) && !settling.contains(profile.id.uuidString)
        }.map(\.id))
    }

    static func remove(_ bootstrap: FirstRunBootstrap, from state: inout OrbitState) {
        state.profiles.removeAll { $0.id == bootstrap.profileID }
        state.spaces.removeAll { $0.id == bootstrap.spaceID }
        for (tabID, tab) in state.tabs where tab.spaceID == bootstrap.spaceID {
            state.tabs.removeValue(forKey: tabID)
        }
        state.activeTabBySpace.removeValue(forKey: bootstrap.spaceID)
        if state.activeSpaceID == nil || state.activeSpaceID == bootstrap.spaceID {
            let hidden = SyncScope.ephemeralSpaceIDs(in: state)
            state.activeSpaceID = state.spaces.filter { !hidden.contains($0.id) }.min { $0.order < $1.order }?.id
                ?? state.spaces.first?.id
        }
    }

    // MARK: Healing the sidebar

    struct HealResult {
        var changed = false
        // pinned tabs that had no row and were given one at the end of their space's pinned list
        var pinnedWithoutRow: [TabID] = []
        // list rows taken out because their tab's own record puts the tab elsewhere
        var misplaced: [MisplacedRow] = []
    }

    struct MisplacedRow: Hashable {
        var spaceID: SpaceID
        var tabID: TabID
        var isPinned: Bool
    }

    // the tab's own record says where it shows: today for .today, pinned for .pinned, in its own space, once. a list
    // entry that disagrees is stale, whichever arrived last, so a list row never reopens a closed tab and no tab shows
    // twice. splits are rebuilt from the panes' own claims, keeping the fractions and axis this device had.
    static func healSidebar(_ state: inout OrbitState, rowsOnTheirWay: Set<TabID> = []) -> HealResult {
        var result = HealResult()
        let ephemeral = SyncScope.ephemeralSpaceIDs(in: state)
        let tabs = state.tabs
        var placed = Set<TabID>()

        var misplaced: [MisplacedRow] = []
        func fits(_ id: TabID, _ section: TabSection, _ spaceID: SpaceID) -> Bool {
            let fit = tabs[id].map { $0.section == section && $0.spaceID == spaceID } ?? true
            if !fit { misplaced.append(MisplacedRow(spaceID: spaceID, tabID: id, isPinned: section == .pinned)) }
            return fit
        }
        func filtered(_ nodes: [SidebarNode], spaceID: SpaceID) -> [SidebarNode] {
            nodes.compactMap { node in
                switch node {
                case .tab(let id):
                    return fits(id, .pinned, spaceID) && placed.insert(id).inserted ? node : nil
                case .folder(var folder):
                    folder.children = filtered(folder.children, spaceID: spaceID)
                    return .folder(folder)
                }
            }
        }

        for index in state.spaces.indices where !ephemeral.contains(state.spaces[index].id) {
            let spaceID = state.spaces[index].id
            let today = state.spaces[index].today.filter { fits($0, .today, spaceID) && placed.insert($0).inserted }
            if today != state.spaces[index].today {
                state.spaces[index].today = today
                result.changed = true
            }
            let pinned = filtered(state.spaces[index].pinned, spaceID: spaceID)
            if pinned != state.spaces[index].pinned {
                state.spaces[index].pinned = pinned
                result.changed = true
            }
        }

        let liveSpaces = Set(state.spaces.map(\.id)).subtracting(ephemeral)
        let unrowed = tabs.values
            .filter {
                $0.section == .pinned && $0.archivedAt == nil && liveSpaces.contains($0.spaceID)
                    && !placed.contains($0.id) && !rowsOnTheirWay.contains($0.id)
            }
            .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
        for tab in unrowed {
            guard let index = state.spaces.firstIndex(where: { $0.id == tab.spaceID }) else { continue }
            state.spaces[index].pinned.append(.tab(tab.id))
            result.pinnedWithoutRow.append(tab.id)
            result.changed = true
        }

        // a space showing a tab another device closed shows another of its tabs instead
        for index in state.spaces.indices where !ephemeral.contains(state.spaces[index].id) {
            let space = state.spaces[index]
            guard let active = state.activeTabBySpace[space.id], tabs[active]?.section == .archived else { continue }
            let firstPinned = space.pinned.flatMap(\.allTabIDs).first
            state.activeTabBySpace[space.id] = space.today.first ?? firstPinned
            result.changed = true
        }

        result.misplaced = misplaced
        if healSplitGroups(&state) { result.changed = true }
        // the sidebar joins panes into one row only where they sit side by side
        if !state.splitGroups.isEmpty {
            var gathered = state
            gathered.gatherAllSplitMembers()
            for index in state.spaces.indices
            where gathered.spaces[index].today != state.spaces[index].today || gathered.spaces[index].pinned != state.spaces[index].pinned {
                state.spaces[index].today = gathered.spaces[index].today
                state.spaces[index].pinned = gathered.spaces[index].pinned
                result.changed = true
            }
        }
        return result
    }

    // a group stands while two or more open tabs claim it, in their pane order. a lone claim is left on its tab, so a
    // split whose other pane is still on its way comes back whole when it lands.
    static func healSplitGroups(_ state: inout OrbitState) -> Bool {
        var claims: [UUID: [Tab]] = [:]
        for tab in state.tabs.values where tab.section != .archived {
            guard let groupID = tab.splitGroupID else { continue }
            claims[groupID, default: []].append(tab)
        }
        var groups: [UUID: SplitGroup] = [:]
        var changed = false
        for (groupID, members) in claims where members.count >= 2 {
            let existing = state.splitGroups[groupID]
            let previousOrder = Dictionary(
                (existing?.tabIDs ?? []).enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first }
            )
            let ordered = members
                .sorted {
                    ($0.splitIndex, previousOrder[$0.id] ?? Int.max, $0.id.uuidString)
                        < ($1.splitIndex, previousOrder[$1.id] ?? Int.max, $1.id.uuidString)
                }
                .map(\.id)
            var group = existing ?? SplitGroup(id: groupID, tabIDs: ordered)
            if group.tabIDs != ordered {
                let isReorder = Set(group.tabIDs) == Set(ordered)
                group.tabIDs = ordered
                if !isReorder { group.fractions = Array(repeating: 1.0 / Double(ordered.count), count: ordered.count) }
            }
            if group.fractions.count != ordered.count {
                group.fractions = Array(repeating: 1.0 / Double(ordered.count), count: ordered.count)
            }
            groups[groupID] = group
            for (paneIndex, tabID) in ordered.enumerated() where state.tabs[tabID]?.splitIndex != paneIndex {
                state.tabs[tabID]?.splitIndex = paneIndex
                changed = true
            }
        }
        if groups != state.splitGroups {
            state.splitGroups = groups
            changed = true
        }
        return changed
    }

    // the held default was never uploaded; once iCloud has supplied the user's own spaces it would only be a stray duplicate
    private func dropFirstRunBootstrapIfReplaced(_ bootstrap: FirstRunBootstrap) {
        guard let store else { return }
        let state = store.syncSnapshot
        guard recordCache[bootstrap.profileID.uuidString] == nil,
              recordCache[bootstrap.spaceID.uuidString] == nil,
              state.profiles.contains(where: { $0.id == bootstrap.profileID }),
              let space = state.spaces.first(where: { $0.id == bootstrap.spaceID }),
              Self.isUntouchedFirstRunSpace(space, in: state),
              // the temporary space is made on the default at launch and only lives here; it moves to the person's profile
              !state.spaces.contains(where: { $0.id != bootstrap.spaceID && !$0.isTemporary && $0.profileID == bootstrap.profileID })
        else { return }
        let syncedSpaceIDs = Set(SyncScope.syncable(state).spaces.map(\.id)).subtracting([bootstrap.spaceID])
        guard !syncedSpaceIDs.isEmpty else { return }

        updateFollowingTemporarySpace(store) { Self.remove(bootstrap, from: &$0) }
    }

    // MARK: Building CKRecords to save

    func buildRecordForSave(recordID: CKRecord.ID) -> CKRecord? {
        let name = recordID.recordName
        // a save kept in the engine's queue from an earlier launch carries no content; the document still has it
        if pendingPush[name] == nil, let store,
           let rebuilt = desiredPushes(for: store.syncSnapshot)[name],
           !setAsideRecordTypes.contains(rebuilt.recordType),
           !(recordCache[name]?.isUnreadable == true && recordCache[name]?.unreadableLocalHash == hashMemo.hash(of: rebuilt.payload, name: name)) {
            stagePendingPush(rebuilt, name: name, at: ledgerClock(for: name, contentHash: hashMemo.hash(of: rebuilt.payload, name: name)) ?? Date())
        }
        guard let push = pendingPush[name] else { return nil }
        sentSaves[name] = SentSave(clientModifiedAt: push.clientModifiedAt, contentHash: push.contentHash)
        // a record id cannot change type, so system fields cached for another type would rebuild the wrong record
        if let cached = recordCache[name], cached.recordType != push.recordType {
            recordCache.removeValue(forKey: name)
            persistCaches()
        }
        let existing = recordCache[name]
            .flatMap { decodeSystemFields($0.systemFieldsData) }
            .flatMap { $0.recordType == push.recordType ? $0 : nil }

        // cloudkit asks for a record again only once the batch that carried it is over, so its older files are spent
        discardAssets(for: name)
        switch push.payload {
        case .profile(let model):
            return SyncRecordMapping.profileRecord(from: model, clientModifiedAt: push.clientModifiedAt, existing: existing)
        case .space(let model):
            return SyncRecordMapping.spaceRecord(from: model, clientModifiedAt: push.clientModifiedAt, existing: existing)
        case .favorite(let model):
            return SyncRecordMapping.favoriteRecord(from: model, clientModifiedAt: push.clientModifiedAt, existing: existing)
        case .sidebarNode(let model):
            let olderForm = push.recordType != SidebarNodeRecordName.recordType(for: model)
            let base = existing ?? (olderForm ? CKRecord(recordType: push.recordType, recordID: recordID) : nil)
            return SyncRecordMapping.sidebarNodeRecord(from: model, clientModifiedAt: push.clientModifiedAt, existing: base)
        case .todayEntry(let model):
            return SyncRecordMapping.todayEntryRecord(from: model, clientModifiedAt: push.clientModifiedAt, existing: existing)
        case .tab(let model):
            return SyncRecordMapping.tabRecord(from: model, clientModifiedAt: push.clientModifiedAt, existing: existing)
        case .boost(let model):
            return SyncRecordMapping.boostRecord(from: model, existing: existing)
        case .easel(let model):
            let record = SyncRecordMapping.easelRecord(from: model, images: imagesForUpload(of: model), existing: existing)
            if let assetFile = record.flatMap(SyncRecordMapping.assetFileURL(in:)) { pendingAssetFiles[name, default: []].append(assetFile) }
            return record
        case .note(let model):
            guard let fileURL = try? SyncRecordMapping.writeNoteAssetFile(model.bodyData, noteID: model.id) else { return nil }
            pendingAssetFiles[name, default: []].append(fileURL)
            return SyncRecordMapping.noteRecord(from: model, assetFileURL: fileURL, existing: existing)
        case .routingRule(let model):
            return SyncRecordMapping.routingRuleRecord(from: model, clientModifiedAt: push.clientModifiedAt, existing: existing)
        case .device(let model):
            return SyncRecordMapping.deviceRecord(from: model, clientModifiedAt: push.clientModifiedAt, existing: existing)
        }
    }

    // MARK: Persistence (record cache, tombstones, CKSyncEngine state)

    private static func defaultRootDirectory() -> URL {
        let directory = OrbitDataRoot.processDefault.sync
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private var recordCacheURL: URL { rootDirectory.appendingPathComponent("record-cache.json") }
    private var tombstoneLogURL: URL { rootDirectory.appendingPathComponent("tombstones.json") }
    private var stateSerializationURL: URL { rootDirectory.appendingPathComponent("sync-engine-state.json") }
    private var initialFetchMarkerURL: URL { rootDirectory.appendingPathComponent("initial-fetch-pending") }
    private var pendingDeletesURL: URL { rootDirectory.appendingPathComponent("pending-deletes.json") }
    private var zoneResetMarkerURL: URL { rootDirectory.appendingPathComponent("zone-reset-pending") }
    private var parkedRowsURL: URL { rootDirectory.appendingPathComponent("parked-rows.json") }
    private var pinnedRowLedgerURL: URL { rootDirectory.appendingPathComponent("pinned-row-ledger.json") }
    private var arrivedDefaultProfilesURL: URL { rootDirectory.appendingPathComponent("arrived-default-profiles.json") }
    private var lostParkedRowsMarkerURL: URL { rootDirectory.appendingPathComponent("parked-rows-lost") }

    private func loadCaches() {
        try? FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        cacheWriter.flush()
        if let decoded = recordFile.load() {
            recordCache = decoded
            compactRecordFile()
        }
        if let data = try? Data(contentsOf: tombstoneLogURL),
           let decoded = try? JSONDecoder.orbitSync.decode(SyncTombstoneLog.self, from: data) {
            tombstones = decoded
        }
        if let data = try? Data(contentsOf: pendingDeletesURL),
           let decoded = try? JSONDecoder.orbitSync.decode([String: String].self, from: data) {
            pendingDeletes = decoded
        }
        if let data = try? Data(contentsOf: parkedRowsURL) {
            if let decoded = try? JSONDecoder.orbitSync.decode([String: ParkedEntry].self, from: data) {
                parkedRows = decoded
                parkedRowGenerations = decoded.mapValues { _ in -1 }
            } else {
                refetchesForLostParkedRows = true
                cacheWriter.write(to: lostParkedRowsMarkerURL) { Data() }
            }
        }
        if FileManager.default.fileExists(atPath: lostParkedRowsMarkerURL.path) { refetchesForLostParkedRows = true }
        if let data = try? Data(contentsOf: arrivedDefaultProfilesURL),
           let decoded = try? JSONDecoder.orbitSync.decode([String: Date].self, from: data) {
            arrivedDefaultProfiles = decoded
        }
        if let data = try? Data(contentsOf: pinnedRowLedgerURL),
           let decoded = try? JSONDecoder.orbitSync.decode(PinnedRowLedger.self, from: data) {
            pinnedRowLedger = decoded
        }
        replacesLocalOnNextFetch = FileManager.default.fileExists(atPath: zoneResetMarkerURL.path)
    }

    // a burst is written once after the delay, and flush writes at once. only what changed is written.
    // during a fetch they would name records the saved document does not have yet, so they wait for its end.
    private func persistCaches() {
        let now = Date()
        if tombstones.deletedAt.values.contains(where: { now.timeIntervalSince($0) >= SyncTombstoneLog.retention })
            || tombstones.deletedContentHash.keys.contains(where: { tombstones.deletedAt[$0] == nil }) {
            tombstones.prune(now: now)
        }
        if isFetching {
            cachePersistDeferred = true
            return
        }
        guard cachePersistTask == nil else { return }
        let delay = cacheWriteDelay
        cachePersistTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.cachePersistTask = nil
            guard !self.isFetching else {
                self.cachePersistDeferred = true
                return
            }
            self.writeCaches()
        }
    }

    private func writeCaches() {
        let records = recordCache
        dirtyCaches.formUnion(cacheWriter.takeFailedWrites())
        let recordFile = recordFile
        cacheWriter.perform(for: recordFile.url) { recordFile.save(records) }
        scheduleCompaction()
        if needsInitialCacheWrite || dirtyCaches.contains(tombstoneLogURL) {
            let log = tombstones
            cacheWriter.writeIfChanged(to: tombstoneLogURL) { SyncCacheWriter.encode(log) }
        }
        if needsInitialCacheWrite || dirtyCaches.contains(pendingDeletesURL) {
            let deletes = pendingDeletes
            cacheWriter.writeIfChanged(to: pendingDeletesURL) { SyncCacheWriter.encode(deletes) }
        }
        if needsInitialCacheWrite || dirtyCaches.contains(parkedRowsURL) {
            let parked = parkedRows
            cacheWriter.writeIfChanged(to: parkedRowsURL) { SyncCacheWriter.encode(parked) }
        }
        if needsInitialCacheWrite || dirtyCaches.contains(pinnedRowLedgerURL) {
            let ledger = pinnedRowLedger
            cacheWriter.writeIfChanged(to: pinnedRowLedgerURL) { SyncCacheWriter.encode(ledger) }
        }
        if needsInitialCacheWrite || dirtyCaches.contains(arrivedDefaultProfilesURL) {
            let arrived = arrivedDefaultProfiles
            cacheWriter.writeIfChanged(to: arrivedDefaultProfilesURL) { SyncCacheWriter.encode(arrived) }
        }
        needsInitialCacheWrite = false
        dirtyCaches.removeAll()
    }

    /// Blocks until every queued cache write and delete has reached disk.
    public func flushPendingCacheWrites() {
        if let task = cachePersistTask {
            task.cancel()
            cachePersistTask = nil
            if isFetching {
                cachePersistDeferred = true
            } else {
                writeCaches()
            }
        }
        compactRecordFile()
        cacheWriter.flush()
    }

    private func compactRecordFile() {
        compactTask?.cancel()
        compactTask = nil
        let recordFile = recordFile
        cacheWriter.perform(for: recordFile.changesURL, last: true) { recordFile.compact() }
    }

    // an older version reads only the whole file, so it is never left more than about an hour behind
    private func scheduleCompaction() {
        guard compactTask == nil else { return }
        compactTask = Task { [weak self, compactDelay] in
            try? await Task.sleep(for: compactDelay, tolerance: compactDelay / 10)
            guard !Task.isCancelled else { return }
            self?.compactRecordFile()
        }
    }

    private func loadStateSerialization() -> CKSyncEngine.State.Serialization? {
        if let latestSerialization { return latestSerialization }
        guard !serializationCleared, let data = try? Data(contentsOf: stateSerializationURL) else { return nil }
        return try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
    }

    private func persistStateSerialization(_ serialization: CKSyncEngine.State.Serialization) {
        guard let data = try? JSONEncoder().encode(serialization) else { return }
        latestSerialization = serialization
        serializationCleared = false
        cacheWriter.write(to: stateSerializationURL) { data }
    }

    // MARK: CKRecord <-> system-fields archive helpers

    private func encodeSystemFields(_ record: CKRecord) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    private func decodeSystemFields(_ data: Data) -> CKRecord? {
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        unarchiver.requiresSecureCoding = true
        defer { unarchiver.finishDecoding() }
        return CKRecord(coder: unarchiver)
    }

    private func extractClock(_ record: CKRecord) -> Date {
        if let updatedAt = record[secure: "updatedAt"] as? Date { return updatedAt }
        if let clientModifiedAt = record[secure: "clientModifiedAt"] as? Date { return clientModifiedAt }
        return record.modificationDate ?? .distantPast
    }

    private func groupingKey(for record: CKRecord) -> String? {
        record[secure: "spaceID"] as? String
    }

    static func recordID(_ recordType: String, name: String) -> CKRecord.ID {
        _ = recordType
        return CKRecord.ID(recordName: name, zoneID: zoneID)
    }

    // MARK: Record identity

    // contentHash is always what iCloud holds as far as this device knows, never content still on its way there
    private nonisolated struct CachedRecord: Codable, Equatable, Sendable {
        var recordType: String
        var systemFieldsData: Data
        var contentHash: String
        var clientModifiedAt: Date
        var groupingKey: String?
        // a list row's place in iCloud; listParent is the folder id, empty at the top level
        var listOrder: Int? = nil
        var listParent: String? = nil
        // when iCloud saved this copy, which caps the clock its editing device claimed
        var serverModifiedAt: Date? = nil
        // iCloud holds it and this build could not read it: never taken for something the document deleted
        var isUnreadable: Bool? = nil
        // the document's own copy when it became unreadable; only an edit away from it is sent over iCloud's copy
        var unreadableLocalHash: String? = nil
        // 2 for an entry hashed with whole-second dates; nil for one a build before 2.7 wrote
        var hashVersion: Int? = nil
        // the document's hash when this build first compared it with an entry from before 2.7
        var upgradeDocumentHash: String? = nil
    }

    private func cachedEntry(for record: CKRecord, payload: PendingPayload?, contentHash: String, clientModifiedAt: Date) -> CachedRecord {
        let slot = payload.flatMap(Self.listSlot(for:))
        return CachedRecord(
            recordType: record.recordType,
            systemFieldsData: encodeSystemFields(record),
            contentHash: contentHash,
            clientModifiedAt: clientModifiedAt,
            groupingKey: groupingKey(for: record),
            listOrder: slot?.order,
            listParent: slot?.parent,
            serverModifiedAt: record.modificationDate,
            hashVersion: Self.hashVersion
        )
    }

    static func listSlot(for payload: PendingPayload) -> (order: Int, parent: String?)? {
        switch payload {
        case .favorite(let favorite): return (favorite.order, nil)
        case .todayEntry(let entry): return (entry.order, nil)
        case .sidebarNode(let node): return (node.order, node.parentID?.uuidString ?? "")
        default: return nil
        }
    }

    nonisolated enum ParkedRow: Codable, Hashable, Sendable {
        case favorite(FlatFavorite)
        case todayEntry(FlatTodayEntry)
        case sidebarNode(FlatSidebarNode)

        var spaceID: SpaceID {
            switch self {
            case .favorite(let row): return row.spaceID
            case .todayEntry(let row): return row.spaceID
            case .sidebarNode(let row): return row.spaceID
            }
        }
    }

    nonisolated struct ParkedEntry: Codable, Hashable, Sendable {
        var row: ParkedRow
        // shown at the top level of its space while its folder is late; iCloud keeps the folder it names
        var shownLoose: Bool

        init(row: ParkedRow, shownLoose: Bool = false) {
            self.row = row
            self.shownLoose = shownLoose
        }
    }

    nonisolated struct LedgerRow: Codable, Hashable, Sendable {
        // when an older build's delete of the row was kept; nil for a row made up here
        var keptAt: Date?
        var clock: Date
        // the content the row was kept or made with, filled at its first reconcile when not known
        var contentHash: String?
    }

    // pinned rows that go up with an older clock than now: ones an older build deleted while their tabs stay pinned
    // here (never counted as in iCloud), and ones made here for pinned tabs that arrived without a row
    nonisolated struct PinnedRowLedger: Codable, Sendable {
        var rows: [String: LedgerRow] = [:]

        // a save under either of the tab's names settles it
        mutating func forgetTab(_ tabID: TabID) {
            rows.removeValue(forKey: SidebarNodeRecordName.make(pinnedTabID: tabID))
            rows.removeValue(forKey: SidebarNodeRecordName.supersededPinRow(pinnedTabID: tabID))
        }

        // a row stays while its tab is pinned in either form, since the form written can change between launches
        mutating func forgetRows(notIn desired: [String: PendingPush]) -> Bool {
            guard !rows.isEmpty else { return false }
            let before = rows.count
            rows = rows.filter { name, _ in
                guard let tabID = SidebarNodeRecordName.nodeID(in: name) else { return false }
                return desired[SidebarNodeRecordName.make(pinnedTabID: tabID)] != nil
                    || desired[SidebarNodeRecordName.supersededPinRow(pinnedTabID: tabID)] != nil
            }
            return rows.count != before
        }
    }

    nonisolated struct PinnedSlot: Hashable, Sendable {
        var parentID: UUID?
        var order: Int
    }

    nonisolated struct KnownListSlots: Sendable {
        var favorites: [SpaceID: [UUID: Int]] = [:]
        var today: [SpaceID: [TabID: Int]] = [:]
        var pinned: [SpaceID: [UUID: PinnedSlot]] = [:]
    }

    struct SentSave {
        var clientModifiedAt: Date
        var contentHash: String
    }

    private enum RecoveryPhase {
        case replacingICloudBeforeZoneDeletion
        case replacingICloudAfterZoneDeletion
        case replacingThisDevice
    }

    // until the zone is gone nothing fetched may reach the document: on success it is discarded, on failure merged
    private var holdsIncomingForRecovery: Bool { recoveryPhase == .replacingICloudBeforeZoneDeletion }

    enum PendingPayload: Equatable {
        case profile(Profile)
        case space(SpaceScalarFields)
        case favorite(FlatFavorite)
        case sidebarNode(FlatSidebarNode)
        case todayEntry(FlatTodayEntry)
        case tab(Tab)
        case boost(Boost)
        case easel(Easel)
        case note(Note)
        case routingRule(RoutingRule)
        case device(DevicePresence)
    }

    struct PendingPush {
        var recordType: String
        var clientModifiedAt: Date
        var payload: PendingPayload
        var contentHash: String = ""
    }

    // MARK: Desired-state computation (pure)

    // while production has no PinnedTabRow schema, pinned tab rows keep the "pin-" SidebarNode form, so the pinned
    // folders still reach other devices and no row the new type would replace is deleted
    private var writesPinnedRowsAsSidebarNodes: Bool { setAsideRecordTypes.contains(SyncRecordType.pinnedTabRow) }

    private func desiredPushes(for state: OrbitState) -> [String: PendingPush] {
        var desired = Self.desiredPushes(from: state, pinnedRowsAsSidebarNodes: writesPinnedRowsAsSidebarNodes)
        pushingLooseRowsAsICloudHoldsThem(&desired)
        return desired
    }

    static func desiredPushes(from rawState: OrbitState, pinnedRowsAsSidebarNodes: Bool = false) -> [String: PendingPush] {
        desiredPushes(scoped: SyncScope.syncable(rawState), pinnedRowsAsSidebarNodes: pinnedRowsAsSidebarNodes)
    }

    private static func desiredPushes(scoped state: OrbitState, pinnedRowsAsSidebarNodes: Bool) -> [String: PendingPush] {
        var desired: [String: PendingPush] = [:]

        for profile in state.profiles {
            desired[profile.id.uuidString] = PendingPush(recordType: SyncRecordType.profile, clientModifiedAt: .distantPast, payload: .profile(profile))
        }

        for space in state.spaces {
            desired[space.id.uuidString] = PendingPush(
                recordType: SyncRecordType.space, clientModifiedAt: .distantPast,
                payload: .space(SpaceScalarFields(from: space))
            )
            for (index, favorite) in space.favorites.enumerated() {
                desired[favorite.id.uuidString] = PendingPush(
                    recordType: SyncRecordType.favorite, clientModifiedAt: .distantPast,
                    payload: .favorite(FlatFavorite(favorite: favorite, spaceID: space.id, order: index))
                )
            }
            for node in SidebarTreeFlattening.flatten(space.pinned, spaceID: space.id) {
                let olderForm = pinnedRowsAsSidebarNodes && node.kind == .tab
                let name = olderForm ? SidebarNodeRecordName.supersededPinRow(pinnedTabID: node.id) : SidebarNodeRecordName.make(for: node)
                desired[name] = PendingPush(
                    recordType: olderForm ? SyncRecordType.sidebarNode : SidebarNodeRecordName.recordType(for: node),
                    clientModifiedAt: .distantPast, payload: .sidebarNode(node)
                )
            }
            for (index, tabID) in space.today.enumerated() {
                let entry = FlatTodayEntry(spaceID: space.id, tabID: tabID, order: index)
                desired[TodayEntryRecordName.make(spaceID: space.id, tabID: tabID)] = PendingPush(
                    recordType: SyncRecordType.todayEntry, clientModifiedAt: .distantPast,
                    payload: .todayEntry(entry)
                )
            }
        }

        // Every tab of a live Space, not only the ones Today/Pinned reference: an archived tab that dropped out of here read as a deletion, which tombstoned its id and then censored it out of Today for good.
        let liveSpaceIDs = Set(state.spaces.map(\.id))
        for tab in state.tabs.values where liveSpaceIDs.contains(tab.spaceID) {
            desired[tab.id.uuidString] = PendingPush(recordType: SyncRecordType.tab, clientModifiedAt: .distantPast, payload: .tab(tab))
        }

        for boost in state.boosts {
            desired[boost.id.uuidString] = PendingPush(recordType: SyncRecordType.boost, clientModifiedAt: boost.updatedAt, payload: .boost(boost))
        }
        for easel in state.easels {
            desired[easel.id.uuidString] = PendingPush(recordType: SyncRecordType.easel, clientModifiedAt: easel.updatedAt, payload: .easel(easel))
        }
        for note in state.notes {
            desired[note.id.uuidString] = PendingPush(recordType: SyncRecordType.note, clientModifiedAt: note.updatedAt, payload: .note(note))
        }
        for rule in state.routingRules {
            desired[rule.id.uuidString] = PendingPush(recordType: SyncRecordType.routingRule, clientModifiedAt: .distantPast, payload: .routingRule(rule))
        }
        for device in retainedDevices(state.devices, now: Date()) {
            desired[device.id.uuidString] = PendingPush(recordType: SyncRecordType.device, clientModifiedAt: .distantPast, payload: .device(device))
        }

        return desired
    }

    static let deviceRetention: TimeInterval = 30 * 24 * 60 * 60

    // the local device is never pruned, however long ago it was last active
    static func retainedDevices(_ devices: [DevicePresence], now: Date) -> [DevicePresence] {
        let localID = DevicePresence.localID
        let cutoff = now.addingTimeInterval(-deviceRetention)
        return devices.filter { $0.id == localID || $0.lastActiveAt >= cutoff }
    }

    public static func syncableRecordNames(in state: OrbitState) -> Set<String> {
        Set(desiredPushes(from: state).keys)
    }

    static func contentHash(for payload: PendingPayload) -> String {
        StableHash.hex(hashInput(for: payload))
    }

    static let hashVersion = 2

    private static func legacyContentHash(for payload: PendingPayload) -> String {
        StableHash.hex(legacyHashInput(for: payload))
    }

    // dates go in at whole seconds, the precision the state and library files keep, so a document read back after a
    // relaunch hashes as it did before it was saved. builds before 2.7 used full precision (legacyHashInput).
    static func hashInput(for payload: PendingPayload) -> String {
        hashInput(for: payload, wholeSecondDates: true)
    }

    static func legacyHashInput(for payload: PendingPayload) -> String {
        hashInput(for: payload, wholeSecondDates: false)
    }

    private static func hashInput(for payload: PendingPayload, wholeSecondDates: Bool) -> String {
        func stamp(_ date: Date) -> String {
            let interval = date.timeIntervalSinceReferenceDate
            return wholeSecondDates ? "\(interval.rounded(.down))" : "\(interval)"
        }
        let input: String
        switch payload {
        case .profile(let p):
            input = "name=\(p.name)|symbol=\(p.symbolName)|tint=\(p.tint.red),\(p.tint.green),\(p.tint.blue),\(p.tint.alpha)|persistent=\(p.isPersistent)|created=\(stamp(p.createdAt))|policy=\(p.archivePolicy.rawValue)"
        case .space(let s):
            let theme = (try? JSONEncoder.orbitSync.encode(s.theme))?.base64EncodedString() ?? ""
            input = "name=\(s.name)|icon=\(s.icon)|emoji=\(s.iconIsEmoji)|iconKind=\(s.iconKind?.rawValue ?? "")|iconImage=\(s.iconImageID?.uuidString ?? "")|theme=\(theme)|profile=\(s.profileID)|order=\(s.order)|created=\(stamp(s.createdAt))"
        case .favorite(let f):
            input = "space=\(f.spaceID)|order=\(f.order)|url=\(f.favorite.url.absoluteString)|title=\(f.favorite.title)|icon=\(f.favorite.customIcon ?? "")|emoji=\(f.favorite.customIconIsEmoji)|live=\(f.favorite.liveTabID?.uuidString ?? "")"
        case .sidebarNode(let n):
            input = "space=\(n.spaceID)|parent=\(n.parentID?.uuidString ?? "")|order=\(n.order)|kind=\(n.kind.rawValue)|name=\(n.name ?? "")|expanded=\(n.isExpanded.map(String.init) ?? "")|icon=\(n.icon ?? "")|emoji=\(n.iconIsEmoji.map(String.init) ?? "")"
        case .todayEntry(let e):
            input = "space=\(e.spaceID)|tab=\(e.tabID)|order=\(e.order)"
        case .tab(let t):
            input = "space=\(t.spaceID)|section=\(t.section.rawValue)|url=\(t.url.absoluteString)|title=\(t.title)|custom=\(t.customTitle ?? "")|favicon=\(t.faviconURL?.absoluteString ?? "")|lastAccessed=\(stamp(t.lastAccessedAt))|created=\(stamp(t.createdAt))|archived=\(t.archivedAt.map(stamp) ?? "\(0.0)")|unloaded=\(t.isUnloaded)|muted=\(t.isMuted)|zoom=\(t.zoomFactor ?? -1)|splitGroup=\(t.splitGroupID?.uuidString ?? "")|splitIndex=\(t.splitIndex)"
        case .boost(let b):
            let bg = (try? JSONEncoder.orbitSync.encode(b.backgroundColor))?.base64EncodedString() ?? ""
            let tx = (try? JSONEncoder.orbitSync.encode(b.textColor))?.base64EncodedString() ?? ""
            let ac = (try? JSONEncoder.orbitSync.encode(b.accentColor))?.base64EncodedString() ?? ""
            input = "name=\(b.name)|host=\(b.host)|enabled=\(b.isEnabled)|selectors=\(b.zappedSelectors.joined(separator: ","))|css=\(b.customCSS)|js=\(b.customJavaScript)|bg=\(bg)|tx=\(tx)|ac=\(ac)|font=\(b.fontFamily ?? "")|created=\(stamp(b.createdAt))"
        case .easel(let e):
            let items = (try? JSONEncoder.orbitSync.encode(e.items))?.base64EncodedString() ?? ""
            input = "title=\(e.title)|items=\(items)|created=\(stamp(e.createdAt))|originX=\(e.viewportOrigin.x)|originY=\(e.viewportOrigin.y)|zoom=\(e.viewportZoom)"
        case .note(let n):
            input = "title=\(n.title)|body=\(n.bodyData.base64EncodedString())|created=\(stamp(n.createdAt))"
        case .routingRule(let r):
            input = "pattern=\(r.pattern)|enabled=\(r.isEnabled)|dest=\(destinationDescription(r.destination))"
        case .device(let d):
            input = "name=\(d.name)|platform=\(d.platform.rawValue)|model=\(d.model)|space=\(d.activeSpaceID?.uuidString ?? "")|tab=\(d.activeTabID?.uuidString ?? "")|url=\(d.activeURL?.absoluteString ?? "")|title=\(d.activeTitle ?? "")|lastActive=\(stamp(d.lastActiveAt))"
        }
        return input
    }

    static func cacheContentHash(for record: CKRecord) -> String {
        guard let payload = payload(from: record) else { return "" }
        return contentHash(for: payload)
    }

    private static func payload(from record: CKRecord) -> PendingPayload? {
        switch record.recordType {
        case SyncRecordType.profile:
            return SyncRecordMapping.profile(from: record).map(PendingPayload.profile)
        case SyncRecordType.space:
            return SyncRecordMapping.spaceScalarFields(from: record).map(PendingPayload.space)
        case SyncRecordType.favorite:
            return SyncRecordMapping.favorite(from: record).map(PendingPayload.favorite)
        case SyncRecordType.sidebarNode, SyncRecordType.pinnedTabRow:
            return SyncRecordMapping.sidebarNode(from: record).map(PendingPayload.sidebarNode)
        case SyncRecordType.todayEntry:
            return SyncRecordMapping.todayEntry(from: record).map(PendingPayload.todayEntry)
        case SyncRecordType.tab:
            return SyncRecordMapping.tab(from: record).map(PendingPayload.tab)
        case SyncRecordType.boost:
            return SyncRecordMapping.boost(from: record).map(PendingPayload.boost)
        case SyncRecordType.easel:
            return SyncRecordMapping.easel(from: record).map(PendingPayload.easel)
        case SyncRecordType.note:
            return SyncRecordMapping.note(from: record).map(PendingPayload.note)
        case SyncRecordType.routingRule:
            return SyncRecordMapping.routingRule(from: record).map(PendingPayload.routingRule)
        case SyncRecordType.device:
            return SyncRecordMapping.device(from: record).map(PendingPayload.device)
        default:
            return nil
        }
    }

    private static func destinationDescription(_ destination: RoutingRule.Destination) -> String {
        switch destination {
        case .space(let id): return "space:\(id)"
        case .profile(let id): return "profile:\(id)"
        case .application(let bundleID): return "application:\(bundleID)"
        case .littleOrbit: return "littleOrbit"
        case .mostRecentSpace: return "mostRecentSpace"
        }
    }

    // MARK: Absorbing incoming changes (pull, and the "server wins" half of conflict resolution)

    // iCloud's order for a list: a row this fetch carried at its new place, every other row at the place iCloud last
    // held it. a row with no known place there is left out, and the local merge slots it in by its neighbours, so a
    // pull that carries part of a list never moves the rows it did not carry.
    static func serverOrder<ID: Hashable>(of members: [ID], pulled: [ID: Int], known: [ID: Int]) -> [ID] {
        members.enumerated()
            .compactMap { index, id -> (id: ID, order: Int, rank: Int, index: Int)? in
                if let order = pulled[id] { return (id, order, 0, index) }
                if let order = known[id] { return (id, order, 1, index) }
                return nil
            }
            .sorted { ($0.order, $0.rank, $0.index) < ($1.order, $1.rank, $1.index) }
            .map(\.id)
    }

    static func mergeOrderedList<ID: Hashable>(
        local: [ID], pulled: [(id: ID, order: Int)], deleted: Set<ID>, known: [ID: Int], tombstoned: Set<ID>
    ) -> [ID] {
        var seen = Set<ID>()
        let localOrder = local.filter { !deleted.contains($0) && seen.insert($0).inserted }
        let arrived = pulled.map(\.id).filter { !deleted.contains($0) && seen.insert($0).inserted }
        let pulledByID = Dictionary(pulled.map { ($0.id, $0.order) }, uniquingKeysWith: { _, new in new })
        let remote = serverOrder(of: localOrder + arrived, pulled: pulledByID, known: known)
        return SyncMerge.mergeOrderedIDs(remoteOrder: remote, localOrder: localOrder, tombstoned: tombstoned)
    }

    static func mergeFavorites(
        into space: inout Space, pulled: [FlatFavorite], deletedIDs: Set<UUID>, tombstoned: Set<UUID>, known: [UUID: Int] = [:]
    ) {
        guard !pulled.isEmpty || !deletedIDs.isEmpty else { return }
        var byID = Dictionary(space.favorites.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for flat in pulled { byID[flat.favorite.id] = flat.favorite }
        for id in deletedIDs { byID.removeValue(forKey: id) }
        let merged = mergeOrderedList(
            local: space.favorites.map(\.id), pulled: pulled.map { ($0.favorite.id, $0.order) },
            deleted: deletedIDs, known: known, tombstoned: tombstoned
        )
        space.favorites = merged.compactMap { byID[$0] }
    }

    static func mergeToday(
        into space: inout Space, pulled: [FlatTodayEntry], deletedTabIDs: Set<TabID>, tombstoned: Set<TabID>, known: [TabID: Int] = [:]
    ) {
        guard !pulled.isEmpty || !deletedTabIDs.isEmpty else { return }
        space.today = mergeOrderedList(
            local: space.today, pulled: pulled.map { ($0.tabID, $0.order) },
            deleted: deletedTabIDs, known: known, tombstoned: tombstoned
        )
    }

    static func mergePinnedTree(
        into space: inout Space, pulledNodes: [FlatSidebarNode], deletedIDs: Set<UUID>, tombstoned: Set<UUID>,
        known: [UUID: PinnedSlot] = [:]
    ) {
        guard !pulledNodes.isEmpty || !deletedIDs.isEmpty else { return }

        let originalFlat = SidebarTreeFlattening.flatten(space.pinned, spaceID: space.id)
        var originalByID = Dictionary(originalFlat.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var patchedByID = originalByID
        var pulledOrderByID: [UUID: Int] = [:]
        for node in pulledNodes {
            patchedByID[node.id] = node
            pulledOrderByID[node.id] = node.order
        }
        for id in deletedIDs {
            patchedByID.removeValue(forKey: id)
            originalByID.removeValue(forKey: id)
            pulledOrderByID.removeValue(forKey: id)
        }
        // a row deleted here must not come back through the rows the fetch carried
        patchedByID = patchedByID.filter { !tombstoned.contains($0.key) }

        var membersByParent: [UUID?: [UUID]] = [:]
        for node in patchedByID.values {
            membersByParent[node.parentID, default: []].append(node.id)
        }
        for (parentID, memberIDs) in membersByParent {
            let localOrder = memberIDs
                .filter { originalByID[$0].map { $0.parentID == parentID } ?? false }
                .sorted { (originalByID[$0]?.order ?? 0, $0.uuidString) < (originalByID[$1]?.order ?? 0, $1.uuidString) }
            let localSet = Set(localOrder)
            let arrived = memberIDs
                .filter { !localSet.contains($0) }
                .sorted { (patchedByID[$0]?.order ?? 0, $0.uuidString) < (patchedByID[$1]?.order ?? 0, $1.uuidString) }
            var knownOrders: [UUID: Int] = [:]
            for id in memberIDs {
                if let slot = known[id], slot.parentID == parentID { knownOrders[id] = slot.order }
            }
            let remote = serverOrder(of: localOrder + arrived, pulled: pulledOrderByID, known: knownOrders)
            let merged = SyncMerge.mergeOrderedIDs(remoteOrder: remote, localOrder: localOrder, tombstoned: tombstoned)
            for (index, id) in merged.enumerated() {
                patchedByID[id]?.order = index
            }
        }

        space.pinned = SidebarTreeFlattening.unflatten(Array(patchedByID.values), spaceID: space.id)
    }

    struct IncomingBuckets {
        var profiles: [Profile] = []
        var spaceFields: [SpaceScalarFields] = []
        var favorites: [FlatFavorite] = []
        var sidebarNodes: [FlatSidebarNode] = []
        var todayEntries: [FlatTodayEntry] = []
        var tabs: [Tab] = []
        var boosts: [Boost] = []
        var easels: [Easel] = []
        var notes: [Note] = []
        var routingRules: [RoutingRule] = []
        var devices: [DevicePresence] = []

        var deletedProfileIDs: Set<UUID> = []
        var deletedSpaceIDs: Set<UUID> = []
        var deletedTabIDs: Set<UUID> = []
        var deletedBoostIDs: Set<UUID> = []
        var deletedEaselIDs: Set<UUID> = []
        var deletedNoteIDs: Set<UUID> = []
        var deletedRoutingRuleIDs: Set<UUID> = []
        var deletedDeviceIDs: Set<UUID> = []
        var favoriteDeletionsBySpace: [SpaceID: Set<UUID>] = [:]
        var sidebarDeletionsBySpace: [SpaceID: Set<UUID>] = [:]
        var todayDeletionsBySpace: [SpaceID: Set<TabID>] = [:]

        var hasChanges: Bool {
            !profiles.isEmpty || !spaceFields.isEmpty || !favorites.isEmpty || !sidebarNodes.isEmpty
                || !todayEntries.isEmpty || !tabs.isEmpty || !boosts.isEmpty || !easels.isEmpty || !notes.isEmpty
                || !routingRules.isEmpty || !devices.isEmpty || !deletedProfileIDs.isEmpty || !deletedSpaceIDs.isEmpty
                || !deletedTabIDs.isEmpty || !deletedBoostIDs.isEmpty || !deletedEaselIDs.isEmpty
                || !deletedNoteIDs.isEmpty || !deletedRoutingRuleIDs.isEmpty || !deletedDeviceIDs.isEmpty
                || !favoriteDeletionsBySpace.isEmpty
                || !sidebarDeletionsBySpace.isEmpty || !todayDeletionsBySpace.isEmpty || !pinRowDeletions.isEmpty
        }

        // a fetch's batches accumulate here, so a record named again later in the same fetch replaces what came before
        private var modifiedRecordTypes: [String: String] = [:]
        // the newest of a tab row's names seen in this fetch; see SidebarNodeRecordName.generation(of:)
        private var tabRowGenerations: [TabID: Int] = [:]
        // deleted tab rows by record name: "pinned-" ones, and "pin-" ones that say nothing about the tab
        private(set) var pinRowDeletions: [String: PinRowDeletion] = [:]

        struct PinRowDeletion {
            var tabID: TabID
            var spaceID: SpaceID
            // the deleted row's clock and content as this device last knew them
            var clock: Date?
            var contentHash: String?
        }

        // tabs this fetch carried a "pinned-" row for
        var pinnedTabRowIDs: [TabID] {
            tabRowGenerations.filter { $0.value == 2 }.map(\.key)
        }

        mutating func absorb(_ payload: PendingPayload, recordName: String) {
            if case .sidebarNode(let m) = payload {
                if m.kind == .tab {
                    let generation = SidebarNodeRecordName.generation(of: recordName)
                    if let known = tabRowGenerations[m.id] {
                        guard known <= generation else { return }
                        if known < generation { sidebarNodes.removeAll { $0.id == m.id } }
                    }
                    tabRowGenerations[m.id] = generation
                    pinRowDeletions = pinRowDeletions.filter { $0.value.tabID != m.id }
                }
            }
            modifiedRecordTypes[recordName] = Self.recordType(of: payload)
            switch payload {
            case .profile(let m):
                deletedProfileIDs.remove(m.id)
                if SyncScope.isSyncable(m) { profiles.append(m) }
            case .space(let m):
                deletedSpaceIDs.remove(m.id)
                spaceFields.append(m)
            case .favorite(let m):
                favoriteDeletionsBySpace[m.spaceID]?.remove(m.favorite.id)
                favorites.append(m)
            case .sidebarNode(let m):
                sidebarDeletionsBySpace[m.spaceID]?.remove(m.id)
                sidebarNodes.append(m)
            case .todayEntry(let m):
                todayDeletionsBySpace[m.spaceID]?.remove(m.tabID)
                todayEntries.append(m)
            case .tab(let m):
                deletedTabIDs.remove(m.id)
                tabs.append(m)
            case .boost(let m):
                deletedBoostIDs.remove(m.id)
                boosts.append(m)
            case .easel(let m):
                deletedEaselIDs.remove(m.id)
                easels.append(m)
            case .note(let m):
                deletedNoteIDs.remove(m.id)
                notes.append(m)
            case .routingRule(let m):
                deletedRoutingRuleIDs.remove(m.id)
                routingRules.append(m)
            case .device(let m):
                deletedDeviceIDs.remove(m.id)
                devices.append(m)
            }
        }

        mutating func keepPinnedRows(_ names: Set<String>) {
            for name in names {
                guard let deletion = pinRowDeletions.removeValue(forKey: name),
                      SidebarNodeRecordName.pinnedTabID(in: name) != nil else { continue }
                sidebarDeletionsBySpace[deletion.spaceID]?.remove(deletion.tabID)
                if sidebarDeletionsBySpace[deletion.spaceID]?.isEmpty == true { sidebarDeletionsBySpace.removeValue(forKey: deletion.spaceID) }
            }
        }

        mutating func dropPinnedTabRow(_ tabID: TabID) {
            sidebarNodes.removeAll { $0.id == tabID && $0.kind == .tab }
            tabRowGenerations.removeValue(forKey: tabID)
        }

        // what an earlier fetch parked joins this one, unless this one carried the same record again or its deletion
        mutating func absorbParked(_ parked: [String: ParkedEntry]) {
            for (key, entry) in parked {
                switch entry.row {
                case .favorite(let m):
                    if modifiedRecordTypes[key] == nil { absorb(.favorite(m), recordName: key) }
                case .todayEntry(let m):
                    if modifiedRecordTypes[key] == nil { absorb(.todayEntry(m), recordName: key) }
                case .sidebarNode(let m):
                    if !sidebarNodes.contains(where: { $0.id == m.id }) { absorb(.sidebarNode(m), recordName: SidebarNodeRecordName.make(for: m)) }
                }
            }
        }

        // takes out the list rows whose space, or whose folder, neither the document nor this fetch has. a row of a
        // space or folder deleted here or in this fetch is no orphan: it goes the way the old code took it.
        // a row whose folder has not come after its wait is shown at the top level, yet stays parked under that
        // folder: icloud keeps the folder it named, and the row goes back into it when the folder arrives
        mutating func takeOrphans(
            in state: OrbitState, tombstoned: Set<UUID>, expired: (String) -> Bool = { _ in false }
        ) -> [String: ParkedEntry] {
            guard !favorites.isEmpty || !todayEntries.isEmpty || !sidebarNodes.isEmpty else { return [:] }
            let ephemeral = SyncScope.ephemeralSpaceIDs(in: state)
            var present = Set(state.spaces.map(\.id)).subtracting(ephemeral)
            present.formUnion(spaceFields.map(\.id).filter { !tombstoned.contains($0) && !ephemeral.contains($0) })
            present.subtract(deletedSpaceIDs)
            let gone = deletedSpaceIDs.union(tombstoned).union(ephemeral)
            var orphans: [String: ParkedEntry] = [:]
            func park(_ row: ParkedRow, shownLoose: Bool = false) {
                orphans[CloudSyncEngine.parkKey(for: row)] = ParkedEntry(row: row, shownLoose: shownLoose)
            }

            favorites.removeAll { flat in
                guard !present.contains(flat.spaceID) else { return false }
                if !gone.contains(flat.spaceID) { park(.favorite(flat)) }
                return true
            }
            todayEntries.removeAll { entry in
                guard !present.contains(entry.spaceID) else { return false }
                if !gone.contains(entry.spaceID) { park(.todayEntry(entry)) }
                return true
            }

            var foldersBySpace: [SpaceID: Set<UUID>] = [:]
            for space in state.spaces where present.contains(space.id) {
                let deleted = sidebarDeletionsBySpace[space.id] ?? []
                foldersBySpace[space.id] = Set(
                    SidebarTreeFlattening.flatten(space.pinned, spaceID: space.id)
                        .filter { $0.kind == .folder && !deleted.contains($0.id) }
                        .map(\.id)
                )
            }
            // a folder fetched under a folder fetched later in the same fetch is placed once that one is
            var waiting = sidebarNodes.filter { $0.kind == .folder && present.contains($0.spaceID) }
            var placedAny = true
            while placedAny, !waiting.isEmpty {
                placedAny = false
                waiting.removeAll { folder in
                    guard folder.parentID.map({ foldersBySpace[folder.spaceID]?.contains($0) == true }) ?? true else { return false }
                    foldersBySpace[folder.spaceID, default: []].insert(folder.id)
                    placedAny = true
                    return true
                }
            }
            let rowDeletions = sidebarDeletionsBySpace
            sidebarNodes.removeAll { node in
                guard present.contains(node.spaceID) else {
                    if !gone.contains(node.spaceID) { park(.sidebarNode(node)) }
                    return true
                }
                guard let parentID = node.parentID, foldersBySpace[node.spaceID]?.contains(parentID) != true else { return false }
                // a folder deleted here or in this fetch takes its stale rows to the top level, as before
                if tombstoned.contains(parentID) || rowDeletions[node.spaceID]?.contains(parentID) == true { return false }
                let shown = expired(node.id.uuidString)
                park(.sidebarNode(node), shownLoose: shown)
                return !shown
            }
            return orphans
        }

        func latestTab(_ id: TabID) -> Tab? {
            tabs.last { $0.id == id }
        }

        // a record changed here while the fetch ran keeps this device's version
        mutating func discardModification(named recordName: String) {
            guard let type = modifiedRecordTypes.removeValue(forKey: recordName) else { return }
            dropModifications(of: recordName, type: type)
        }

        private static func recordType(of payload: PendingPayload) -> String {
            switch payload {
            case .profile: return SyncRecordType.profile
            case .space: return SyncRecordType.space
            case .favorite: return SyncRecordType.favorite
            case .sidebarNode(let node): return SidebarNodeRecordName.recordType(for: node)
            case .todayEntry: return SyncRecordType.todayEntry
            case .tab: return SyncRecordType.tab
            case .boost: return SyncRecordType.boost
            case .easel: return SyncRecordType.easel
            case .note: return SyncRecordType.note
            case .routingRule: return SyncRecordType.routingRule
            case .device: return SyncRecordType.device
            }
        }

        mutating func absorbDeletion(id: CKRecord.ID, type: String, groupingKey: String?, clock: Date? = nil, contentHash: String? = nil) {
            if modifiedRecordTypes.removeValue(forKey: id.recordName) != nil {
                dropModifications(of: id.recordName, type: type)
            }
            if type == SyncRecordType.todayEntry {
                if let (spaceID, tabID) = TodayEntryRecordName.parse(id.recordName) {
                    todayDeletionsBySpace[spaceID, default: []].insert(tabID)
                }
                return
            }
            if type == SyncRecordType.sidebarNode || type == SyncRecordType.pinnedTabRow {
                let spaceID = groupingKey.flatMap(UUID.init(uuidString:))
                // a "pin-" row goes when its PinnedTabRow replaces it, or when a build that cannot read it deletes it;
                // neither says where the tab is
                if let tabID = SidebarNodeRecordName.supersededPinRowTabID(in: id.recordName) {
                    if let spaceID {
                        pinRowDeletions[id.recordName] = PinRowDeletion(tabID: tabID, spaceID: spaceID, clock: clock, contentHash: contentHash)
                    }
                    return
                }
                if let nodeID = SidebarNodeRecordName.nodeID(in: id.recordName), let spaceID {
                    sidebarDeletionsBySpace[spaceID, default: []].insert(nodeID)
                    if SidebarNodeRecordName.pinnedTabID(in: id.recordName) != nil {
                        pinRowDeletions[id.recordName] = PinRowDeletion(tabID: nodeID, spaceID: spaceID, clock: clock, contentHash: contentHash)
                    }
                }
                return
            }
            guard let entityID = UUID(uuidString: id.recordName) else { return }
            switch type {
            case SyncRecordType.profile: deletedProfileIDs.insert(entityID)
            case SyncRecordType.space: deletedSpaceIDs.insert(entityID)
            case SyncRecordType.favorite:
                if let key = groupingKey, let spaceID = UUID(uuidString: key) {
                    favoriteDeletionsBySpace[spaceID, default: []].insert(entityID)
                }
            case SyncRecordType.tab: deletedTabIDs.insert(entityID)
            case SyncRecordType.boost: deletedBoostIDs.insert(entityID)
            case SyncRecordType.easel: deletedEaselIDs.insert(entityID)
            case SyncRecordType.note: deletedNoteIDs.insert(entityID)
            case SyncRecordType.routingRule: deletedRoutingRuleIDs.insert(entityID)
            case SyncRecordType.device: deletedDeviceIDs.insert(entityID)
            default: break
            }
        }

        private mutating func dropModifications(of recordName: String, type: String) {
            if type == SyncRecordType.todayEntry {
                guard let (spaceID, tabID) = TodayEntryRecordName.parse(recordName) else { return }
                todayEntries.removeAll { $0.spaceID == spaceID && $0.tabID == tabID }
                return
            }
            if type == SyncRecordType.sidebarNode || type == SyncRecordType.pinnedTabRow {
                guard let nodeID = SidebarNodeRecordName.nodeID(in: recordName) else { return }
                sidebarNodes.removeAll { $0.id == nodeID }
                return
            }
            guard let id = UUID(uuidString: recordName) else { return }
            switch type {
            case SyncRecordType.profile: profiles.removeAll { $0.id == id }
            case SyncRecordType.space: spaceFields.removeAll { $0.id == id }
            case SyncRecordType.favorite: favorites.removeAll { $0.favorite.id == id }
            case SyncRecordType.tab: tabs.removeAll { $0.id == id }
            case SyncRecordType.boost: boosts.removeAll { $0.id == id }
            case SyncRecordType.easel: easels.removeAll { $0.id == id }
            case SyncRecordType.note: notes.removeAll { $0.id == id }
            case SyncRecordType.routingRule: routingRules.removeAll { $0.id == id }
            case SyncRecordType.device: devices.removeAll { $0.id == id }
            default: break
            }
        }

        // a tombstoned id was deleted here after its copy was fetched, so that copy is stale
        func apply(
            to state: inout OrbitState, tombstonedUUIDs: Set<UUID>, tombstonedPinnedTabIDs: Set<UUID> = [],
            knownSlots: KnownListSlots = KnownListSlots()
        ) {
            let localEphemeralProfiles = SyncScope.ephemeralProfileIDs(in: state)
            let localEphemeralSpaces = SyncScope.ephemeralSpaceIDs(in: state)

            var profileIndex = Self.firstIndexByID(state.profiles)
            for profile in profiles where !localEphemeralProfiles.contains(profile.id) && !tombstonedUUIDs.contains(profile.id) {
                if let idx = profileIndex[profile.id] {
                    state.profiles[idx] = SyncRecordMapping.merging(incoming: profile, onto: state.profiles[idx])
                } else {
                    profileIndex[profile.id] = state.profiles.count
                    state.profiles.append(profile)
                }
            }
            state.profiles.removeAll { deletedProfileIDs.contains($0.id) && !localEphemeralProfiles.contains($0.id) }

            var spaceIndex = Self.firstIndexByID(state.spaces)
            for fields in spaceFields where !localEphemeralSpaces.contains(fields.id) && !tombstonedUUIDs.contains(fields.id) {
                if let idx = spaceIndex[fields.id] {
                    fields.applying(to: &state.spaces[idx])
                } else {
                    var space = Space(id: fields.id, name: fields.name, profileID: fields.profileID)
                    fields.applying(to: &space)
                    spaceIndex[fields.id] = state.spaces.count
                    state.spaces.append(space)
                }
            }
            state.spaces.removeAll { deletedSpaceIDs.contains($0.id) && !localEphemeralSpaces.contains($0.id) }
            state.moveSpaces(fromMissing: deletedProfileIDs)

            for tab in tabs where !localEphemeralSpaces.contains(tab.spaceID) && !tombstonedUUIDs.contains(tab.id) {
                state.tabs[tab.id] = SyncRecordMapping.merging(incoming: tab, onto: state.tabs[tab.id])
            }
            for id in deletedTabIDs {
                guard let existing = state.tabs[id], !localEphemeralSpaces.contains(existing.spaceID) else { continue }
                state.tabs.removeValue(forKey: id)
            }
            // a tab whose own record says it is no longer pinned leaves the pinned tree even if its row's deletion came earlier
            let rowBackedTabIDs = Set(tabRowGenerations.filter { $0.value > 0 }.keys)
            let unpinnedTabIDs = Set(tabs.filter { $0.section != .pinned }.map(\.id)).subtracting(rowBackedTabIDs)
            if !unpinnedTabIDs.isEmpty {
                for index in state.spaces.indices where !localEphemeralSpaces.contains(state.spaces[index].id) {
                    let pinnedTabs = Set(state.spaces[index].pinned.flatMap(\.allTabIDs))
                    guard !pinnedTabs.isDisjoint(with: unpinnedTabIDs) else { continue }
                    let spaceID = state.spaces[index].id
                    let rows = SidebarTreeFlattening.flatten(state.spaces[index].pinned, spaceID: spaceID)
                        .filter { !($0.kind == .tab && unpinnedTabIDs.contains($0.id)) }
                    state.spaces[index].pinned = SidebarTreeFlattening.unflatten(rows, spaceID: spaceID)
                }
            }

            upsert(boosts.filter { !tombstonedUUIDs.contains($0.id) }, into: &state.boosts, deleting: deletedBoostIDs)
            upsert(easels.filter { !tombstonedUUIDs.contains($0.id) }, into: &state.easels, deleting: deletedEaselIDs)
            upsert(notes.filter { !tombstonedUUIDs.contains($0.id) }, into: &state.notes, deleting: deletedNoteIDs)
            upsert(routingRules.filter { !tombstonedUUIDs.contains($0.id) }, into: &state.routingRules, deleting: deletedRoutingRuleIDs)
            upsert(devices.filter { !tombstonedUUIDs.contains($0.id) }, into: &state.devices, deleting: deletedDeviceIDs)

            let favoritesBySpace = Dictionary(grouping: favorites, by: \.spaceID)
            let sidebarNodesBySpace = Dictionary(grouping: sidebarNodes, by: \.spaceID)
            let todayEntriesBySpace = Dictionary(grouping: todayEntries, by: \.spaceID)
            let touchedSpaceIDs = Set(favoritesBySpace.keys)
                .union(sidebarNodesBySpace.keys)
                .union(todayEntriesBySpace.keys)
                .union(favoriteDeletionsBySpace.keys)
                .union(sidebarDeletionsBySpace.keys)
                .union(todayDeletionsBySpace.keys)
                .subtracting(localEphemeralSpaces)

            let mergedSpaceIndex = Self.firstIndexByID(state.spaces)
            for spaceID in touchedSpaceIDs {
                guard let index = mergedSpaceIndex[spaceID] else { continue }
                var space = state.spaces[index]

                CloudSyncEngine.mergeFavorites(
                    into: &space,
                    pulled: favoritesBySpace[spaceID] ?? [],
                    deletedIDs: favoriteDeletionsBySpace[spaceID] ?? [],
                    tombstoned: tombstonedUUIDs,
                    known: knownSlots.favorites[spaceID] ?? [:]
                )
                CloudSyncEngine.mergePinnedTree(
                    into: &space,
                    pulledNodes: sidebarNodesBySpace[spaceID] ?? [],
                    deletedIDs: sidebarDeletionsBySpace[spaceID] ?? [],
                    tombstoned: tombstonedUUIDs.union(tombstonedPinnedTabIDs),
                    known: knownSlots.pinned[spaceID] ?? [:]
                )
                CloudSyncEngine.mergeToday(
                    into: &space,
                    pulled: todayEntriesBySpace[spaceID] ?? [],
                    deletedTabIDs: todayDeletionsBySpace[spaceID] ?? [],
                    tombstoned: tombstonedUUIDs,
                    known: knownSlots.today[spaceID] ?? [:]
                )

                state.spaces[index] = space
            }
        }

        private static func firstIndexByID<T: Identifiable>(_ items: [T]) -> [T.ID: Int] {
            var index: [T.ID: Int] = [:]
            index.reserveCapacity(items.count)
            for (offset, item) in items.enumerated() where index[item.id] == nil {
                index[item.id] = offset
            }
            return index
        }

        private func upsert<T: Identifiable>(_ items: [T], into array: inout [T], deleting ids: Set<UUID>) where T.ID == UUID {
            var index = Self.firstIndexByID(array)
            for item in items {
                if let idx = index[item.id] {
                    array[idx] = item
                } else {
                    index[item.id] = array.count
                    array.append(item)
                }
            }
            array.removeAll { ids.contains($0.id) }
        }
    }

    func absorbIncoming(modifications: [CKRecord], deletions: [(id: CKRecord.ID, type: String)]) {
        guard let store, isEnabled else { return }
        if recoveryPhase == .replacingICloudAfterZoneDeletion {
            recordServerCopiesWithoutMerging(modifications: modifications, deletions: deletions)
            return
        }
        var unreadable: [String] = []
        var supersededSaves: [CKSyncEngine.PendingRecordZoneChange] = []
        var reasserted: [CKSyncEngine.PendingRecordZoneChange] = []
        var withdrawnDeletes: [CKSyncEngine.PendingRecordZoneChange] = []
        var keptLocalCopy = false
        let document = store.syncSnapshot
        var hashesOfDocument: [String: String]?
        func documentHashes() -> [String: String] {
            if let hashesOfDocument { return hashesOfDocument }
            var computed: [String: String] = [:]
            for (name, push) in desiredPushes(for: document) {
                computed[name] = hashMemo.hash(of: push.payload, name: name)
            }
            hashesOfDocument = computed
            return computed
        }

        for record in modifications {
            let name = record.recordID.recordName

            // this device deleted it and the delete is on its way; only an edit made after the delete outranks it
            if pendingDeletes[name] != nil {
                guard record.recordType != SyncRecordType.device, let deletedAt = tombstones.deletedAt[name],
                      Self.editTime(of: record, isAfter: deletedAt) else { continue }
                pendingDeletes.removeValue(forKey: name)
                withdrawnDeletes.append(.deleteRecord(record.recordID))
            }
            if isSupersededLegacyPinnedTabRow(record) { continue }
            if record.recordType == SyncRecordType.pinnedTabRow, setAsideRecordTypes.remove(SyncRecordType.pinnedTabRow) != nil {
                // another device saved one, so production has the type now; this device moves its rows over too
                Self.logger.notice("iCloud holds PinnedTabRow records now; writing pinned rows as PinnedTabRow again")
                keptLocalCopy = true
            }

            if record.recordType != SyncRecordType.device, let deletedAt = tombstones.deletedAt[name] {
                // a copy saved again by a device that had not heard of the delete, and not edited after it
                guard Self.editTime(of: record, isAfter: deletedAt) else {
                    reasserted.append(reassertDeletion(of: record))
                    continue
                }
                tombstones.forget(name)
            }
            if let closedAt = archivedAt(ofTabIn: record, document: document), !Self.editTime(of: record, isAfter: closedAt) {
                // a list row for a tab closed here after that row was last edited
                if record.recordType != SyncRecordType.tab {
                    reasserted.append(reassertDeletion(of: record))
                    continue
                }
                // the tab itself: its open copy is older than the close, so the closed one is saved over it
                keepLocalVersion(of: record)
                keptLocalCopy = true
                continue
            }

            // a record of another type under this name is a legacy row, not a newer copy of what is pending here
            let localClock = pendingLocalModifiedAt[name] ?? pinnedRowLedger.rows[name]?.clock
            if let localClock, pendingPush[name].map({ $0.recordType == record.recordType }) ?? true {
                let remoteClock = extractClock(record)
                if localClock >= remoteClock {
                    if pinnedRowLedger.rows.removeValue(forKey: name) != nil { keptLocalCopy = true }
                    let payload = Self.payload(from: record)
                    recordCache[name] = cachedEntry(
                        for: record, payload: payload, contentHash: payload.map { hashMemo.hash(of: $0, name: record.recordID.recordName) } ?? "",
                        clientModifiedAt: recordCache[name]?.clientModifiedAt ?? localClock
                    )
                    continue
                }
                pendingPush.removeValue(forKey: name)
                pendingLocalModifiedAt.removeValue(forKey: name)
                supersededSaves.append(.saveRecord(record.recordID))
            }
            pinnedRowLedger.rows.removeValue(forKey: name)

            let previousClock = recordCache[name]?.clientModifiedAt
            let easelDocument: SyncRecordMapping.EaselSyncDocument?
            var payload: PendingPayload?
            if record.recordType == SyncRecordType.easel {
                easelDocument = SyncRecordMapping.easelDocument(from: record)
                payload = easelDocument.map { .easel($0.easel) }
            } else {
                easelDocument = nil
                payload = Self.payload(from: record)
            }
            recordCache[name] = cachedEntry(
                for: record, payload: payload, contentHash: payload.map { hashMemo.hash(of: $0, name: record.recordID.recordName) } ?? "",
                clientModifiedAt: extractClock(record)
            )
            if case .easel(let incoming)? = payload, SyncRecordMapping.isInlineOnlyEasel(record),
               let local = document.easels.first(where: { $0.id == incoming.id }) {
                payload = .easel(SyncRecordMapping.restoringItemsTooLargeForInline(in: incoming, from: local))
            }
            if case .tab(let incoming)? = payload,
               let kept = keepingSplit(of: incoming, record: record, previousClock: previousClock, document: document) {
                payload = .tab(kept)
                keptLocalCopy = true
            }
            if SidebarNodeRecordName.isSupersededTabRow(name: name, recordType: record.recordType),
               let tabID = SidebarNodeRecordName.supersededPinRowTabID(in: name),
               recordCache[SidebarNodeRecordName.make(pinnedTabID: tabID)] != nil {
                // kept in the cache only so it is deleted; its PinnedTabRow already speaks for the tab
                continue
            }
            if let payload {
                pendingIncoming.absorb(payload, recordName: name)
                if let easelDocument {
                    storeArrivedEaselImages(from: easelDocument)
                    if record["documentAsset"] != nil { forgetSchemaRefusals(of: SyncRecordType.easel) }
                }
            } else {
                recordCache[name]?.isUnreadable = true
                recordCache[name]?.unreadableLocalHash = documentHashes()[name]
                if SyncRecordType.all.contains(record.recordType) { unreadable.append(record.recordType) }
            }
        }
        if !supersededSaves.isEmpty { transport.remove(pendingRecordZoneChanges: supersededSaves) }
        if !withdrawnDeletes.isEmpty { transport.remove(pendingRecordZoneChanges: withdrawnDeletes) }
        if !reasserted.isEmpty { transport.add(pendingRecordZoneChanges: reasserted) }

        if !unreadable.isEmpty {
            unreadableRemoteRecordCount += unreadable.count
            surface(.unreadableRemoteData(count: unreadableRemoteRecordCount, recordTypes: Set(unreadable)))
        }

        var droppedChanges: [CKSyncEngine.PendingRecordZoneChange] = []
        let localDeviceName = DevicePresence.localID.uuidString
        for (id, type) in deletions {
            let name = id.recordName
            // builds up to 2.6.7 delete every Device record they fetch. this device's own is saved again with its next
            // presence update, so the document keeps it meanwhile rather than dropping and re-adding it
            if type == SyncRecordType.device, name == localDeviceName { continue }
            if isLegacyPinnedTabRowDeletion(name: name, type: type) {
                absorbLegacyPinnedTabRowDeletion(id: id)
                continue
            }
            let key = recordCache[name]?.groupingKey
            let clock = recordCache[name]?.clientModifiedAt
            let deletedHash = recordCache[name]?.contentHash
            refusedSaves.removeValue(forKey: name)
            let deletedCopyWasRead = recordCache[name].map { $0.isUnreadable != true && !$0.contentHash.isEmpty } ?? false
            tombstones.record(name, contentHash: deletedCopyWasRead ? deletedHash : nil)
            recordCache.removeValue(forKey: name)
            pendingPush.removeValue(forKey: name)
            pendingLocalModifiedAt.removeValue(forKey: name)
            pendingDeletes.removeValue(forKey: name)
            // a tab row deleted under an older name says nothing while a newer one is on record, and one an older
            // build deleted may yet be kept; that is settled when the fetch is applied
            let isTabRow = SidebarNodeRecordName.pinnedTabID(in: name) != nil || SidebarNodeRecordName.supersededPinRowTabID(in: name) != nil
            if let parkKey = Self.parkKey(recordName: name, recordType: type), !hasNewerTabRowName(than: name), !isTabRow || key == nil {
                parkedRows.removeValue(forKey: parkKey)
            }
            if type == SyncRecordType.space { parkedRows = parkedRows.filter { $0.value.row.spaceID.uuidString != name } }
            pinnedRowLedger.rows.removeValue(forKey: name)
            droppedChanges.append(contentsOf: [.saveRecord(id), .deleteRecord(id)])
            pendingIncoming.absorbDeletion(id: id, type: type, groupingKey: key, clock: clock, contentHash: deletedHash)
        }
        if !droppedChanges.isEmpty { transport.remove(pendingRecordZoneChanges: droppedChanges) }

        if let progress = initialFetch, !progress.isComplete {
            initialFetch = InitialFetchProgress(
                receivedRecordCount: progress.receivedRecordCount + modifications.count + deletions.count,
                isComplete: false
            )
        }

        persistCaches()
        if !isFetching { applyPendingIncoming() }
        if !reasserted.isEmpty || keptLocalCopy {
            // what this device keeps over icloud's copy goes back up
            if isFetching { needsReconcileAfterFetch = true } else { debounceReconcile() }
        }
    }

    // when an edit was made, as far as the server lets a device's clock claim: never later than the server saved it
    static func editTime(of record: CKRecord, isAfter date: Date) -> Bool {
        let stamped = (record[secure: "updatedAt"] as? Date) ?? (record[secure: "clientModifiedAt"] as? Date)
            ?? record.modificationDate ?? .distantPast
        let edited = record.modificationDate.map { min($0, stamped) } ?? stamped
        return edited > date.addingTimeInterval(deleteClockTolerance)
    }

    // the delete this device made, or took from another, goes to icloud again; the stale copy never reaches the document
    private func reassertDeletion(of record: CKRecord) -> CKSyncEngine.PendingRecordZoneChange {
        let name = record.recordID.recordName
        pendingDeletes[name] = record.recordType
        if tombstones.deletedAt[name] == nil { tombstones.record(name) }
        Self.logger.notice("a \(record.recordType, privacy: .public) record deleted here came back unedited since; deleting it again")
        return .deleteRecord(record.recordID)
    }

    // icloud's copy is recorded as what icloud holds, so the next reconcile saves this device's version over it
    private func keepLocalVersion(of record: CKRecord) {
        let payload = Self.payload(from: record)
        recordCache[record.recordID.recordName] = cachedEntry(
            for: record, payload: payload, contentHash: payload.map { hashMemo.hash(of: $0, name: record.recordID.recordName) } ?? "", clientModifiedAt: extractClock(record)
        )
    }

    // the time this device closed the tab an incoming tab, today row or pinned row brings back open
    private func archivedAt(ofTabIn record: CKRecord, document: OrbitState) -> Date? {
        let name = record.recordID.recordName
        let tabID: TabID?
        switch record.recordType {
        case SyncRecordType.tab:
            guard SyncRecordMapping.tab(from: record)?.section != .archived else { return nil }
            tabID = UUID(uuidString: name)
        case SyncRecordType.todayEntry:
            tabID = TodayEntryRecordName.parse(name)?.tabID
        case SyncRecordType.pinnedTabRow, SyncRecordType.sidebarNode:
            // a bare-uuid legacy row shares its name with the tab's own record, so it is never deleted on its own here
            guard UUID(uuidString: name) == nil, SyncRecordMapping.sidebarNode(from: record)?.kind == .tab else { return nil }
            tabID = SidebarNodeRecordName.nodeID(in: name)
        default:
            return nil
        }
        guard let tabID, let tab = document.tabs[tabID], tab.section == .archived else { return nil }
        return tab.archivedAt
    }

    // a pane the person still has in a split is not pulled out of it by a copy older than the split here
    private func keepingSplit(of incoming: Tab, record: CKRecord, previousClock: Date?, document: OrbitState) -> Tab? {
        guard let local = document.tabs[incoming.id], let groupID = local.splitGroupID,
              incoming.splitGroupID != groupID, incoming.section != .archived,
              document.tabs.values.filter({ $0.splitGroupID == groupID && $0.section != .archived }).count >= 2,
              let localClock = pendingLocalModifiedAt[incoming.id.uuidString] ?? previousClock,
              extractClock(record) < localClock
        else { return nil }
        var kept = incoming
        kept.splitGroupID = local.splitGroupID
        kept.splitIndex = local.splitIndex
        return kept
    }

    // while Replace iCloud rebuilds the zone, what iCloud holds is only recorded: anything this Mac does not have is
    // deleted and anything that differs is saved over by the next reconcile, and the document is never touched
    private func recordServerCopiesWithoutMerging(modifications: [CKRecord], deletions: [(id: CKRecord.ID, type: String)]) {
        for record in modifications {
            let payload = Self.payload(from: record)
            recordCache[record.recordID.recordName] = cachedEntry(
                for: record, payload: payload, contentHash: payload.map { hashMemo.hash(of: $0, name: record.recordID.recordName) } ?? "",
                clientModifiedAt: extractClock(record)
            )
        }
        for (id, _) in deletions {
            recordCache.removeValue(forKey: id.recordName)
        }
        persistCaches()
    }

    // an older build's row for a pinned tab, named with the bare tab uuid, says nothing once a newer row is known
    private func isSupersededLegacyPinnedTabRow(_ record: CKRecord) -> Bool {
        guard record.recordType == SyncRecordType.sidebarNode,
              let tabID = UUID(uuidString: record.recordID.recordName),
              hasNamedTabRow(tabID),
              let node = SyncRecordMapping.sidebarNode(from: record), node.kind == .tab
        else { return false }
        return true
    }

    private func hasNewerTabRowName(than name: String) -> Bool {
        guard let tabID = SidebarNodeRecordName.nodeID(in: name) else { return false }
        let generation = SidebarNodeRecordName.generation(of: name)
        return [SidebarNodeRecordName.make(pinnedTabID: tabID), SidebarNodeRecordName.supersededPinRow(pinnedTabID: tabID)]
            .contains { SidebarNodeRecordName.generation(of: $0) > generation && recordCache[$0] != nil }
    }

    // a "pin-" or "pinned-" row for the tab is on record
    private func hasNamedTabRow(_ tabID: TabID) -> Bool {
        recordCache[SidebarNodeRecordName.make(pinnedTabID: tabID)] != nil
            || recordCache[SidebarNodeRecordName.supersededPinRow(pinnedTabID: tabID)] != nil
    }

    // a tab row an older build named with the bare tab uuid. it is deleted when a device moves it to a newer name
    // or when an older build unpins the tab; either way the tab itself and its own record under that name stay.
    private func isLegacyPinnedTabRowDeletion(name: String, type: String) -> Bool {
        guard type == SyncRecordType.sidebarNode, let tabID = UUID(uuidString: name) else { return false }
        if let cached = recordCache[name], cached.recordType != SyncRecordType.sidebarNode { return true }
        if pendingPush[name]?.recordType == SyncRecordType.tab || mistypedRecordRepairs.contains(name) { return true }
        if hasNamedTabRow(tabID) { return true }
        return store?.syncSnapshot.tabs[tabID] != nil
    }

    private func absorbLegacyPinnedTabRowDeletion(id: CKRecord.ID) {
        let name = id.recordName
        let cached = recordCache[name]
        if cached?.recordType == SyncRecordType.sidebarNode {
            recordCache.removeValue(forKey: name)
        }
        // with a newer row on record the tab's place is already known; otherwise an older build unpinned it
        guard let tabID = UUID(uuidString: name), !hasNamedTabRow(tabID) else { return }
        pendingIncoming.absorbDeletion(id: id, type: SyncRecordType.sidebarNode, groupingKey: cached?.groupingKey)
    }

    // MARK: Conflict resolution (push-time `.serverRecordChanged`)

    func resolveConflict(clientRecord: CKRecord, serverRecord: CKRecord) {
        if serverRecord.recordType != clientRecord.recordType {
            repairMistypedServerRecord(clientRecord: clientRecord, serverRecord: serverRecord)
            return
        }
        let name = serverRecord.recordID.recordName
        let clientClock = extractClock(clientRecord)
        let serverClock = extractClock(serverRecord)

        if clientClock >= serverClock {
            // the cache keeps what iCloud holds until the resubmitted save lands, so a quit before then still resends it
            let serverPayload = Self.payload(from: serverRecord)
            let serverHash = serverPayload.map { hashMemo.hash(of: $0, name: name) } ?? ""
            for key in clientRecord.allKeys() + clientRecord.encryptedValues.allKeys() {
                serverRecord.setStoredValue(clientRecord.storedValue(forKey: key), forKey: key)
            }
            recordCache[name] = cachedEntry(
                for: serverRecord, payload: serverPayload, contentHash: serverHash, clientModifiedAt: serverClock
            )
            pendingLocalModifiedAt[name] = clientClock
            persistCaches()
            transport.add(pendingRecordZoneChanges: [.saveRecord(serverRecord.recordID)])
        } else {
            absorbIncoming(modifications: [serverRecord], deletions: [])
            transport.remove(pendingRecordZoneChanges: [.saveRecord(clientRecord.recordID)])
        }
    }

    // older builds gave a pinned tab's Tab and SidebarNode records the same name, so the server may hold a
    // SidebarNode where this device saves the Tab. cloudkit never changes a record's type: the stale row is
    // deleted and the Tab saved fresh once the delete lands. a Tab on the server is never deleted.
    private func repairMistypedServerRecord(clientRecord: CKRecord, serverRecord: CKRecord) {
        let recordID = clientRecord.recordID
        let name = recordID.recordName
        guard serverRecord.recordType != SyncRecordType.tab else {
            abandonPendingSave(recordID)
            absorbIncoming(modifications: [serverRecord], deletions: [])
            return
        }
        Self.logger.notice("iCloud holds a \(serverRecord.recordType, privacy: .public) record where this device saves a \(clientRecord.recordType, privacy: .public); replacing it")
        if recordCache[name]?.recordType != clientRecord.recordType {
            recordCache.removeValue(forKey: name)
        }
        mistypedRecordRepairs.insert(name)
        transport.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
        transport.add(pendingRecordZoneChanges: [.deleteRecord(recordID)])
        persistCaches()
    }

    private func finishMistypedRecordRepair(_ recordID: CKRecord.ID) {
        let name = recordID.recordName
        guard mistypedRecordRepairs.remove(name) != nil else { return }
        let stillWanted = store.map { desiredPushes(for: $0.syncSnapshot)[name] != nil } ?? false
        if pendingPush[name] != nil, stillWanted {
            transport.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
        } else {
            pendingPush.removeValue(forKey: name)
            pendingLocalModifiedAt.removeValue(forKey: name)
        }
    }

    func handleFailedDelete(recordID: CKRecord.ID, error: CKError) {
        if error.code == .unknownItem {
            // iCloud no longer has it, which is all the delete was for
            let name = recordID.recordName
            if mistypedRecordRepairs.contains(name) {
                recordCache.removeValue(forKey: name)
                finishMistypedRecordRepair(recordID)
            } else if pendingDeletes.removeValue(forKey: name) != nil {
                transport.remove(pendingRecordZoneChanges: [.deleteRecord(recordID)])
            }
            persistCaches()
            return
        }
        handleTopLevelError(error)
    }

    private func discardAssets(for name: String) {
        guard let files = pendingAssetFiles.removeValue(forKey: name) else { return }
        for url in files { try? FileManager.default.removeItem(at: url) }
    }

    // only a file written here: a record from the server carries cloudkit's own
    private func discardAsset(carriedBy record: CKRecord) {
        let name = record.recordID.recordName
        guard let url = SyncRecordMapping.assetFileURL(in: record),
              let index = pendingAssetFiles[name]?.firstIndex(of: url) else { return }
        pendingAssetFiles[name]?.remove(at: index)
        try? FileManager.default.removeItem(at: url)
    }

    private func discardAllAssets() {
        for name in pendingAssetFiles.keys { discardAssets(for: name) }
    }

    private func abandonPendingSave(_ recordID: CKRecord.ID) {
        discardAssets(for: recordID.recordName)
        transport.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
        pendingPush.removeValue(forKey: recordID.recordName)
        pendingLocalModifiedAt.removeValue(forKey: recordID.recordName)
    }

    // MARK: Error handling

    private func handleFailedSave(_ failure: CKSyncEngine.Event.SentRecordZoneChanges.FailedRecordSave) {
        handleFailedSave(record: failure.record, error: failure.error)
    }

    func handleFailedSave(record: CKRecord, error: CKError) {
        defer { discardAsset(carriedBy: record) }
        // the cached change tag names a server record that does not exist (it was deleted, the zone was reset, or the
        // cache came from another cloudkit environment). forgetting it makes the retry a plain create.
        if let serverRecord = error.serverRecord, serverRecord.recordType != record.recordType {
            repairMistypedServerRecord(clientRecord: record, serverRecord: serverRecord)
            return
        }
        if error.code == .unknownItem {
            let name = record.recordID.recordName
            recordCache.removeValue(forKey: name)
            persistCaches()
            // deleted in iCloud by another device or here: a create would bring it back
            if tombstones.contains(name) || pendingDeletes[name] != nil {
                abandonPendingSave(record.recordID)
                return
            }
            if pendingPush[name] != nil {
                transport.add(pendingRecordZoneChanges: [.saveRecord(record.recordID)])
            } else {
                debounceReconcile()
            }
            return
        }
        // a batch too large as a whole reports limitExceeded against each of its records too, so only a record
        // whose own fields pass the limit is this record's problem; the rest stay a batch problem, as before
        if error.code == .limitExceeded, SyncRecordMapping.estimatedFieldBytes(of: record) > SyncRecordMapping.recordFieldLimit {
            setAsideOversizedSave(record)
            return
        }
        let problem = SyncProblem.classify(error, recordType: record.recordType)
        if setAsideIfOptional(problem, failedRecordType: record.recordType) { return }
        switch problem.kind {
        case .conflict:
            if let serverRecord = error.serverRecord {
                resolveConflict(clientRecord: record, serverRecord: serverRecord)
            } else {
                abandonPendingSave(record.recordID)
            }
        case .zoneMissing:
            transport.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
        case .network, .interrupted:
            break // transient — CKSyncEngine retries automatically
        case .rateLimited(let retryAfter):
            scheduleRetry(after: retryAfter ?? 3)
        case .schemaNotDeployed, .permissionDenied, .recordTooLarge:
            // a rejection that will repeat unchanged is set aside until the content changes or Try Again, so it never
            // retries in a loop
            setAsideRefusedSave(record, problem: problem)
        default:
            // anything else, an unknown code included, goes again with the next reconcile, as 2.6.7 did
            if problem.isPermanent { abandonPendingSave(record.recordID) }
            surface(problem)
        }
    }

    // CKSyncEngine sizes its batches itself, so a save refused for size is this one record: it would be refused in
    // every batch it joined. it waits until its content changes, and says which kind of item it is.
    private func setAsideOversizedSave(_ record: CKRecord) {
        Self.logger.error("iCloud refused a \(record.recordType, privacy: .public) record as too large; it stays on this device until it changes")
        setAsideRefusedSave(record, problem: .recordTooLarge(recordType: record.recordType))
    }

    // the content that was refused is what the failed record carried, so the hash of that send wins over any edit
    // queued after it, which may be the very change that fixes it
    private func setAsideRefusedSave(_ record: CKRecord, problem: SyncProblem) {
        let name = record.recordID.recordName
        if let hash = sentSaves[name]?.contentHash ?? pendingPush[name]?.contentHash {
            refusedSaves[name] = RefusedSave(contentHash: hash, recordType: record.recordType, problem: problem)
        }
        discardAssets(for: name)
        let editedSince = sentSaves[name].map { sent in pendingPush[name].map { $0.contentHash != sent.contentHash } ?? false } ?? false
        sentSaves.removeValue(forKey: name)
        if editedSince {
            transport.add(pendingRecordZoneChanges: [.saveRecord(record.recordID)])
        } else {
            abandonPendingSave(record.recordID)
        }
        if lastProblem != problem { surface(problem) }
    }

    // an entry from before 2.7 hashed sub-second dates the reloaded document no longer has, so it can miss with
    // nothing changed. unless an edit was queued then, or one has been made here since, it keeps the clock it was
    // synced with: a copy that differs only in precision is never a new edit, and never outranks a close elsewhere.
    private func precisionOnlyClock(name: String, hash: String, queued: Set<String>) -> Date? {
        guard let cached = recordCache[name], cached.hashVersion == nil, !queued.contains(name),
              cached.upgradeDocumentHash == nil || cached.upgradeDocumentHash == hash else { return nil }
        return cached.clientModifiedAt
    }

    private func isPrecisionOnlyDifference(name: String, hash: String, queued: Set<String>) -> Bool {
        precisionOnlyClock(name: name, hash: hash, queued: queued) != nil
    }

    private func queuedSaveRecordNames() -> Set<String> {
        Set(transport.pendingRecordZoneChanges.compactMap { change in
            if case .saveRecord(let id) = change { return id.recordName }
            return nil
        })
    }

    private func forgetRefusedSaves() {
        refusedSaves.removeAll()
    }

    // another device saved this type with the fields refused here, so production has them now
    private func forgetSchemaRefusals(of recordType: String) {
        let names = refusedSaves.filter {
            guard $0.value.recordType == recordType, case .schemaNotDeployed = $0.value.problem.kind else { return false }
            return true
        }.keys
        guard !names.isEmpty else { return }
        for name in names { refusedSaves.removeValue(forKey: name) }
        debounceReconcile()
    }

    // a refused save left out of iCloud is still a problem, so finishing a send never reads as synced while one waits
    private func settleAfterSend() {
        if let refused = refusedSaves.values.first?.problem {
            if lastProblem != refused { surface(refused) }
        } else {
            status = .idle(lastSyncedAt: Date())
        }
    }

    private func imagesForUpload(of easel: Easel) -> [String: Data] {
        guard let easelImages else { return [:] }
        var images: [String: Data] = [:]
        for item in easel.items {
            guard case .image(let fileName) = item.content, images[fileName] == nil,
                  let data = easelImages.syncedImageData(fileName: fileName, forEasel: easel.id) else { continue }
            images[fileName] = data
        }
        return images
    }

    private func storeArrivedEaselImages(from document: SyncRecordMapping.EaselSyncDocument) {
        guard let easelImages else { return }
        for (fileName, data) in document.images {
            easelImages.storeSyncedImage(data, fileName: fileName, forEasel: document.easel.id)
        }
    }

    // a container whose production schema predates an optional type rejects every save of it; that must not
    // become a sync error or a retry loop while every other record still syncs.
    private func setAsideIfOptional(_ problem: SyncProblem, failedRecordType: String?) -> Bool {
        guard case .schemaNotDeployed(let reportedType) = problem.kind,
              let recordType = reportedType ?? failedRecordType,
              Self.optionalRecordTypes.contains(recordType) else { return false }
        if setAsideRecordTypes.insert(recordType).inserted {
            Self.logger.notice("iCloud has no deployed schema for \(recordType, privacy: .public) records; not syncing them until the next launch")
            // pinned rows go up again in the form iCloud does take
            if recordType == SyncRecordType.pinnedTabRow { debounceReconcile() }
        }
        let dropped = pendingPush.filter { $0.value.recordType == recordType }.map(\.key)
        for name in dropped {
            abandonPendingSave(Self.recordID(recordType, name: name))
        }
        return true
    }

    private func surface(_ problem: SyncProblem) {
        if case .notAuthenticated = problem.kind {
            status = .unavailable(reason: .noAccount)
            return
        }
        storedProblem = problem
        status = .error(message: problem.message)
    }

    private func hasFailureBesidesOptionalSchema(_ error: Error) -> Bool {
        guard let ckError = error as? CKError, ckError.code == .partialFailure else { return false }
        return (ckError.partialErrorsByItemID ?? [:]).values.contains { subError in
            guard (subError as? CKError)?.code != .batchRequestFailed else { return false }
            guard case .schemaNotDeployed(let recordType?) = SyncProblem.classify(subError).kind else { return true }
            return !Self.optionalRecordTypes.contains(recordType)
        }
    }

    private func scheduleRetry(after seconds: Double) {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(1, seconds)))
            guard !Task.isCancelled, let self else { return }
            self.reconcileAndPush()
        }
    }

    func handleTopLevelError(_ error: Error) {
        let problem = SyncProblem.classify(error)
        if !hasFailureBesidesOptionalSchema(error), setAsideIfOptional(problem, failedRecordType: nil) {
            // the rest of a refused batch is still queued and goes out without the set-aside records
            scheduleRetry(after: 1)
            return
        }
        switch problem.kind {
        case .network, .interrupted:
            break
        case .rateLimited(let retryAfter):
            scheduleRetry(after: retryAfter ?? 3)
        case .zoneMissing:
            transport.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
            surface(problem)
        default:
            surface(problem)
        }
    }

    // MARK: Push bookkeeping

    func notePushSucceeded(savedRecords: [CKRecord], deletedRecordIDs: [CKRecord.ID]) {
        var stillToSend: [CKSyncEngine.PendingRecordZoneChange] = []
        var replacedRowsAwaitDelete = false
        for record in savedRecords {
            let name = record.recordID.recordName
            if !pinnedRowLedger.rows.isEmpty,
               let tabID = SidebarNodeRecordName.pinnedTabID(in: name) ?? SidebarNodeRecordName.supersededPinRowTabID(in: name) {
                pinnedRowLedger.forgetTab(tabID)
            }
            if record.recordType == SyncRecordType.pinnedTabRow, let tabID = SidebarNodeRecordName.pinnedTabID(in: name) {
                if recordCache[SidebarNodeRecordName.supersededPinRow(pinnedTabID: tabID)] != nil
                    || recordCache[tabID.uuidString]?.recordType == SyncRecordType.sidebarNode {
                    replacedRowsAwaitDelete = true
                }
            }
            defer { discardAssets(for: name) }
            let sent = sentSaves.removeValue(forKey: name)
            let payload = Self.payload(from: record)
            // the hash of what this record carried, never of an edit queued after it was built
            let savedHash = sent?.contentHash ?? payload.map { hashMemo.hash(of: $0, name: record.recordID.recordName) } ?? ""
            recordCache[name] = cachedEntry(for: record, payload: payload, contentHash: savedHash, clientModifiedAt: extractClock(record))
            if let pending = pendingPush[name],
               !Self.savedRecordCoversPendingSave(pending: pending, sent: sent, savedHash: savedHash, savedClock: record[secure: "clientModifiedAt"] as? Date) {
                stillToSend.append(.saveRecord(record.recordID))
                continue
            }
            pendingPush.removeValue(forKey: name)
            pendingLocalModifiedAt.removeValue(forKey: name)
        }
        if !stillToSend.isEmpty { transport.add(pendingRecordZoneChanges: stillToSend) }
        for id in deletedRecordIDs {
            discardAssets(for: id.recordName)
            recordCache.removeValue(forKey: id.recordName)
            pendingDeletes.removeValue(forKey: id.recordName)
            finishMistypedRecordRepair(id)
        }
        persistCaches()
        // a row a PinnedTabRow replaces is deleted, or its tab's record freed, only now that the new row is in icloud
        if replacedRowsAwaitDelete { reconcile() }
        if pendingPush.isEmpty, transport.pendingRecordZoneChanges.isEmpty, !isRecovering, unreadableRemoteRecordCount == 0 {
            settleAfterSend()
        }
    }

    // a pending save is done when the saved record carried its content or was built from it or a later edit
    static func savedRecordCoversPendingSave(pending: PendingPush, sent: SentSave?, savedHash: String, savedClock: Date?) -> Bool {
        if !savedHash.isEmpty, pending.contentHash == savedHash { return true }
        if let sent { return pending.clientModifiedAt <= sent.clientModifiedAt }
        if let savedClock { return pending.clientModifiedAt <= savedClock }
        return false
    }

    private static let maximumChangesPerBatch = 200

    public func replaceICloudWithThisMac() async {
        guard await beginRecovery(.replacingICloudBeforeZoneDeletion) else { return }
        var zoneDeleted = false
        do {
            clearPendingChanges()
            transport.add(pendingDatabaseChanges: [.deleteZone(Self.zoneID)])
            try await sendChangesOutsideDelegateCallback()
            guard zoneDeletionCompleted() else {
                restoreChangesAfterFailedZoneDeletion()
                return finishRecovery()
            }
            zoneDeleted = true
            recoveryPhase = .replacingICloudAfterZoneDeletion
            // the zone and every record in it are gone, pending deletes included
            try restartEngineWithEmptyState()
            transport.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
            reconcile()
            try await sendChangesOutsideDelegateCallback()
            // another device may have written to the new zone meanwhile: a complete fetch records what iCloud now
            // holds, and the reconcile after it deletes every record this Mac lacks and saves over every one that differs
            try await fetchChangesOutsideDelegateCallback()
            reconcile()
            try await sendChangesOutsideDelegateCallback()
            finishRecovery()
        } catch {
            // Left queued, the engine would delete the zone on a later send after the user was told it failed.
            transport.remove(pendingDatabaseChanges: [.deleteZone(Self.zoneID)])
            if !zoneDeleted { restoreChangesAfterFailedZoneDeletion() }
            failRecovery(error)
        }
    }

    public func replaceThisMacWithICloud() async {
        guard await beginRecovery(.replacingThisDevice) else { return }
        do {
            clearPendingChanges()
            try restartEngineWithEmptyState()
            transport.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
            try await fetchChangesOutsideDelegateCallback()
            reconcile()
            try await sendChangesOutsideDelegateCallback()
            finishRecovery()
        } catch {
            failRecovery(error)
        }
    }

    private func beginRecovery(_ phase: RecoveryPhase) async -> Bool {
        guard !isRecovering, isEnabled, isStarted, transport.isActivated else { return false }
        isRecovering = true
        recoveryPhase = phase
        storedProblem = nil
        needsReconcileAfterRecovery = false
        debounceTask?.cancel()
        retryTask?.cancel()
        status = .syncing
        await refreshAccountStatus()
        guard case .syncing = status else {
            isRecovering = false
            recoveryPhase = nil
            return false
        }
        return true
    }

    private func finishRecovery() {
        let heldIncoming = holdsIncomingForRecovery
        isRecovering = false
        recoveryPhase = nil
        if heldIncoming, !isFetching {
            applyPendingIncoming()
            if let serialization = deferredStateSerialization {
                deferredStateSerialization = nil
                persistStateSerialization(serialization)
            }
        }
        if case .syncing = status { status = .idle(lastSyncedAt: Date()) }
        if needsReconcileAfterRecovery {
            needsReconcileAfterRecovery = false
            reconcileAndPush()
        }
    }

    private func failRecovery(_ error: Error) {
        surface(SyncProblem.classify(error))
        finishRecovery()
    }

    // iCloud was never cleared, so what was waiting to go to it still has to
    private func restoreChangesAfterFailedZoneDeletion() {
        requeuePendingDeletes()
        let unsent = pendingPush
            .map { (rank: Self.saveRank(of: $0.value, parent: { pendingPush[$0] }), name: $0.key, push: $0.value) }
            .sorted { ($0.rank, $0.name) < ($1.rank, $1.name) }
            .map { CKSyncEngine.PendingRecordZoneChange.saveRecord(Self.recordID($0.push.recordType, name: $0.name)) }
        if !unsent.isEmpty { transport.add(pendingRecordZoneChanges: unsent) }
        needsReconcileAfterRecovery = true
    }

    private func clearPendingChanges() {
        transport.remove(pendingRecordZoneChanges: transport.pendingRecordZoneChanges)
        transport.remove(pendingDatabaseChanges: transport.pendingDatabaseChanges)
        discardAllAssets()
    }

    private func zoneDeletionCompleted() -> Bool {
        let stillPending = transport.pendingDatabaseChanges.contains { change in
            if case .deleteZone(let id) = change { return id == Self.zoneID }
            return false
        }
        transport.remove(pendingDatabaseChanges: [.deleteZone(Self.zoneID)])
        guard case .syncing = status else { return false }
        guard !stillPending else {
            surface(.incompleteRecovery())
            return false
        }
        return true
    }

    // CKSyncEngine has no API to forget its change token, so a full re-fetch needs a new engine built without the saved state.
    private func restartEngineWithEmptyState() throws {
        clearLocalCaches()
        transport.deactivate()
        engineGeneration += 1
        try transport.activate(delegate: self, stateSerialization: nil)
        nextFetchIsFull = true
    }

    // MARK: Zone deleted elsewhere

    // CKSyncEngine guidance: a zone deleted by another device or by the person in iCloud settings takes this
    // device's copy with it, so the rebuilt zone replaces it rather than being merged with it and pushed back.
    // an encrypted data reset lost iCloud's copy without anyone asking, so this device uploads its own again.
    // only the server's own report of the deletion starts this, never an error from a save or fetch
    func handleZoneDeleted(encryptedDataReset: Bool) {
        guard isEnabled, !isRecovering, !zoneResetInFlight, transport.isActivated else { return }
        switch status {
        case .unavailable, .off, .disabled: return
        case .idle, .syncing, .error: break
        }
        zoneResetInFlight = true
        Self.logger.notice("iCloud reported Orbit's zone deleted\(encryptedDataReset ? " by an encrypted data reset" : "", privacy: .public); starting again from iCloud")
        Task { [weak self] in
            await self?.resetAfterZoneLoss(replacingLocal: !encryptedDataReset)
            self?.zoneResetInFlight = false
        }
    }

    func resetAfterZoneLoss(replacingLocal: Bool) async {
        guard isEnabled, !isRecovering, transport.isActivated else { return }
        debounceTask?.cancel()
        retryTask?.cancel()
        clearPendingChanges()
        do {
            try restartEngineWithEmptyState()
        } catch {
            handleTopLevelError(error)
            return
        }
        if replacingLocal {
            replacesLocalOnNextFetch = true
            cacheWriter.write(to: zoneResetMarkerURL) { Data() }
        }
        transport.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
        do {
            try await fetchChangesOutsideDelegateCallback()
        } catch {
            handleTopLevelError(error)
            return
        }
        reconcileAndPush()
    }

    // MARK: Test-visible state

    #if DEBUG
    var _test_cachedRecordNames: Set<String> { Set(recordCache.keys) }
    var _test_pendingPushNames: Set<String> { Set(pendingPush.keys) }
    var _test_setAsideRecordTypes: Set<String> { setAsideRecordTypes }
    var _test_refusedSaveNames: Set<String> { Set(refusedSaves.keys) }
    func _test_isTombstoned(_ recordName: String) -> Bool { tombstones.contains(recordName) }
    var _test_cachedContentHashes: [String: String] { recordCache.mapValues(\.contentHash) }
    var _test_cachedRecordTypes: [String: String] { recordCache.mapValues(\.recordType) }
    var _test_pendingDeleteNames: Set<String> { Set(pendingDeletes.keys) }
    var _test_replacesLocalOnNextFetch: Bool { replacesLocalOnNextFetch }
    var _test_parkedRowNames: Set<String> { Set(parkedRows.keys) }
    var _test_refetchesForLostParkedRows: Bool { refetchesForLostParkedRows }
    var _test_keptPinnedRowNames: Set<String> { Set(pinnedRowLedger.rows.filter { $0.value.keptAt != nil }.keys) }
    func _test_pendingClock(_ recordName: String) -> Date? { pendingPush[recordName]?.clientModifiedAt }
    func _test_recordTombstone(_ recordName: String) { tombstones.record(recordName) }

    static func _test_desiredContentHashes(for state: OrbitState) -> [String: String] {
        desiredPushes(from: state).mapValues { contentHash(for: $0.payload) }
    }

    static func _test_desiredHashInputs(for state: OrbitState) -> [String: String] {
        desiredPushes(from: state).mapValues { hashInput(for: $0.payload) }
    }
    #endif
}

// MARK: - CKSyncEngineDelegate

extension CloudSyncEngine: @unchecked Sendable {}

extension CloudSyncEngine: CKSyncEngineDelegate {

    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        // an engine replaced by a recovery or a zone reset, or stopped by turning sync off, still delivers what it had in flight
        guard transport.isCurrent(syncEngine), isEnabled else { return }
        switch event {
        case .stateUpdate(let update):
            // saved mid-fetch, the change token would skip records that never reached the document if the app quit before the fetch ended
            if isFetching || holdsIncomingForRecovery {
                deferredStateSerialization = update.stateSerialization
            } else {
                persistStateSerialization(update.stateSerialization)
            }

        case .accountChange(let change):
            switch change.changeType {
            case .signIn:
                await refreshAccountStatus()
                reconcileAndPush()
            case .signOut:
                status = .unavailable(reason: .noAccount)
            case .switchAccounts:
                resetForAccountSwitch()
                await refreshAccountStatus()
                reconcileAndPush()
            @unknown default:
                await refreshAccountStatus()
            }

        case .fetchedRecordZoneChanges(let changes):
            let modifications = changes.modifications.map(\.record)
            let deletions = changes.deletions.map { (id: $0.recordID, type: $0.recordType) }
            if isFetching { armFetchStallWatchdog() }
            absorbIncoming(modifications: modifications, deletions: deletions)

        case .fetchedDatabaseChanges(let changes):
            for deletion in changes.deletions where deletion.zoneID == Self.zoneID {
                handleZoneDeleted(encryptedDataReset: deletion.reason == .encryptedDataReset)
            }

        case .willFetchChanges:
            beginFetch()

        case .didFetchChanges:
            finishFetch(completed: true)

        case .willFetchRecordZoneChanges, .didFetchRecordZoneChanges:
            if isFetching { armFetchStallWatchdog() }

        case .sentRecordZoneChanges(let sent):
            notePushSucceeded(savedRecords: sent.savedRecords, deletedRecordIDs: sent.deletedRecordIDs)
            for failure in sent.failedRecordSaves {
                handleFailedSave(failure)
            }
            for (recordID, error) in sent.failedRecordDeletes {
                handleFailedDelete(recordID: recordID, error: error)
            }

        case .sentDatabaseChanges(let sent):
            for failure in sent.failedZoneSaves {
                handleTopLevelError(failure.error)
            }
            for (_, error) in sent.failedZoneDeletes where error.code != .zoneNotFound {
                handleTopLevelError(error)
            }

        case .willSendChanges:
            status = .syncing

        case .didSendChanges:
            if status.isActivelyWorking, !isRecovering, unreadableRemoteRecordCount == 0 {
                settleAfterSend()
            }

        @unknown default:
            break
        }
    }

    // Device-local only: the record cache, the tombstone log and CKSyncEngine's
    // serialised state. Nothing is deleted from iCloud.
    public func clearLocalCaches() {
        latestSerialization = nil
        serializationCleared = true
        resetForAccountSwitch()
        needsInitialCacheWrite = true
        cachePersistTask?.cancel()
        cachePersistTask = nil
        cacheWriter.remove([
            recordCacheURL, recordFile.changesURL, tombstoneLogURL, stateSerializationURL, pendingDeletesURL, zoneResetMarkerURL, parkedRowsURL,
            pinnedRowLedgerURL, arrivedDefaultProfilesURL, lostParkedRowsMarkerURL,
        ])
    }

    func resetForAccountSwitch() {
        refusedSaves.removeAll()
        pendingIncoming = IncomingBuckets()
        deferredStateSerialization = nil
        cachePersistDeferred = false
        isFetching = false
        fetchStallTask?.cancel()
        fetchStallTask = nil
        unreadableRemoteRecordCount = 0
        recordCache.removeAll()
        tombstones = SyncTombstoneLog()
        pendingPush.removeAll()
        pendingLocalModifiedAt.removeAll()
        pendingDeletes.removeAll()
        sentSaves.removeAll()
        discardAllAssets()
        fetchBaseline = nil
        replacesLocalOnNextFetch = false
        cacheWriter.remove([zoneResetMarkerURL])
        mistypedRecordRepairs.removeAll()
        parkedRows.removeAll()
        parkedRowGenerations.removeAll()
        refetchesForLostParkedRows = false
        cacheWriter.remove([lostParkedRowsMarkerURL])
        arrivedDefaultProfiles.removeAll()
        pinnedRowLedger = PinnedRowLedger()
        persistCaches()
    }

    private static func recordName(of change: CKSyncEngine.PendingRecordZoneChange) -> String? {
        switch change {
        case .saveRecord(let id), .deleteRecord(let id): return id.recordName
        @unknown default: return nil
        }
    }

    struct SendPlan: Equatable {
        // deletes first, then saves, each in queue order
        var batch: [CKSyncEngine.PendingRecordZoneChange] = []
        // queued saves with no content in this launch for an edit iCloud does not have yet; they are built from the document
        var rebuilt: [String] = []
        // queued saves for records the document no longer has but iCloud does
        var convertedToDeletes: [CKRecord.ID] = []
        // queued saves for records iCloud already holds as they are, or that neither the document nor iCloud has
        var dropped: [CKSyncEngine.PendingRecordZoneChange] = []
    }

    // a save the engine kept from an earlier launch has no content in this one. left in place it is never sent, and
    // since batches take from the front, a backlog of them starved every change behind it.
    static func partitionForSend(
        _ changes: [CKSyncEngine.PendingRecordZoneChange],
        hasPayload: (String) -> Bool,
        isWanted: (String) -> Bool,
        isUploaded: (String) -> Bool,
        serverHolds: (String) -> Bool,
        rank: (String) -> Int = { _ in 0 }
    ) -> SendPlan {
        var plan = SendPlan()
        var deletes: [CKSyncEngine.PendingRecordZoneChange] = []
        var saves: [CKSyncEngine.PendingRecordZoneChange] = []
        for change in changes {
            switch change {
            case .saveRecord(let id):
                let name = id.recordName
                if hasPayload(name) {
                    saves.append(change)
                } else if isWanted(name) {
                    if isUploaded(name) {
                        plan.dropped.append(change)
                    } else {
                        plan.rebuilt.append(name)
                        saves.append(change)
                    }
                } else if serverHolds(name) {
                    plan.convertedToDeletes.append(id)
                    deletes.append(.deleteRecord(id))
                } else {
                    plan.dropped.append(change)
                }
            case .deleteRecord:
                deletes.append(change)
            @unknown default:
                saves.append(change)
            }
        }
        // a stable sort, so saves of one rank keep their queue order
        let rankedSaves = saves.enumerated()
            .map { (rank: Self.recordName(of: $0.element).map(rank) ?? Int.max, index: $0.offset, change: $0.element) }
            .sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }
            .map(\.change)
        plan.batch = deletes + rankedSaves
        return plan
    }

    public func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard isEnabled, transport.isCurrent(syncEngine) else { return nil }
        let scope = context.options.scope
        let inScope = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
        var desired: [String: PendingPush]?
        func wanted(_ name: String) -> PendingPush? {
            if desired == nil { desired = store.map { desiredPushes(for: $0.syncSnapshot) } ?? [:] }
            guard let push = desired?[name], !setAsideRecordTypes.contains(push.recordType) else { return nil }
            return push
        }
        let plan = Self.partitionForSend(
            inScope,
            hasPayload: { pendingPush[$0] != nil },
            isWanted: { wanted($0) != nil },
            isUploaded: { name in
                guard let push = wanted(name), let cached = recordCache[name] else { return false }
                return cached.recordType == push.recordType && cached.contentHash == hashMemo.hash(of: push.payload, name: name)
            },
            serverHolds: { recordCache[$0] != nil },
            rank: { name in
                guard let push = pendingPush[name] ?? wanted(name) else { return Int.max }
                return Self.saveRank(of: push, parent: { pendingPush[$0] ?? wanted($0) })
            }
        )
        for name in plan.rebuilt {
            if let push = wanted(name) {
                stagePendingPush(push, name: name, at: ledgerClock(for: name, contentHash: hashMemo.hash(of: push.payload, name: name)) ?? Date())
            }
        }
        if !plan.convertedToDeletes.isEmpty || !plan.dropped.isEmpty {
            syncEngine.state.remove(pendingRecordZoneChanges: plan.dropped + plan.convertedToDeletes.map { .saveRecord($0) })
            for id in plan.convertedToDeletes {
                let name = id.recordName
                tombstones.record(name)
                pendingDeletes[name] = recordCache.removeValue(forKey: name)?.recordType ?? ""
            }
            syncEngine.state.add(pendingRecordZoneChanges: plan.convertedToDeletes.map { .deleteRecord($0) })
            persistCaches()
            Self.logger.notice("queued saves with no content: \(plan.rebuilt.count, privacy: .public) rebuilt, \(plan.convertedToDeletes.count, privacy: .public) now deletes, \(plan.dropped.count, privacy: .public) dropped")
        }
        let changes = Array(plan.batch.prefix(Self.maximumChangesPerBatch))
        guard !changes.isEmpty else { return nil }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { [weak self] recordID in
            await self?.buildRecordForSave(recordID: recordID)
        }
    }
}

/// Encodes and writes files on one serial queue, in the order they were requested. A newer write to a file replaces an older one still waiting, unless a delete of that file sits between them, so a delete is never overtaken by an earlier write.
nonisolated final class SyncCacheWriter: @unchecked Sendable {

    private enum Operation {
        case perform(url: URL, work: @Sendable () -> Void)
        case remove([URL])
    }

    private let queue = DispatchQueue(label: "com.orbit.sync-cache-writer", qos: .default)
    private let lock = NSLock()
    private var pending: [Operation] = []
    private var drainScheduled = false
    private var failedWrites: Set<URL> = []

    func takeFailedWrites() -> Set<URL> {
        lock.withLock {
            defer { failedWrites.removeAll() }
            return failedWrites
        }
    }

    static func encode<Value: Encodable>(_ value: Value) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(value)
    }

    /// What `writeIfChanged` last wrote; only the queue touches it.
    private var lastWritten: [URL: SHA256.Digest] = [:]

    func write(to url: URL, encode: @escaping @Sendable () -> Data?) {
        perform(for: url) {
            guard let data = encode() else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    func writeIfChanged(to url: URL, encode: @escaping @Sendable () -> Data?) {
        perform(for: url) { [self] in
            guard let data = encode() else {
                lock.withLock { _ = failedWrites.insert(url) }
                return
            }
            let digest = SHA256.hash(data: data)
            guard lastWritten[url] != digest || !FileManager.default.fileExists(atPath: url.path) else { return }
            do {
                try data.write(to: url, options: .atomic)
                lastWritten[url] = digest
            } catch {
                lastWritten[url] = nil
                lock.withLock { _ = failedWrites.insert(url) }
            }
        }
    }

    /// `work` replaces work for the same file that is still waiting, in its place unless it has to follow everything else.
    func perform(for url: URL, last: Bool = false, _ work: @escaping @Sendable () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        if last {
            pending.removeAll { if case .perform(url, _) = $0 { true } else { false } }
            pending.append(.perform(url: url, work: work))
            scheduleDrainLocked()
            return
        }
        for index in pending.indices.reversed() {
            switch pending[index] {
            case .remove(let urls) where urls.contains(url):
                pending.append(.perform(url: url, work: work))
                scheduleDrainLocked()
                return
            case .perform(let queuedURL, _) where queuedURL == url:
                pending[index] = .perform(url: url, work: work)
                return
            default:
                continue
            }
        }
        pending.append(.perform(url: url, work: work))
        scheduleDrainLocked()
    }

    func remove(_ urls: [URL]) {
        lock.lock()
        defer { lock.unlock() }
        pending.append(.remove(urls))
        scheduleDrainLocked()
    }

    /// Returns once everything requested before the call has been written. Never call it from the writer's own queue.
    func flush() {
        queue.sync {}
    }

    private func scheduleDrainLocked() {
        guard !drainScheduled else { return }
        drainScheduled = true
        queue.async { [self] in drain() }
    }

    private func drain() {
        while let operation = nextOperation() {
            switch operation {
            case .perform(_, let work):
                work()
            case .remove(let urls):
                for url in urls {
                    lastWritten[url] = nil
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
    }

    private func nextOperation() -> Operation? {
        lock.lock()
        defer { lock.unlock() }
        guard !pending.isEmpty else {
            drainScheduled = false
            return nil
        }
        return pending.removeFirst()
    }
}
