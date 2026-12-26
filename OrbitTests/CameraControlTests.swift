import CoreGraphics
import Foundation
import XCTest

final class CameraControlTests: XCTestCase {
    private let page = CameraControlTravel(contentHeight: 5000, viewHeight: 800, topInset: 50, bottomInset: 100)

    func testPercentAndOffsetAgreeAcrossThePage() {
        XCTAssertEqual(page.offset(atPercent: 0), -50)
        XCTAssertEqual(page.offset(atPercent: 100), 4300)
        for percent in 0...100 {
            XCTAssertEqual(page.percent(at: page.offset(atPercent: Double(percent))), Double(percent), accuracy: 0.0001)
        }
    }

    func testBouncingPastAnEndStaysInsideTheSlider() {
        XCTAssertEqual(page.percent(at: -400), 0)
        XCTAssertEqual(page.percent(at: 9000), 100)
        XCTAssertEqual(page.offset(atPercent: 140), 4300)
        XCTAssertEqual(page.offset(atPercent: -3), -50)
    }

    func testAPageThatFitsDoesNotScroll() {
        let short = CameraControlTravel(contentHeight: 300, viewHeight: 800, topInset: 50, bottomInset: 100)
        XCTAssertFalse(short.isScrollable)
        XCTAssertEqual(short.percent(at: 20), 0)
        XCTAssertEqual(short.offset(atPercent: 80), -50)
    }

    func testEasingLandsWithoutOvershootingAtAnyFrameRate() {
        for rate in [30.0, 60, 120] {
            for (start, target) in [(0.0, 4000.0), (4000.0, 120.0)] as [(CGFloat, CGFloat)] {
                var offset = start
                var frames = 0
                while offset != target, frames < 1000 {
                    let next = CameraControlTravel.step(from: offset, to: target, elapsed: 1 / rate)
                    XCTAssertLessThan(abs(next - target), abs(offset - target))
                    XCTAssertTrue((min(start, target)...max(start, target)).contains(next))
                    offset = next
                    frames += 1
                }
                XCTAssertEqual(offset, target)
                XCTAssertLessThan(Double(frames) / rate, 0.8)
            }
        }
    }

    func testTheLastActionUsedComesFirstWithinTheRoomThereIs() {
        var configuration = CameraControlConfiguration()
        configuration.actions = .init(order: [.newTab, .reload, .back, .share], hidden: [.back])
        XCTAssertEqual(configuration.offeredActions(limit: 7, lastUsed: nil), [.newTab, .reload, .share])
        XCTAssertEqual(configuration.offeredActions(limit: 7, lastUsed: .share), [.share, .newTab, .reload])
        XCTAssertEqual(configuration.offeredActions(limit: 7, lastUsed: .back), [.newTab, .reload, .share], "a hidden action came back")
        XCTAssertEqual(configuration.offeredActions(limit: 2, lastUsed: .share), [.newTab, .reload], "an action there is no room for took a place")
        configuration.firstAction = .reload
        XCTAssertEqual(configuration.offeredActions(limit: 7, lastUsed: .share), [.reload, .newTab, .share], "the last one used came before the one picked to open on")
        configuration.firstAction = .back
        XCTAssertEqual(configuration.offeredActions(limit: 7, lastUsed: .share), [.share, .newTab, .reload], "a hidden pick should fall back to the last used")
    }

    func testAnActionShowsTheSymbolItWasGiven() {
        var configuration = CameraControlConfiguration()
        XCTAssertEqual(configuration.symbol(for: .reload), CameraControlAction.reload.symbol)
        configuration.symbols["reload"] = "leaf"
        XCTAssertEqual(configuration.symbol(for: .reload), "leaf")
    }

