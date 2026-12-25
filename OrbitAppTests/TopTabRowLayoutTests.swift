import CoreGraphics
import Foundation
import XCTest
@testable import Orbit

@MainActor
final class TopTabRowLayoutTests: XCTestCase {
    private typealias M = TopTabRowMetrics
    private typealias Layout = TopTabRowLayout

    private static let widths: [CGFloat] = [760, 800, 900, 1000, 1100, 1280, 1440, 1728, 2560]
    private static let counts = [1, 2, 5, 12, 43]

    private let ids = (0..<64).map { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", $0))! }

    private func icons(_ count: Int, from offset: Int, current: Int? = nil) -> [TopTabRowEntry] {
        (0..<count).map { index in
            TopTabRowEntry(slot: .favorite(ids[offset + index]), shape: index == current ? .tab : .icon, isCurrent: index == current)
        }
    }

    /// Folders, with the current tab beside the one it is in, as the row's content builds them.
    private func pins(_ count: Int, current: Int? = nil) -> [TopTabRowEntry] {
        (0..<count).flatMap { index -> [TopTabRowEntry] in
            let folder = TopTabRowEntry(slot: .folder(ids[50 + index]), shape: .icon, holdsCurrent: index == current)
            return index == current ? [folder, TopTabRowEntry(slot: .tab(ids[40]), shape: .tab, isCurrent: true)] : [folder]
        }
    }

    private func tabs(_ count: Int, current: Int?) -> [TopTabRowEntry] {
        (0..<count).map { TopTabRowEntry(slot: .tab(ids[$0]), shape: .tab, isCurrent: $0 == current) }
    }

    private func input(_ width: CGFloat, tabs count: Int, current: Int? = 0, favorites: Int = 4, pinned: Int = 3) -> Layout.Input {
        Layout.Input(width: width, favorites: icons(favorites, from: 44), pinned: pins(pinned), today: tabs(count, current: current))
    }

    private func names(_ layout: Layout) -> [TopTabRowSlot] { layout.elements.map(\.slot) }

    private func assertSound(_ layout: Layout, width: CGFloat, _ note: String, file: StaticString = #filePath, line: UInt = #line) {
        var edge: CGFloat = 0
        for element in layout.elements {
            XCTAssertEqual(element.frame.minX, edge, accuracy: 0.01, "\(note): \(element.slot) leaves a gap or overlaps", file: file, line: line)
            XCTAssertEqual(element.frame.height, TopTabMetrics.rowHeight, file: file, line: line)
            XCTAssertGreaterThanOrEqual(element.leading, -0.01, "\(note): \(element.slot)", file: file, line: line)
            XCTAssertLessThanOrEqual(element.leading + element.content, element.frame.width + 0.01, "\(note): \(element.slot) draws outside its slot", file: file, line: line)
            edge = element.frame.maxX
        }
        XCTAssertEqual(edge, width, accuracy: 0.01, "\(note): the row is not filled", file: file, line: line)
        XCTAssertEqual(Set(names(layout)).count, layout.elements.count, "\(note): a slot appears twice", file: file, line: line)
    }

    // MARK: - Everywhere

    func test_nothingOverlapsAndTheCurrentTabIsAlwaysReadableAndInView() throws {
        for width in Self.widths {
            for count in Self.counts {
                for current in Set([0, count / 2, count - 1]) {
                    for start in [0, count / 3, count - 1] {
                        let input = input(width, tabs: count, current: current)
                        let layout = Layout.resolve(input, start: start)
                        let note = "\(Int(width)) pt, \(count) tabs, current \(current), start \(start)"
                        assertSound(layout, width: width, note)

                        let pill = try XCTUnwrap(layout.element(.tab(ids[current])), "\(note): the current tab is out of view")
                        XCTAssertGreaterThanOrEqual(pill.content, M.currentMinimum - 0.01, note)
                        XCTAssertLessThanOrEqual(pill.content, M.currentMaximum + 0.01, note)
                        for item in layout.runItems where item.slot != pill.slot {
                            XCTAssertGreaterThanOrEqual(item.content, M.tabMinimum - 0.01, note)
                            XCTAssertLessThanOrEqual(item.content, M.tabMaximum + 0.01, note)
                        }

                        let run = layout.runItems.map(\.slot)
                        XCTAssertEqual(run, Array(input.today.map(\.slot)[layout.start..<layout.start + run.count]), "\(note): the run is broken")
                        XCTAssertEqual(layout.overflows, run.count < count || !layout.hiddenIcons.isEmpty, note)
                        XCTAssertEqual(layout.element(.all) != nil, layout.overflows, note)
                        XCTAssertNotNil(layout.element(.newTab), note)
                        let stretch = try XCTUnwrap(layout.element(.gap))
                        XCTAssertGreaterThanOrEqual(stretch.content, M.emptyStretch - 0.01, "\(note): nowhere left to move the window from")
                    }
                }
            }
        }
    }

    func test_resolvingAgainFromItsOwnStartChangesNothing() {
        for width in Self.widths {
            for start in 0..<43 {
                let input = input(width, tabs: 43, current: 20)
                let layout = Layout.resolve(input, start: start)
                XCTAssertEqual(Layout.resolve(input, start: layout.start), layout)
            }
        }
    }

    /// The drawings of the approved direction at 1440 points.
    func test_theApprovedMeasurementsAt1440() throws {
        let resting = Layout.resolve(input(1440, tabs: 5))
        func x(_ slot: TopTabRowSlot) throws -> CGFloat {
            let element = try XCTUnwrap(resting.element(slot))
            return element.frame.minX + element.leading
        }
        XCTAssertEqual(try x(.sidebar), 74, accuracy: 0.01)
        XCTAssertEqual(try x(.back), 104, accuracy: 0.01)
        XCTAssertEqual(try x(.reload), 156, accuracy: 0.01)
        XCTAssertEqual(try x(.space), 186, accuracy: 0.01)
        XCTAssertEqual(try x(.favorite(ids[44])), 224, accuracy: 0.01)
        XCTAssertEqual(try x(.tab(ids[0])), 478, accuracy: 0.01)
        XCTAssertEqual(try x(.splitView), 1406, accuracy: 0.01)
        XCTAssertEqual(resting.runItems.map(\.content), [300, 125.5, 125.5, 125.5, 125.5])
        XCTAssertFalse(resting.overflows)

        let crowded = Layout.resolve(input(1440, tabs: 34, pinned: 6))
        XCTAssertEqual(crowded.runItems.count, 3)
        XCTAssertEqual(crowded.runItems[0].content, 300, accuracy: 0.01)
        XCTAssertTrue(crowded.hiddenIcons.isEmpty)
        XCTAssertTrue(crowded.overflows)
    }

    // MARK: - The visible run

    func test_theRunMovesByTheLeastThatIncludesTheCurrentTab() {
        var seed: UInt64 = 7
        func next(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(seed >> 33) % bound
        }
        for _ in 0..<400 {
            let count = 2 + next(40)
            let minimums = (0..<count).map { _ in CGFloat(60 + next(300)) }
            let room = CGFloat(300 + next(900))
            let current = next(count)
            let start = next(count)
            func run(from first: Int) -> Range<Int> {
                var used: CGFloat = 0
                var end = first
                while end < count {
                    used += minimums[end] + (end > first ? M.tabGap : 0)
                    if used > room { break }
                    end += 1
                }
                return first..<max(end, first == current ? first + 1 : end)
            }
            let result = Layout.window(minimums: minimums, room: room, current: current, start: start)
            XCTAssertTrue(result.contains(current))
            XCTAssertEqual(result, run(from: result.lowerBound))
            // starts that leave no room unused at the end, and show the current tab
            let useful = (0..<count).filter { first in
                run(from: first).contains(current) && !(first > 0 && run(from: first - 1).upperBound == count && run(from: first - 1).contains(current))
            }
            let least = useful.map { abs($0 - start) }.min()
            XCTAssertEqual(abs(result.lowerBound - start), least, "\(minimums) room \(room) current \(current) start \(start)")
        }
    }

    func test_theCurrentTabMayBeScrolledOutOfViewAndIsFollowedAgainAfterwards() {
        var scrolled = input(1440, tabs: 43)
        scrolled.followsCurrent = false
        let away = Layout.resolve(scrolled, start: 30)
        XCTAssertEqual(away.start, 30)
        XCTAssertNil(away.element(.tab(ids[0])))
        XCTAssertTrue(away.runItems.allSatisfy { $0.content <= M.tabMaximum + 0.01 })
        XCTAssertGreaterThan(away.runItems.count, 3, "the current tab's width is there for the others")
        assertSound(away, width: 1440, "scrolled away")
        scrolled.followsCurrent = true
        XCTAssertEqual(Layout.resolve(scrolled, start: away.start).start, 0)
    }

    func test_theCurrentTabIsAsWideAsWhatItSays() throws {
        func width(_ wanted: CGFloat, address: CGFloat? = nil, tabs count: Int, in room: CGFloat = 1440) throws -> CGFloat {
            var input = input(room, tabs: count)
            input.currentWanted = .init(whole: wanted, address: address ?? wanted)
            let layout = Layout.resolve(input)
            assertSound(layout, width: room, "wants \(wanted) of \(count)")
            return try XCTUnwrap(layout.element(.tab(ids[0]))).content
        }
        XCTAssertEqual(try width(256, tabs: 3), 256, accuracy: 0.01, "no wider than what it says")
        XCTAssertEqual(try width(90, tabs: 3), M.currentMinimum, accuracy: 0.01)
        XCTAssertEqual(try width(410, tabs: 3), 410, accuracy: 0.01, "nothing is cut short while there is room")
        XCTAssertEqual(try width(900, tabs: 2), M.currentMaximumWithSpare, accuracy: 0.01)
        XCTAssertGreaterThan(try width(480, address: 330, tabs: 43), 329, "the address comes before wider tabs around it")
        XCTAssertLessThan(try width(480, address: 330, tabs: 43), 480, "and they come before the rest of a long title")
        XCTAssertGreaterThanOrEqual(try width(410, tabs: 43, in: 760), M.currentMinimum)
    }

    func test_theAddressTakesWhatTheTitleLeaves() {
        let chrome = M.currentChrome(isSounding: false)
        XCTAssertEqual(M.addressLimit(in: 300, title: 44), 300 - chrome - 44, "a short title gives its room away")
        XCTAssertEqual(M.addressLimit(in: 300, title: 400), 150, "a long one keeps half")
        XCTAssertEqual(M.addressLimit(in: 480, title: 400), 480 - chrome - M.currentTitleComfortable)
        XCTAssertEqual(M.addressLimit(in: 240, title: 400), min(120, 240 - chrome - M.currentTitleMinimum))
        XCTAssertEqual(M.addressLimit(in: 300, title: 44) - M.addressLimit(in: 300, title: 44, isSounding: true), M.closeButton)
    }

    func test_iconsThatDoNotFitCanBeScrolledTo() {
        var crowded = input(1040, tabs: 20, favorites: 4, pinned: 9)
        let rest = Layout.resolve(crowded)
        let folders = crowded.pinned.map(\.slot)
        func shown(_ layout: Layout) -> [TopTabRowSlot] { names(layout).filter(folders.contains) }
        XCTAssertTrue(rest.canScroll(.pinned))
        let count = shown(rest).count
        XCTAssertGreaterThan(count, 1)
        XCTAssertLessThan(count, 9)
        XCTAssertEqual(shown(rest), Array(folders.prefix(count)))

        for start in 1...12 {
            crowded.iconStarts.pinned = start
            let layout = Layout.resolve(crowded)
            let first = min(start, 9 - count)
            XCTAssertEqual(layout.iconStarts.pinned, first)
            XCTAssertEqual(shown(layout), Array(folders[first..<(first + count)]))
            assertSound(layout, width: 1040, "icons scrolled by \(start)")
        }
        XCTAssertFalse(Layout.resolve(input(1440, tabs: 2)).canScroll(.pinned))
    }

    func test_aCurrentTabWithNoOtherInViewIsNoWiderThanDrawn() throws {
        let layout = Layout.resolve(input(760, tabs: 43))
        XCTAssertEqual(layout.runItems.count, 1)
        XCTAssertEqual(try XCTUnwrap(layout.element(.tab(ids[0]))).content, M.currentMaximumAlone, accuracy: 0.01)
    }

    func test_theAllButtonStaysWhileItsListIsOpen() {
        var input = input(1440, tabs: 3)
        XCTAssertNil(Layout.resolve(input).element(.all))
        input.showsAll = true
        let layout = Layout.resolve(input)
        XCTAssertNotNil(layout.element(.all))
        XCTAssertFalse(layout.overflows)
        assertSound(layout, width: 1440, "its list is open")
    }

    // MARK: - What gives way

    func test_thingsGiveWayInOrderAsTheWindowNarrows() {
        func rank(_ width: CGFloat) -> [Bool] {
            var input = input(width, tabs: 4)
            input.space = .init(short: M.icon, full: 90)
            input.player = .init(short: 49, full: 262)
            let layout = Layout.resolve(input)
            return [
                layout.style.fullSpace, layout.style.fullPlayer,
                layout.element(.folder(ids[50])) != nil, layout.element(.favorite(ids[44])) != nil,
                layout.element(.tab(ids[0])) != nil && layout.element(.newTab) != nil,
            ]
        }
        var seen: Set<Int> = []
        for width in stride(from: CGFloat(2400), through: 760, by: -10) {
            let kept = rank(width)
            XCTAssertEqual(kept, kept.sorted { !$0 && $1 }, "\(width): something went before its turn: \(kept)")
            seen.insert(kept.filter { $0 }.count)
        }
        XCTAssertEqual(seen, [1, 2, 3, 4, 5], "every step happens at some width")
    }

    func test_aTornOffWindowKeepsItsWarningInPlaceOfTheSpace() throws {
        for width in Self.widths {
            for count in Self.counts {
                var input = input(width, tabs: count, favorites: 0, pinned: 0)
                input.warning = .init(short: 126, full: 262)
                let layout = Layout.resolve(input)
                assertSound(layout, width: width, "torn off at \(width) with \(count)")
                XCTAssertNil(layout.element(.space))
                let warning = try XCTUnwrap(layout.element(.warning))
                XCTAssertEqual(warning.content, layout.style.fullWarning ? 262 : 126)
                XCTAssertNotNil(layout.element(.tab(ids[0])))
                XCTAssertEqual(try XCTUnwrap(layout.runItems.first).leading, M.tabGap / 2, accuracy: 0.01, "as close as the tabs to each other")
                if width >= 1280 { XCTAssertTrue(layout.style.fullWarning, "full text strength while there is room") }
            }
        }
    }

    /// With everything there is to show at once, in the smallest window.
    func test_thePageMenuAlwaysHasRoom() throws {
        typealias Alternatives = Layout.Alternatives
        let player = Alternatives(short: 57, full: 300), calendar = Alternatives(short: 66, full: 112)
        var cases: [(String, Layout.Input)] = []
        var torn = input(760, tabs: 43, favorites: 0, pinned: 0)
        torn.warning = .init(short: 134, full: 290)
        torn.player = player
        cases.append(("torn off", torn))
        var temporary = input(760, tabs: 43, favorites: 0, pinned: 0)
        temporary.space = .init(short: 96, full: 180)
        temporary.player = player
        cases.append(("temporary", temporary))
        var folder = input(760, tabs: 43, current: nil, favorites: 12)
        folder.pinned = pins(9, current: 4)
        folder.player = player
        folder.calendar = calendar
        cases.append(("in a folder", folder))
        for (name, var input) in cases {
            input.all = 81
            for showsAll in [false, true] {
                input.showsAll = showsAll
                let layout = Layout.resolve(input)
                assertSound(layout, width: 760, name)
                let pill = try XCTUnwrap(layout.elements.first { $0.slot == layout.current })
                XCTAssertNotEqual(TopTabRowCurrent.face(pill.content), .icon, "\(name): \(pill.content) leaves the page without its menu")
                XCTAssertGreaterThanOrEqual(try XCTUnwrap(layout.element(.gap)).content, M.emptyStretch - 0.01, name)
            }
        }
        XCTAssertEqual(Layout.resolve(folder).element(.calendar)?.content, calendar.short, "the minutes go before the page's own controls")
    }

    func test_incognitoShowsTodaysTabsOnlyAndNoSeparators() {
        var input = input(1100, tabs: 3, favorites: 0, pinned: 0)
        input.space = .init(short: 96, full: 96)
        let layout = Layout.resolve(input)
        XCTAssertEqual(layout.element(.space)?.content, 96, "the word Incognito never gives way")
        XCTAssertFalse(layout.elements.contains { $0.group == .favorites || $0.group == .pinned })
        assertSound(layout, width: 1100, "incognito")
    }

    // MARK: - Where the current tab is

    func test_aPinnedCurrentTabOpensInItsOwnPlace() throws {
        for width in Self.widths {
            for count in [0, 3, 43] {
                var input = input(width, tabs: count, current: nil)
                input.pinned = pins(3, current: 1)
                let layout = Layout.resolve(input)
                assertSound(layout, width: width, "pinned current at \(width) with \(count)")
                let pill = try XCTUnwrap(layout.element(.tab(ids[40])), "the current tab never folds away")
                XCTAssertEqual(pill.group, .pinned)
                let folder = try XCTUnwrap(layout.element(.folder(ids[51])), "and never without the folder it is in")
                XCTAssertEqual(folder.frame.maxX, pill.frame.minX, accuracy: 0.01, "side by side")
                XCTAssertGreaterThanOrEqual(pill.content, M.currentMinimum - 0.01)
                XCTAssertNil(layout.element(.address))
            }
        }
        var wide = input(1440, tabs: 3, current: nil)
        wide.pinned = pins(3, current: 1)
        let row = names(Layout.resolve(wide))
        XCTAssertEqual(row.filter(pins(3, current: 1).map(\.slot).contains), pins(3, current: 1).map(\.slot), "in order, not moved")
    }

    func test_withoutACurrentTabAnAddressFieldStartsTodaysTabs() throws {
        for count in [0, 4, 43] {
            var input = input(1440, tabs: count, current: nil)
            input.needsAddress = true
            let layout = Layout.resolve(input)
            assertSound(layout, width: 1440, "no current tab, \(count)")
            XCTAssertEqual(layout.runItems.first?.slot, .address)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(layout.element(.address)).content, M.currentMinimum)
        }
    }

