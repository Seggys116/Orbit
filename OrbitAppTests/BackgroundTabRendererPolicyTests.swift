import XCTest
@testable import Orbit

@MainActor
final class BackgroundTabRendererPolicyTests: XCTestCase {

    // MARK: - Harness

    private final class RendererRecorder {
        var requests: [(tabID: TabID, url: URL)] = []
        var contentsByTab: [TabID: MockWebContents] = [:]

        var lastRequestedURL: URL? { requests.last?.url }
    }

    private func makeEnvironment() -> (AppEnvironment, RendererRecorder) {
        let env = AppEnvironment.demo
        let recorder = RendererRecorder()
        env._test_webContentsFactory = { tabID, url in
            let contents = MockWebContents()
            contents.navigationState = NavigationState(url: url)
            recorder.requests.append((tabID, url))
            recorder.contentsByTab[tabID] = contents
            return contents
        }
        return (env, recorder)
    }

    @discardableResult
    private func makeLiveTab(
        _ env: AppEnvironment,
        in spaceID: SpaceID,
        url: String,
        idleSeconds: TimeInterval
    ) -> TabID {
        let tabID = env.store.openTab(url: URL(string: url)!, in: spaceID, activate: false)
        env.materializeWebContents(for: tabID, url: URL(string: url)!)
        env.store.state.tabs[tabID]?.lastAccessedAt = Date().addingTimeInterval(-idleSeconds)
        return tabID
    }

    private func firstSpaceID(_ env: AppEnvironment) -> SpaceID {
        env.store.state.spaces[0].id
    }

    // MARK: - The core claim

    func testAnIdleBackgroundTabActuallyReleasesItsWebContents() throws {
        let (env, recorder) = makeEnvironment()
        let spaceID = firstSpaceID(env)
        let coldTabID = makeLiveTab(env, in: spaceID, url: "https://example.com/cold", idleSeconds: 3600)
        let contents = try XCTUnwrap(recorder.contentsByTab[coldTabID])

        XCTAssertNotNil(env.webContents[coldTabID], "precondition: the tab has a renderer")
        XCTAssertEqual(env.store.tab(coldTabID)?.isUnloaded, false, "precondition: and is not flagged unloaded")

        let released = env.releaseBackgroundRenderers(.memoryPressureWarning(idleThreshold: 60))

        XCTAssertEqual(released, [coldTabID])
        XCTAssertTrue(contents.isClosed, "the renderer must be closed, not just dropped from the map")
        XCTAssertNil(env.webContents[coldTabID])
        XCTAssertEqual(env.store.tab(coldTabID)?.isUnloaded, true, "Tab.isUnloaded must finally mean what it says")
        XCTAssertNil(env.navigationStates[coldTabID], "state describing a dead renderer must not outlive it")
    }

    func testSelectingAnUnloadedTabRestoresItOnItsLastCommittedPage() throws {
        let (env, recorder) = makeEnvironment()
        let spaceID = firstSpaceID(env)
        let tabID = makeLiveTab(env, in: spaceID, url: "https://example.com/opened-here", idleSeconds: 3600)
        let original = try XCTUnwrap(recorder.contentsByTab[tabID])

        let landedOn = URL(string: "https://example.com/read-this-one")!
        original.navigationState = NavigationState(url: landedOn, title: "Read This One")
        env.webContentsDidChangeNavigationState(original)
        XCTAssertEqual(env.store.tab(tabID)?.url, landedOn, "precondition: the navigation reached the document")

        env.releaseBackgroundRenderers(.memoryPressureCritical)
        XCTAssertTrue(original.isClosed, "precondition: it really was unloaded")
        XCTAssertEqual(env.store.tab(tabID)?.isUnloaded, true)

        env.activateTab(tabID)

        let restored = try XCTUnwrap(env.webContents[tabID], "selecting an unloaded tab must give it a renderer again")
        XCTAssertFalse(restored === original, "and a genuinely new one — the old one was closed")
        XCTAssertEqual(
            recorder.lastRequestedURL, landedOn,
            "the tab must come back on its last committed page, not on the URL it was opened with"
        )
        XCTAssertEqual(env.store.tab(tabID)?.isUnloaded, false, "and must no longer be flagged unloaded")
        XCTAssertEqual(env.store.tab(tabID)?.title, "Read This One", "its title survived the unload")
    }

