import XCTest
import SwiftUI

@MainActor
final class CommandBarRankingTests: XCTestCase {

    // MARK: - 1. FuzzyMatcher ranking on realistic inputs

    func test_fuzzyMatcher_exactPrefixOutranksMidStringSubstring() {
        let prefixScore = try! XCTUnwrap(FuzzyMatcher.match(pattern: "git", in: "GitHub"))
        let midWordScore = try! XCTUnwrap(FuzzyMatcher.match(pattern: "git", in: "My Legitimate Site"))
        XCTAssertGreaterThan(
            prefixScore, midWordScore,
            "A prefix, word-boundary match for \"git\" should outscore the same letters buried inside \"Legitimate\"."
        )
    }

    func test_fuzzyMatcher_consecutiveRunOutranksScatteredSubsequence() {
        let consecutive = try! XCTUnwrap(FuzzyMatcher.match(pattern: "abc", in: "abcdef"))
        let scattered = try! XCTUnwrap(FuzzyMatcher.match(pattern: "abc", in: "aXbYcZ"))
        XCTAssertGreaterThan(consecutive, scattered)
    }

    func test_fuzzyMatcher_shorterHaystackOutranksLongerForSamePattern() {
        let short = try! XCTUnwrap(FuzzyMatcher.match(pattern: "orbit", in: "Orbit"))
        let long = try! XCTUnwrap(FuzzyMatcher.match(pattern: "orbit", in: "Orbit — A Very Long Page Title About Many Other Things Too"))
        XCTAssertGreaterThan(short, long)
    }

    func test_fuzzyMatcher_nonSubsequenceReturnsNil() {
        XCTAssertNil(FuzzyMatcher.match(pattern: "xyz", in: "abcdef"), "\"xyz\" is not a subsequence of \"abcdef\" and must not match.")
    }

    func test_fuzzyMatcher_caseInsensitive() {
        XCTAssertNotNil(FuzzyMatcher.match(pattern: "GIT", in: "github.com"))
        XCTAssertNotNil(FuzzyMatcher.match(pattern: "git", in: "GITHUB.COM"))
    }

    // MARK: - 2. Typed-URL vs search-query detection

    func test_detectTypedURL_bareDomainDetectedAsURL() {
        XCTAssertEqual(CommandBarEngine.detectTypedURL("example.com")?.absoluteString, "https://example.com")
        XCTAssertEqual(CommandBarEngine.detectTypedURL("sub.example.co.uk/path")?.absoluteString, "https://sub.example.co.uk/path")
    }

    func test_detectTypedURL_fullySchemedURLDetectedAsURL() {
        XCTAssertEqual(CommandBarEngine.detectTypedURL("https://www.google.com")?.absoluteString, "https://www.google.com")
        XCTAssertEqual(CommandBarEngine.detectTypedURL("file:///Users/me/file.txt")?.scheme, "file")
    }

    func test_detectTypedURL_localhostWithPortDetectedAsURL() {
        XCTAssertEqual(CommandBarEngine.detectTypedURL("localhost:3000")?.absoluteString, "http://localhost:3000")
        XCTAssertEqual(CommandBarEngine.detectTypedURL("localhost")?.absoluteString, "http://localhost")
    }

    func test_detectTypedURL_plainSearchPhraseIsNotAURL() {
        XCTAssertNil(CommandBarEngine.detectTypedURL("how to make pasta"), "A multi-word phrase with spaces must never be detected as a typed URL.")
        XCTAssertNil(CommandBarEngine.detectTypedURL("weather"), "A bare word with no dot and not \"localhost\" must not be detected as a typed URL.")
    }

    func test_results_typedDomainProducesTypedURLResultAheadOfEverythingElse() {
        let env = AppEnvironment()
        env.state.profiles = [Profile(name: "Personal")]
        let space = Space(name: "Personal", profileID: env.state.profiles[0].id)
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id

        let results = CommandBarEngine.results(query: "example.com", mode: .newTab, env: env, suggestions: [])
        guard case .typedURL(let url) = results.first?.kind else {
            XCTFail("Expected the top result for \"example.com\" to be a typedURL kind, got \(String(describing: results.first?.kind)).")
            return
        }
        XCTAssertEqual(url.absoluteString, "https://example.com")
    }

    func test_results_plainWordProducesSearchSuggestionNotTypedURL() {
        let env = AppEnvironment()
        env.state.profiles = [Profile(name: "Personal")]
        let space = Space(name: "Personal", profileID: env.state.profiles[0].id)
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id

        let results = CommandBarEngine.results(query: "recipes", mode: .newTab, env: env, suggestions: [])
        guard case .searchSuggestion(let text) = results.first?.kind else {
            XCTFail("Expected the top result for a plain word with no matching tab/history/favourite to be a searchSuggestion kind, got \(String(describing: results.first?.kind)).")
            return
        }
        XCTAssertEqual(text, "recipes")
    }

    // MARK: - 3. Selecting an open tab switches to it, never duplicates

    func test_activationIntent_openTabMapsToSwitchNeverNavigate() {
        let tabID = TabID()
        let intent = CommandResultKind.openTab(tabID).activationIntent
        guard case .switchToTab(let resolvedID) = intent else {
            XCTFail("CommandResultKind.openTab(_:).activationIntent must be .switchToTab, got \(intent) — this is exactly the regression spec §3.3 forbids (a duplicate new tab instead of switching).")
            return
        }
        XCTAssertEqual(resolvedID, tabID)
    }

    func test_activationIntent_pinnedTabAlsoMapsToSwitch() {
        let tabID = TabID()
        guard case .switchToTab(let resolvedID) = CommandResultKind.pinnedTab(tabID).activationIntent else {
            XCTFail("CommandResultKind.pinnedTab(_:).activationIntent must also be .switchToTab.")
            return
        }
        XCTAssertEqual(resolvedID, tabID)
    }

    func test_activationIntent_typedURLAndHistoryMapToNavigateNotSwitch() {
        let url = URL(string: "https://example.com")!
        guard case .navigate(let navigatedURL) = CommandResultKind.typedURL(url).activationIntent else {
            XCTFail("typedURL must map to .navigate.")
            return
        }
        XCTAssertEqual(navigatedURL, url)

        let entry = HistoryEntry(url: url, title: "Example", profileID: ProfileID())
        guard case .navigate(let historyURL) = CommandResultKind.history(entry).activationIntent else {
            XCTFail("history must map to .navigate, not .switchToTab — a history entry is not a live tab.")
            return
        }
        XCTAssertEqual(historyURL, url)
    }

    func test_results_matchingOpenTab_surfacesAsOpenTabKind_endToEnd() {
        let env = AppEnvironment()
        let profile = Profile(name: "Personal")
        env.state.profiles = [profile]
        let space = Space(name: "Personal", profileID: profile.id)
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id

        let tab = Tab(spaceID: space.id, section: .today, url: URL(string: "https://github.com/pulls")!, title: "GitHub - Pull Requests")
        env.state.tabs[tab.id] = tab

        let results = CommandBarEngine.results(query: "github", mode: .newTab, env: env, suggestions: [])

        guard let tabResult = results.first(where: { result in
            if case .openTab(let id) = result.kind { return id == tab.id }
            return false
        }) else {
            XCTFail("Expected an .openTab result for the matching open tab; results were: \(results.map(\.title))")
            return
        }

        guard case .switchToTab(let resolvedID) = tabResult.kind.activationIntent else {
            XCTFail("The open-tab result's activationIntent must be .switchToTab.")
            return
        }
        XCTAssertEqual(resolvedID, tab.id, "Activating this result must switch to the existing tab, never open a duplicate.")

        XCTAssertEqual(results.first?.id, tabResult.id, "The matching open tab should be the top-ranked result for a query that matches its title as a prefix.")
    }

