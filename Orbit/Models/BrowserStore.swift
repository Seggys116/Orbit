import Foundation
import Observation

@MainActor
@Observable
public final class BrowserStore {

    // MARK: - Persisted document

    @ObservationIgnored private var document: OrbitState
    @ObservationIgnored private var lastActiveTabBySpace: [SpaceID: TabID] = [:]
    @ObservationIgnored var sortedSpaces: [Space]?
    private(set) var libraryRevision = 0

    public internal(set) var state: OrbitState {
        get {
            access(keyPath: \.state)
            return document
        }
        set {
            let libraryChanged = document.boosts != newValue.boosts || document.notes != newValue.notes
                || document.easels != newValue.easels
            mutateState(spacesChanged: document.spaces != newValue.spaces) { current in
                if !archivedTabsCache.isEmpty, current.tabs != newValue.tabs {
                    archiveChecks.formUnion(archivedTabsCache.keys)
                }
                current = newValue
            }
            if libraryChanged { libraryRevision &+= 1 }
        }
    }

    // only known, non-library edits use this path. direct replacements check every derived value.
    func mutateState(archiveChanged: Bool = false, spacesChanged: Bool = false, _ edit: (inout OrbitState) -> Void) {
        withMutation(keyPath: \.state) {
            edit(&document)
            if archiveChanged {
                archivedTabsCache.removeAll()
                archiveChecks.removeAll()
            }
            if spacesChanged { sortedSpaces = nil }
        }
        recordActiveTabTransitions()
        scheduleAutosave()
    }

    @ObservationIgnored var archiveChecks: Set<SpaceID?> = []
    @ObservationIgnored
    var archivedTabsCache: [SpaceID?: [Tab]] = [:]

    // opener -> the tab most recently opened in the background from it, so a run of middle-clicks lands in the order it was made; session-only
    @ObservationIgnored
    var lastBackgroundTabOpenedFrom: [TabID: TabID] = [:]

    // MARK: - Recently closed (session-only; not persisted)

    // Posted here rather than at the mutation sites so the clears in
    // BrowserStore+Spaces and AppEnvironment+DataReset can't be the ones that forget.
    var recentlyClosedRecords: [ClosedTabRecord] = [] {
        didSet {
            guard recentlyClosedRecords != oldValue else { return }
            NotificationCenter.default.post(name: .orbitRecentlyClosedDidChange, object: self)
        }
    }
    let recentlyClosedCapacity = 25

    public var recentlyClosed: [Tab] {
        recentlyClosedRecords.compactMap { state.tabs[$0.tabID] }
    }

    // MARK: - Active-tab history (session-only; not persisted)

    // Per-space history of previously active tabs, oldest first; fallbackActiveTab uses it to
    // return to the tab the user came from. Populated automatically from every transition.
    var activationHistoryBySpace: [SpaceID: [TabID]] = [:]
    let activationHistoryCapacity = 25

    private func recordActiveTabTransitions() {
        guard lastActiveTabBySpace != document.activeTabBySpace else { return }
        defer { lastActiveTabBySpace = document.activeTabBySpace }
        for (spaceID, previouslyActiveID) in lastActiveTabBySpace
        where document.activeTabBySpace[spaceID] != previouslyActiveID {
            var history = activationHistoryBySpace[spaceID] ?? []
            history.removeAll { $0 == previouslyActiveID }
            history.append(previouslyActiveID)
            if history.count > activationHistoryCapacity {
                history.removeFirst(history.count - activationHistoryCapacity)
            }
            activationHistoryBySpace[spaceID] = history
        }
    }

    // MARK: - Persistence

    let stateStore: StateStore

    @ObservationIgnored private var autosaveTask: Task<Void, Never>?
    @ObservationIgnored private var autosavePending = false

    // MARK: - Auto-archive

    private var autoArchiveTask: Task<Void, Never>?

    // MARK: - Init

