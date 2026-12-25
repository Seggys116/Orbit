//  Regression guard: the split view button opened no dropdown. Drives SplitLayoutOption
//  directly, and menuEntries' actions.

import Foundation
import AppKit
import XCTest
@testable import Orbit

@MainActor
final class SplitLayoutMenuTests: XCTestCase {

    private lazy var env: AppEnvironment = AppEnvironment.demo

    private func makeTab(url: String = "https://example.com") -> Orbit.Tab {
        let spaceID = env.state.spaces.first?.id
            ?? env.createSpace(name: "Test Space", icon: "circle", iconIsEmoji: false, theme: SpaceTheme(), profileID: env.createDefaultProfileIfNeeded())
        let tab = Orbit.Tab(spaceID: spaceID, section: .today, url: URL(string: url)!, title: "")
        env.state.tabs[tab.id] = tab
        return tab
    }

    private func cleanup(_ tabIDs: [TabID]) {
        for id in tabIDs {
            env.state.tabs.removeValue(forKey: id)
        }
    }

    // MARK: - Which options are offered (the "list of options" itself)

    func test_options_forAStandalonePane_offersAllFourDirectionsAndNothingElse() {
        let tab = makeTab()
        defer { cleanup([tab.id]) }

        XCTAssertNil(env.splitGroup(for: tab.id), "test precondition: not already split")
        let options = SplitLayoutOption.options(forPaneOf: tab, in: env)

        XCTAssertEqual(options, [.splitRight, .splitLeft, .splitDown, .splitUp])
    }

    func test_options_forAPaneInAnUnderfullSplit_offersArcsFullListInArcsOrder() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        defer { cleanup([tabA.id, tabB.id]) }
        guard let groupID = env.store.createSplit(with: [tabA.id, tabB.id], axis: .horizontal) else {
            XCTFail("Failed to create a split group.")
            return
        }
        defer { env.store.dissolveSplit(groupID) }

