import Observation
import OSLog
import SwiftUI
import UIKit
import WebKit

// what every window shares: the store, sync, history, the live pages and the launch options. each window is a
// MobileBrowser over these with a selection of its own or the shared one.
@MainActor
@Observable
final class OrbitServices {
    private nonisolated static let logger = Logger(subsystem: "com.orbit.browser", category: "OrbitServices")

    let store: BrowserStore
    let sync: CloudSyncEngine?
    private(set) var history: HistoryStore?
    private let openingHistory: Task<HistoryStore?, Never>
    let pages: WebTabRegistry
    let launch: MobileLaunchOptions
    let toasts = MobileToastCenter.shared
    let webViews = WindowWebViewOwnership()
    let boostStore: BoostStore
    let contentBlocking: MobileContentBlocking
    let noteStore: NoteStore
    let easelStore: EaselStore

    // the window last brought forward; page dialogs show there and the page registry reports through it.
    private(set) var frontWindowID: UUID?

    @ObservationIgnored private var windows: [UUID: WeakWindow] = [:]
    @ObservationIgnored private var hasAppliedDemoScene = false
    @ObservationIgnored private var dialogHostByDialog: (dialog: UUID, window: UUID)?
    @ObservationIgnored var pendingTypedVisit: (url: URL, spaceID: SpaceID, profileID: ProfileID)?
    @ObservationIgnored var pendingSnapshots: [TabID: Task<Void, Never>] = [:]
    private let libraryBridge: LibraryStateBridge

    init(launch: MobileLaunchOptions) {
        self.launch = launch
        let snapshotFolder: URL
        let tabHistory: TabHistoryStore
        if launch.isDemo {
            let root = OrbitDataRoot.scratch(label: "MobileDemo")
            // the fixture's tabs keep their ids between launches, so demo previews live in a folder of their own
            // that outlasts the throwaway state, which is how a relaunch is checked in the simulator.
            snapshotFolder = URL.cachesDirectory.appendingPathComponent("TabSnapshots-Demo")
            tabHistory = TabHistoryStore(directory: URL.cachesDirectory.appendingPathComponent("TabHistory-Demo"))
            let stateStore = StateStore(rootDirectory: root.state)
            stateStore.temporaryTabRetention = TemporaryTabRetention.current.interval
            do {
                _ = try stateStore.saveNow(launch.demoState())
            } catch {
                Self.logger.error("demo fixture write failed: \(error.localizedDescription, privacy: .public)")
            }
            store = BrowserStore(stateStore: stateStore, autoArchiveInterval: nil)
            let url = root.url.appendingPathComponent("History/History.sqlite")
            let profileID = store.state.spaces.first?.profileID
            let count = launch.historyCount
            // built here, where the initializer is isolated, so seeding does not hop back for every visit.
            var visits: [HistoryVisit] = []
            if count > 0, let profileID {
                let now = Date()
                visits.reserveCapacity(count)
                for index in 0..<count {
                    guard let url = URL(string: "https://zebra\(index).example.com/") else { continue }
                    visits.append(HistoryVisit(
                        url: url, title: "Zebra \(index)", profileID: profileID,
                        visitedAt: now.addingTimeInterval(Double(-index) * 60)
                    ))
                }
            }
            openingHistory = Task.detached(priority: .userInitiated) { [visits] in
                guard let opened = try? HistoryStore(databaseURL: url) else { return nil }
                if !visits.isEmpty {
                    do {
                        _ = try await opened.record(visits: visits)
                    } catch {
                        Self.logger.error("demo history seed failed: \(error.localizedDescription, privacy: .public)")
                    }
                }
                return opened
            }
            ScreenGeometryProbeView.demoCutouts = launch.cutouts
            sync = nil
            // filter lists are not user data, but the demo keeps its settings and downloads to itself like the rest.
            contentBlocking = MobileContentBlocking(directory: root.contentBlocking)
            pages = WebTabRegistry(persistentWebsiteData: false, contentBlocking: contentBlocking, history: tabHistory)
            boostStore = BoostStore(fileURL: root.boostsFile)
            noteStore = NoteStore(directory: root.notes)
            easelStore = EaselStore(directory: root.easels)
        } else {
            snapshotFolder = URL.cachesDirectory.appendingPathComponent("TabSnapshots")
            tabHistory = TabHistoryStore(directory: URL.applicationSupportDirectory.appendingPathComponent("TabHistory"))
            StateStore.shared.temporaryTabRetention = TemporaryTabRetention.current.interval
            store = BrowserStore()
            openingHistory = Task.detached(priority: .userInitiated) { try? HistoryStore() }
            sync = CloudSyncEngine(store: nil)
            contentBlocking = MobileContentBlocking()
            pages = WebTabRegistry(persistentWebsiteData: true, contentBlocking: contentBlocking, history: tabHistory)
            boostStore = BoostStore()
            noteStore = NoteStore()
            easelStore = EaselStore()
        }
        libraryBridge = LibraryStateBridge(
            store: store, boosts: boostStore, notes: noteStore, easels: easelStore, deletionSource: sync
        )
        MobileBoostRuntime.shared.configure(store: boostStore)
        contentBlocking.start()
        TabSnapshots.shared.configure(directory: snapshotFolder, liveTabs: Set(store.state.tabs.keys))
        tabHistory.prune(keeping: Set(store.state.tabs.keys))
        if let old = store.strandedTemporaryProfileID, let new = store.state.temporarySpaceProfileID {
            pages.moveCookies(from: old, to: new)
        }
        if let sync {
            sync.onTemporarySpaceMoved = { [pages] in pages.moveCookies(from: $0, to: $1) }
            sync.easelImages = easelStore
            sync.attach(store: store)
        }
        Task { @MainActor [weak self] in
            await Task.yield()
            self?.startLibraryAndSync()
        }
        Task { @MainActor [weak self, openingHistory] in
            let opened = await openingHistory.value
            self?.history = opened
        }
        if launch.posesCameraControl { CameraControlSettings.shared.poseForDemo() }
        if launch.isDemo {
            if let pageFit = launch.pageFit { PageFitSettings.shared.isEnabled = pageFit }
            if let intelligence = launch.pageFitIntelligence { PageFitSettings.shared.usesAppleIntelligence = intelligence }
        } else {
            // on this device orbit opens into the temporary space unless the person turned that off.
            OrbitDefaults.standard.register(defaults: [TemporarySpaceSettings.opensAtLaunchKey: true])
            applyTemporarySpacePreference(atLaunch: true)
            applyTemporaryTabRetention()
        }
    }