    func test_results_editURLMode_excludesTheTabBeingEdited() {
        let env = AppEnvironment()
        let profile = Profile(name: "Personal")
        env.state.profiles = [profile]
        let space = Space(name: "Personal", profileID: profile.id)
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id

        let currentURL = URL(string: "https://github.com/pulls")!
        let tab = Tab(spaceID: space.id, section: .today, url: currentURL, title: "GitHub - Pull Requests")
        env.state.tabs[tab.id] = tab
        env.activeTabID = tab.id

        let results = CommandBarEngine.results(query: "github", mode: .editURL(currentURL), env: env, suggestions: [])
        let stillOffersSelfSwitch = results.contains { result in
            if case .openTab(let id) = result.kind { return id == tab.id }
            return false
        }
        XCTAssertFalse(stillOffersSelfSwitch, "In .editURL mode, the tab currently being edited must not appear as a \"switch to it\" result.")
    }

    // Clicking a tab's address and pressing Enter must navigate that tab, never switch to another one that happens to match what was typed.
    func test_results_editURLMode_leadsWithWhatWasTypedEvenWhenAnotherOpenTabMatches() {
        let env = AppEnvironment()
        let profile = Profile(name: "Personal")
        env.state.profiles = [profile]
        var space = Space(name: "Personal", profileID: profile.id)
        space.favorites = [Favorite(url: URL(string: "https://github.com/notifications")!, title: "GitHub Notifications")]
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id

        let current = Tab(spaceID: space.id, section: .today, url: URL(string: "https://example.com")!, title: "Example")
        let other = Tab(spaceID: space.id, section: .today, url: URL(string: "https://github.com/pulls")!, title: "GitHub Pull Requests")
        env.state.tabs[current.id] = current
        env.state.tabs[other.id] = other
        env.activeTabID = current.id

        let query = "github pull requests"
        let editing = CommandBarEngine.results(query: query, mode: .editURL(current.url), env: env, suggestions: [])
        guard case .searchSuggestion(let typed)? = editing.first?.kind else {
            return XCTFail("The first row while editing a URL must be what was typed, got \(String(describing: editing.first?.kind)).")
        }
        XCTAssertEqual(typed, query)
        XCTAssertTrue(
            editing.contains { if case .openTab(let id) = $0.kind { return id == other.id }; return false },
            "The matching tab is still offered, just never as the default."
        )

        let newTab = CommandBarEngine.results(query: query, mode: .newTab, env: env, suggestions: [])
        if case .openTab(let id)? = newTab.first?.kind {
            XCTAssertEqual(id, other.id, "Control: ⌘T keeps switching to a matching open tab first.")
        } else {
            XCTFail("Control: ⌘T should still lead with the matching open tab, got \(String(describing: newTab.first?.kind)).")
        }
    }

    func test_results_editURLMode_aTypedAddressLeadsOverAMatchingFavourite() {
        let env = AppEnvironment()
        let profile = Profile(name: "Personal")
        env.state.profiles = [profile]
        var space = Space(name: "Personal", profileID: profile.id)
        space.favorites = [Favorite(url: URL(string: "https://github.com/notifications")!, title: "github.com notifications")]
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id
        let current = Tab(spaceID: space.id, section: .today, url: URL(string: "https://example.com")!, title: "Example")
        env.state.tabs[current.id] = current
        env.activeTabID = current.id

        let results = CommandBarEngine.results(query: "github.com/notifications", mode: .editURL(current.url), env: env, suggestions: [])
        guard case .typedURL(let url)? = results.first?.kind else {
            return XCTFail("The first row must be the typed address, got \(String(describing: results.first?.kind)).")
        }
        XCTAssertEqual(url.absoluteString, "https://github.com/notifications")
    }

    func test_results_newTabMode_stillOffersAllOpenTabs() {
        let env = AppEnvironment()
        let profile = Profile(name: "Personal")
        env.state.profiles = [profile]
        let space = Space(name: "Personal", profileID: profile.id)
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id

        let tab = Tab(spaceID: space.id, section: .today, url: URL(string: "https://github.com/pulls")!, title: "GitHub - Pull Requests")
        env.state.tabs[tab.id] = tab
        env.activeTabID = tab.id

        let results = CommandBarEngine.results(query: "github", mode: .newTab, env: env, suggestions: [])
        let offersSwitch = results.contains { result in
            if case .openTab(let id) = result.kind { return id == tab.id }
            return false
        }
        XCTAssertTrue(offersSwitch, "In .newTab mode (Cmd+T), even the active tab should still be offered as a switch-to-it result.")
    }

    // MARK: - Blending sanity: tabs/history/favourites/actions in one ranked list

    func test_results_blendsOpenTabsHistoryFavoritesAndActionsInOneList() {
        let env = AppEnvironment()
        let profile = Profile(name: "Personal")
        env.state.profiles = [profile]
        var space = Space(name: "Personal", profileID: profile.id)
        space.favorites = [Favorite(url: URL(string: "https://gitea.example.com")!, title: "Gitea Self-Hosted")]
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id

        let tab = Tab(spaceID: space.id, section: .today, url: URL(string: "https://github.com/pulls")!, title: "GitHub - Pull Requests")
        env.state.tabs[tab.id] = tab

        env.historyEntries = [
            HistoryEntry(url: URL(string: "https://github.com")!, title: "GitHub", visitedAt: Date().addingTimeInterval(-3600), profileID: profile.id),
        ]

        let results = CommandBarEngine.results(query: "git", mode: .newTab, env: env, suggestions: [])

        let kinds = results.map(\.kind)
        XCTAssertTrue(kinds.contains { if case .openTab = $0 { return true }; return false }, "Expected the open tab to appear in the blended list.")
        XCTAssertTrue(kinds.contains { if case .history = $0 { return true }; return false }, "Expected the history entry to appear in the blended list.")
        XCTAssertTrue(kinds.contains { if case .favorite = $0 { return true }; return false }, "Expected the favourite (\"Gitea\") to appear in the blended list.")
        XCTAssertTrue(kinds.contains { if case .searchSuggestion = $0 { return true }; return false }, "Expected the literal \"search Google for git\" fallback to still be offered.")

        let tabIndex = results.firstIndex { if case .openTab = $0.kind { return true }; return false }
        let historyIndex = results.firstIndex { if case .history = $0.kind { return true }; return false }
        XCTAssertNotNil(tabIndex)
        XCTAssertNotNil(historyIndex)
        if let tabIndex, let historyIndex {
            XCTAssertLessThan(historyIndex, tabIndex, "A visited address leads an open tab that merely matches the text.")
        }
    }

    // MARK: - Addresses lead tabs

    private func makeTwoSpaceEnvironment() -> (env: AppEnvironment, profile: Profile, home: Space, other: Space) {
        let env = AppEnvironment()
        let profile = Profile(name: "Personal")
        env.state.profiles = [profile]
        let home = Space(name: "Home", profileID: profile.id)
        let other = Space(name: "Work", profileID: profile.id)
        env.state.spaces = [home, other]
        env.state.activeSpaceID = home.id
        return (env, profile, home, other)
    }

    func test_results_neverOfferATabFromAnotherSpace() {
        let (env, profile, _, other) = makeTwoSpaceEnvironment()
        let tab = Tab(spaceID: other.id, section: .today, url: URL(string: "https://github.com/pulls")!, title: "GitHub - Pull Requests")
        let pinned = Tab(spaceID: other.id, section: .pinned, url: URL(string: "https://work.example.com/board")!, title: "Work Board")
        env.state.tabs[tab.id] = tab
        env.state.tabs[pinned.id] = pinned
        env.historyEntries = [
            HistoryEntry(url: URL(string: "https://github.com")!, title: "GitHub", visitedAt: Date().addingTimeInterval(-3600), profileID: profile.id),
        ]

        // "Work" is the other space's exact name, which used to let its tab lead
        for query in ["github", "github.com/pulls", "pull requests", "work", "Work Board", "work.example.com"] {
            let results = CommandBarEngine.results(query: query, mode: .newTab, env: env, suggestions: [])
            let offered = results.compactMap { result -> TabID? in
                if case .switchToTab(let id) = result.kind.activationIntent { return id }
                return nil
            }
            let ids = Set(results.map(\.id))
            XCTAssertFalse(offered.contains(tab.id) || ids.contains("tab-\(tab.id)"), "\"\(query)\" offered another Space's tab; results were \(results.map(\.title))")
            XCTAssertFalse(offered.contains(pinned.id) || ids.contains("tab-\(pinned.id)"), "\"\(query)\" offered another Space's pinned tab; results were \(results.map(\.title))")
        }

        let github = CommandBarEngine.results(query: "github", mode: .newTab, env: env, suggestions: [])
        XCTAssertTrue(github.contains { if case .history = $0.kind { return true }; return false }, "history for a plain address is still offered; it opens here")
    }