        let options = SplitLayoutOption.options(forPaneOf: tabA, in: env)
        XCTAssertEqual(options, [
            .movePaneBackward, .movePaneForward, .moveAcrossBackward, .moveAcrossForward,
            .splitRight, .splitLeft, .splitDown, .splitUp,
            .addSplitTrailing, .addSplitLeading,
            .separateThisTab, .flipToVertical,
            .separateAllTabs, .expandThisPane,
            .shareSplitView,
        ])
    }

    func test_options_forAPaneInAFullSplit_omitsBothAddItems() {
        var tabIDs: [TabID] = []
        for index in 0..<SplitGroup.maximumPanes {
            tabIDs.append(makeTab(url: "https://pane\(index).example.com").id)
        }
        defer { cleanup(tabIDs) }
        guard let groupID = env.store.createSplit(with: tabIDs, axis: .horizontal) else {
            XCTFail("Failed to create a full split group.")
            return
        }
        defer { env.store.dissolveSplit(groupID) }
        XCTAssertEqual(env.store.splitGroup(for: tabIDs[0])?.tabIDs.count, SplitGroup.maximumPanes, "test precondition: group is genuinely full")

        let options = SplitLayoutOption.options(forPaneOf: env.tab(tabIDs[0])!, in: env)
        XCTAssertEqual(
            options,
            [.movePaneBackward, .movePaneForward, .moveAcrossBackward, .moveAcrossForward,
             .separateThisTab, .flipToVertical, .separateAllTabs, .expandThisPane, .shareSplitView],
            "Neither Add item may be offered once the group is already at SplitGroup.maximumPanes."
        )
    }

    // MARK: - Move Left / Move Right

    func test_movePair_isAlwaysListed_andDisabledOnlyAtTheEnds() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        let tabC = makeTab(url: "https://c.example.com")
        defer { cleanup([tabA.id, tabB.id, tabC.id]) }
        guard let groupID = env.store.createSplit(with: [tabA.id, tabB.id, tabC.id], axis: .horizontal) else {
            XCTFail("Failed to create a split group.")
            return
        }
        defer { env.store.dissolveSplit(groupID) }

        for tab in [tabA, tabB, tabC] {
            let options = SplitLayoutOption.options(forPaneOf: tab, in: env)
            XCTAssertTrue(options.contains(.movePaneBackward), "Move Left must be listed for every pane, greyed or not.")
            XCTAssertTrue(options.contains(.movePaneForward), "Move Right must be listed for every pane, greyed or not.")
        }

        XCTAssertFalse(SplitLayoutOption.isEnabled(.movePaneBackward, forPaneOf: tabA, in: env), "The first pane cannot move further left.")
        XCTAssertTrue(SplitLayoutOption.isEnabled(.movePaneForward, forPaneOf: tabA, in: env))
        XCTAssertTrue(SplitLayoutOption.isEnabled(.movePaneBackward, forPaneOf: tabB, in: env))
        XCTAssertTrue(SplitLayoutOption.isEnabled(.movePaneForward, forPaneOf: tabB, in: env))
        XCTAssertTrue(SplitLayoutOption.isEnabled(.movePaneBackward, forPaneOf: tabC, in: env))
        XCTAssertFalse(SplitLayoutOption.isEnabled(.movePaneForward, forPaneOf: tabC, in: env), "The last pane cannot move further right — exactly the greyed state the reference capture was taken in.")
    }

    func test_perform_movePaneForward_reordersThePanesAndCarriesTheirFractions() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        defer { cleanup([tabA.id, tabB.id]) }
        guard let groupID = env.store.createSplit(with: [tabA.id, tabB.id], axis: .horizontal) else {
            XCTFail("Failed to create a split group.")
            return
        }
        defer { env.store.dissolveSplit(groupID) }
        env.resizeSplit(groupID, fractions: [0.7, 0.3])

        SplitLayoutOption.perform(.movePaneForward, forPaneOf: tabA, in: env)

        guard let group = env.splitGroup(for: tabA.id) else {
            XCTFail("Moving a pane must not dissolve the group.")
            return
        }
        XCTAssertEqual(group.tabIDs, [tabB.id, tabA.id], "\"Move Right\" must put the pane after its neighbour.")
        XCTAssertEqual(group.fractions.count, 2)
        XCTAssertEqual(group.fractions[1], 0.7, accuracy: 0.0001, "The moved pane must keep its own width, not inherit its neighbour's.")
        XCTAssertEqual(group.fractions[0], 0.3, accuracy: 0.0001)
    }

    func test_perform_movePaneBackward_movesThePaneTowardTheLeadingEdge() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        let tabC = makeTab(url: "https://c.example.com")
        defer { cleanup([tabA.id, tabB.id, tabC.id]) }
        guard let groupID = env.store.createSplit(with: [tabA.id, tabB.id, tabC.id], axis: .horizontal) else {
            XCTFail("Failed to create a split group.")
            return
        }
        defer { env.store.dissolveSplit(groupID) }

        SplitLayoutOption.perform(.movePaneBackward, forPaneOf: tabC, in: env)

        XCTAssertEqual(env.splitGroup(for: tabC.id)?.tabIDs, [tabA.id, tabC.id, tabB.id])
    }

    func test_perform_movePane_atTheEnd_changesNothing() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        defer { cleanup([tabA.id, tabB.id]) }
        guard let groupID = env.store.createSplit(with: [tabA.id, tabB.id], axis: .horizontal) else {
            XCTFail("Failed to create a split group.")
            return
        }
        defer { env.store.dissolveSplit(groupID) }

        SplitLayoutOption.perform(.movePaneBackward, forPaneOf: tabA, in: env)

        XCTAssertEqual(env.splitGroup(for: tabA.id)?.tabIDs, [tabA.id, tabB.id])
    }

    func test_movePane_keepsTheFocusOnTheSamePane_notTheSameIndex() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        defer { cleanup([tabA.id, tabB.id]) }
        guard let groupID = env.store.createSplit(with: [tabA.id, tabB.id], axis: .horizontal) else {
            XCTFail("Failed to create a split group.")
            return
        }
        defer { env.store.dissolveSplit(groupID) }
        env.activateTab(tabA.id)
        env.focusSplitPane(index: 0)
        XCTAssertEqual(env.focusedSplitPaneIndex, 0, "test precondition: the leading pane is focused")

        SplitLayoutOption.perform(.movePaneForward, forPaneOf: tabA, in: env)

        XCTAssertEqual(env.splitGroup(for: tabA.id)?.tabIDs, [tabB.id, tabA.id])
        XCTAssertEqual(env.focusedSplitPaneIndex, 1, "The focused pane moved to index 1, so the focus index must follow it.")
    }

    func test_rearrangedIndex_landsBesideTheTargetWhicheverWayThePaneCameFrom() {
        // Three panes, indexes 0 1 2. Dropping on the leading edge of a pane puts the dragged one before it, on the trailing edge after it.
        XCTAssertEqual(AppEnvironment.rearrangedIndex(from: 0, onto: 2, edge: .right), 2, "first pane to the end")
        XCTAssertEqual(AppEnvironment.rearrangedIndex(from: 0, onto: 2, edge: .left), 1, "first pane to just before the last")
        XCTAssertEqual(AppEnvironment.rearrangedIndex(from: 2, onto: 0, edge: .left), 0, "last pane to the front")
        XCTAssertEqual(AppEnvironment.rearrangedIndex(from: 2, onto: 0, edge: .right), 1, "last pane to just after the first")
        XCTAssertEqual(AppEnvironment.rearrangedIndex(from: 1, onto: 0, edge: .top), 0, "stacked splits use top and bottom the same way")
        XCTAssertEqual(AppEnvironment.rearrangedIndex(from: 1, onto: 0, edge: .bottom), 1, "dropping on the side it already sits on changes nothing")
    }

    func test_rearrangePane_movesThePageAndKeepsTheFocusOnIt() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        let tabC = makeTab(url: "https://c.example.com")
        defer { cleanup([tabA.id, tabB.id, tabC.id]) }
        guard let groupID = env.store.createSplit(with: [tabA.id, tabB.id, tabC.id], axis: .horizontal) else {
            XCTFail("Failed to create a split group.")
            return
        }
        defer { env.store.dissolveSplit(groupID) }
        env.store.selectTab(tabA.id)

        XCTAssertTrue(env.rearrangePane(tabA.id, onto: tabC.id, edge: .right))
        XCTAssertEqual(env.splitGroup(for: tabA.id)?.tabIDs, [tabB.id, tabC.id, tabA.id])
        XCTAssertEqual(env.activeTabID, tabA.id, "the page that was moved is still the active one")
        XCTAssertEqual(env.focusedSplitPaneIndex, 2, "and its pane is where the focus border is")

        XCTAssertFalse(env.rearrangePane(tabA.id, onto: tabA.id, edge: .left), "a pane dropped on itself stays")
        XCTAssertFalse(env.rearrangePane(tabA.id, onto: tabC.id, edge: .right), "a pane dropped where it already is stays")
        XCTAssertEqual(env.splitGroup(for: tabA.id)?.tabIDs, [tabB.id, tabC.id, tabA.id])
    }

    // MARK: - Axis-aware titles and icons

    func test_titles_followTheGroupsAxis() {
        XCTAssertEqual(SplitLayoutOption.movePaneBackward.title(inGroupWith: .horizontal), "Move Left")
        XCTAssertEqual(SplitLayoutOption.movePaneForward.title(inGroupWith: .horizontal), "Move Right")
        XCTAssertEqual(SplitLayoutOption.addSplitTrailing.title(inGroupWith: .horizontal), "Add Right Split")
        XCTAssertEqual(SplitLayoutOption.addSplitLeading.title(inGroupWith: .horizontal), "Add Left Split")
        XCTAssertEqual(SplitLayoutOption.separateThisTab.title(inGroupWith: .horizontal), "Separate Tab from Split")
        XCTAssertEqual(SplitLayoutOption.flipToVertical.title(inGroupWith: .horizontal), "Convert to Vertical Split View")
        XCTAssertEqual(SplitLayoutOption.shareSplitView.title(inGroupWith: .horizontal), "Share Split View…")

        XCTAssertEqual(SplitLayoutOption.movePaneBackward.title(inGroupWith: .vertical), "Move Up")
        XCTAssertEqual(SplitLayoutOption.movePaneForward.title(inGroupWith: .vertical), "Move Down")
        XCTAssertEqual(SplitLayoutOption.addSplitTrailing.title(inGroupWith: .vertical), "Add Bottom Split")
        XCTAssertEqual(SplitLayoutOption.addSplitLeading.title(inGroupWith: .vertical), "Add Top Split")
        XCTAssertEqual(SplitLayoutOption.flipToHorizontal.title(inGroupWith: .vertical), "Convert to Horizontal Split View")
    }

    func test_menuEntries_forAStackedSplit_usesTheStackedWording() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        defer { cleanup([tabA.id, tabB.id]) }
        guard let groupID = env.store.createSplit(with: [tabA.id, tabB.id], axis: .vertical) else {
            XCTFail("Failed to create a split group.")
            return
        }
        defer { env.store.dissolveSplit(groupID) }

        let titles = SplitLayoutOption.menuEntries(forPaneOf: tabA, in: env).flattenedItems.map(\.title)

        XCTAssertTrue(titles.contains("Move Up"), "A stacked split must not offer \"Move Left\"; it had: \(titles)")
        XCTAssertTrue(titles.contains("Add Bottom Split"), "…nor \"Add Right Split\"; it had: \(titles)")
        XCTAssertTrue(titles.contains("Convert to Horizontal Split View"))
    }

    func test_menuEntries_everyItemCarriesARealSymbolImage() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        defer { cleanup([tabA.id, tabB.id]) }
        guard let groupID = env.store.createSplit(with: [tabA.id, tabB.id], axis: .horizontal) else {
            XCTFail("Failed to create a split group.")
            return
        }
        defer { env.store.dissolveSplit(groupID) }

        for (axis, label) in [(SplitGroup.Axis.horizontal, "side-by-side"), (.vertical, "stacked")] {
            env.setSplitAxis(axis, forGroup: groupID)
            let items = SplitLayoutOption.menuEntries(forPaneOf: tabA, in: env).flattenedItems
            for item in items {
                let symbol = item.systemImage ?? ""
                XCTAssertNotNil(
                    NSImage(systemSymbolName: symbol, accessibilityDescription: nil),
                    "\"\(item.title)\" (\(label)) has no icon — its SF Symbol name does not resolve on this OS."
                )
            }
        }

        let lone = makeTab(url: "https://lone.example.com")
        defer { cleanup([lone.id]) }
        for item in SplitLayoutOption.menuEntries(forPaneOf: lone, in: env).flattenedItems {
            XCTAssertNotNil(
                NSImage(systemSymbolName: item.systemImage ?? "", accessibilityDescription: nil),
                "\"\(item.title)\" has no icon."
            )
        }
    }

    // MARK: - Share Split View…

    func test_shareItems_areEveryPanesPageInPaneOrder() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        defer { cleanup([tabA.id, tabB.id]) }
        guard let groupID = env.store.createSplit(with: [tabA.id, tabB.id], axis: .horizontal) else {
            XCTFail("Failed to create a split group.")
            return
        }
        defer { env.store.dissolveSplit(groupID) }

        XCTAssertEqual(
            SplitLayoutOption.shareItems(forPaneOf: tabB, in: env).map(\.absoluteString),
            ["https://a.example.com", "https://b.example.com"]
        )
        XCTAssertTrue(SplitLayoutOption.isEnabled(.shareSplitView, forPaneOf: tabB, in: env))
    }

    func test_shareItems_dropBlankPanes_andTheItemGreysOutWithNothingToShare() {
        let real = makeTab(url: "https://a.example.com")
        let blank = makeTab(url: "orbit://new-tab")
        let blankToo = makeTab(url: "orbit://new-tab")
        defer { cleanup([real.id, blank.id, blankToo.id]) }

        guard let mixedID = env.store.createSplit(with: [real.id, blank.id], axis: .horizontal) else {
            XCTFail("Failed to create a split group.")
            return
        }
        XCTAssertEqual(
            SplitLayoutOption.shareItems(forPaneOf: real, in: env).map(\.absoluteString), ["https://a.example.com"],
            "A blank pane has no page to share."
        )
        env.store.dissolveSplit(mixedID)

        guard let blankOnlyID = env.store.createSplit(with: [blank.id, blankToo.id], axis: .horizontal) else {
            XCTFail("Failed to create a split group.")
            return
        }
        defer { env.store.dissolveSplit(blankOnlyID) }
        XCTAssertTrue(SplitLayoutOption.shareItems(forPaneOf: blank, in: env).isEmpty)
        XCTAssertFalse(
            SplitLayoutOption.isEnabled(.shareSplitView, forPaneOf: blank, in: env),
            "With nothing shareable the item must be greyed, not silently no-op when clicked."
        )
    }

    // MARK: - Flipping the orientation (Horizontal = side by side, Vertical = top and bottom)

    func test_options_offerOnlyTheFlipThatWouldChangeSomething() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        defer { cleanup([tabA.id, tabB.id]) }
        guard let groupID = env.store.createSplit(with: [tabA.id, tabB.id], axis: .horizontal) else {
            XCTFail("Failed to create a split group.")
            return
        }
        defer { env.store.dissolveSplit(groupID) }

        let sideBySide = SplitLayoutOption.options(forPaneOf: tabA, in: env)
        XCTAssertTrue(sideBySide.contains(.flipToVertical), "a side-by-side split must be offered the stack-them flip")
        XCTAssertFalse(sideBySide.contains(.flipToHorizontal), "…and must not be offered the axis it already has")

        env.setSplitAxis(.vertical, forGroup: groupID)

        let stacked = SplitLayoutOption.options(forPaneOf: tabA, in: env)
        XCTAssertTrue(stacked.contains(.flipToHorizontal))
        XCTAssertFalse(stacked.contains(.flipToVertical))
    }

    func test_perform_flip_changesTheGroupsAxisBothWays() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        defer { cleanup([tabA.id, tabB.id]) }
        guard let groupID = env.store.createSplit(with: [tabA.id, tabB.id], axis: .horizontal) else {
            XCTFail("Failed to create a split group.")
            return
        }
        defer { env.store.dissolveSplit(groupID) }

        SplitLayoutOption.perform(.flipToVertical, forPaneOf: tabA, in: env)
        XCTAssertEqual(env.splitGroup(for: tabA.id)?.axis, .vertical, "picking the flip must actually stack the panes")
        XCTAssertEqual(env.splitGroup(for: tabA.id)?.tabIDs, [tabA.id, tabB.id], "a flip must not drop or reorder panes")

        SplitLayoutOption.perform(.flipToHorizontal, forPaneOf: tabA, in: env)
        XCTAssertEqual(env.splitGroup(for: tabA.id)?.axis, .horizontal, "…and it must flip back")
    }

    func test_perform_flip_actsOnTheMenusOwnPaneNotTheActiveTab() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        let unrelated = makeTab(url: "https://elsewhere.example.com")
        defer { cleanup([tabA.id, tabB.id, unrelated.id]) }
        guard let groupID = env.store.createSplit(with: [tabA.id, tabB.id], axis: .horizontal) else {
            XCTFail("Failed to create a split group.")
            return
        }
        defer { env.store.dissolveSplit(groupID) }
        env.activateTab(unrelated.id)

        SplitLayoutOption.perform(.flipToVertical, forPaneOf: tabB, in: env)

        XCTAssertEqual(env.splitGroup(for: tabB.id)?.axis, .vertical)
    }

    func test_invokingTheFlipMenuItem_flipsTheGroup() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        defer { cleanup([tabA.id, tabB.id]) }
        guard let groupID = env.store.createSplit(with: [tabA.id, tabB.id], axis: .horizontal) else {
            XCTFail("Failed to create a split group.")
            return
        }
        defer { env.store.dissolveSplit(groupID) }

        let entries = SplitLayoutOption.menuEntries(forPaneOf: tabA, in: env)
        guard let item = entries.first(titled: SplitLayoutOption.flipToVertical.title(inGroupWith: .horizontal)) else {
            XCTFail("The Split View menu must carry a flip item; it had: \(entries.flattenedItems.map(\.title))")
            return
        }
        guard let action = item.action else {
            XCTFail("The flip menu item has no action, so clicking it would do nothing.")
            return
        }
        action()

        XCTAssertEqual(env.splitGroup(for: tabA.id)?.axis, .vertical)
    }

    // MARK: - What picking an option actually does

    func test_perform_splitRight_createsATwoPaneGroupWithTheExistingTabFirst() {
        let tab = makeTab()
        defer {
            if let group = env.splitGroup(for: tab.id) {
                cleanup(group.tabIDs)
                env.store.dissolveSplit(group.id)
            } else {
                cleanup([tab.id])
            }
        }

        SplitLayoutOption.perform(.splitRight, forPaneOf: tab, in: env)

        guard let group = env.splitGroup(for: tab.id) else {
            XCTFail("SplitLayoutOption.perform(.splitRight, ...) did not create a split group.")
            return
        }
        XCTAssertEqual(group.tabIDs.count, 2)
        XCTAssertEqual(group.tabIDs.first, tab.id, "\"Split Right\" must keep the existing tab in the leading position.")
        XCTAssertEqual(group.axis, .horizontal)
    }

    func test_perform_splitLeft_insertsTheNewPaneBeforeTheExistingTab() {
        let tab = makeTab()
        defer {
            if let group = env.splitGroup(for: tab.id) {
                cleanup(group.tabIDs)
                env.store.dissolveSplit(group.id)
            } else {
                cleanup([tab.id])
            }
        }

        SplitLayoutOption.perform(.splitLeft, forPaneOf: tab, in: env)

        guard let group = env.splitGroup(for: tab.id) else {
            XCTFail("SplitLayoutOption.perform(.splitLeft, ...) did not create a split group.")
            return
        }
        XCTAssertEqual(group.tabIDs.count, 2)
        XCTAssertEqual(group.tabIDs.last, tab.id, "\"Split Left\" must place the existing tab in the trailing position, after the new pane.")
    }

    func test_perform_splitDown_createsAVerticalGroup() {
        let tab = makeTab()
        defer {
            if let group = env.splitGroup(for: tab.id) {
                cleanup(group.tabIDs)
                env.store.dissolveSplit(group.id)
            } else {
                cleanup([tab.id])
            }
        }

        SplitLayoutOption.perform(.splitDown, forPaneOf: tab, in: env)

        guard let group = env.splitGroup(for: tab.id) else {
            XCTFail("SplitLayoutOption.perform(.splitDown, ...) did not create a split group.")
            return
        }
        XCTAssertEqual(group.axis, .vertical)
    }

    func test_perform_addSplitTrailing_extendsAnExistingGroupToThreePanesOnTheTrailingEdge() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        guard let groupID = env.store.createSplit(with: [tabA.id, tabB.id], axis: .horizontal) else {
            XCTFail("Failed to create a split group.")
            return
        }

        SplitLayoutOption.perform(.addSplitTrailing, forPaneOf: tabA, in: env)

        let group = env.splitGroup(for: tabA.id)
        defer {
            cleanup((group?.tabIDs ?? [tabA.id, tabB.id]))
            if let group { env.store.dissolveSplit(group.id) } else { env.store.dissolveSplit(groupID) }
        }
        XCTAssertEqual(group?.tabIDs.count, 3, "\"Add Right Split\" should extend the existing group to three panes.")
        XCTAssertEqual(Array(group?.tabIDs.prefix(2) ?? []), [tabA.id, tabB.id], "The new pane belongs on the trailing edge, after both existing panes.")
        XCTAssertEqual(group?.axis, .horizontal, "Adding a pane must not change the group's axis.")
    }

    func test_perform_addSplitLeading_putsTheNewPaneBeforeEveryExistingOne() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        guard let groupID = env.store.createSplit(with: [tabA.id, tabB.id], axis: .horizontal) else {
            XCTFail("Failed to create a split group.")
            return
        }

        SplitLayoutOption.perform(.addSplitLeading, forPaneOf: tabA, in: env)

        let group = env.splitGroup(for: tabA.id)
        defer {
            cleanup((group?.tabIDs ?? [tabA.id, tabB.id]))
            if let group { env.store.dissolveSplit(group.id) } else { env.store.dissolveSplit(groupID) }
        }
        XCTAssertEqual(group?.tabIDs.count, 3)
        XCTAssertEqual(Array(group?.tabIDs.suffix(2) ?? []), [tabA.id, tabB.id], "\"Add Left Split\" must insert ahead of both existing panes.")
        XCTAssertEqual(group?.axis, .horizontal, "The added pane must stay on the group's own axis — SplitGroup cannot represent a grid.")
    }

    func test_perform_addSplitLeading_onAStackedSplit_addsARowAboveAndKeepsTheAxis() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        guard let groupID = env.store.createSplit(with: [tabA.id, tabB.id], axis: .vertical) else {
            XCTFail("Failed to create a split group.")
            return
        }

        SplitLayoutOption.perform(.addSplitLeading, forPaneOf: tabA, in: env)

        let group = env.splitGroup(for: tabA.id)
        defer {
            cleanup((group?.tabIDs ?? [tabA.id, tabB.id]))
            if let group { env.store.dissolveSplit(group.id) } else { env.store.dissolveSplit(groupID) }
        }
        XCTAssertEqual(Array(group?.tabIDs.suffix(2) ?? []), [tabA.id, tabB.id])
        XCTAssertEqual(group?.axis, .vertical, "\"Add Top Split\" must keep the split stacked.")
    }

    func test_perform_separateAllTabs_dissolvesTheGroup() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        defer { cleanup([tabA.id, tabB.id]) }
        guard env.store.createSplit(with: [tabA.id, tabB.id], axis: .horizontal) != nil else {
            XCTFail("Failed to create a split group.")
            return
        }
        XCTAssertNotNil(env.splitGroup(for: tabA.id), "test precondition: actually split")

        SplitLayoutOption.perform(.separateAllTabs, forPaneOf: tabA, in: env)

        XCTAssertNil(env.splitGroup(for: tabA.id), "\"Separate All Tabs\" must dissolve the group for every former member.")
        XCTAssertNil(env.splitGroup(for: tabB.id), "\"Separate All Tabs\" must dissolve the group for every former member.")
        XCTAssertNotNil(env.tab(tabA.id))
        XCTAssertNotNil(env.tab(tabB.id))
    }

    func test_perform_expandThisPane_dissolvesTheSplitAndActivatesThatPane() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        defer { cleanup([tabA.id, tabB.id]) }
        guard env.store.createSplit(with: [tabA.id, tabB.id], axis: .horizontal) != nil else {
            XCTFail("Failed to create a split group.")
            return
        }
        env.activateTab(tabA.id)
        XCTAssertNotNil(env.splitGroup(for: tabB.id), "test precondition: actually split")

        SplitLayoutOption.perform(.expandThisPane, forPaneOf: tabB, in: env)

        XCTAssertNil(env.splitGroup(for: tabA.id), "Expanding a pane must dissolve the split it was in.")
        XCTAssertNil(env.splitGroup(for: tabB.id), "Expanding a pane must dissolve the split it was in.")
        XCTAssertEqual(env.activeTabID, tabB.id, "The expanded pane's own tab must end up active, or some other tab is what fills the window.")
        XCTAssertNotNil(env.tab(tabA.id), "The former sibling must survive as an ordinary tab — this is \"Separate All Tabs\", not \"close the others\".")
    }

    // MARK: - The entries a click presents

    private func invoke(_ item: OrbitContextMenuItem) {
        guard let action = item.action else {
            XCTFail("Menu item \"\(item.title)\" has no action wired — a real click could never invoke it.")
            return
        }
        action()
    }

    private func titlesWithDividers(_ entries: [OrbitContextMenuEntry]) -> [String] {
        entries.map { entry in
            if case .item(let item) = entry { return item.title }
            return ""
        }
    }

    func test_menuEntries_itemTitles_matchOptionsExactly() {
        let tab = makeTab()
        defer { cleanup([tab.id]) }

        let entries = SplitLayoutOption.menuEntries(forPaneOf: tab, in: env)
        let axis = env.splitGroup(for: tab.id)?.axis
        let expected = SplitLayoutOption.options(forPaneOf: tab, in: env).map { $0.title(inGroupWith: axis) }

        XCTAssertEqual(entries.flattenedItems.map(\.title), expected)
    }

    func test_menuEntries_dividersAndOrderMatchArcsOwnCapture() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        defer { cleanup([tabA.id, tabB.id]) }
        guard let groupID = env.store.createSplit(with: [tabA.id, tabB.id], axis: .horizontal) else {
            XCTFail("Failed to create a split group.")
            return
        }
        defer { env.store.dissolveSplit(groupID) }

        let entries = SplitLayoutOption.menuEntries(forPaneOf: tabA, in: env)

        XCTAssertEqual(titlesWithDividers(entries), [
            "Move Left",
            "Move Right",
            "Move Up",
            "Move Down",
            "",
            "Split Right",
            "Split Left",
            "Split Down",
            "Split Up",
            "",
            "Add Right Split",
            "Add Left Split",
            "",                                 // separator
            "Separate Tab from Split",
            "Convert to Vertical Split View",
            "Layout",
            "Separate All Tabs",
            "Expand to Full Width",
            "",                                 // separator
            "Share Split View…",
        ])
        for index in [4, 9, 12, 18] {
            guard case .divider = entries[index] else {
                XCTFail("Expected a divider at index \(index).")
                continue
            }
        }
    }

    func test_menuEntries_everyRealItem_hasAnAction() {
        let tab = makeTab()
        defer { cleanup([tab.id]) }

        for item in SplitLayoutOption.menuEntries(forPaneOf: tab, in: env).flattenedItems {
            XCTAssertNotNil(item.action, "\"\(item.title)\" has no action.")
        }
    }

    func test_invokingTheSplitRightMenuItem_createsATwoPaneGroupWithTheExistingTabFirst() {
        let tab = makeTab()
        defer {
            if let group = env.splitGroup(for: tab.id) {
                cleanup(group.tabIDs)
                env.store.dissolveSplit(group.id)
            } else {
                cleanup([tab.id])
            }
        }

        let entries = SplitLayoutOption.menuEntries(forPaneOf: tab, in: env)
        guard let splitRightItem = entries.first(titled: "Split Right") else {
            XCTFail("Expected a \"Split Right\" item in the real menu.")
            return
        }

        invoke(splitRightItem)

        guard let group = env.splitGroup(for: tab.id) else {
            XCTFail("Invoking the real \"Split Right\" menu item did not create a split group.")
            return
        }
        XCTAssertEqual(group.tabIDs.count, 2)
        XCTAssertEqual(group.tabIDs.first, tab.id, "\"Split Right\" must keep the existing tab in the leading position.")
        XCTAssertEqual(group.axis, .horizontal)
    }

    func test_invokingTheSeparateAllTabsMenuItem_dissolvesTheGroup() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        defer { cleanup([tabA.id, tabB.id]) }
        guard env.store.createSplit(with: [tabA.id, tabB.id], axis: .horizontal) != nil else {
            XCTFail("Failed to create a split group.")
            return
        }
        XCTAssertNotNil(env.splitGroup(for: tabA.id), "test precondition: actually split")

        let entries = SplitLayoutOption.menuEntries(forPaneOf: tabA, in: env)
        guard let separateItem = entries.first(titled: "Separate All Tabs") else {
            XCTFail("Expected a \"Separate All Tabs\" item in the real menu.")
            return
        }

        invoke(separateItem)

        XCTAssertNil(env.splitGroup(for: tabA.id), "Invoking the real \"Separate All Tabs\" menu item must dissolve the group.")
        XCTAssertNil(env.splitGroup(for: tabB.id))
        XCTAssertNotNil(env.tab(tabA.id), "\"Separate\", not \"close\" — the tab must survive.")
        XCTAssertNotNil(env.tab(tabB.id))
    }

    func test_perform_separateThisTab_removesOnlyThatPaneFromTheGroupAndKeepsTheTab() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        let tabC = makeTab(url: "https://c.example.com")
        defer { cleanup([tabA.id, tabB.id, tabC.id]) }
        guard let groupID = env.store.createSplit(with: [tabA.id, tabB.id, tabC.id], axis: .horizontal) else {
            XCTFail("Failed to create a split group.")
            return
        }
        defer {
            if let remainingGroup = env.splitGroup(for: tabB.id) {
                env.store.dissolveSplit(remainingGroup.id)
            } else {
                env.store.dissolveSplit(groupID)
            }
        }

        SplitLayoutOption.perform(.separateThisTab, forPaneOf: tabB, in: env)

        XCTAssertNil(env.splitGroup(for: tabB.id), "The separated pane must no longer be part of any group.")
        XCTAssertNotNil(env.tab(tabB.id), "\"Separate Tab from Split\" leaves the tab open — that is why it is no longer titled \"Close This Pane\".")
        let remainingGroup = env.splitGroup(for: tabA.id)
        XCTAssertEqual(remainingGroup?.tabIDs.count, 2, "The other two panes must remain grouped together.")
        XCTAssertFalse(remainingGroup?.tabIDs.contains(tabB.id) ?? true)
    }

    // MARK: - Drag-to-split geometry

    // Regression guard: drag previews only ever suggested a horizontal split.
    func test_splitDropZone_suggestsAllFourEdges_notOnlyTheHorizontalOnes() {
        let size = CGSize(width: 1600, height: 900)
        let cases: [(String, CGPoint, SplitEdge)] = [
            ("far left, vertically centred", CGPoint(x: 20, y: 450), .left),
            ("far right, vertically centred", CGPoint(x: 1580, y: 450), .right),
            ("top edge, horizontally centred", CGPoint(x: 800, y: 10), .top),
            ("bottom edge, horizontally centred", CGPoint(x: 800, y: 890), .bottom),
        ]
        for (label, point, expected) in cases {
            XCTAssertEqual(
                SplitDropZoneGeometry.edge(at: point, in: size), expected,
                "A drag at \(label) must preview a \(expected) split. Every point resolving to one direction is the reported defect."
            )
        }

        let distinct = Set(cases.map { SplitDropZoneGeometry.edge(at: $0.1, in: size) })
        XCTAssertEqual(
            distinct.count, 4,
            "All four edges must be reachable somewhere on the card; only \(distinct.count) distinct edge(s) were."
        )
    }

    func test_splitDropZone_hasNoDeadCentre_andTheDiagonalsDecide() {
        let size = CGSize(width: 1000, height: 1000)
        XCTAssertEqual(SplitDropZoneGeometry.edge(at: CGPoint(x: 400, y: 500), in: size), .left)
        XCTAssertEqual(SplitDropZoneGeometry.edge(at: CGPoint(x: 600, y: 500), in: size), .right)
        XCTAssertEqual(SplitDropZoneGeometry.edge(at: CGPoint(x: 500, y: 400), in: size), .top)
        XCTAssertEqual(SplitDropZoneGeometry.edge(at: CGPoint(x: 500, y: 600), in: size), .bottom)
    }

    func test_splitDropZone_withAnExistingSplit_offersAllFourEdges() {
        let size = CGSize(width: 1600, height: 900)
        let cases: [(CGPoint, SplitEdge)] = [
            (CGPoint(x: 20, y: 450), .left), (CGPoint(x: 1580, y: 450), .right),
            (CGPoint(x: 800, y: 10), .top), (CGPoint(x: 800, y: 890), .bottom),
            (CGPoint(x: 800, y: 450), .left)
        ]
        for (point, expected) in cases {
            XCTAssertEqual(SplitDropZoneGeometry.edge(at: point, in: size, allowedOrientation: .horizontal), expected)
            XCTAssertEqual(SplitDropZoneGeometry.edge(at: point, in: size, allowedOrientation: .vertical),
                           point.y == 450 && point.x == 800 ? .top : expected)
        }
    }

    func test_mixedMenuTargetsItsOwnStackAndEnablesMatchingPresets() throws {
        let (a, b, c) = (makeTab(), makeTab(), makeTab())
        let groupID = try XCTUnwrap(env.store.createSplit(with: [a.id, b.id]))
        defer {
            env.store.dissolveSplit(groupID)
            cleanup([a.id, b.id, c.id])
        }
        env.activateTab(a.id)
        env.createSplit(existingTabID: b.id, newTabID: c.id, edge: .bottom)
        env.activateTab(a.id)
        let entries = SplitLayoutOption.menuEntries(forPaneOf: c, in: env)
        XCTAssertTrue(try XCTUnwrap(entries.first(titled: "Move Up")).isEnabled)
        XCTAssertTrue(try XCTUnwrap(entries.first(titled: "Move Left")).isEnabled)
        XCTAssertFalse(try XCTUnwrap(entries.first(titled: "Move Right")).isEnabled)
        XCTAssertFalse(try XCTUnwrap(entries.first(titled: "Grid")).isEnabled)
        XCTAssertTrue(try XCTUnwrap(entries.first(titled: "Two and One")).isEnabled)
        invoke(try XCTUnwrap(entries.first(titled: "Convert to Horizontal Split View")))
        XCTAssertEqual(env.splitGroup(for: a.id)?.layout?.isFlat, true)
        invoke(try XCTUnwrap(entries.first(titled: "Two and One")))
        XCTAssertEqual(env.splitGroup(for: a.id)?.stackAxis(for: a.id), .vertical)
        XCTAssertEqual(env.splitGroup(for: a.id)?.stackAxis(for: c.id), .horizontal)
        env.focusSplitPane(toward: .right)
        XCTAssertEqual(env.activeTabID, c.id)
    }

    func test_preferredSplitOrientation_splitsAlongTheLongerAxis() {
        XCTAssertEqual(
            AppEnvironment.preferredSplitOrientation(in: CGSize(width: 1600, height: 900)), .horizontal,
            "A wide card must split side by side — stacking it gives two letterbox panes no page is usable in."
        )
        XCTAssertEqual(
            AppEnvironment.preferredSplitOrientation(in: CGSize(width: 900, height: 1600)), .vertical,
            "A tall card must split top and bottom for the same reason, mirrored."
        )
        XCTAssertEqual(
            AppEnvironment.preferredSplitOrientation(in: .zero), .horizontal,
            "Before the first layout pass there is nothing to measure; the answer must be the existing default, not a crash or a divide by zero."
        )
    }

    // For n >= 2, min(w/n, h) >= min(w, h/n) exactly when w >= h, whatever n is — so the
    // production rule takes no pane count, and this guards against reintroducing one.
    func test_preferredSplitOrientation_isDecidedByTheCardsShapeAlone() {
        XCTAssertEqual(AppEnvironment.preferredSplitOrientation(in: CGSize(width: 1001, height: 1000)), .horizontal)
        XCTAssertEqual(AppEnvironment.preferredSplitOrientation(in: CGSize(width: 1000, height: 1001)), .vertical)
        XCTAssertEqual(
            AppEnvironment.preferredSplitOrientation(in: CGSize(width: 1000, height: 1000)), .horizontal,
            "A perfectly square card has no better axis; it must fall to the existing default rather than to whichever comparison ran first."
        )
    }

    // A window of its own keeps its own selection. Choosing the tab the document already holds for the Space used to change nothing in that window, so a split it was showing stayed on screen and marked active.
    func test_aWindowOfItsOwn_followsAChosenTabTheDocumentAlreadyHolds() {
        let tabA = makeTab(url: "https://a.example.com")
        let tabB = makeTab(url: "https://b.example.com")
        let tabN = makeTab(url: "https://n.example.com")
        defer { cleanup([tabA.id, tabB.id, tabN.id]) }
        guard let groupID = env.store.createSplit(with: [tabA.id, tabB.id], axis: .horizontal) else {
            XCTFail("Failed to create a split group.")
            return
        }
        defer { env.store.dissolveSplit(groupID) }
        let spaceID = tabA.spaceID
        env.store.state.activeTabBySpace[spaceID] = tabN.id

        let window = AppEnvironment.makeWindowScoped(sharing: env, activeSpaceID: spaceID, isIndependentStandardWindow: true)
        defer { window.disposeWindowSession() }

        window.activateTab(tabA.id)
        XCTAssertEqual(window.activeTabID, tabA.id, "the window shows the split's pane")
        XCTAssertEqual(env.state.activeTabBySpace[spaceID], tabN.id, "the document's own selection is left where it was")

        window.activateTab(tabN.id)
        XCTAssertEqual(window.activeTabID, tabN.id, "choosing the tab the document already holds still moves this window to it")
        XCTAssertNil(window.activeSplitGroup, "the split is no longer the active one")
    }
    func test_aPressOnTheFloatingSidebar_isNotAPressOnThePaneBeneathIt() {
        XCTAssertTrue(SplitViewContainer.floatingSidebarCovers(x: 40, windowWidth: 1400, sidebarWidth: 280, isRevealed: true))
        XCTAssertFalse(SplitViewContainer.floatingSidebarCovers(x: 700, windowWidth: 1400, sidebarWidth: 280, isRevealed: true), "a press well inside the page is still the page's")
        XCTAssertFalse(SplitViewContainer.floatingSidebarCovers(x: 40, windowWidth: 1400, sidebarWidth: 280, isRevealed: false), "with the sidebar away, the whole width is the page")
    }

    func test_aPressOnTheTabSwitcher_isNotAPressOnThePaneBeneathIt() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        func press(fromTop y: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: .leftMouseDown, location: NSPoint(x: 300, y: 600 - y), modifierFlags: .command, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 2, pressure: 1
            ))
        }
        env.topTabs.coveredFrame = CGRect(x: 0, y: 0, width: 900, height: 240)
        XCTAssertTrue(env.topTabs.covers(try press(fromTop: 20)))
        XCTAssertFalse(env.topTabs.covers(try press(fromTop: 300)), "a press below the switcher is still the page's")

        env.topTabs.coveredFrame = .null
        XCTAssertFalse(env.topTabs.covers(try press(fromTop: 20)), "with the switcher gone, the whole window is the page")

        env.topTabs.countFrame = CGRect(x: 280, y: 10, width: 62, height: 23)
        XCTAssertTrue(env.topTabs.covers(try press(fromTop: 20)), "a press on the tab count is not a press on the pane whose toolbar has it")
        XCTAssertFalse(env.topTabs.covers(try press(fromTop: 40)))
    }
}
