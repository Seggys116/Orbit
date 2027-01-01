import Foundation
import Network
import Observation
import WebKit

nonisolated enum TabWarmup {

    static let settleDelay: Duration = .seconds(3)
    static let loadTimeout: Duration = .seconds(15)
    static let loadStartGrace: Duration = .seconds(1)
    static let recentTabCount = 4
    static let totalLimit = 6

    static func isAllowed(isLowPowerModeEnabled: Bool, thermalState: ProcessInfo.ThermalState) -> Bool {
        !isLowPowerModeEnabled && thermalState != .serious && thermalState != .critical
    }

    static func isPathSuitable(isSatisfied: Bool, isConstrained: Bool, isExpensive: Bool) -> Bool {
        isSatisfied && !isConstrained && !isExpensive
    }

    static func readCurrentPathIsSuitable() async -> Bool {
        let monitor = NWPathMonitor()
        let (readings, continuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        monitor.pathUpdateHandler = { path in
            continuation.yield(isPathSuitable(
                isSatisfied: path.status == .satisfied,
                isConstrained: path.isConstrained,
                isExpensive: path.isExpensive
            ))
            continuation.finish()
        }
        monitor.start(queue: .global(qos: .utility))
        defer { monitor.cancel() }
        for await reading in readings { return reading }
        return false
    }
}

extension AppEnvironment {

    // MARK: - One tab

    /// Builds the page of a tab the user is about to open. The selection and the tab's last use stay as they are.
    @discardableResult
    func warmTab(_ id: TabID) -> Bool {
        guard !isUnderCriticalMemoryPressure,
              !rendererPolicyEnvironments.contains(where: { $0.webContents[id] != nil }),
              !rendererOnScreenTabIDs.contains(id),
              let tab = store.tab(id), tab.section != .archived else { return false }
        // Selecting a favorite whose tab has no page opens the favorite's own address.
        let favorite = store.favorites(for: tab.spaceID).first { $0.liveTabID == id }
        guard !OrbitScheme.parse(favorite?.url ?? tab.url).isNative else { return false }
        let saved = releasedSessionStates[id]
        materializeWebContents(for: id, url: favorite?.url ?? tab.url, isWake: true, restoresSession: favorite == nil)
        guard let contents = webContents[id] else { return false }
        warmedSessionStates[id] = saved
        // The flag syncs, and a page nobody has opened is no news to the other devices.
        store.setRendererLive(id, !tab.isUnloaded)

        contents.setVisible(false)
        (contents as? WebKitWebContents)?.webView.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        rootEnvironment.warmedRendererIDs.insert(contents.id)
        if tab.spaceID != activeSpace?.id, let activeTabID { pointGitHubLiveFolders(at: activeTabID) }
        return true
    }

    /// Called when a pane first shows a renderer; only one built by warmTab(_:) has anything to undo.
    func warmedRendererWasShown(_ contentsID: UUID) {
        guard rootEnvironment.warmedRendererIDs.remove(contentsID) != nil,
              let (tabID, contents) = webContents.first(where: { $0.value.id == contentsID }) else { return }
        warmedSessionStates.removeValue(forKey: tabID)
        store.setRendererLive(tabID, true)
        webContents(contents, didChangeMediaState: contents.mediaState)
        (contents as? WebKitWebContents)?.webView.setAllMediaPlaybackSuspended(false, completionHandler: nil)
        pointGitHubLiveFolders(at: tabID)
    }

    func isWarmed(_ contents: any WebContents) -> Bool {
        rootEnvironment.warmedRendererIDs.contains(contents.id)
    }

    /// Lets go of a page nobody has seen that failed or needs an answer, so opening its tab loads it afresh. False for any other page.
    func abandonWarmup(of contents: any WebContents) -> Bool {
        guard isWarmed(contents), let tabID = tabID(for: contents) else { return false }
        rootEnvironment.warmedRendererIDs.remove(contents.id)
        let saved = warmedSessionStates.removeValue(forKey: tabID)
        releaseWebContents(for: tabID, keepingSessionState: false)
        if let saved { keepSessionState(saved, for: tabID) }
        quietLoadTabIDs.remove(tabID)
        removeNavigationState(for: tabID)
        Task { @MainActor in withExtendedLifetime(contents) {} }
        return true
    }

    // Building any page points the live folders at its account; they belong to the Space on screen.
    private func pointGitHubLiveFolders(at tabID: TabID) {
        guard let contents = webContents[tabID] as? WebKitWebContents, contents.session.isPersistent,
              store.siteProfileForSession(of: tabID) == nil,
              let space = store.space(for: tabID), !space.isEphemeral else { return }
        let session = contents.session
        // Queued behind the activation materializeWebContents queues for the page it has just built.
        Task { @MainActor [weak self] in
            GitHubLiveFolderStore.shared.activate(space: space, session: session)
            GitHubLiveFolderStore.shared.onAutoActivate = {
                self?.autoActivateGitHubLiveFolder(in: space.id)
            }
        }
    }

    // MARK: - After launch

    func startTabWarmup() {
        guard OrbitRuntimeScope.current != .test, tabWarmupTask == nil else { return }
        tabWarmupTask = Task { [weak self] in
            await self?.runLaunchWarmup()
            guard !Task.isCancelled else { return }
            self?.tabWarmupTask = nil
        }
    }

    func stopTabWarmup() {
        tabWarmupTask?.cancel()
        tabWarmupTask = nil
    }

    func launchWarmupCandidates() -> [TabID] {
        let live = rendererPolicyEnvironments.reduce(into: Set<TabID>()) { $0.formUnion($1.webContents.keys) }
        let onScreen = rendererOnScreenTabIDs
        func canWarm(_ tab: Tab) -> Bool {
            guard tab.section != .archived, !live.contains(tab.id), !onScreen.contains(tab.id) else { return false }
            return tab.url.scheme == "https" || tab.url.scheme == "http"
        }

        let currentSpaceID = activeSpace?.id
        var ordered = spaces
            .filter { $0.id != currentSpaceID }
            .compactMap { activeTab(in: $0.id) }
            .filter(canWarm)
            .map(\.id)
        let recent = state.tabs.values
            .filter { canWarm($0) && !ordered.contains($0.id) }
            .sorted { $0.lastAccessedAt > $1.lastAccessedAt }
            .prefix(TabWarmup.recentTabCount)
        ordered.append(contentsOf: recent.map(\.id))
        return Array(ordered.prefix(TabWarmup.totalLimit))
    }

    private func runLaunchWarmup() async {
        repeat {
            guard await waitUntil(timeout: nil, { self.activePageHasLoaded }) else { return }
            try? await Task.sleep(for: TabWarmup.settleDelay, tolerance: TabWarmup.settleDelay / 10)
            guard !Task.isCancelled else { return }
        } while !activePageHasLoaded

        guard isWarmupAllowedNow, await TabWarmup.readCurrentPathIsSuitable() else { return }
        await warmTabsInTurn(launchWarmupCandidates())
    }

    func warmTabsInTurn(
        _ ids: [TabID],
        startGrace: Duration = TabWarmup.loadStartGrace,
        loadTimeout: Duration = TabWarmup.loadTimeout
    ) async {
        for id in ids.prefix(TabWarmup.totalLimit) {
            guard !Task.isCancelled, isWarmupAllowedNow else { return }
            guard warmTab(id) else { continue }
            let started = await waitUntil(timeout: startGrace) { self.navigationBox(for: id)?.isLoading != false }
            guard started else { continue }
            await waitUntil(timeout: loadTimeout) { self.navigationBox(for: id)?.isLoading != true }
        }
    }

    private var isWarmupAllowedNow: Bool {
        let info = ProcessInfo.processInfo
        return !isUnderCriticalMemoryPressure
            && TabWarmup.isAllowed(isLowPowerModeEnabled: info.isLowPowerModeEnabled, thermalState: info.thermalState)
    }

    private var activePageHasLoaded: Bool {
        guard let activeTabID else { return true }
        if let tab = store.tab(activeTabID), OrbitScheme.parse(tab.url).isNative { return true }
        guard webContents[activeTabID] != nil else { return false }
        return navigationBox(for: activeTabID)?.isLoading != true
    }

    /// Waits on Observation rather than a poll. False when the time ran out or the task was cancelled first.
    @discardableResult
    private func waitUntil(timeout: Duration?, _ condition: () -> Bool) async -> Bool {
        let deadline = timeout.map { ContinuousClock.now + $0 }
        while !condition() {
            guard !Task.isCancelled else { return false }
            if let deadline, deadline <= .now { return false }
            let (changes, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            withObservationTracking {
                _ = condition()
            } onChange: {
                continuation.yield()
                continuation.finish()
            }
            let timer = deadline.map { end in
                Task {
                    try? await Task.sleep(until: end, clock: .continuous)
                    continuation.finish()
                }
            }
            for await _ in changes { break }
            timer?.cancel()
        }
        return true
    }
}