    public init(stateStore: StateStore = .shared, autoArchiveInterval: TimeInterval? = 300) {
        self.stateStore = stateStore
        self.document = (try? stateStore.load()) ?? OrbitState()
        self.lastActiveTabBySpace = document.activeTabBySpace
        bootstrapIfNeeded()
        migrateRetiredDefaultSpaceIcon()
        migrateSpaceArchivePolicyToProfile()
        purgeIncognitoResidue()
        purgeTemporaryResidue()
        rehomeStrandedTemporarySpace()
        runArchiveSweep()
        repairSidebarMembership()
        if let autoArchiveInterval {
            startAutoArchiveTimer(interval: autoArchiveInterval)
        }
        wireDebouncedSaveFailureReporting()
    }

    private func wireDebouncedSaveFailureReporting() {
        let store = stateStore
        Task {
            await store.onDebouncedSaveFailure { _ in
                Task { @MainActor in
                    PersistenceToastPresenter.shared.announceSaveFailed()
                }
            }
        }
    }

    private func migrateRetiredDefaultSpaceIcon() {
        let retired = "sparkles"
        let replacement = "house"
        guard state.spaces.contains(where: { !$0.iconIsEmoji && $0.icon == retired }) else { return }
        var newState = state
        for index in newState.spaces.indices where
            !newState.spaces[index].iconIsEmoji && newState.spaces[index].icon == retired {
            newState.spaces[index].icon = replacement
        }
        state = newState
    }

    private func migrateSpaceArchivePolicyToProfile() {
        guard state.spaces.contains(where: { $0.legacyArchivePolicy != nil }) else { return }
        var newState = state

        for profileIndex in newState.profiles.indices {
            let profileID = newState.profiles[profileIndex].id
            let adopted = newState.spaces
                .filter { $0.profileID == profileID && $0.legacyArchivePolicy != nil }
                .sorted {
                    if $0.order != $1.order { return $0.order < $1.order }
                    if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                    return $0.id.uuidString < $1.id.uuidString
                }
                .first?
                .legacyArchivePolicy
                .flatMap(ArchivePolicy.init(rawValue:))
            guard let adopted else { continue }
            newState.profiles[profileIndex].archivePolicy = adopted
        }

        for spaceIndex in newState.spaces.indices {
            newState.spaces[spaceIndex].legacyArchivePolicy = nil
        }
        state = newState
    }

    func repairSidebarMembership() {
        guard let repaired = state.repairingSidebarMembership() else { return }
        state = repaired
    }

    private func purgeIncognitoResidue() {
        let purged = state.strippingEphemeralEntities()
        guard purged.profiles.count != state.profiles.count
            || purged.spaces.count != state.spaces.count
            || purged.tabs.count != state.tabs.count
            || purged.activeSpaceID != state.activeSpaceID
            || purged.spaces.map(\.profileID) != state.spaces.map(\.profileID)
        else { return }
        state = purged
    }

    /// a crash can leave a state file written while temporary tabs were open, so they are dropped at launch too
    /// (only the expired ones when the app keeps temporary tabs for a while)
    private func purgeTemporaryResidue() {
        let cutoff = stateStore.temporaryTabRetention.map { Date().addingTimeInterval(-$0) }
        let purged = state.strippingTemporaryTabs(keepingAccessedSince: cutoff)
        guard purged.tabs.count != state.tabs.count else { return }
        state = purged
    }

    /// the profile the temporary space was on at launch, when that profile no longer existed and it was moved to another
    public private(set) var strandedTemporaryProfileID: ProfileID?

    private func rehomeStrandedTemporarySpace() {
        var repaired = state
        repaired.rehomeTemporarySpaces()
        guard let before = state.temporarySpaceProfileID, repaired.temporarySpaceProfileID != before else { return }
        strandedTemporaryProfileID = before
        state = repaired
    }

    // MARK: - Autosave

