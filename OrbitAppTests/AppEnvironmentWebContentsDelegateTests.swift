import Foundation
import Observation
import os
import XCTest
@testable import Orbit

@MainActor
final class AppEnvironmentWebContentsDelegateTests: XCTestCase {

    private lazy var env: AppEnvironment = AppEnvironment.demo

    private func makeAttachedTab(url: String = "https://www.google.com") -> (TabID, MockWebContents) {
        let spaceID = env.state.spaces.first?.id
            ?? env.createSpace(name: "Test Space", icon: "circle", iconIsEmoji: false, theme: SpaceTheme(), profileID: env.createDefaultProfileIfNeeded())
        let tab = Tab(spaceID: spaceID, section: .today, url: URL(string: url)!, title: "")
        env.state.tabs[tab.id] = tab

        let mock = MockWebContents()
        XCTAssertNotEqual(mock.id, tab.id)
        env._test_attachWebContents(mock, for: tab.id)
        return (tab.id, mock)
    }

    private func detach(_ tabID: TabID) {
        env._test_detachWebContents(for: tabID)
        env.state.tabs.removeValue(forKey: tabID)
    }

    func testNativeTabsBuildTheirWebViewAfterTheOpeningTurn() async throws {
        let spaceID = try XCTUnwrap(env.activeSpace?.id)
        env._test_webContentsFactory = { _, url in
            let page = MockWebContents()
            page.navigationState = NavigationState(url: url)
            return page
        }
        let note = env.openTab(url: try XCTUnwrap(URL(string: "orbit://note/\(UUID())")), in: spaceID)
        let blank = env.openTab(url: NewTabPageModel.url, in: spaceID, activate: false)
        let group = try XCTUnwrap(env.createSplit(existingTabID: note, newTabID: blank, edge: .right))
        let easel = env.openTab(url: try XCTUnwrap(URL(string: "orbit://easel/\(UUID())")), in: spaceID, activate: false)
        XCTAssertEqual(env.addToSplit(tabID: easel, groupID: group, edge: .bottom), group)
        for id in [note, blank, easel] {
            env.activateTab(id)
            env.materializeActiveTabIfNeeded()
            env.materializeDisplayedTab(id)
            XCTAssertNil(env.webContents[id])
            XCTAssertTrue(env.isTabOpen(id))
        }
        XCTAssertTrue(env._test_materializations.isEmpty)
        let closed = env.openTab(url: NewTabPageModel.url, in: spaceID, activate: false)
        env.closeTab(closed)

        let deadline = ContinuousClock.now + .seconds(5)
        while [note, blank, easel].contains(where: { env.webContents[$0] == nil }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        for id in [note, blank, easel] {
            XCTAssertEqual(env.webContents[id]?.navigationState.url, env.tab(id)?.url)
        }
        XCTAssertEqual(Set(env._test_materializations.map(\.tabID)), [note, blank, easel])
        XCTAssertEqual(env._test_materializations.count, 3)

        let destination = try XCTUnwrap(URL(string: "https://example.org/"))
        env.loadInTab(blank, url: destination)
        env.activateTab(blank)
        XCTAssertEqual(env.tab(blank)?.url, destination)
        XCTAssertEqual(env.webContents[blank]?.navigationState.url, destination)
        XCTAssertEqual(env._test_materializations.count, 3)
    }

    func testNavigatingANativeTabBuildsItsOwnPageFirst() throws {
        let spaceID = try XCTUnwrap(env.activeSpace?.id)
        var built: [URL] = []
        env._test_webContentsFactory = { _, url in
            built.append(url)
            return MockWebContents()
        }
        let blank = env.openTab(url: NewTabPageModel.url, in: spaceID)
        XCTAssertNil(env.webContents[blank])
        env.loadInTab(blank, url: try XCTUnwrap(URL(string: "https://example.org/")))
        XCTAssertEqual(built, [NewTabPageModel.url])
        XCTAssertNotNil(env.webContents[blank])
    }

    func testNativeBookmarkOnlyReopensOnSelection() throws {
        let spaceID = try XCTUnwrap(env.activeSpace?.id)
        env._test_webContentsFactory = { _, _ in MockWebContents() }
        let url = try XCTUnwrap(URL(string: "orbit://note/\(UUID())"))
        let id = env.openTab(url: url, in: spaceID, section: .pinned)
        XCTAssertTrue(env.isTabOpen(id))
        env.closeTabKeepingBookmark(id)
        XCTAssertFalse(env.isTabOpen(id))
        env.prefetchRenderer(for: id)
        XCTAssertFalse(env.warmTab(id))
        XCTAssertFalse(env.isTabOpen(id))
        env.activateTab(id)
        XCTAssertTrue(env.isTabOpen(id))
        XCTAssertNil(env.webContents[id])
    }

    func testViewSourceAndInvalidDocumentRoutesStillBuildWebContents() throws {
        let spaceID = try XCTUnwrap(env.activeSpace?.id)
        env._test_webContentsFactory = { _, _ in MockWebContents() }
        for raw in ["view-source:https://example.org/", "orbit://note/invalid", "orbit://easel/invalid", "orbit://other"] {
            let id = env.openTab(url: try XCTUnwrap(URL(string: raw)), in: spaceID)
            XCTAssertNotNil(env.webContents[id], raw)
        }
    }

    // MARK: - tabID(for:) itself

    func testTabIDForResolvesTheAttachedTabsRealID() {
        let (tabID, mock) = makeAttachedTab()
        defer { detach(tabID) }
        XCTAssertEqual(env.tabID(for: mock), tabID)
    }

    func testTabIDForIsNilForUnattachedContents() {
        let stray = MockWebContents()
        XCTAssertNil(env.tabID(for: stray), "A WebContents that was never attached to any tab must not resolve to one.")
    }

    // MARK: - D5: title

    func testDidChangeTitlePersistsToTheStore() {
        let (tabID, mock) = makeAttachedTab()
        defer { detach(tabID) }

        XCTAssertEqual(env.store.tab(tabID)?.title, "", "test precondition")

        env.webContents(mock, didChangeTitle: "Google")

        XCTAssertEqual(env.store.tab(tabID)?.title, "Google", "didChangeTitle did not persist to BrowserStore (D5).")
        XCTAssertEqual(env.tab(tabID)?.displayTitle, "Google", "displayTitle should show the real title, not fall back to the host, once it's set.")
    }

    func testDisplayTitleFallsBackToHostWhenTitleNeverArrives() {
        let (tabID, _) = makeAttachedTab(url: "https://www.google.com")
        defer { detach(tabID) }
        XCTAssertEqual(env.tab(tabID)?.displayTitle, "www.google.com")
    }

    // MARK: - Favicon / URL (D5's "also confirm the favicon and URL updates")

    func testDidChangeFaviconPersistsURLToTheStore() {
        let (tabID, mock) = makeAttachedTab()
        defer { detach(tabID) }
        let faviconURL = URL(string: "https://www.google.com/favicon.ico")!

        env.webContents(mock, didChangeFavicon: nil, url: faviconURL)

        XCTAssertEqual(env.store.tab(tabID)?.faviconURL, faviconURL, "didChangeFavicon did not persist faviconURL to BrowserStore.")
    }

    private func observedStateWrite(during action: () -> Void) -> Bool {
        let store = env.store
        let changed = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = store.state
        } onChange: {
            changed.withLock { $0 = true }
        }
        action()
        return changed.withLock { $0 }
    }

