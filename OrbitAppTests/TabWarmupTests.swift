import XCTest
@testable import Orbit

@MainActor
final class TabWarmupTests: XCTestCase {

    private func makeEnvironment(loading: Bool = false) -> AppEnvironment {
        let env = AppEnvironment.demo
        env._test_webContentsFactory = { _, url in
            let contents = MockWebContents()
            contents.navigationState = NavigationState(url: url, isLoading: loading)
            return contents
        }
        env._test_materializations = []
        return env
    }

    private func addTab(_ env: AppEnvironment, in spaceID: SpaceID, _ path: String, idleSeconds: TimeInterval) -> TabID {
        let id = env.store.openTab(url: URL(string: "https://example.com/\(path)")!, in: spaceID, activate: false)
        env.store.state.tabs[id]?.lastAccessedAt = Date().addingTimeInterval(-idleSeconds)
        return id
    }

    private func waitUntil(_ description: String, _ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate() {
            guard ContinuousClock.now < deadline else { return XCTFail("timed out waiting for: \(description)") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: - One tab

    func test_warmingBuildsThePageAndLeavesTheSelectionAndLastUseAlone() throws {
        let env = makeEnvironment()
        let spaceID = try XCTUnwrap(env.activeSpace?.id)
        let id = addTab(env, in: spaceID, "next", idleSeconds: 5000)
        let selection = env.activeTabID
        let lastUse = env.tab(id)?.lastAccessedAt

        XCTAssertTrue(env.warmTab(id))

        XCTAssertNotNil(env.webContents[id])
        XCTAssertEqual(env.activeTabID, selection)
        XCTAssertEqual(env.activeSpace?.id, spaceID)
        XCTAssertEqual(env.tab(id)?.lastAccessedAt, lastUse)
    }

    func test_warmingLeavesALivePageAndAnArchivedTabAlone() throws {
        let env = makeEnvironment()
        let spaceID = try XCTUnwrap(env.activeSpace?.id)
        let live = addTab(env, in: spaceID, "live", idleSeconds: 100)
        XCTAssertTrue(env.warmTab(live))
        let page = try XCTUnwrap(env.webContents[live])
        let archived = addTab(env, in: spaceID, "archived", idleSeconds: 100)
        env.store.archiveTab(archived)

        XCTAssertFalse(env.warmTab(live))
        XCTAssertFalse(env.warmTab(archived))

        XCTAssertTrue(env.webContents[live] === page)
        XCTAssertNil(env.webContents[archived])
    }

    func test_warmingAFavoritesTabLoadsTheAddressAClickWouldOpen() throws {
        let env = makeEnvironment()
        let spaceID = try XCTUnwrap(env.activeSpace?.id)
        let favorite = try XCTUnwrap(env.favorites(for: spaceID).first)
        let id = addTab(env, in: spaceID, "wandered-off", idleSeconds: 100)
        env.store.bindLiveTab(id, toFavorite: favorite.id, in: spaceID)

        XCTAssertTrue(env.warmTab(id))

        XCTAssertEqual(env.webContents[id]?.navigationState.url, favorite.url)
    }

    func test_nothingIsWarmedUnderCriticalMemoryPressure() throws {
        let env = makeEnvironment()
        let id = addTab(env, in: try XCTUnwrap(env.activeSpace?.id), "next", idleSeconds: 100)
        env.handleMemoryPressure(.critical)
        XCTAssertFalse(env.warmTab(id))

        env.handleMemoryPressure(.normal)
        XCTAssertTrue(env.warmTab(id))
    }

    func test_showingAWarmedPageEndsItsWarmState() throws {
        let env = makeEnvironment()
        let id = addTab(env, in: try XCTUnwrap(env.activeSpace?.id), "next", idleSeconds: 100)
        env.warmTab(id)
        let contentsID = try XCTUnwrap(env.webContents[id]?.id)
        XCTAssertTrue(env.warmedRendererIDs.contains(contentsID))

        env.noteRendererShown(contentsID)

        XCTAssertFalse(env.warmedRendererIDs.contains(contentsID))
    }

    private func warmOne(_ env: AppEnvironment) throws -> (id: TabID, page: any WebContents) {
        let id = addTab(env, in: try XCTUnwrap(env.activeSpace?.id), "next", idleSeconds: 5000)
        env.store.setRendererLive(id, false)
        XCTAssertTrue(env.warmTab(id))
        return (id, try XCTUnwrap(env.webContents[id]))
    }

    func test_aWarmedPageCountsAsNeitherOpenNorUsedNorPlayingUntilItIsShown() throws {
        let env = makeEnvironment()
        let (id, page) = try warmOne(env)
        let before = env.tab(id)
        var playing = MediaState.idle
        playing.isPlaying = true
        (page as? MockWebContents)?.mediaState = playing

        env.webContents(page, didCommitNavigationTo: try XCTUnwrap(before?.url), kind: .other)
        env.webContents(page, didChangeMediaState: playing)

        XCTAssertEqual(env.tab(id), before, "warming a tab changed what syncs")
        XCTAssertFalse(env.isTabOpen(id))
        XCTAssertNotEqual(env.mediaStates[id]?.isPlaying, true)

        env.noteRendererShown(page.id)
        XCTAssertTrue(env.isTabOpen(id))
        XCTAssertEqual(env.tab(id)?.isUnloaded, false)
        XCTAssertEqual(env.mediaStates[id]?.isPlaying, true)
        env.webContents(page, didCommitNavigationTo: try XCTUnwrap(before?.url), kind: .other)
        XCTAssertGreaterThan(try XCTUnwrap(env.tab(id)?.lastAccessedAt), try XCTUnwrap(before?.lastAccessedAt))
    }

    func test_aWarmedPageThatFailsIsLetGoWithItsSavedHistoryKept() throws {
        let env = makeEnvironment()
        let id = addTab(env, in: try XCTUnwrap(env.activeSpace?.id), "next", idleSeconds: 5000)
        let saved = AppEnvironment.ReleasedSessionState(data: Data("list".utf8), capturedAt: Date(), pageFailed: false)
        env.keepSessionState(saved, for: id)
        XCTAssertTrue(env.warmTab(id))
        let page = try XCTUnwrap(env.webContents[id])

        env.webContents(page, didFailLoading: EngineError(code: .connectionRefused, url: env.tab(id)?.url))

        XCTAssertNil(env.webContents[id])
        XCTAssertNil(env.tabErrors[id], "the click would have opened on an old error page")
        XCTAssertNil(env.navigationBox(for: id))
        XCTAssertEqual(env.releasedSessionStates[id]?.data, saved.data)
    }

    func test_aShownPageThatFailsKeepsItsErrorPage() throws {
        let env = makeEnvironment()
        let (id, page) = try warmOne(env)
        env.noteRendererShown(page.id)
        env.webContents(page, didFailLoading: EngineError(code: .connectionRefused, url: env.tab(id)?.url))
        XCTAssertNotNil(env.webContents[id])
        XCTAssertNotNil(env.tabErrors[id])
    }

    func test_aWarmedPageThatNeedsAnAnswerIsLetGoInsteadOfAsking() async throws {
        let origin = try XCTUnwrap(URL(string: "https://example.com"))
        let asks: [(String, (AppEnvironment, any WebContents) async -> Void)] = [
            ("a password", { env, page in
                _ = await env.webContents(page, requestsHTTPCredentials: HTTPCredentialRequest(host: "example.com", port: 443, realm: nil, isProxy: false, previousAttemptFailed: false, canRemember: true))
            }),
            ("another app", { env, page in _ = env.webContents(page, requestsOpenInExternalApp: URL(string: "voicemod://x")!) }),
            ("a download", { env, page in
                let place = await env.webContents(page, willBeginDownload: "a.zip", mimeType: "", totalBytes: 1, sourceURL: origin, downloadID: UUID())
                XCTAssertNil(place)
            }),
        ]
        for (what, ask) in asks {
            let env = makeEnvironment()
            let (id, page) = try warmOne(env)
            await ask(env, page)
            XCTAssertNil(env.webContents[id], "\(what) was asked for by a page nobody opened")
            XCTAssertTrue(env.warmTab(id), "the tab can still be opened")
        }
    }

    // MARK: - After launch

    func test_otherSpacesActiveTabsComeFirstThenTheMostRecentTabs() throws {
        let env = makeEnvironment()
        let currentSpaceID = try XCTUnwrap(env.activeSpace?.id)
        env.store.state.tabs = [:]
        env.store.state.activeTabBySpace = [:]
        let otherSpaceID = try XCTUnwrap(env.spaces.first { $0.id != currentSpaceID }?.id)
        let otherActive = addTab(env, in: otherSpaceID, "other", idleSeconds: 90_000)
        env.store.state.activeTabBySpace[otherSpaceID] = otherActive
        let recent = (1...6).map { addTab(env, in: currentSpaceID, "\($0)", idleSeconds: Double($0) * 100) }

        XCTAssertEqual(env.launchWarmupCandidates(), [otherActive] + recent.prefix(4))
    }

    func test_neverMoreThanSixTabsAreWarmed() async throws {
        let env = makeEnvironment()
        let spaceID = try XCTUnwrap(env.activeSpace?.id)
        let ids = (0..<9).map { addTab(env, in: spaceID, "\($0)", idleSeconds: 100) }
        XCTAssertLessThanOrEqual(env.launchWarmupCandidates().count, 6)
        let info = ProcessInfo.processInfo
        try XCTSkipUnless(
            TabWarmup.isAllowed(isLowPowerModeEnabled: info.isLowPowerModeEnabled, thermalState: info.thermalState),
            "this Mac is in a state where nothing is warmed"
        )

        await env.warmTabsInTurn(ids, startGrace: .milliseconds(5), loadTimeout: .milliseconds(5))

        XCTAssertEqual(env._test_materializations.map(\.tabID), Array(ids.prefix(6)))
    }

    func test_theNextTabWaitsForThePreviousOneToLoad() async throws {
        let info = ProcessInfo.processInfo
        try XCTSkipUnless(
            TabWarmup.isAllowed(isLowPowerModeEnabled: info.isLowPowerModeEnabled, thermalState: info.thermalState),
            "this Mac is in a state where nothing is warmed"
        )
        let env = makeEnvironment(loading: true)
        let spaceID = try XCTUnwrap(env.activeSpace?.id)
        let ids = (0..<2).map { addTab(env, in: spaceID, "\($0)", idleSeconds: 100) }

        let warming = Task { await env.warmTabsInTurn(ids, loadTimeout: .seconds(30)) }
        defer { warming.cancel() }
        try await waitUntil("the first tab") { env.webContents[ids[0]] != nil }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(env.webContents[ids[1]], "two pages were loading at once")

        env.setNavigationState(NavigationState(url: env.tab(ids[0])?.url, isLoading: false), for: ids[0])
        try await waitUntil("the second tab") { env.webContents[ids[1]] != nil }
    }

    func test_warmupIsSkippedWhenPowerHeatOrTheNetworkSaySo() {
        XCTAssertTrue(TabWarmup.isAllowed(isLowPowerModeEnabled: false, thermalState: .nominal))
        XCTAssertTrue(TabWarmup.isAllowed(isLowPowerModeEnabled: false, thermalState: .fair))
        XCTAssertFalse(TabWarmup.isAllowed(isLowPowerModeEnabled: true, thermalState: .nominal))
        XCTAssertFalse(TabWarmup.isAllowed(isLowPowerModeEnabled: false, thermalState: .serious))
        XCTAssertFalse(TabWarmup.isAllowed(isLowPowerModeEnabled: false, thermalState: .critical))

        XCTAssertTrue(TabWarmup.isPathSuitable(isSatisfied: true, isConstrained: false, isExpensive: false))
        XCTAssertFalse(TabWarmup.isPathSuitable(isSatisfied: true, isConstrained: true, isExpensive: false))
        XCTAssertFalse(TabWarmup.isPathSuitable(isSatisfied: true, isConstrained: false, isExpensive: true))
        XCTAssertFalse(TabWarmup.isPathSuitable(isSatisfied: false, isConstrained: false, isExpensive: false))
    }

    func test_theLaunchWarmupNeverStartsUnderATestHost() {
        let env = makeEnvironment()
        env.startTabWarmup()
        XCTAssertNil(env.tabWarmupTask)
    }
}