    func test_results_neverOfferAFavouriteFromAnotherSpace() {
        let env = AppEnvironment()
        let personal = Profile(name: "Personal")
        let work = Profile(name: "Work")
        env.state.profiles = [personal, work]
        let home = Space(name: "Home", profileID: personal.id)
        var office = Space(name: "Office", profileID: work.id)
        let elsewhere = Favorite(url: URL(string: "https://intranet.example.com")!, title: "Intranet")
        office.favorites = [elsewhere]
        env.state.spaces = [home, office]
        env.state.activeSpaceID = home.id

        let results = CommandBarEngine.results(query: "intranet", mode: .newTab, env: env, suggestions: [])

        XCTAssertFalse(
            results.contains { if case .favorite(let favorite) = $0.kind { return favorite.id == elsewhere.id }; return false },
            "a favourite that lives only in another Space was offered; results were \(results.map(\.title))"
        )
    }

    func test_results_anOpenTabInThisSpaceStillFollowsTheSiteRoot() {
        let (env, profile, home, _) = makeTwoSpaceEnvironment()
        let tab = Tab(spaceID: home.id, section: .today, url: URL(string: "https://github.com/pulls")!, title: "GitHub - Pull Requests")
        env.state.tabs[tab.id] = tab
        env.historyEntries = [
            HistoryEntry(url: URL(string: "https://github.com")!, title: "GitHub", visitedAt: Date().addingTimeInterval(-3600), profileID: profile.id),
        ]

        let results = CommandBarEngine.results(query: "github", mode: .newTab, env: env, suggestions: [])

        let tabIndex = results.firstIndex { if case .openTab = $0.kind { return true }; return false }
        let historyIndex = results.firstIndex { if case .history = $0.kind { return true }; return false }
        XCTAssertNotNil(tabIndex)
        XCTAssertNotNil(historyIndex)
        if let tabIndex, let historyIndex {
            XCTAssertLessThan(historyIndex, tabIndex)
        }
    }

    // MARK: - Opened from the tab switcher

    func test_openedFromTheTabSwitcher_openTabsLeadEverythingElse() {
        let (env, profile, home, _) = makeTwoSpaceEnvironment()
        let tabs = (0..<6).map { index in
            Tab(spaceID: home.id, section: .today, url: URL(string: "https://github.com/pulls/\(index)")!, title: "GitHub pull \(index)")
        }
        for tab in tabs { env.state.tabs[tab.id] = tab }
        env.historyEntries = [
            HistoryEntry(url: URL(string: "https://github.com")!, title: "GitHub", visitCount: 40, profileID: profile.id, wasTyped: true),
        ]
        func isTab(_ result: CommandResult) -> Bool { if case .openTab = result.kind { return true }; return false }

        let results = CommandBarEngine.results(query: "github", mode: .findingTab(typing: "github", blankPane: nil), env: env, suggestions: ["github desktop"])
        XCTAssertTrue(results.prefix(6).allSatisfy(isTab), "every matching open tab leads; got \(results.map(\.title))")
        XCTAssertEqual(results.filter(isTab).count, 6)
        guard results.count > 6, case .searchSuggestion("github") = results[6].kind else {
            return XCTFail("the typed text follows the tabs; got \(results.map(\.title))")
        }

        let switcher = CommandBarMode.findingTab(typing: "github", blankPane: nil)
        let leading = CommandBarEngine.leadingTabRowID(in: results, query: "github", mode: switcher)
        XCTAssertEqual(leading, results.first?.id)
        guard case .activate(let row, _) = CommandBarEngine.returnAction(results: results, chosenRowID: leading, query: "github", instant: false) else {
            return XCTFail("Return switches to the first matching tab")
        }
        XCTAssertEqual(row.id, results.first?.id)
        XCTAssertNil(CommandBarEngine.leadingTabRowID(in: results, query: "github", mode: .newTab))
        XCTAssertNil(CommandBarEngine.leadingTabRowID(in: results, query: " ", mode: switcher))

        let ordinary = CommandBarEngine.results(query: "github", mode: .newTab, env: env, suggestions: [])
        XCTAssertFalse(ordinary.first.map(isTab) ?? true, "an ordinary bar keeps its own order")
    }

    func test_openedFromTheTabSwitcherWithNothingTyped_listsTheOtherOpenTabsFirst() {
        let (env, _, home, other) = makeTwoSpaceEnvironment()
        var recent = Tab(spaceID: home.id, section: .today, url: URL(string: "https://recent.example")!, title: "Recent")
        recent.lastAccessedAt = Date()
        var older = Tab(spaceID: home.id, section: .today, url: URL(string: "https://older.example")!, title: "Older")
        older.lastAccessedAt = Date().addingTimeInterval(-600)
        let current = Tab(spaceID: home.id, section: .today, url: URL(string: "https://current.example")!, title: "Current")
        let elsewhere = Tab(spaceID: other.id, section: .today, url: URL(string: "https://elsewhere.example")!, title: "Elsewhere")
        for tab in [recent, older, current, elsewhere] { env.state.tabs[tab.id] = tab }
        env.activeTabID = current.id

        let results = CommandBarEngine.results(query: "", mode: .findingTab(typing: "", blankPane: nil), env: env, suggestions: [])
        XCTAssertEqual(results.prefix(2).map(\.title), ["Recent", "Older"])
        XCTAssertFalse(results.contains { $0.title == "Current" || $0.title == "Elsewhere" })
    }

    // MARK: - Return submits what was typed

    func test_return_typedDomainOpenInAnotherSpace_navigatesToTheTypedDomain() {
        let (env, _, _, other) = makeTwoSpaceEnvironment()
        let elsewhere = Tab(spaceID: other.id, section: .today, url: URL(string: "https://example.com/path")!, title: "Example Path")
        env.state.tabs[elsewhere.id] = elsewhere

        for mode in [CommandBarMode.newTab, .editURL(URL(string: "https://orbit.example.org/start")!)] {
            let results = CommandBarEngine.results(query: "example.com", mode: mode, env: env, suggestions: [])
            guard case .submitTypedText = CommandBarEngine.returnAction(results: results, chosenRowID: nil, query: "example.com", instant: false) else {
                XCTFail("Return with no row chosen must submit the typed text in \(mode); results were \(results.map(\.title))")
                continue
            }
        }
        XCTAssertEqual(CommandBarEngine.typedTextDestination("example.com", searchEngine: .fallback)?.absoluteString, "https://example.com")
    }

    func test_return_typedDomainNeverTakesAMatchingTabOrHistoryRowThatRanksFirst() {
        let (env, profile, home, _) = makeTwoSpaceEnvironment()
        let local = Tab(spaceID: home.id, section: .today, url: URL(string: "https://github.com/pulls")!, title: "GitHub - Pull Requests")
        env.state.tabs[local.id] = local
        env.historyEntries = [
            HistoryEntry(url: URL(string: "https://github.com/notifications")!, title: "Notifications", visitCount: 40, profileID: profile.id, wasTyped: true),
        ]

        for query in ["github", "github.co", "git"] {
            let results = CommandBarEngine.results(query: query, mode: .newTab, env: env, suggestions: [])
            guard case .submitTypedText = CommandBarEngine.returnAction(results: results, chosenRowID: nil, query: query, instant: false) else {
                XCTFail("Return on \"\(query)\" ran a row the user never chose; results were \(results.map(\.title))")
                continue
            }
        }
    }