    func testDidChangeTitleWithTheSameTitleDoesNotWriteState() {
        let (tabID, mock) = makeAttachedTab()
        defer { detach(tabID) }
        env.webContents(mock, didChangeTitle: "Google")
        let wroteState = observedStateWrite {
            env.webContents(mock, didChangeTitle: "Google")
        }

        XCTAssertFalse(wroteState, "An unchanged title still wrote state.tabs, which autosaves and invalidates the sidebar.")
        XCTAssertEqual(env.store.tab(tabID)?.title, "Google")
    }

    func testDidChangeTitleWithANewTitleStillWritesState() {
        let (tabID, mock) = makeAttachedTab()
        defer { detach(tabID) }
        env.webContents(mock, didChangeTitle: "Google")
        let wroteState = observedStateWrite {
            env.webContents(mock, didChangeTitle: "Google Search")
        }

        XCTAssertTrue(wroteState)
        XCTAssertEqual(env.store.tab(tabID)?.title, "Google Search")
    }

    func testDidChangeFaviconWithTheSameURLDoesNotWriteState() {
        let (tabID, mock) = makeAttachedTab()
        defer { detach(tabID) }
        let faviconURL = URL(string: "https://www.google.com/favicon.ico")!
        env.webContents(mock, didChangeFavicon: nil, url: faviconURL)
        let wroteState = observedStateWrite {
            env.webContents(mock, didChangeFavicon: nil, url: faviconURL)
        }

        XCTAssertFalse(wroteState, "An unchanged favicon URL still wrote state.tabs.")
        XCTAssertEqual(env.store.tab(tabID)?.faviconURL, faviconURL)
    }