    func test_aSplitIsOneItemAndTheRowLosesNavigationWhileItShows() throws {
        var input = input(1440, tabs: 4, current: nil)
        input.today[1] = TopTabRowEntry(slot: .split(ids[60]), shape: .split(panes: 2), isCurrent: true)
        input.isSplitShowing = true
        let layout = Layout.resolve(input)
        assertSound(layout, width: 1440, "split")
        for slot: TopTabRowSlot in [.back, .forward, .reload, .splitView] { XCTAssertNil(layout.element(slot)) }
        let split = try XCTUnwrap(layout.element(.split(ids[60])))
        XCTAssertEqual(split.content, M.split(2, pane: M.paneMaximum), accuracy: 0.01)

        let place = TopTabRowPlace(width: split.frame.width, leading: split.leading, content: split.content)
        let panes = TopTabRowSplit.panes(2, in: place)
        XCTAssertEqual(panes.map(\.width).reduce(0, +), place.width, accuracy: 0.01, "the panes share the whole slot")
        XCTAssertEqual(panes[0].leading, place.leading + M.splitInset, accuracy: 0.01)
        XCTAssertEqual(panes[1].width + panes[1].leading - (panes[0].leading + panes[0].content), M.tabGap, accuracy: 0.01)

        input.today[1].shape = .split(panes: 4)
        input.width = 760
        assertSound(Layout.resolve(input), width: 760, "four panes in the smallest window")
        XCTAssertNotNil(Layout.resolve(input).element(.split(ids[60])))
    }