    func testAStepOfThePageSliderIsAFractionOfAScreenOnALongPage() {
        let long = CameraControlTravel(contentHeight: 80_000, viewHeight: 800, topInset: 0, bottomInset: 0)
        let step = long.offset(atPercent: 1 / CameraControlTravel.stepsPerPercent) - long.offset(atPercent: 0)
        XCTAssertLessThan(step, 800 / 4)
        XCTAssertEqual(CameraControlTravel.snapped(43.27), 43.2, accuracy: 0.0001)
        XCTAssertEqual(CameraControlTravel.snapped(180), 100)
    }

    func testAnArrangementMovesAndHidesWithoutLosingAnything() {
        var actions = CameraControlArrangement<CameraControlAction>(order: [.newTab, .reload, .back, .share], hidden: [.share])
        XCTAssertEqual(actions.shown, [.newTab, .reload, .back], "an action this build adds showed up unasked")
        XCTAssertEqual(Set(actions.order), Set(CameraControlAction.allCases))
        actions.move(from: IndexSet(integer: 0), to: 3)
        XCTAssertEqual(actions.shown, [.reload, .back, .newTab])
        actions.setShown(false, .back)
        XCTAssertEqual(actions.shown, [.reload, .newTab])
        actions.setShown(true, .back)
        XCTAssertEqual(actions.shown, [.reload, .back, .newTab], "an action switched back on lost its place")
        actions.move(from: IndexSet(integer: 3), to: 0)
        XCTAssertEqual(Array(actions.order.prefix(4)), [.share, .reload, .back, .newTab])
    }

    func testASavedConfigurationComesBackAndSurvivesAnotherBuildsChoices() throws {
        var saved = CameraControlConfiguration()
        saved.kind = .actions
        saved.actions.move(from: IndexSet(integer: 1), to: 0)
        saved.symbols["reload"] = "leaf"
        saved.press = .scrollToTop
        saved.idleMinutes = 0
        saved.firstAction = .share
        XCTAssertEqual(try JSONDecoder().decode(CameraControlConfiguration.self, from: JSONEncoder().encode(saved)), saved)

        let earlier = try JSONDecoder().decode(CameraControlConfiguration.self, from: Data(#"{"controls":{"order":["tabs"],"hidden":[]},"kind":"teleport","press":"reload","volumeUp":"teleport","idleMinutes":5}"#.utf8))
        XCTAssertEqual(earlier.kind, .page)
        XCTAssertEqual(CameraControlConfiguration().idleMinutes, 2)
        XCTAssertEqual(earlier.press, .reload)
        XCTAssertNil(earlier.volumeUp)
        XCTAssertEqual(earlier.idleMinutes, 5)

        let json = Data(#"{"order":["reload","teleport","newTab","reload"],"hidden":["newTab","teleport"]}"#.utf8)
        let other = try JSONDecoder().decode(CameraControlArrangement<CameraControlAction>.self, from: json)
        XCTAssertEqual(Array(other.order.prefix(2)), [.reload, .newTab])
        XCTAssertEqual(other.shown, [.reload])
    }

    func testTabTitlesFitTheOverlay() {
        XCTAssertEqual(CameraControlLayout.title("  Orbit \n", host: "example.com"), "Orbit")
        XCTAssertEqual(CameraControlLayout.title(" ", host: "example.com"), "example.com")
        XCTAssertEqual(CameraControlLayout.title("", host: nil), "Untitled")
        let long = CameraControlLayout.title(String(repeating: "page ", count: 20), host: nil)
        XCTAssertLessThanOrEqual(long.count, CameraControlLayout.titleLimit)
        XCTAssertTrue(long.hasSuffix("…"))
    }

    func testATabIsFoundByItsIdentity() {
        let ids = [UUID(), UUID()]
        let layout = CameraControlLayout(kind: .tabs, spaceID: nil, tabs: ids.map { .init(id: $0, title: "Same") }, spaces: [], actions: [])
        XCTAssertEqual(layout.tabIndex(of: ids[1]), 1)
        XCTAssertNil(layout.tabIndex(of: UUID()))
        XCTAssertNil(layout.tabIndex(of: nil))
    }
}