    // MARK: - The invariants the archive sweep already honours

    func testOnlyTheVisibleSpacesActiveTabIsSpared() {
        let (env, _) = makeEnvironment()
        let profileID = env.store.state.profiles[0].id
        let firstSpace = firstSpaceID(env)
        let secondSpace = env.store.createSpace(name: "Second", profileID: profileID)

        let firstActive = makeLiveTab(env, in: firstSpace, url: "https://example.com/a", idleSeconds: 9999)
        let secondActive = makeLiveTab(env, in: secondSpace, url: "https://example.com/b", idleSeconds: 9999)
        env.store.state.activeTabBySpace[firstSpace] = firstActive
        env.store.state.activeTabBySpace[secondSpace] = secondActive
        env.store.state.activeSpaceID = firstSpace
        // Assigning the active pointers above does not stamp `lastAccessedAt`.
        env.store.state.tabs[firstActive]?.lastAccessedAt = Date().addingTimeInterval(-9999)
        env.store.state.tabs[secondActive]?.lastAccessedAt = Date().addingTimeInterval(-9999)

        let released = env.releaseBackgroundRenderers(.memoryPressureCritical)

        XCTAssertFalse(released.contains(firstActive), "the tab on screen keeps its renderer under critical pressure")
        XCTAssertNotNil(env.webContents[firstActive])
        XCTAssertTrue(
            released.contains(secondActive),
            "a Space that is not on screen holds its active tab only by recency, like any other background tab"
        )
        XCTAssertNil(env.webContents[secondActive])
    }

    func testASplitOnScreenIsSparedAndOneOffScreenIsNot() throws {
        let (env, _) = makeEnvironment()
        let spaceID = firstSpaceID(env)
        let left = makeLiveTab(env, in: spaceID, url: "https://example.com/left", idleSeconds: 9999)
        let right = makeLiveTab(env, in: spaceID, url: "https://example.com/right", idleSeconds: 9999)
        _ = try XCTUnwrap(env.createSplit(existingTabID: left, newTabID: right, edge: .right))
        env.store.state.activeSpaceID = spaceID
        env.store.state.activeTabBySpace[spaceID] = left
        let offScreen = makeLiveTab(env, in: spaceID, url: "https://example.com/elsewhere", idleSeconds: 9999)
        env.store.state.tabs[offScreen]?.splitGroupID = UUID()
        for id in [left, right] { env.store.state.tabs[id]?.lastAccessedAt = Date().addingTimeInterval(-9999) }

        let released = env.releaseBackgroundRenderers(.memoryPressureCritical)

        XCTAssertFalse(released.contains(left))
        XCTAssertFalse(released.contains(right), "every pane of the split on screen keeps its renderer")
        XCTAssertNotNil(env.webContents[right])
        XCTAssertTrue(released.contains(offScreen), "a split nobody is looking at is released like any background tab")
    }

    func testATabPlayingMediaIsNeverReleased() {
        let (env, _) = makeEnvironment()
        let spaceID = firstSpaceID(env)
        let playingTabID = makeLiveTab(env, in: spaceID, url: "https://example.com/radio", idleSeconds: 9999)
        let silentTabID = makeLiveTab(env, in: spaceID, url: "https://example.com/quiet", idleSeconds: 9999)
        env.mediaStates[playingTabID] = MediaState(isAudible: true, isPlaying: true)

        let released = env.releaseBackgroundRenderers(.memoryPressureCritical)

        XCTAssertFalse(released.contains(playingTabID), "a tab playing media keeps its renderer")
        XCTAssertNotNil(env.webContents[playingTabID])
        XCTAssertTrue(released.contains(silentTabID), "while an equally idle silent tab does not")
    }