    func testDidChangeFaviconWithANewURLStillWritesState() {
        let (tabID, mock) = makeAttachedTab()
        defer { detach(tabID) }
        env.webContents(mock, didChangeFavicon: nil, url: URL(string: "https://www.google.com/favicon.ico")!)
        let replacement = URL(string: "https://www.google.com/icon.png")!

        let wroteState = observedStateWrite {
            env.webContents(mock, didChangeFavicon: nil, url: replacement)
        }

        XCTAssertTrue(wroteState)
        XCTAssertEqual(env.store.tab(tabID)?.faviconURL, replacement)
    }

    func testNavigationStateChangeUpdatesURLInTheStore() {
        let (tabID, mock) = makeAttachedTab()
        defer { detach(tabID) }
        let newURL = URL(string: "https://www.google.com/search?q=orbit")!
        mock.navigationState = NavigationState(url: newURL, title: "", isLoading: true)

        env.webContentsDidChangeNavigationState(mock)

        XCTAssertEqual(env.store.tab(tabID)?.url, newURL, "webContentsDidChangeNavigationState did not persist the new URL to BrowserStore.")
    }

    // MARK: - D4 (enabled by the same fix): reactive navigationState mirror

    func testNavigationStateChangeUpdatesTheReactiveMirrorUnderTheRealTabID() {
        let (tabID, mock) = makeAttachedTab()
        defer { detach(tabID) }

        mock.navigationState = NavigationState(url: mock.navigationState.url, title: "", isLoading: true)
        env.webContentsDidChangeNavigationState(mock)
        XCTAssertEqual(env.navigationStates[tabID]?.isLoading, true, "Loading state never reached env.navigationStates[tabID] — this is D4's stuck stop/reload icon.")

        mock.navigationState.isLoading = false
        env.webContentsDidChangeNavigationState(mock)
        XCTAssertEqual(env.navigationStates[tabID]?.isLoading, false, "Loading state did not clear in env.navigationStates[tabID] once the load finished.")
    }

    // MARK: - Crash / responsiveness (same identity bug, different symptom)

    func testCrashIsRecordedAgainstTheRealTabID() {
        let (tabID, mock) = makeAttachedTab()
        defer { detach(tabID) }
        env.webContentsDidCrash(mock)
        XCTAssertTrue(env.crashedTabs.contains(tabID))
    }

    func testRequestCloseArchivesTheRealTabAndReleasesItsWebContents() {
        let (tabID, mock) = makeAttachedTab()
        defer { detach(tabID) }

        env.webContentsDidRequestClose(mock)

        XCTAssertEqual(env.store.tab(tabID)?.section, .archived, "webContentsDidRequestClose did not archive the real tab.")
        XCTAssertNil(env.webContents[tabID], "webContentsDidRequestClose did not release the tab's WebContents.")
    }

    // MARK: - The page's live colour, and the opacity gate on it