    func test_tidyGroupsAreDividersAndNeverEndTheRun() {
        for width in Self.widths {
            var input = input(width, tabs: 12)
            for index in [9, 6, 3] { input.today.insert(TopTabRowEntry(slot: .tidy(ids[index]), shape: .tidy), at: index) }
            for start in 0..<input.today.count {
                let layout = Layout.resolve(input, start: start)
                assertSound(layout, width: width, "tidy groups at \(width)")
                let last = layout.elements.last { $0.group == .today }?.slot
                if case .tidy = last { XCTFail("a divider with nothing after it at \(width)") }
            }
        }
    }

    // MARK: - Closing several in a row

    private func closeCenter(_ element: Layout.Element?) throws -> CGFloat {
        let element = try XCTUnwrap(element)
        return element.frame.minX + element.leading + element.content - M.actionOverhang - M.closeButton / 2
    }

    func test_afterACloseTheNextTabsButtonIsInTheSamePlace() throws {
        for (width, count) in [(CGFloat(1440), 5), (1440, 43), (1100, 12), (2560, 12)] {
            var input = input(width, tabs: count)
            var layout = Layout.resolve(input)
            let index = min(1, layout.runItems.count - 1)
            guard layout.runItems.count > 2 || layout.hasMoreAfter else { continue }
            let pointer = try closeCenter(layout.runItems[index])
            let newTab = try XCTUnwrap(layout.element(.newTab)).frame
            for round in 0..<2 where layout.runItems.count > index + 1 || layout.hasMoreAfter {
                let closed = layout.runItems[index].slot
                let frozen = layout.freezing(closing: closed)
                input.today.removeAll { $0.slot == closed }
                layout = Layout.resolve(input, frozen: frozen)
                assertSound(layout, width: width, "frozen, round \(round)")
                XCTAssertEqual(try closeCenter(layout.runItems[index]), pointer, accuracy: 0.01, "\(width), \(count) tabs, round \(round)")
                XCTAssertEqual(layout.element(.newTab)?.frame, newTab, "New Tab must not slide into the emptied slot")
            }
        }
    }