    func test_return_searchPhrase_searchesWithTheConfiguredEngine() {
        let (env, _, _, _) = makeTwoSpaceEnvironment()
        let results = CommandBarEngine.results(query: "how to make pasta", mode: .newTab, env: env, suggestions: ["how to make pasta dough"])
        guard case .submitTypedText = CommandBarEngine.returnAction(results: results, chosenRowID: nil, query: "how to make pasta", instant: false) else {
            return XCTFail("a search phrase must submit as typed")
        }
        XCTAssertEqual(
            CommandBarEngine.typedTextDestination("how to make pasta", searchEngine: .fallback),
            SearchEngine.fallback.searchURL(for: "how to make pasta")
        )
        XCTAssertNil(CommandBarEngine.typedTextDestination("   ", searchEngine: .fallback))
    }

    func test_return_runsARowTheUserChose() throws {
        let (env, profile, home, _) = makeTwoSpaceEnvironment()
        let local = Tab(spaceID: home.id, section: .today, url: URL(string: "https://example.com/path")!, title: "Example Path")
        env.state.tabs[local.id] = local
        env.historyEntries = [
            HistoryEntry(url: URL(string: "https://example.com/docs")!, title: "Example Docs", profileID: profile.id),
        ]
        let results = CommandBarEngine.results(query: "example", mode: .newTab, env: env, suggestions: [])

        let tabRow = try XCTUnwrap(results.first { if case .openTab = $0.kind { return true }; return false })
        guard case .activate(let chosen, let instant) = CommandBarEngine.returnAction(results: results, chosenRowID: tabRow.id, query: "example", instant: false) else {
            return XCTFail("a chosen row must run")
        }
        XCTAssertEqual(chosen.id, tabRow.id)
        XCTAssertFalse(instant)
        guard case .switchToTab(let id) = chosen.kind.activationIntent else { return XCTFail("the chosen tab row must switch to its tab") }
        XCTAssertEqual(id, local.id)

        let historyRow = try XCTUnwrap(results.first { if case .history = $0.kind { return true }; return false })
        guard case .activate(let chosenHistory, _) = CommandBarEngine.returnAction(results: results, chosenRowID: historyRow.id, query: "example", instant: false) else {
            return XCTFail("a chosen history row must run")
        }
        XCTAssertEqual(chosenHistory.id, historyRow.id)
    }

    func test_return_aChosenRowThatLeftTheListFallsBackToTheTypedText() {
        let (env, _, _, _) = makeTwoSpaceEnvironment()
        let results = CommandBarEngine.results(query: "example.com", mode: .newTab, env: env, suggestions: [])
        guard case .submitTypedText = CommandBarEngine.returnAction(results: results, chosenRowID: "tab-gone", query: "example.com", instant: false) else {
            return XCTFail("a chosen row that is no longer listed must not be replaced by whatever ranks first")
        }
    }

    func test_return_shiftReturnStillInstantOpensTheTypedTextsOwnRow() throws {
        let instantURL = URL(string: "https://example.com/instant")!
        let verbatim = CommandResult(id: "search-pasta", kind: .searchSuggestion("pasta"), title: "pasta", symbolName: "magnifyingglass", score: 15, instantOpenURL: instantURL)
        let history = CommandResult(id: "hist-1", kind: .history(HistoryEntry(url: URL(string: "https://pasta.example.com")!, title: "Pasta", profileID: UUID())), title: "Pasta", symbolName: "clock", score: 90)
        guard case .activate(let row, let instant) = CommandBarEngine.returnAction(results: [history, verbatim], chosenRowID: nil, query: "pasta", instant: true) else {
            return XCTFail("shift-return must instant-open the typed text's row")
        }
        XCTAssertEqual(row.id, verbatim.id)
        XCTAssertTrue(instant)
        guard case .submitTypedText = CommandBarEngine.returnAction(results: [history, verbatim], chosenRowID: nil, query: "pasta", instant: false) else {
            return XCTFail("plain return must submit the typed text")
        }
    }

    func test_defaultRowIndex_isTheTypedTextsRowWhereverRankingPutsIt() {
        let verbatim = CommandResult(id: "search-x", kind: .searchSuggestion("x"), title: "x", symbolName: "magnifyingglass", score: 15)
        let root = CommandResult(id: "site-root-x.com", kind: .history(HistoryEntry(url: URL(string: "https://x.com")!, title: "x.com", profileID: UUID())), title: "x.com", symbolName: "globe", score: 90)
        XCTAssertEqual(CommandBarEngine.defaultRowIndex(in: [root, verbatim], query: "x"), 1)
        XCTAssertEqual(CommandBarEngine.defaultRowIndex(in: [], query: "x"), 0)
    }

    // MARK: - Relevance: a subsequence in a long URL is not a match

    func test_matcher_substringStrictnessRejectsAScatteredSubsequenceInALongURL() {
        let url = "https://www.youtube.com/watch?v=xKiwqxlWkQI"

        XCTAssertNotNil(
            FuzzyMatcher.matchQuery("wiki", in: [url], strictness: .subsequence),
            "Precondition: w-i-k-i really can be threaded through this URL's characters, which is the whole defect."
        )
        XCTAssertNil(
            FuzzyMatcher.matchQuery("wiki", in: [url], strictness: .substring),
            "\"wiki\" appears nowhere in this URL as text; a page like this must not be offered for that query."
        )
    }

    func test_matcher_substringStrictnessStillMatchesRealContent() {
        let fields = ["Wikipedia, the free encyclopedia", "https://en.wikipedia.org/wiki/Main_Page", "wikipedia.org"]
        XCTAssertNotNil(FuzzyMatcher.matchQuery("wiki", in: fields, strictness: .substring))
        XCTAssertNotNil(
            FuzzyMatcher.matchQuery("free wikipedia", in: fields, strictness: .substring),
            "Terms in any order, across any field, is still the rule — strictness governs how literally each term must appear, not where."
        )
        XCTAssertNil(
            FuzzyMatcher.matchQuery("wikipedia kubernetes", in: fields, strictness: .substring),
            "AND across terms is unchanged."
        )
    }

    func test_results_openTabMatchingOnlyAsAScatteredSubsequenceIsNotOffered() {
        let env = AppEnvironment()
        let profile = Profile(name: "Personal")
        env.state.profiles = [profile]
        let space = Space(name: "Personal", profileID: profile.id)
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id

        let irrelevant = Tab(spaceID: space.id, section: .today, url: URL(string: "https://www.youtube.com/watch?v=xKiwqxlWkQI")!, title: "Yaeji - With a Hammer")
        env.state.tabs[irrelevant.id] = irrelevant

        let results = CommandBarEngine.results(query: "wiki", mode: .newTab, env: env, suggestions: [])
        let offersIrrelevantTab = results.contains { result in
            if case .openTab(let id) = result.kind { return id == irrelevant.id }
            return false
        }
        XCTAssertFalse(
            offersIrrelevantTab,
            "A tab whose title and URL contain \"wiki\" only as a scattered subsequence must not be offered — it was, and with a +30 open-tab bonus on top."
        )
    }

    func test_results_actionsStillMatchFuzzily() {
        let env = AppEnvironment()
        let profile = Profile(name: "Personal")
        env.state.profiles = [profile]
        let space = Space(name: "Personal", profileID: profile.id)
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id

        let results = CommandBarEngine.results(query: "tglsdbr", mode: .newTab, env: env, suggestions: [])
        let offersToggleSidebar = results.contains { result in
            if case .action(let action) = result.kind { return action.id == "toggle-sidebar" }
            return false
        }
        XCTAssertTrue(offersToggleSidebar, "An abbreviation must still reach an Action; results were: \(results.map(\.title))")
    }