    func testATabThatIsStillLoadingIsNeverReleased() {
        let (env, _) = makeEnvironment()
        let spaceID = firstSpaceID(env)
        let loadingTabID = makeLiveTab(env, in: spaceID, url: "https://example.com/slow", idleSeconds: 9999)
        env.navigationStates[loadingTabID] = NavigationState(url: URL(string: "https://example.com/slow"), isLoading: true)

        let released = env.releaseBackgroundRenderers(.memoryPressureCritical)

        XCTAssertFalse(released.contains(loadingTabID))
        XCTAssertNotNil(env.webContents[loadingTabID])
    }

    // MARK: - Idleness and the budget

    func testATabIsNeverReleasedForSittingIdle() {
        let (env, _) = makeEnvironment()
        let spaceID = firstSpaceID(env)
        let abandoned = (0..<20).map {
            makeLiveTab(env, in: spaceID, url: "https://example.com/\($0)", idleSeconds: 90 * 24 * 3600)
        }

        // Every pass that runs without memory pressure: a new page being adopted, and a tab switch.
        let opened = makeLiveTab(env, in: spaceID, url: "https://example.com/new", idleSeconds: 0)
        env.activateTab(opened)

        for tabID in abandoned {
            XCTAssertNotNil(env.webContents[tabID], "a tab left alone for three months lost its page with memory to spare")
            XCTAssertEqual(env.store.tab(tabID)?.isUnloaded, false)
        }
    }

    func testTheBudgetGrowsWithMemoryAndNeverFallsBelowItsFloor() {
        let gigabyte: UInt64 = 1 << 30
        XCTAssertEqual(AppEnvironment.rendererBudget(forPhysicalMemory: 0), 32)
        XCTAssertEqual(AppEnvironment.rendererBudget(forPhysicalMemory: 8 * gigabyte), 32)
        XCTAssertEqual(AppEnvironment.rendererBudget(forPhysicalMemory: 16 * gigabyte), 48)
        XCTAssertEqual(AppEnvironment.rendererBudget(forPhysicalMemory: 64 * gigabyte), 192)
        XCTAssertEqual(
            makeEnvironment().0.liveRendererBudget,
            AppEnvironment.rendererBudget(forPhysicalMemory: ProcessInfo.processInfo.physicalMemory)
        )
    }

    func testAutoArchivingATabClosesItsPage() throws {
        let (env, recorder) = makeEnvironment()
        let spaceID = firstSpaceID(env)
        let profileID = try XCTUnwrap(env.store.state.spaces.first { $0.id == spaceID }?.profileID)
        let profileIndex = try XCTUnwrap(env.store.state.profiles.firstIndex { $0.id == profileID })
        env.store.state.profiles[profileIndex].archivePolicy = .after30Days
        let staleTabID = makeLiveTab(env, in: spaceID, url: "https://example.com/stale", idleSeconds: 60 * 24 * 3600)
        let contents = try XCTUnwrap(recorder.contentsByTab[staleTabID])

        env.runArchiveSweep()

        XCTAssertEqual(env.store.tab(staleTabID)?.section, .archived, "precondition: the sweep archived the tab")
        XCTAssertNil(env.webContents[staleTabID], "an archived tab must not keep its page")
        XCTAssertTrue(contents.isClosed, "the page must be closed, not just dropped from the map")
    }

    // MARK: - Memory pressure

    func testAWarningTakesAtMostTwoLongIdleTabsColdestFirst() {
        let (env, _) = makeEnvironment()
        let spaceID = firstSpaceID(env)
        let warm = makeLiveTab(env, in: spaceID, url: "https://example.com/warm", idleSeconds: 29 * 60)
        let cool = makeLiveTab(env, in: spaceID, url: "https://example.com/cool", idleSeconds: 40 * 60)
        let coldest = makeLiveTab(env, in: spaceID, url: "https://example.com/coldest", idleSeconds: 9000)
        let cold = makeLiveTab(env, in: spaceID, url: "https://example.com/cold", idleSeconds: 6000)

        env.handleMemoryPressure(.warning)

        XCTAssertNil(env.webContents[coldest])
        XCTAssertNil(env.webContents[cold])
        XCTAssertNotNil(env.webContents[cool], "one warning took more than two tabs")

        env.handleMemoryPressure(.warning)

        XCTAssertNil(env.webContents[cool])
        XCTAssertNotNil(env.webContents[warm], "a tab used in the last half hour was taken at warning level")
        XCTAssertFalse(env.isUnderCriticalMemoryPressure, "a warning must not start the repeating rounds")
    }