    func test_closingTheLastTabKeepsTheRightEdgeUntilTheyCannotGrow() throws {
        var input = input(1440, tabs: 5)
        var layout = Layout.resolve(input)
        let pointer = try closeCenter(layout.runItems.last)
        for remaining in stride(from: 4, through: 2, by: -1) {
            let frozen = layout.freezing(closing: layout.runItems.last?.slot)
            input.today.removeLast()
            layout = Layout.resolve(input, frozen: frozen)
            assertSound(layout, width: 1440, "\(remaining) left")
            XCTAssertEqual(try closeCenter(layout.runItems.last), pointer, accuracy: 0.01, "\(remaining) left")
            XCTAssertTrue(layout.runItems.dropFirst().allSatisfy { $0.content <= M.tabMaximum + 0.01 })
        }
        XCTAssertNotNil(layout.element(.blank(0)), "past their maximum the tabs move over instead")
        XCTAssertNil(Layout.resolve(input).element(.blank(0)), "and settle when the freeze ends")
    }

    func test_aNewCurrentTabWaitsForItsWidth() throws {
        var input = input(1440, tabs: 5)
        let layout = Layout.resolve(input)
        input.today.removeFirst()
        input.today[2].isCurrent = true
        let frozen = Layout.resolve(input, frozen: layout.freezing(closing: .tab(ids[0])))
        let next = try XCTUnwrap(frozen.element(.tab(ids[3])))
        XCTAssertLessThan(next.content, M.addressMinimumWidth)
        XCTAssertEqual(frozen.current, .tab(ids[3]))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(Layout.resolve(input).element(.tab(ids[3]))).content, M.currentMinimum)
    }

    func test_closingATabShownBesideItsFolderMovesNothing() throws {
        var input = input(1440, tabs: 4, current: nil)
        input.pinned.insert(TopTabRowEntry(slot: .tab(ids[40]), shape: .tab, isCurrent: true), at: 1)
        let layout = Layout.resolve(input)
        let before = layout.runItems.map(\.frame)
        input.pinned.remove(at: 1)
        input.needsAddress = true
        var frozen = Layout.resolve(input, frozen: layout.freezing(closing: nil))
        XCTAssertEqual(frozen.runItems.map(\.frame), before)
        XCTAssertNil(frozen.element(.address), "the address field waits for the freeze to end")
        // a second close while frozen finds the same places again
        frozen = Layout.resolve(input, frozen: frozen.freezing(closing: nil))
        XCTAssertEqual(frozen.runItems.map(\.frame), before)
        assertSound(frozen, width: 1440, "held in place")
    }

    func test_theNextCurrentTabIsBroughtIntoViewWithoutChangingAWidth() throws {
        for (current, next) in [(0, 30), (30, 2)] {
            var input = input(1440, tabs: 43, current: current)
            let layout = Layout.resolve(input, start: current)
            let widths = layout.runItems.map(\.content)
            let target = input.today[next].slot
            input.today.remove(at: current)
            for index in input.today.indices { input.today[index].isCurrent = input.today[index].slot == target }
            let frozen = Layout.resolve(input, frozen: layout.freezing(closing: .tab(ids[current])))
            assertSound(frozen, width: 1440, "from \(current) to \(next)")
            XCTAssertNotNil(frozen.element(target), "nothing selected is in the row")
            XCTAssertEqual(frozen.runItems.map(\.content), widths)
            XCTAssertEqual(frozen.element(.newTab)?.frame, layout.element(.newTab)?.frame)
        }
    }

    func test_aFoldedBookmarkThatBecomesTheCurrentTabTakesTheLastIconsPlace() throws {
        var input = input(760, tabs: 43, favorites: 2, pinned: 0)
        input.pinned = pins(6)
        let layout = Layout.resolve(input)
        XCTAssertFalse(layout.hiddenIcons.isEmpty, "test precondition")
        input.pinned = pins(6, current: 5)
        input.today.removeFirst()
        let frozen = Layout.resolve(input, frozen: layout.freezing(closing: .tab(ids[0])))
        assertSound(frozen, width: 760, "a folded pin")
        XCTAssertNotNil(frozen.element(.tab(ids[40])))
        XCTAssertNotNil(frozen.element(.folder(ids[55])), "with its folder")
        XCTAssertEqual(frozen.element(.newTab)?.frame, layout.element(.newTab)?.frame)

        var roomy = self.input(1440, tabs: 43, favorites: 3, pinned: 0)
        roomy.pinned = pins(3)
        let whole = Layout.resolve(roomy)
        let run = whole.runItems.map(\.frame)
        roomy.pinned = pins(3, current: 0)
        roomy.today.removeFirst()
        let held = Layout.resolve(roomy, frozen: whole.freezing(closing: .tab(ids[0])))
        assertSound(held, width: 1440, "a pin in view")
        XCTAssertEqual(held.runItems.map(\.frame), run, "the tabs do not notice")
        XCTAssertEqual(held.element(.tab(ids[40]))?.content, M.icon)
        XCTAssertEqual(TopTabRowCurrent.face(M.icon), .icon, "only an icon fits there until the freeze ends")
    }

    func test_theControlsAroundTheTabsAreHeldToo() throws {
        var input = input(1440, tabs: 5, current: nil)
        input.today[1] = TopTabRowEntry(slot: .split(ids[60]), shape: .split(panes: 2), isCurrent: true)
        input.isSplitShowing = true
        input.player = .init(short: 49, full: 262)
        let layout = Layout.resolve(input)
        let frozen = layout.freezing(closing: nil)
        input.today[1] = TopTabRowEntry(slot: .tab(ids[61]), shape: .tab, isCurrent: true)
        input.isSplitShowing = false
        input.player = nil
        input.all += 10
        let held = Layout.resolve(input, frozen: frozen)
        XCTAssertEqual(held.elements.map(\.frame), layout.elements.map(\.frame), "navigation and the split button wait")
        XCTAssertEqual(held.current, .tab(ids[61]))
        XCTAssertNotNil(Layout.resolve(input).element(.back))
    }

    func test_theAddressFieldKeepsItsPlaceWhileTabsAreClosed() throws {
        var input = input(1440, tabs: 6, current: nil)
        input.needsAddress = true
        var layout = Layout.resolve(input)
        let address = try XCTUnwrap(layout.element(.address)).frame
        let closing = try XCTUnwrap(layout.element(.tab(ids[2]))).frame
        for next in [3, 4] {
            let slot = TopTabRowSlot.tab(ids[next - 1])
            let frozen = layout.freezing(closing: slot)
            input.today.removeAll { $0.slot == slot }
            layout = Layout.resolve(input, frozen: frozen)
            assertSound(layout, width: 1440, "closing beside the address field")
            XCTAssertEqual(layout.element(.address)?.frame, address)
            XCTAssertEqual(layout.element(.tab(ids[next]))?.frame, closing)
        }
    }

    func test_closingAWholeTidyGroupMovesNoCloseButton() throws {
        var input = input(1440, tabs: 6, current: nil)
        input.needsAddress = true
        input.today.insert(TopTabRowEntry(slot: .tidy(ids[3]), shape: .tidy), at: 3)
        input.today.insert(TopTabRowEntry(slot: .tidy(ids[2]), shape: .tidy), at: 2)
        let layout = Layout.resolve(input)
        let place = try XCTUnwrap(layout.element(.tab(ids[2]))).frame
        // the only tab of its group, so its line goes with it
        input.today.removeAll { $0.slot == .tab(ids[2]) || $0.slot == .tidy(ids[2]) }
        let held = Layout.resolve(input, frozen: layout.freezing(closing: .tab(ids[2])))
        assertSound(held, width: 1440, "a group less")
        XCTAssertEqual(held.element(.tab(ids[3]))?.frame, place)
    }

    // MARK: - The list

    func test_theListFlowsDownItsColumnsWithoutStrandingAHeading() throws {
        func entries(_ groups: [Int]) -> [TopTabRowListEntry] {
            var result: [TopTabRowListEntry] = []
            for count in groups {
                result.append(.heading("Group", id: result.count))
                for _ in 0..<count { result.append(.tab(UUID(), depth: 0)) }
            }
            return result
        }
        for groups in [[1], [8, 34], [2, 1, 1, 1, 9, 30], [43]] {
            for width in Self.widths {
                let entries = entries(groups)
                let layout = TopTabRowListLayout(entries: entries, rowWidth: width)
                XCTAssertLessThanOrEqual(layout.width, width - 2 * OrbitMetrics.cardInset)
                XCTAssertLessThanOrEqual(layout.columns.count, 3)
                XCTAssertEqual(layout.columns.flatMap { Array($0) }, Array(entries.indices), "every entry once, in order")
                for column in layout.columns {
                    XCTAssertNotNil(entries[column].last?.stop, "a heading at the foot of a column")
                    XCTAssertLessThanOrEqual(entries[column].map(\.height).reduce(0, +), layout.columnHeight + 0.01)
                }
            }
        }
        let many = entries([43])
        let layout = TopTabRowListLayout(entries: many, rowWidth: 1440)
        XCTAssertEqual(layout.columns.count, 3)
        var fewer = many
        let closed = layout.columns[1].lowerBound + 2
        let place = try XCTUnwrap(layout.frame(of: try XCTUnwrap(many[closed].stop), in: many))
        fewer.remove(at: closed)
        let held = TopTabRowListLayout(entries: fewer, rowWidth: 1440, height: layout.columnHeight)
        XCTAssertEqual(held.frame(of: try XCTUnwrap(fewer[closed].stop), in: fewer), place, "the next row takes the closed one's place")
        XCTAssertEqual(held.stop(at: CGPoint(x: place.midX, y: place.midY), in: fewer), fewer[closed].stop)
        XCTAssertNil(held.stop(at: CGPoint(x: place.minX - 1, y: place.midY), in: fewer), "between two columns")
        XCTAssertEqual(TopTabRowListLayout.offset(showing: CGRect(x: 0, y: 320, width: 1, height: 32), from: 0, height: 320), 32, "one row at a time")
        XCTAssertEqual(TopTabRowListLayout.offset(showing: CGRect(x: 0, y: 64, width: 1, height: 32), from: 0, height: 320), 0)
    }

    // MARK: - Keyboard order

    func test_keyboardStepsStopAtTheEndsAndGroupsGoRound() {
        let a = TopTabRowStop.tab(ids[0]), b = TopTabRowStop.tab(ids[1]), folder = TopTabRowStop.folder(ids[2])
        let stops = TopTabRowStops(groups: [[.space], [], [folder], [a, b, .all], [.newTab], [.library]])
        XCTAssertEqual(stops.groups.count, 5, "empty groups are passed over")
        XCTAssertEqual(stops.step(from: a, by: 1), b)
        XCTAssertEqual(stops.step(from: a, by: -1), folder)
        XCTAssertEqual(stops.step(from: .space, by: -1), .space)
        XCTAssertEqual(stops.step(from: .library, by: 1), .library)
        XCTAssertEqual(stops.jump(from: b, by: 1), .newTab)
        XCTAssertEqual(stops.jump(from: b, by: -1), folder)
        XCTAssertEqual(stops.jump(from: .library, by: 1), .space)
        XCTAssertEqual(stops.afterClosing(a), b)
        XCTAssertEqual(stops.afterClosing(b), a, "the previous one at the end, not the All button")
        XCTAssertNotNil(stops.afterClosing(folder))
    }
}