    func test_results_historyRowsAreBudgeted() {
        let env = AppEnvironment()
        let profile = Profile(name: "Personal")
        env.state.profiles = [profile]
        let space = Space(name: "Personal", profileID: profile.id)
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id

        env.historyEntries = (1...30).map { index in
            HistoryEntry(
                url: URL(string: "https://en.wikipedia.org/wiki/Article_\(index)")!,
                title: "Wikipedia — Article \(index)",
                visitedAt: Date().addingTimeInterval(-Double(index) * 60),
                visitCount: index,
                profileID: profile.id
            )
        }

        let results = CommandBarEngine.results(query: "wikipedia", mode: .newTab, env: env, suggestions: [])
        let historyRows = results.filter { if case .history = $0.kind { return true }; return false }
        XCTAssertEqual(historyRows.count, 8, "Thirty matching history entries produced \(historyRows.count) rows; the list shows about ten in total.")

        let dropped = historyRows.contains { $0.title == "Wikipedia — Article 30" }
        XCTAssertTrue(dropped, "Article 30 is the most-visited entry and must survive the budget: \(historyRows.map(\.title))")
    }

    // MARK: - The verbatim row is always offered

    func test_results_verbatimSearchRowIsOfferedInTheTopTwo_evenBuriedInMatchingHistory() {
        let env = AppEnvironment()
        let profile = Profile(name: "Personal")
        env.state.profiles = [profile]
        var space = Space(name: "Personal", profileID: profile.id)
        space.favorites = [Favorite(url: URL(string: "https://en.wikipedia.org/wiki/Main_Page")!, title: "Wikipedia, the free encyclopedia")]
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id

        let tab = Tab(spaceID: space.id, section: .today, url: URL(string: "https://en.wikipedia.org/wiki/Orbit")!, title: "Wikipedia — Orbit")
        env.state.tabs[tab.id] = tab

        env.historyEntries = (1...12).map { index in
            HistoryEntry(
                url: URL(string: "https://en.wikipedia.org/wiki/Article_\(index)")!,
                title: "Wikipedia — Article \(index)",
                visitedAt: Date().addingTimeInterval(-60),
                visitCount: 50,
                profileID: profile.id,
                wasTyped: true
            )
        }

        let results = CommandBarEngine.results(query: "wikipedia", mode: .newTab, env: env, suggestions: [])

        guard let verbatimIndex = results.firstIndex(where: { result in
            if case .searchSuggestion(let text) = result.kind { return text == "wikipedia" }
            return false
        }) else {
            XCTFail("The \"search for exactly what I typed\" row must be offered; results were: \(results.map(\.title))")
            return
        }
        XCTAssertLessThanOrEqual(
            verbatimIndex, 1,
            "The verbatim row must be reserved rank 0 or 1 so it is always visible without scrolling — it was at \(verbatimIndex) of \(results.count)."
        )

        switch results.first?.kind {
        case .history, .favorite, .searchSuggestion:
            break
        default:
            XCTFail("An address must lead the open tab that merely matches, got \(String(describing: results.first?.kind)).")
        }
        let firstTab = results.firstIndex { if case .openTab = $0.kind { return true }; return false }
        let firstAddress = results.firstIndex { result in
            switch result.kind {
            case .history, .favorite: return true
            default: return false
            }
        }
        if let firstTab, let firstAddress {
            XCTAssertLessThan(firstAddress, firstTab, "the open tab follows the addresses the user has been to")
        }
    }

    func test_results_verbatimTypedURLKeepsRankZeroRatherThanBeingPushedToOne() {
        let env = AppEnvironment()
        let profile = Profile(name: "Personal")
        env.state.profiles = [profile]
        let space = Space(name: "Personal", profileID: profile.id)
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id

        let tab = Tab(spaceID: space.id, section: .today, url: URL(string: "https://example.com/deep/page")!, title: "Example Domain")
        env.state.tabs[tab.id] = tab

        let results = CommandBarEngine.results(query: "example.com", mode: .newTab, env: env, suggestions: [])
        guard case .typedURL = results.first?.kind else {
            XCTFail("A typed address must stay the top result, got \(String(describing: results.first?.kind)).")
            return
        }
    }

    func test_results_chatGPTAskRowStaysDirectlyBelowTheVerbatimRow() {
        let env = AppEnvironment()
        let profile = Profile(name: "Personal")
        env.state.profiles = [profile]
        let space = Space(name: "Personal", profileID: profile.id)
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id

        let tab = Tab(spaceID: space.id, section: .today, url: URL(string: "https://en.wikipedia.org/wiki/Orbit")!, title: "Wikipedia — Orbit")
        env.state.tabs[tab.id] = tab
        env.historyEntries = (1...6).map { index in
            HistoryEntry(
                url: URL(string: "https://en.wikipedia.org/wiki/Article_\(index)")!,
                title: "Wikipedia — Article \(index)",
                visitedAt: Date().addingTimeInterval(-60),
                visitCount: 50,
                profileID: profile.id,
                wasTyped: true
            )
        }

        let results = CommandBarEngine.results(
            query: "wikipedia", mode: .newTab, env: env, suggestions: [],
            isChatGPTCommandBarAvailable: true
        )

        let verbatimIndex = results.firstIndex { result in
            if case .searchSuggestion(let text) = result.kind { return text == "wikipedia" }
            return false
        }
        let askIndex = results.firstIndex { if case .chatGPTAsk = $0.kind { return true }; return false }
        XCTAssertNotNil(verbatimIndex, "Expected the verbatim row.")
        XCTAssertNotNil(askIndex, "Expected an .chatGPTAsk row when the feature is available.")
        if let verbatimIndex, let askIndex {
            XCTAssertEqual(askIndex, verbatimIndex + 1, "The Ask ChatGPT row must sit directly below the verbatim row.")
        }
    }

    // MARK: - RelativeTimeFormatter (the history row's dim secondary line)

    func test_relativeTime_justNowForVeryRecent() {
        let now = Date()
        XCTAssertEqual(CommandBarRelativeTime.string(from: now.addingTimeInterval(-5), relativeTo: now), "Just now")
    }

    func test_relativeTime_minutesAgo() {
        let now = Date()
        XCTAssertEqual(CommandBarRelativeTime.string(from: now.addingTimeInterval(-18 * 60), relativeTo: now), "18 minutes ago")
        XCTAssertEqual(CommandBarRelativeTime.string(from: now.addingTimeInterval(-60), relativeTo: now), "1 minute ago")
    }

    func test_relativeTime_hoursAgo() {
        let now = Date()
        XCTAssertEqual(CommandBarRelativeTime.string(from: now.addingTimeInterval(-3 * 3600), relativeTo: now), "3 hours ago")
        XCTAssertEqual(CommandBarRelativeTime.string(from: now.addingTimeInterval(-3600), relativeTo: now), "1 hour ago")
    }

    // MARK: - Partial domains: the known-TLD gate (Chromium's has_known_tld, autocomplete_input.cc)

    func test_detectTypedURL_knownTLDTable() {
        let cases: [(input: String, isURL: Bool, reason: String)] = [
            ("google.c", false, "\".c\" is not a registered TLD; this is the reported defect."),
            ("google.co", true, "\".co\" is a real ccTLD (Colombia), unlike \".c\"."),
            ("example.com", true, "\".com\" is a known TLD."),
            ("sub.example.co.uk/path", true, "\".uk\" is a known ccTLD regardless of subdomain depth."),
            ("java.awt.event", false, "\"event\" is not a TLD; this is Chromium's own textbook false-positive to avoid."),
            ("weather", false, "No dot at all."),
            ("192.168.1.1", true, "A fully-dotted IPv4 quad is navigable independent of the known-TLD table."),
            ("999.999.999.999", false, "Digits that fail the 0–255 octet range are not a real IP, and \"999\" is not a TLD either."),
        ]
        for testCase in cases {
            let detected = CommandBarEngine.detectTypedURL(testCase.input) != nil
            XCTAssertEqual(detected, testCase.isURL, "\(testCase.input): \(testCase.reason)")
        }
    }