    func cancelSnapshot(for id: TabID) {
        pendingSnapshots.removeValue(forKey: id)?.cancel()
    }

    func resolveHistory() async -> HistoryStore? {
        if let history { return history }
        return await openingHistory.value
    }

    private func startLibraryAndSync() {
        libraryBridge.start()
        if OrbitRuntimeScope.current.isProduction { sync?.start() }
    }

    // MARK: windows

    var liveWindows: [MobileBrowser] { windows.values.compactMap(\.browser) }

    func window(_ id: UUID) -> MobileBrowser? { windows[id]?.browser }

    var frontWindow: MobileBrowser? { frontWindowID.flatMap { window($0) } ?? liveWindows.first }

    var sharedWindow: MobileBrowser? { liveWindows.first { $0.followsSharedSelection } }

    func register(_ browser: MobileBrowser) {
        windows = windows.filter { $0.value.browser != nil }
        windows[browser.id] = WeakWindow(browser: browser)
        if let scale = browser.windowScene?.screen.scale { TabSnapshots.shared.updateDisplayScale(scale) }
        if pages.browser == nil { pages.browser = browser }
        if frontWindowID == nil { frontWindowID = browser.id }
        if launch.isDemo, !hasAppliedDemoScene, browser.followsSharedSelection {
            hasAppliedDemoScene = true
            launch.applyDemoScene(to: browser)
        }
        browser.ensureActivePage()
    }

    func unregister(_ browser: MobileBrowser) {
        windows.removeValue(forKey: browser.id)
        webViews.release(window: browser.id)
        let next = liveWindows.first
        if frontWindowID == browser.id { frontWindowID = next?.id }
        if pages.browser === browser { pages.browser = frontWindow }
    }

    func bringForward(_ browser: MobileBrowser) {
        if frontWindowID != browser.id { frontWindowID = browser.id }
        if pages.browser !== browser { pages.browser = browser }
    }

    // the window showing a tab, preferring the one in front, for pages that open links in new tabs.
    func window(showing tabID: TabID) -> MobileBrowser? {
        if let front = frontWindow, front.isDisplaying(tabID) { return front }
        return liveWindows.first { $0.isDisplaying(tabID) }
    }