    func testDidChangeThemeColorTracksThePagesLatestColour() {
        let (tabID, mock) = makeAttachedTab()
        defer { detach(tabID) }

        env.webContents(mock, didChangeThemeColor: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        XCTAssertEqual(env.themeColors[tabID]?.red ?? -1, 1.0, accuracy: 0.01)

        env.webContents(mock, didChangeThemeColor: NSColor(srgbRed: 0.05, green: 0.07, blue: 0.09, alpha: 1))
        XCTAssertEqual(
            env.themeColors[tabID]?.red ?? -1, 0.05, accuracy: 0.01,
            "A second report must replace the first: the colour is a live signal, not a first answer that sticks."
        )

        env.webContents(mock, didChangeThemeColor: nil)
        XCTAssertNil(
            env.themeColors[tabID],
            "nil is a real answer — the pane must fall back to its neutral rather than keeping a colour the page no longer has."
        )
    }

    func testDidChangeThemeColorRejectsAColourTooTransparentToBeOne() {
        let (tabID, mock) = makeAttachedTab()
        defer { detach(tabID) }

        env.webContents(mock, didChangeThemeColor: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        XCTAssertNotNil(env.themeColors[tabID], "Test precondition: an opaque colour is accepted.")

        env.webContents(mock, didChangeThemeColor: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.02))
        XCTAssertNil(
            env.themeColors[tabID],
            "A 2%-opaque white is not a colour: painted it is whatever is behind it, but ThemeColor.luminance would read it as near-white and pick dark glyphs for a dark bar."
        )
    }

    func testDidChangeThemeColorKeepsAMeaningfullyTranslucentColour() {
        let (tabID, mock) = makeAttachedTab()
        defer { detach(tabID) }

        env.webContents(mock, didChangeThemeColor: NSColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 0.5))

        XCTAssertEqual(env.themeColors[tabID]?.alpha ?? -1, 0.5, accuracy: 0.01, "Only barely-there colours are rejected; the rest keep their alpha for the consumer to composite.")
        XCTAssertEqual(env.themeColors[tabID]?.blue ?? -1, 0.8, accuracy: 0.01)
    }

    // MARK: - Mute survives navigation

    // Mute is driven by JavaScript against a document-start observer that is
    // reinstalled fresh on every navigation, so it has to be resent on commit.
    func testMutedTabIsRemutedOnEveryCommittedNavigation() {
        let (tabID, mock) = makeAttachedTab()
        defer { detach(tabID) }
        env.muteTab(tabID, muted: true)
        XCTAssertEqual(mock.muteCalls, [true], "Precondition.")

        env.webContents(mock, didCommitNavigationTo: URL(string: "https://www.google.com/search")!, kind: .typed)

        XCTAssertEqual(
            mock.muteCalls, [true, true],
            "A committed navigation did not resend the tab's mute state to the fresh document."
        )
    }

    func testAnUnmutedTabIsNotToldToMuteItselfOnNavigation() {
        let (tabID, mock) = makeAttachedTab()
        defer { detach(tabID) }

        env.webContents(mock, didCommitNavigationTo: URL(string: "https://www.google.com/search")!, kind: .typed)

        XCTAssertTrue(mock.muteCalls.isEmpty, "A tab nobody muted must not be told to mute itself on navigation.")
    }

    func testMuteReapplicationGoesToTheRightTabsContentsOnly() {
        let (mutedTabID, mutedMock) = makeAttachedTab(url: "https://muted.example.com")
        defer { detach(mutedTabID) }
        let (otherTabID, otherMock) = makeAttachedTab(url: "https://other.example.com")
        defer { detach(otherTabID) }
        env.muteTab(mutedTabID, muted: true)

        env.webContents(otherMock, didCommitNavigationTo: URL(string: "https://other.example.com/next")!, kind: .typed)

        XCTAssertTrue(otherMock.muteCalls.isEmpty, "Navigating an unrelated tab must not mute it.")
        XCTAssertEqual(mutedMock.muteCalls, [true], "...and must not touch the muted tab either.")
    }
}