    func test_results_partialDomainWithTypedHistoryMatchNavigatesToTheFullDomainNotTheLiteralText() {
        let env = AppEnvironment()
        let profile = Profile(name: "Personal")
        env.state.profiles = [profile]
        let space = Space(name: "Personal", profileID: profile.id)
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id

        env.historyEntries = [
            HistoryEntry(
                url: URL(string: "https://google.com")!,
                title: "Google",
                visitedAt: Date().addingTimeInterval(-3600),
                visitCount: 12,
                profileID: profile.id,
                wasTyped: true
            ),
        ]

        let results = CommandBarEngine.results(query: "google.c", mode: .newTab, env: env, suggestions: [])

        guard let top = results.first else {
            XCTFail("\"google.c\" produced no rows at all.")
            return
        }
        guard case .navigate(let url) = top.kind.activationIntent else {
            XCTFail("Expected the top (and Enter-activated) row for \"google.c\" to navigate, got \(top.kind.activationIntent).")
            return
        }
        XCTAssertEqual(url.host(), "google.com", "\"google.c\" with google.com in history must complete to google.com, not stop at the literal typed text.")
        XCTAssertNotEqual(url.absoluteString, "https://google.c", "Must not navigate to the bogus, never-visited \"google.c\" domain.")
    }

    func test_results_partialDomainWithNoHistoryFallsBackToSearchingTheLiteralText() {
        let env = AppEnvironment()
        let profile = Profile(name: "Personal")
        env.state.profiles = [profile]
        let space = Space(name: "Personal", profileID: profile.id)
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id

        let results = CommandBarEngine.results(query: "google.c", mode: .newTab, env: env, suggestions: [])

        guard case .searchSuggestion(let text) = results.first?.kind else {
            XCTFail("With no history for \"google.c\", the documented choice is to search the literal text, not guess a destination; got \(String(describing: results.first?.kind)).")
            return
        }
        XCTAssertEqual(text, "google.c")
    }

    func test_results_multiWordPhraseAlwaysSearchesEvenWithADomainLikeWord() {
        let env = AppEnvironment()
        let profile = Profile(name: "Personal")
        env.state.profiles = [profile]
        let space = Space(name: "Personal", profileID: profile.id)
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id

        let results = CommandBarEngine.results(query: "visit example.com today", mode: .newTab, env: env, suggestions: [])
        guard case .searchGoogle = results.first?.kind.activationIntent else {
            XCTFail("A multi-word query must search, even when a word inside it looks like a domain; got \(String(describing: results.first?.kind)).")
            return
        }
    }

    func test_results_localhostWithPortStillNavigates_endToEnd() {
        let env = AppEnvironment()
        let profile = Profile(name: "Personal")
        env.state.profiles = [profile]
        let space = Space(name: "Personal", profileID: profile.id)
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id

        let results = CommandBarEngine.results(query: "localhost:3000", mode: .newTab, env: env, suggestions: [])
        guard case .navigate(let url) = results.first?.kind.activationIntent else {
            XCTFail("Expected \"localhost:3000\" to navigate, got \(String(describing: results.first?.kind)).")
            return
        }
        XCTAssertEqual(url.absoluteString, "http://localhost:3000")
    }

    func test_results_aTypedAddressLeadsHistoryThatOnlyContainsIt() {
        let env = AppEnvironment()
        let profile = Profile(name: "Personal")
        env.state.profiles = [profile]
        let space = Space(name: "Personal", profileID: profile.id)
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id
        env.historyEntries = [
            HistoryEntry(url: URL(string: "https://www.google.com/search?q=localhost:3000?time%3D19:00")!, title: "localhost:3000?time=19:00 - Google Search", visitedAt: Date().addingTimeInterval(-60), visitCount: 40, profileID: profile.id, wasTyped: true),
            HistoryEntry(url: URL(string: "http://localhost:3000/")!, title: "Next app", visitedAt: Date().addingTimeInterval(-60), visitCount: 200, profileID: profile.id, wasTyped: true),
        ]

        let results = CommandBarEngine.results(query: "localhost:3000", mode: .newTab, env: env, suggestions: [])

        guard case .typedURL(let url) = results.first?.kind else {
            XCTFail("What was typed must lead; results were \(results.map(\.title))")
            return
        }
        XCTAssertEqual(url.absoluteString, "http://localhost:3000")
        XCTAssertFalse(results.contains { result in
            if case .history(let entry) = result.kind { return entry.url.host() == "localhost" }
            return false
        }, "the history entry for the typed page itself only repeats the first row")
    }

    func test_results_aTypedFullDomainLeadsAFrecentDeepPageOnThatSite() {
        let env = AppEnvironment()
        let profile = Profile(name: "Personal")
        env.state.profiles = [profile]
        let space = Space(name: "Personal", profileID: profile.id)
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id
        env.historyEntries = [
            HistoryEntry(url: URL(string: "https://stackoverflow.com/questions/1/stackoverflow-com-tips")!, title: "stackoverflow.com tips", visitedAt: Date().addingTimeInterval(-30), visitCount: 500, profileID: profile.id, wasTyped: true),
        ]

        let results = CommandBarEngine.results(query: "stackoverflow.com", mode: .newTab, env: env, suggestions: [])

        guard case .typedURL = results.first?.kind else {
            XCTFail("The typed address must lead; results were \(results.map(\.title))")
            return
        }
    }

    // Ranking only: results.first is the top-ranked row the user can arrow or click to. Return does not follow it (see the Return section below).
    func test_results_topRankedRow_forThePartialDomainCases() {
        let withHistory = AppEnvironment()
        let profile = Profile(name: "Personal")
        withHistory.state.profiles = [profile]
        let space = Space(name: "Personal", profileID: profile.id)
        withHistory.state.spaces = [space]
        withHistory.state.activeSpaceID = space.id
        withHistory.historyEntries = [
            HistoryEntry(url: URL(string: "https://google.com")!, title: "Google", visitCount: 5, profileID: profile.id, wasTyped: true),
        ]
        let withHistoryResults = CommandBarEngine.results(query: "google.c", mode: .newTab, env: withHistory, suggestions: [])
        guard case .navigate(let url) = withHistoryResults.first?.kind.activationIntent else {
            XCTFail("Expected the top row to navigate; got \(String(describing: withHistoryResults.first?.kind)).")
            return
        }
        XCTAssertEqual(url.host(), "google.com")

        let withoutHistory = AppEnvironment()
        withoutHistory.state.profiles = [profile]
        withoutHistory.state.spaces = [space]
        withoutHistory.state.activeSpaceID = space.id
        let withoutHistoryResults = CommandBarEngine.results(query: "google.c", mode: .newTab, env: withoutHistory, suggestions: [])
        guard case .searchGoogle(let text) = withoutHistoryResults.first?.kind.activationIntent else {
            XCTFail("Expected the top row to search; got \(String(describing: withoutHistoryResults.first?.kind)).")
            return
        }
        XCTAssertEqual(text, "google.c")
    }

    // MARK: - A site the text names leads with its root URL, not a deep history page

    private func makeEnvironment(history: (ProfileID) -> [HistoryEntry]) -> AppEnvironment {
        let env = AppEnvironment()
        let profile = Profile(name: "Personal")
        env.state.profiles = [profile]
        let space = Space(name: "Personal", profileID: profile.id)
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id
        env.historyEntries = history(profile.id)
        return env
    }

    private func historyURLs(in results: [CommandResult]) -> [String] {
        results.compactMap { result in
            if case .history(let entry) = result.kind { return entry.url.absoluteString }
            return nil
        }
    }