    // the window a page dialog shows in: the one in front when it first asked, for as long as that window is open.
    func dialogHost(for dialogID: UUID) -> UUID? {
        if let host = dialogHostByDialog, host.dialog == dialogID, window(host.window) != nil { return host.window }
        guard let front = frontWindow else { return nil }
        dialogHostByDialog = (dialogID, front.id)
        return front.id
    }

    // a window that kept the shared selection has gone for good, so the one in front takes it over.
    func adoptSharedSelectionIfNeeded() {
        guard sharedWindow == nil, let candidate = frontWindow else { return }
        candidate.adoptSharedSelection()
    }

    func deleteSpace(_ spaceID: SpaceID) {
        guard let space = store.space(spaceID), SpaceDeletionRule.canDelete(space, among: store.spaces) else { return }
        let fallback = store.spaces.first { $0.id != spaceID }
        leaveSpace(spaceID, for: fallback)
        store.deleteSpace(spaceID)
    }

    private func leaveSpace(_ spaceID: SpaceID, for fallback: Space?) {
        for window in liveWindows { window.leaveSpace(spaceID, for: fallback?.id) }
        if store.state.activeSpaceID == spaceID, let fallback { store.switchToSpace(fallback.id) }
        for tab in store.state.tabs.values where tab.spaceID == spaceID {
            pages.discard(tab.id, keepsHistory: false)
            TabSnapshots.shared.forget(tab.id)
            webViews.forget(tab.id)
        }
    }

    // MARK: temporary space

    var temporarySpace: Space? { store.temporarySpace }

    // mirrors the mac: shown means the space exists, opening into it selects it at launch, and switching it off takes
    // its tabs with it and moves every window that shows it to another space.
    func applyTemporarySpacePreference(atLaunch: Bool = false) {
        if TemporarySpaceSettings.isEnabled {
            let id = store.ensureTemporarySpace()
            if atLaunch, TemporarySpaceSettings.opensAtLaunch {
                store.switchToSpace(id)
                for window in liveWindows where window.followsSharedSelection { window.overviewSpaceID = id }
            }
            return
        }
        guard let temporary = store.temporarySpace else { return }
        let fallback = store.spaces.first { !$0.isTemporary }
        leaveSpace(temporary.id, for: fallback)
        store.removeTemporarySpace()
    }

    // MARK: temporary tab retention

    @ObservationIgnored private var retentionSweep: Task<Void, Never>?

    // saves keep the space's tabs for the chosen window, and the sweep closes the ones that went unused for longer.
    func applyTemporaryTabRetention() {
        let interval = TemporaryTabRetention.current.interval
        store.stateStore.temporaryTabRetention = interval
        retentionSweep?.cancel()
        retentionSweep = nil
        guard let interval else { return }
        expireTemporaryTabs()
        retentionSweep = Task { [weak self] in
            // an hour's window is checked every few minutes; a week's no more than every hour.
            let every = Duration.seconds(min(max(interval / 12, 60), 3600))
            while !Task.isCancelled {
                try? await Task.sleep(for: every)
                self?.expireTemporaryTabs()
            }
        }
    }

    func expireTemporaryTabs() {
        guard let interval = TemporaryTabRetention.current.interval else { return }
        let before = Set(store.state.tabs.keys)
        let kept = store.state.strippingTemporaryTabs(keepingAccessedSince: Date().addingTimeInterval(-interval))
        let gone = before.subtracting(kept.tabs.keys)
        guard !gone.isEmpty else { return }
        for tabID in gone {
            pages.discard(tabID)
            TabSnapshots.shared.forget(tabID)
            webViews.forget(tabID)
        }
        store.state = kept
    }

    // MARK: lifecycle

    // ios may end a backgrounded app without warning, so the debounced save and sync caches are written now.
    func flushForBackground() {
        PageParking.shared.releaseAll()
        startLibraryAndSync()
        pages.saveAllHistory()
        do {
            try store.saveNow()
        } catch {
            Self.logger.error("background save failed: \(error.localizedDescription, privacy: .public)")
        }
        do {
            try boostStore.saveNow()
            try noteStore.saveNow()
            try easelStore.saveNow()
        } catch {
            Self.logger.error("background library save failed: \(error.localizedDescription, privacy: .public)")
        }
        sync?.flushPendingCacheWrites()
    }

    func handleMemoryWarning() {
        TabSnapshots.shared.releaseMemory(keeping: Set(liveWindows.compactMap { $0.activeTab?.id }))
        pages.handleMemoryWarning()
    }
}

private struct WeakWindow {
    weak var browser: MobileBrowser?
}
