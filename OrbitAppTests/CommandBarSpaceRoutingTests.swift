//  Nothing the command bar offers or commits moves the user between Spaces.

import XCTest
@testable import Orbit

@MainActor
final class CommandBarSpaceRoutingTests: XCTestCase {

    private var env: AppEnvironment!
    private var currentSpaceID: SpaceID!
    private var otherSpaceID: SpaceID!

    private let pageURL = URL(string: "https://reporting.example.com/dashboard")!

    override func setUp() {
        super.setUp()
        env = AppEnvironment.demo
        let profileID = env.createDefaultProfileIfNeeded()
        let theme = SpaceTheme(style: .solid, colors: [ThemeColor(red: 0.1, green: 0.1, blue: 0.12)], grain: 0)
        currentSpaceID = env.createSpace(name: "Current", icon: "circle", iconIsEmoji: false, theme: theme, profileID: profileID)
        otherSpaceID = env.createSpace(name: "Other", icon: "circle", iconIsEmoji: false, theme: theme, profileID: profileID)
        env.state.tabs = [:]
        env.state.activeSpaceID = currentSpaceID
        env.commandBarMode = .newTab
        env._test_webContentsFactory = { _, url in
            let contents = MockWebContents()
            contents.navigationState = NavigationState(url: url)
            return contents
        }
    }

    override func tearDown() {
        env = nil
        currentSpaceID = nil
        otherSpaceID = nil
        super.tearDown()
    }

    @discardableResult
    private func openInOtherSpace() -> TabID {
        let tabID = env.openTab(url: pageURL, in: otherSpaceID, activate: false)
        env.renameTab(tabID, to: "Quarterly Reporting")
        return tabID
    }

    private func results(_ query: String) -> [CommandResult] {
        CommandBarEngine.results(
            query: query,
            mode: env.commandBarMode,
            env: env,
            suggestions: [],
            searchEngine: env.searchEngine,
            siteSearch: env.siteSearchStore.state(active: nil)
        )
    }

    private func describe(_ rows: [CommandResult]) -> String {
        rows.map { "  [\(String(format: "%.1f", $0.score))] \($0.id) — \($0.title)" }.joined(separator: "\n")
    }

    // any row that would select a tab outside the current space
    private func otherSpaceRow(in rows: [CommandResult]) -> CommandResult? {
        let elsewhere = Set(env.state.tabs.values.filter { $0.spaceID != currentSpaceID }.map { "tab-\($0.id)" })
        return rows.first { row in
            if elsewhere.contains(row.id) { return true }
            guard case .switchToTab(let tabID) = row.kind.activationIntent else { return false }
            return env.tab(tabID)?.spaceID != currentSpaceID
        }
    }

    // MARK: - Committing a URL stays put

    func test_typedURLOpenOnlyInAnotherSpace_opensHereAndLeavesTheActiveSpaceAlone() throws {
        let otherTabID = openInOtherSpace()
        let rows = results("reporting.example.com")
        let top = try XCTUnwrap(rows.first, "The typed address produced no rows at all.")
        guard case .typedURL = top.kind else {
            return XCTFail("The default row for a typed address must be the address itself:\n\(describe(rows))")
        }

        let before = env.state.tabs.count
        CommandBarActivation.activate(top, in: env)

        XCTAssertEqual(
            env.activeSpace?.id, currentSpaceID,
            "Typing an address moved the user to the Space that already had the page open — Spaces are separate contexts."
        )
        XCTAssertEqual(env.state.tabs.count, before + 1, "The address must open a tab here.")
        let opened = try XCTUnwrap(
            env.state.tabs.values.first { $0.spaceID == currentSpaceID && $0.url.host() == pageURL.host() },
            "No tab for the typed address exists in the current Space."
        )
        XCTAssertNotEqual(opened.id, otherTabID, "The other Space's tab must be left where it is.")
        XCTAssertEqual(env.activeTabID, opened.id)
    }

    func test_partialDomainMatchingOnlyAnotherSpacesTab_isNeverTheDefaultRow() throws {
        openInOtherSpace()
        let rows = results("reporting")
        XCTAssertNil(otherSpaceRow(in: rows), "A tab in another Space was offered:\n\(describe(rows))")
        let top = try XCTUnwrap(rows.first)
        guard case .searchSuggestion(let text) = top.kind, text == "reporting" else {
            return XCTFail("The default row must be what the user typed:\n\(describe(rows))")
        }

        CommandBarActivation.activate(top, in: env)

        XCTAssertEqual(env.activeSpace?.id, currentSpaceID)
        XCTAssertTrue(
            env.state.tabs.values.contains { $0.spaceID == currentSpaceID },
            "Committing the typed text must land in the current Space."
        )
    }