    func testCriticalTakesAQuarterColdestFirstAndRepeatsUntilTheLevelDrops() async throws {
        let (env, _) = makeEnvironment()
        env.criticalPressureRoundInterval = .milliseconds(150)
        let spaceID = firstSpaceID(env)
        let coldestFirst = (0..<8).map {
            makeLiveTab(env, in: spaceID, url: "https://example.com/\($0)", idleSeconds: 9000 - Double($0) * 1000)
        }

        env.handleMemoryPressure(.critical)

        XCTAssertEqual(coldestFirst.filter { env.webContents[$0] == nil }, Array(coldestFirst.prefix(2)), "the first round takes the coldest quarter and no more")
        XCTAssertTrue(env.isUnderCriticalMemoryPressure)

        try await waitUntil("another round") { env.webContents[coldestFirst[2]] == nil }
        env.handleMemoryPressure(.normal)
        let afterTheDrop = coldestFirst.filter { env.webContents[$0] != nil }
        XCTAssertFalse(env.isUnderCriticalMemoryPressure, "no timer may outlive critical pressure")
        XCTAssertFalse(afterTheDrop.isEmpty, "precondition: the level dropped before every tab was taken")

        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(coldestFirst.filter { env.webContents[$0] != nil }, afterTheDrop, "a round ran after the level dropped")
    }

    func testAWarningAfterCriticalEndsTheRounds() {
        let (env, _) = makeEnvironment()
        env.handleMemoryPressure(.critical)
        XCTAssertTrue(env.isUnderCriticalMemoryPressure)

        env.handleMemoryPressure(.warning)

        XCTAssertFalse(env.isUnderCriticalMemoryPressure)
    }

    func testCriticalTakesTabsWithUnsavedInputOnlyAfterEveryOther() {
        let (env, _) = makeEnvironment()
        let spaceID = firstSpaceID(env)
        let form = makeLiveTab(env, in: spaceID, url: "https://example.com/form", idleSeconds: 9000)
        let clean = makeLiveTab(env, in: spaceID, url: "https://example.com/clean", idleSeconds: 60)
        env.tabsHoldingUnsavedInput = [form]

        XCTAssertEqual(env.releaseBackgroundRenderers(.memoryPressureCritical), [clean], "a half-filled form went before a tab with nothing to lose")
        XCTAssertEqual(env.releaseBackgroundRenderers(.memoryPressureCritical), [form])
    }

    func testWarningPressureSparesARecentlyUsedTabAndCriticalDoesNot() {
        let (env, _) = makeEnvironment()
        let spaceID = firstSpaceID(env)
        let warmTabID = makeLiveTab(env, in: spaceID, url: "https://example.com/warm", idleSeconds: 5)
        let coldTabID = makeLiveTab(env, in: spaceID, url: "https://example.com/cold", idleSeconds: 3600)

        let afterWarning = env.releaseBackgroundRenderers(.memoryPressureWarning(idleThreshold: 600))
        XCTAssertEqual(afterWarning, [coldTabID], "only the cold tab goes at warning level")
        XCTAssertNotNil(env.webContents[warmTabID])

        let afterCritical = env.releaseBackgroundRenderers(.memoryPressureCritical)
        XCTAssertEqual(afterCritical, [warmTabID], "critical level takes the warm one too")
        XCTAssertNil(env.webContents[warmTabID])
    }