    func test_results_partialSiteNameLeadsWithTheSiteRootEvenWhenADeepPageIsTheMostRecentVisit() {
        let env = makeEnvironment { profileID in
            [
                HistoryEntry(
                    url: URL(string: "https://x.com/someuser/status/123")!, title: "someuser on X: a post",
                    visitedAt: Date().addingTimeInterval(-60), visitCount: 9, profileID: profileID, wasTyped: true
                ),
                HistoryEntry(
                    url: URL(string: "https://x.com/home")!, title: "Home / X",
                    visitedAt: Date().addingTimeInterval(-86_400), visitCount: 2, profileID: profileID
                ),
            ]
        }

        let results = CommandBarEngine.results(query: "x", mode: .newTab, env: env, suggestions: [])

        guard case .navigate(let url)? = results.first?.kind.activationIntent else {
            return XCTFail("Enter on \"x\" must navigate to the site, got \(String(describing: results.first?.kind)); rows: \(results.map(\.title))")
        }
        XCTAssertEqual(url.absoluteString, "https://x.com", "The first row must be the bare site root, with no path, query or fragment.")

        let urls = historyURLs(in: results)
        XCTAssertEqual(urls.first, "https://x.com")
        guard let deepIndex = urls.firstIndex(of: "https://x.com/someuser/status/123"),
              let homeIndex = urls.firstIndex(of: "https://x.com/home") else {
            return XCTFail("The deeper history rows must still be offered below the root; got \(urls)")
        }
        XCTAssertLessThan(0, deepIndex)
        XCTAssertLessThan(deepIndex, homeIndex, "Deeper entries keep their normal frecency order (the recent, frequent post before /home).")
    }

    func test_results_siteRootAlreadyInHistoryIsPromotedNotDuplicated() {
        let env = makeEnvironment { profileID in
            [
                HistoryEntry(
                    url: URL(string: "https://x.com/home")!, title: "Home / X",
                    visitedAt: Date().addingTimeInterval(-60), visitCount: 30, profileID: profileID, wasTyped: true
                ),
                HistoryEntry(url: URL(string: "https://x.com")!, title: "X", visitedAt: Date().addingTimeInterval(-7 * 86_400), visitCount: 1, profileID: profileID),
            ]
        }

        let results = CommandBarEngine.results(query: "x", mode: .newTab, env: env, suggestions: [])

        let urls = historyURLs(in: results)
        XCTAssertEqual(urls.first, "https://x.com", "A root already in history must lead, above the busier /home page.")
        XCTAssertEqual(urls.filter { $0 == "https://x.com" }.count, 1, "The root must appear once, not as both a history row and a synthesised one; got \(urls)")
        XCTAssertTrue(urls.contains("https://x.com/home"))
    }

    func test_results_exactSiteNameLeadsOverAMoreFrecentSiteThatOnlyContainsTheText() {
        let env = makeEnvironment { profileID in
            [
                HistoryEntry(
                    url: URL(string: "https://xkcd.com")!, title: "xkcd",
                    visitedAt: Date().addingTimeInterval(-60), visitCount: 200, profileID: profileID, wasTyped: true
                ),
                HistoryEntry(url: URL(string: "https://x.com/someuser")!, title: "someuser / X", visitedAt: Date().addingTimeInterval(-3 * 86_400), visitCount: 3, profileID: profileID),
            ]
        }

        let results = CommandBarEngine.results(query: "x", mode: .newTab, env: env, suggestions: [])

        XCTAssertEqual(historyURLs(in: results).first, "https://x.com", "Typing exactly \"x\" names x.com; xkcd.com merely contains the letter.")
    }

    func test_results_textThatOnlyAppearsInAPageTitleDoesNotPromoteASiteRoot() {
        let env = makeEnvironment { profileID in
            [
                HistoryEntry(url: URL(string: "https://news.example.org/topics/orbits")!, title: "Orbits explained", visitCount: 4, profileID: profileID),
            ]
        }

        let results = CommandBarEngine.results(query: "explained", mode: .newTab, env: env, suggestions: [])

        let urls = historyURLs(in: results)
        XCTAssertEqual(urls, ["https://news.example.org/topics/orbits"], "No host named \"explained\", so no root row may be invented; got \(urls)")
    }

    func test_results_aPageThatOnlyMatchesThroughItsURLPathNeverLeadsOverWhatWasTyped() {
        let env = makeEnvironment { profileID in
            [
                // "x" appears only in the path. Neither the title nor the host has anything to do with it.
                HistoryEntry(
                    url: URL(string: "https://github.com/x/a")!, title: "GitHub",
                    visitedAt: Date().addingTimeInterval(-60), visitCount: 30, profileID: profileID, wasTyped: true
                ),
            ]
        }

        let results = CommandBarEngine.results(query: "x", mode: .newTab, env: env, suggestions: [])

        guard case .searchSuggestion(let text)? = results.first?.kind else {
            return XCTFail("The first row must be what was typed, got \(String(describing: results.first?.kind)); rows: \(results.map(\.title))")
        }
        XCTAssertEqual(text, "x")
        XCTAssertTrue(historyURLs(in: results).contains("https://github.com/x/a"), "The page is still offered, just not first.")
    }

    func test_siteRootURL_dropsPathQueryAndFragmentButKeepsSchemeAndPort() {
        XCTAssertEqual(CommandBarEngine.siteRootURL(for: URL(string: "https://x.com/a/b?c=d#e")!)?.absoluteString, "https://x.com")
        XCTAssertEqual(CommandBarEngine.siteRootURL(for: URL(string: "http://localhost:3000/app?x=1")!)?.absoluteString, "http://localhost:3000")
        XCTAssertNil(CommandBarEngine.siteRootURL(for: URL(string: "file:///Users/me/file.txt")!))
    }

    func test_results_historyRowSubtitleIsRelativeTime() {
        let env = AppEnvironment()
        let profile = Profile(name: "Personal")
        env.state.profiles = [profile]
        let space = Space(name: "Personal", profileID: profile.id)
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id

        let now = Date()
        env.historyEntries = [
            HistoryEntry(url: URL(string: "https://example.com")!, title: "Example Domain", visitedAt: now.addingTimeInterval(-120), profileID: profile.id),
        ]

        let results = CommandBarEngine.results(query: "example", mode: .newTab, env: env, suggestions: [])
        let historyResult = results.first { if case .history = $0.kind { return true }; return false }
        XCTAssertEqual(historyResult?.subtitle, "2 minutes ago", "refs/reference/arc-bookmarks-search.png shows a relative-time secondary line under a history result, not the host.")
    }

    // The table is hand-curated, so it rots: a real TLD missing from it silently
    // turns a domain the user typed into a search. These are the ones whose
    // absence would be most visible.
    func test_knownTLDs_coverTheTLDsPeopleActuallyType() {
        let mustKnow = [
            "com", "org", "net", "edu", "gov", "io", "co", "uk", "de", "fr", "jp", "au", "ca",
            "dev", "app", "ai", "me", "tv", "xyz", "sh", "gg", "zip", "mov", "blog", "design",
            "cloud", "site", "online", "store", "tech", "news", "chat", "art", "click",
        ]
        let missing = mustKnow.filter { !KnownTLDs.isKnown(tld: $0) }
        XCTAssertEqual(
            missing, [],
            "These are real, registered TLDs absent from KnownTLDs, so a domain ending in one is treated as a search instead of a navigation: \(missing)"
        )
        XCTAssertGreaterThan(
            KnownTLDs.count, 400,
            "KnownTLDs holds only \(KnownTLDs.count) entries — it has been gutted, and most typed domains will fall through to search."
        )
    }