    func test_matchingTabInTheCurrentSpaceIsSwitchedTo_notDuplicated() throws {
        let localTabID = env.openTab(url: pageURL, in: currentSpaceID, activate: false)
        env.renameTab(localTabID, to: "Quarterly Reporting")

        let rows = results("reporting")
        let row = try XCTUnwrap(
            rows.first { if case .openTab = $0.kind { return true } else { return false } },
            "A matching tab in the current Space must still be offered as a switch:\n\(describe(rows))"
        )

        let before = env.state.tabs.count
        CommandBarActivation.activate(row, in: env)

        XCTAssertEqual(env.state.tabs.count, before, "Reusing the tab in this Space must not open a duplicate.")
        XCTAssertEqual(env.activeTabID, localTabID)
        XCTAssertEqual(env.activeSpace?.id, currentSpaceID)
    }

    // MARK: - Another Space's tabs are never offered

    func test_aTabInAnotherSpaceIsNeverOffered() throws {
        openInOtherSpace()
        for query in ["reporting", "Quarterly Reporting", "reporting.example.com", "Other"] {
            let rows = results(query)
            XCTAssertNil(
                otherSpaceRow(in: rows),
                "\"\(query)\" offered a page from another Space:\n\(describe(rows))"
            )
        }
    }

    private func recordVisit(url: URL, title: String) async -> Bool {
        let profileID = env.createDefaultProfileIfNeeded()
        env.recordVisit(url: url, title: title, profileID: profileID, spaceID: currentSpaceID)
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if env.localHistoryCache.contains(where: { $0.url == url }) { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return false
    }

    func test_aPageOpenInAnotherSpaceIsStillOfferedAsHistoryThatOpensHere() async throws {
        let otherTabID = openInOtherSpace()
        let recorded = await recordVisit(url: pageURL, title: "Reporting Dashboard")
        XCTAssertTrue(recorded, "History never recorded the visit, so the assertion below would be vacuous.")

        let rows = results("reporting")
        XCTAssertNil(otherSpaceRow(in: rows), "The other Space's tab must not be offered:\n\(describe(rows))")
        let row = try XCTUnwrap(
            rows.first { if case .history = $0.kind { return true } else { return false } },
            "A previously visited page must still be offered as history:\n\(describe(rows))"
        )

        CommandBarActivation.activate(row, in: env)

        XCTAssertEqual(env.activeSpace?.id, currentSpaceID, "Choosing a history row must never move the user to another Space.")
        let active = try XCTUnwrap(env.activeTabID.flatMap { env.tab($0) })
        XCTAssertNotEqual(active.id, otherTabID)
        XCTAssertEqual(active.spaceID, currentSpaceID)
    }

    func test_returnOnATypedDomainOpenElsewhere_navigatesTheCurrentTabHere() throws {
        let otherTabID = env.openTab(url: URL(string: "https://example.com/path")!, in: otherSpaceID, activate: false)
        let currentTabID = env.openTab(url: URL(string: "https://orbit.example.org/start")!, in: currentSpaceID)
        env.commandBarMode = .editURL(env.tab(currentTabID)?.url)

        let rows = results("example.com")
        guard case .submitTypedText = CommandBarEngine.returnAction(results: rows, chosenRowID: nil, query: "example.com", instant: false) else {
            return XCTFail("Return with no row chosen must submit the typed text:\n\(describe(rows))")
        }
        let before = env.state.tabs.count
        XCTAssertTrue(CommandBarActivation.commitTypedText("example.com", siteEngine: nil, in: env, mode: env.commandBarMode))

        XCTAssertEqual(env.activeSpace?.id, currentSpaceID)
        XCTAssertEqual(env.activeTabID, currentTabID, "Return must load the typed address in the tab being edited.")
        XCTAssertEqual(env.state.tabs.count, before, "Editing the address must not open a tab.")
        XCTAssertEqual(env.tab(otherTabID)?.spaceID, otherSpaceID)
        XCTAssertEqual(env.tab(otherTabID)?.url.absoluteString, "https://example.com/path", "The other Space's tab must be left alone.")
    }
}