    func testACriticalKernelMemoryPressureEventRunsARelease() {
        let (env, _) = makeEnvironment()
        let spaceID = firstSpaceID(env)
        let tabID = makeLiveTab(env, in: spaceID, url: "https://example.com/x", idleSeconds: 1)

        env.handleMemoryPressure(.critical)
        defer { env.handleMemoryPressure(.normal) }

        XCTAssertNil(env.webContents[tabID], "a critical event frees eligible tabs regardless of idle time")
        XCTAssertEqual(env.store.tab(tabID)?.isUnloaded, true)
    }

    func testANormalMemoryPressureEventFreesNothing() {
        let (env, _) = makeEnvironment()
        let spaceID = firstSpaceID(env)
        let tabID = makeLiveTab(env, in: spaceID, url: "https://example.com/x", idleSeconds: 9999)

        env.handleMemoryPressure(.normal)

        XCTAssertNotNil(env.webContents[tabID])
    }

    func testMaterialisingPastTheBudgetFreesTheColdestTab() {
        let (env, _) = makeEnvironment()
        let spaceID = firstSpaceID(env)
        env.liveRendererBudget = 2

        let coldest = makeLiveTab(env, in: spaceID, url: "https://example.com/1", idleSeconds: 9999)
        let middle = makeLiveTab(env, in: spaceID, url: "https://example.com/2", idleSeconds: 5000)
        XCTAssertEqual(env.webContents.count, 2, "precondition: exactly at budget")

        let newest = makeLiveTab(env, in: spaceID, url: "https://example.com/3", idleSeconds: 1000)

        XCTAssertNil(env.webContents[coldest], "the least-recently-used tab is the one that pays")
        XCTAssertNotNil(env.webContents[middle])
        XCTAssertNotNil(env.webContents[newest], "and never the tab that was just opened")
        XCTAssertEqual(env.webContents.count, 2, "the live set is back inside the budget")
    }

    func testTheBudgetWillNotFreeATabTheUserJustUsed() {
        let (env, _) = makeEnvironment()
        let spaceID = firstSpaceID(env)
        env.liveRendererBudget = 1

        let recentlyUsed = makeLiveTab(env, in: spaceID, url: "https://example.com/1", idleSeconds: 1)
        _ = makeLiveTab(env, in: spaceID, url: "https://example.com/2", idleSeconds: 1)

        XCTAssertNotNil(
            env.webContents[recentlyUsed],
            "over budget, but both tabs are inside the idle threshold, so neither is taken"
        )
        XCTAssertEqual(env.webContents.count, 2)
    }

    // MARK: - Leaving a tab