    func test_knownTLDs_holdTheWholeDelegatedRootZone() {
        XCTAssertGreaterThan(KnownTLDs.count, 1_400, "the whole IANA list, not a sample of it")
        for tld in ["fit", "pizza", "photography", "xn--p1ai", "bl", "eh", "internal"] {
            XCTAssertTrue(KnownTLDs.isKnown(tld: tld), "\(tld) must be known")
        }
        XCTAssertFalse(KnownTLDs.isKnown(tld: "c"))
        XCTAssertFalse(KnownTLDs.isKnown(tld: "notatld"))
    }

    func test_results_aTypedDomainOnARecentTLDLeadsEvenWhenAnOpenTabMentionsIt() {
        XCTAssertEqual(CommandBarEngine.detectTypedURL("were.fit")?.absoluteString, "https://were.fit")

        let env = AppEnvironment()
        let profile = Profile(name: "Personal")
        env.state.profiles = [profile]
        let space = Space(name: "Personal", profileID: profile.id)
        env.state.spaces = [space]
        env.state.activeSpaceID = space.id
        let tab = Tab(spaceID: space.id, section: .today, url: URL(string: "https://ap.www.namecheap.com/domains/domaincontrolpanel/were.fit/domain")!, title: "Domain")
        env.state.tabs[tab.id] = tab

        let results = CommandBarEngine.results(query: "were.fit", mode: .newTab, env: env, suggestions: [])

        guard case .typedURL(let url) = results.first?.kind else {
            XCTFail("were.fit is an address and must lead; results were \(results.map(\.title))")
            return
        }
        XCTAssertEqual(url.host(), "were.fit")
    }

    // MARK: - One site, not a flood

    private func historyRow(_ urlString: String, title: String, score: Double) -> CommandResult {
        let url = URL(string: urlString)!
        let entry = HistoryEntry(url: url, title: title, profileID: UUID())
        return CommandResult(
            id: "hist-\(entry.id)", kind: .history(entry), title: title, subtitle: nil,
            symbolName: "clock", score: score, faviconURL: nil, faviconHost: url.host()
        )
    }

    func test_limitingRepeatedPages_keepsOneRowPerHostAndTitle() {
        let rows = (0..<17).map { historyRow("https://example.com/account/\($0)/settings", title: "Settings", score: Double(100 - $0)) }

        let limited = CommandBarEngine.limitingRepeatedPages(in: rows)

        XCTAssertEqual(limited.count, 1, "Seventeen pages all titled \"Settings\" on one site are one answer, not seventeen rows.")
        XCTAssertEqual(limited.first?.score, 100, "The best-ranked of them is the one kept.")
    }

    private func tabRow(_ host: String, title: String, score: Double) -> CommandResult {
        CommandResult(
            id: "tab-\(UUID())", kind: .openTab(UUID()), title: title, subtitle: host,
            symbolName: "square.on.square", score: score, faviconURL: nil, faviconHost: host
        )
    }

    func test_limitingRepeatedPages_capsOpenTabRowsOfOneHost() {
        let rows = (0..<10).map { tabRow("example.com", title: "Page \($0)", score: Double(50 - $0)) }

        let limited = CommandBarEngine.limitingRepeatedPages(in: rows)

        XCTAssertEqual(limited.map(\.title), ["Page 0", "Page 1", "Page 2", "Page 3"], "The cap keeps the best-ranked tab rows and their order.")
    }

    func test_limitingRepeatedPages_leavesDistinctHistoryRowsToTheirOwnBudget() {
        let rows = (0..<10).map { historyRow("https://example.com/page/\($0)", title: "Page \($0)", score: Double(50 - $0)) }

        XCTAssertEqual(CommandBarEngine.limitingRepeatedPages(in: rows).count, 10)
    }

    func test_limitingRepeatedPages_doesNotLimitAcrossHosts() {
        let rows = (0..<6).map { historyRow("https://site\($0).example.com/settings", title: "Settings", score: Double(10 - $0)) }

        XCTAssertEqual(CommandBarEngine.limitingRepeatedPages(in: rows).count, 6, "Same title on different sites is not a repeat.")
    }

    func test_limitingRepeatedPages_neverDropsASiteRootOrANonPageRow() {
        var rows = (0..<6).map { tabRow("example.com", title: "Page \($0)", score: Double(90 - $0)) }
        let root = historyRow("https://example.com", title: "example.com", score: 1)
        let search = CommandResult(id: "search-x", kind: .searchSuggestion("x"), title: "x", subtitle: nil, symbolName: "magnifyingglass", score: 0, faviconURL: nil, faviconHost: nil)
        rows.append(contentsOf: [root, search])

        let limited = CommandBarEngine.limitingRepeatedPages(in: rows)

        XCTAssertTrue(limited.contains { $0.id == root.id }, "The site's own address survives even behind a full set of its open tabs.")
        XCTAssertTrue(limited.contains { $0.id == search.id })
    }

    // MARK: - shared preparation and filtering

    func test_fuzzyMatcher_substringStrictnessScoresTheSameAsSubsequenceWhenTheTermOccurs() {
        let cases: [(String, [String])] = [
            ("git", ["GitHub", "https://github.com/orbit"]),
            ("hub com", ["GitHub", "https://github.com/orbit"]),
            ("café", ["Le Café — Menu", "https://cafe.example.com"]),
            ("menu", ["Le Café — Menu"]),
        ]
        for (query, fields) in cases {
            XCTAssertEqual(
                FuzzyMatcher.matchQuery(query, in: fields, strictness: .substring),
                FuzzyMatcher.matchQuery(query, in: fields, strictness: .subsequence),
                "\(query) in \(fields)"
            )
        }
    }

    func test_fuzzyMatcher_preparedNonASCIITextScoresTheSameEveryTime() {
        let query = FuzzyMatcher.PreparedQuery("cafe menu é")
        let fields = [FuzzyMatcher.PreparedText("Le Café — cafe menu é")]
        let first = FuzzyMatcher.matchQuery(query, in: fields)
        XCTAssertNotNil(first)
        XCTAssertEqual(FuzzyMatcher.matchQuery(query, in: fields), first)
        XCTAssertEqual(FuzzyMatcher.matchQuery("cafe menu é", in: ["Le Café — cafe menu é"]), first)
    }

    func test_results_neverOfferArchivedOtherSpaceOrExcludedTabs() {
        let env = AppEnvironment()
        env.state.profiles = [Profile(name: "Personal")]
        let space = Space(name: "Personal", profileID: env.state.profiles[0].id)
        let other = Space(name: "Work", profileID: env.state.profiles[0].id, order: 1)
        env.state.spaces = [space, other]
        env.state.activeSpaceID = space.id
        let open = Tab(spaceID: space.id, url: URL(string: "https://zebra.example.com/open")!, title: "Zebra open")
        let archived = Tab(spaceID: space.id, section: .archived, url: URL(string: "https://zebra.example.com/archived")!, title: "Zebra archived")
        let elsewhere = Tab(spaceID: other.id, url: URL(string: "https://zebra.example.com/elsewhere")!, title: "Zebra elsewhere")
        let current = Tab(spaceID: space.id, url: URL(string: "https://zebra.example.com/current")!, title: "Zebra current")
        for tab in [open, archived, elsewhere, current] { env.state.tabs[tab.id] = tab }
        env.activeTabID = current.id

        let results = CommandBarEngine.results(query: "zebra", mode: .editURL(current.url), env: env, suggestions: [])
        let offered = results.compactMap { result -> TabID? in
            switch result.kind {
            case .openTab(let id), .pinnedTab(let id): id
            default: nil
            }
        }
        XCTAssertEqual(offered, [open.id])
    }

    func test_relativeTime_olderThanAWeekUsesTheMediumDateStyle() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let date = now.addingTimeInterval(-30 * 86_400)
        let expected = DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .none)
        XCTAssertEqual(CommandBarRelativeTime.string(from: date, relativeTo: now), expected)
        XCTAssertEqual(CommandBarRelativeTime.string(from: date, relativeTo: now), expected)
    }
}