    private func scheduleAutosave() {
        autosavePending = true
        guard autosaveTask == nil else { return }
        autosaveTask = Task {
            while autosavePending {
                autosavePending = false
                let sequence = stateStore.reserveSave()
                await stateStore.scheduleSave(document, sequence: sequence)
            }
            autosaveTask = nil
        }
    }

    public func saveNow() throws {
        autosavePending = false
        try stateStore.saveNow(state)
    }

    // MARK: - First-run bootstrap

    func bootstrapIfNeeded() {
        guard state.profiles.isEmpty else { return }

        var newState = state
        let profile = Profile(name: "default")
        newState.profiles = [profile]

        var space = Space(
            name: "Home",
            icon: "house",
            iconIsEmoji: false,
            theme: SpaceTheme(
                style: .mesh,
                colors: SpaceTheme.defaultPalette,
                angle: 18,
                grain: 0.35
            ),
            profileID: profile.id,
            order: 0,
            favorites: BrowserStore.defaultFavorites()
        )

        let firstTab = Tab(
            spaceID: space.id,
            section: .today,
            url: BrowserStore.firstRunTabURL,
            title: "Orbit"
        )
        space.today = [firstTab.id]
        newState.tabs[firstTab.id] = firstTab

        newState.spaces = [space]
        newState.activeSpaceID = space.id
        state = newState
    }

    static let firstRunTabURL = URL(string: "https://orbit-browser.app")!

    static func defaultFavorites() -> [Favorite] {
        [
            Favorite(url: URL(string: "https://www.google.com")!, title: "Google"),
            Favorite(url: URL(string: "https://www.apple.com")!, title: "Apple"),
            Favorite(url: URL(string: "https://en.wikipedia.org")!, title: "Wikipedia"),
            Favorite(url: URL(string: "https://news.ycombinator.com")!, title: "Hacker News"),
        ]
    }

    // MARK: - Media currently playing (session-only; not persisted)

    public internal(set) var tabsPlayingMedia: Set<TabID> = []

    func setMediaState(_ mediaState: MediaState, forTab tabID: TabID) {
        if mediaState.isMediaActive {
            tabsPlayingMedia.insert(tabID)
        } else {
            tabsPlayingMedia.remove(tabID)
        }
    }

    func clearMediaState(forTab tabID: TabID) {
        tabsPlayingMedia.remove(tabID)
    }

    // MARK: - Auto-archive sweep

    public var onTabsAutoArchived: (([TabID]) -> Void)?

    public func runArchiveSweep(now: Date = Date()) {
        var archivedIDs: [TabID] = []
        let profiles = Dictionary(state.profiles.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for space in state.spaces where !space.isTemporary {
            guard let interval = profiles[space.profileID]?.archivePolicy.interval else { continue }
            let active = state.activeTabBySpace[space.id]
            for id in space.today where id != active && !tabsPlayingMedia.contains(id) {
                guard let tab = state.tabs[id], tab.splitGroupID == nil,
                      now.timeIntervalSince(tab.lastAccessedAt) > interval else { continue }
                archivedIDs.append(id)
            }
        }
        guard !archivedIDs.isEmpty else { return }
        let removed = Set(archivedIDs)
        mutateState(archiveChanged: true, spacesChanged: true) { state in
            for index in state.spaces.indices where !state.spaces[index].isTemporary {
                state.spaces[index].today.removeAll { removed.contains($0) }
            }
            for id in archivedIDs {
                state.tabs[id]?.section = .archived
                state.tabs[id]?.archivedAt = now
                state.tabs[id]?.isUnloaded = true
            }
        }
        onTabsAutoArchived?(archivedIDs)
    }

    private func startAutoArchiveTimer(interval: TimeInterval) {
        autoArchiveTask?.cancel()
        autoArchiveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval), tolerance: .seconds(interval * 0.1))
                guard !Task.isCancelled else { break }
                self?.runArchiveSweep()
            }
        }
    }

    public func stopAutoArchiveTimer() {
        autoArchiveTask?.cancel()
        autoArchiveTask = nil
    }
}