    private func waitUntil(_ description: String, _ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate() {
            guard ContinuousClock.now < deadline else { return XCTFail("timed out waiting for: \(description)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    // a live tab that is the one in use, chosen an hour ago, with two others live and one released tab to open
    private func makeLeavingScenario(_ env: AppEnvironment) -> (current: TabID, older: TabID, newer: TabID, cold: TabID) {
        let spaceID = firstSpaceID(env)
        env.liveRendererBudget = 3
        let current = makeLiveTab(env, in: spaceID, url: "https://example.com/form", idleSeconds: 3600)
        env.store.selectTab(current)
        env.store.state.tabs[current]?.lastAccessedAt = Date().addingTimeInterval(-3600)
        let older = makeLiveTab(env, in: spaceID, url: "https://example.com/older", idleSeconds: 200)
        let newer = makeLiveTab(env, in: spaceID, url: "https://example.com/newer", idleSeconds: 100)
        let cold = env.store.openTab(url: URL(string: "https://example.com/cold")!, in: spaceID, activate: false)
        return (current, older, newer, cold)
    }

    func testTheTabJustLeftIsNotTheFirstOneTheBudgetFrees() {
        let (env, _) = makeEnvironment()
        let scenario = makeLeavingScenario(env)
        XCTAssertEqual(env.activeTabID, scenario.current, "precondition: the long-chosen tab is the one in use")

        env.activateTab(scenario.cold)

        XCTAssertNotNil(env.webContents[scenario.current], "a tab chosen long ago but left a moment ago was freed first, and reloading it empties its form")
        XCTAssertNil(env.webContents[scenario.older], "the tab left alone longest is the one that pays")
        XCTAssertNotNil(env.webContents[scenario.cold])
    }

    func testATabLeftWithAHalfFilledFormSurvivesEveryReleaseButCriticalMemory() async throws {
        let (env, recorder) = makeEnvironment()
        let scenario = makeLeavingScenario(env)
        let form = try XCTUnwrap(recorder.contentsByTab[scenario.current])
        form.evaluateJavaScriptHandler = { script in script == AppEnvironment.unsavedInputProbe ? true : nil }

        env.activateTab(scenario.cold)
        try await waitUntil("the page's answer") { env.tabsHoldingUnsavedInput.contains(scenario.current) }
        env.store.state.tabs[scenario.current]?.lastAccessedAt = Date().addingTimeInterval(-9999)

        let warned = env.releaseBackgroundRenderers(.memoryPressureWarning(idleThreshold: 0))
        XCTAssertFalse(warned.contains(scenario.current), "a memory warning freed a page with something typed into it")
        XCTAssertNotNil(env.webContents[scenario.current])

        var critical: [TabID] = []
        while case let round = env.releaseBackgroundRenderers(.memoryPressureCritical), !round.isEmpty { critical += round }
        XCTAssertEqual(critical.last, scenario.current, "with the system about to run out of memory nothing is spared, but the form goes last")
    }

    func testATabLeftWithACleanPageIsFreedLikeAnyOther() async throws {
        let (env, _) = makeEnvironment()
        let scenario = makeLeavingScenario(env)

        env.activateTab(scenario.cold)
        try await Task.sleep(for: .milliseconds(200))
        env.store.state.tabs[scenario.current]?.lastAccessedAt = Date().addingTimeInterval(-9999)

        let warned = env.releaseBackgroundRenderers(.memoryPressureWarning(idleThreshold: 0))
        XCTAssertTrue(warned.contains(scenario.current), "a page with nothing typed into it should still be freed under memory pressure")
    }

    // MARK: - Ordering and eligibility, at the store

    func testCandidatesAreOrderedLeastRecentlyUsedFirst() {
        let (env, _) = makeEnvironment()
        let spaceID = firstSpaceID(env)
        let oldest = makeLiveTab(env, in: spaceID, url: "https://example.com/1", idleSeconds: 9000)
        let middle = makeLiveTab(env, in: spaceID, url: "https://example.com/2", idleSeconds: 5000)
        let newest = makeLiveTab(env, in: spaceID, url: "https://example.com/3", idleSeconds: 1000)

        let ordered = env.store.tabsToReleaseRenderers(
            liveTabIDs: Set(env.webContents.keys),
            policy: TabRendererReleasePolicy(minimumIdle: 0, limit: nil)
        )

        XCTAssertEqual(ordered, [oldest, middle, newest])
    }

    func testAnArchivedTabIsNotACandidate() {
        let (env, _) = makeEnvironment()
        let spaceID = firstSpaceID(env)
        let tabID = makeLiveTab(env, in: spaceID, url: "https://example.com/x", idleSeconds: 9999)
        env.store.archiveTab(tabID)

        XCTAssertFalse(env.store.isEligibleForRendererRelease(tabID))
        XCTAssertTrue(
            env.store.tabsToReleaseRenderers(
                liveTabIDs: [tabID],
                policy: TabRendererReleasePolicy(minimumIdle: 0, limit: nil)
            ).isEmpty
        )
    }

    // Guards against every materialisation of an already-loaded tab rewriting state.json.
    func testMarkingAnAlreadyLoadedTabAsLiveChangesNothing() {
        let (env, _) = makeEnvironment()
        let spaceID = firstSpaceID(env)
        let tabID = makeLiveTab(env, in: spaceID, url: "https://example.com/x", idleSeconds: 10)
        XCTAssertEqual(env.store.tab(tabID)?.isUnloaded, false)

        let before = env.store.tab(tabID)
        env.store.setRendererLive(tabID, true)

        XCTAssertEqual(env.store.tab(tabID), before, "a no-op must be a genuine no-op")
    }
}
