//  A pane shows its page, so the page must be declared visible. These pin the rule the check uses, that it goes quiet once its few runs are done, and that the engine records what a pane declared.

import XCTest
@testable import Orbit

@MainActor
final class PageVisibilityWatchdogTests: XCTestCase {

    func test_aShownPageDeclaredHiddenOrNeverDeclaredNeedsRepair() {
        XCTAssertTrue(PageVisibilityWatchdog.needsRepair(declaredVisible: false, viewIsHidden: false, paneIsShowingIt: true))
        XCTAssertTrue(PageVisibilityWatchdog.needsRepair(declaredVisible: nil, viewIsHidden: false, paneIsShowingIt: true))
        XCTAssertTrue(PageVisibilityWatchdog.needsRepair(declaredVisible: true, viewIsHidden: true, paneIsShowingIt: true), "a hidden view paints nothing whatever was declared")
    }

    func test_aPageThatIsShownAndDeclaredVisibleIsLeftAlone() {
        XCTAssertFalse(PageVisibilityWatchdog.needsRepair(declaredVisible: true, viewIsHidden: false, paneIsShowingIt: true))
    }

    func test_aPageNoPaneIsShowingIsNeverTouched() {
        XCTAssertFalse(PageVisibilityWatchdog.needsRepair(declaredVisible: false, viewIsHidden: true, paneIsShowingIt: false), "a warm page in the background stays hidden")
    }

    func test_aShownPageLeftSeeThroughNeedsRepairButOneFadingOutDoesNot() {
        XCTAssertTrue(PageVisibilityWatchdog.needsRepair(declaredVisible: true, viewIsHidden: false, paneIsShowingIt: true, alphaValue: 0))
        XCTAssertTrue(PageVisibilityWatchdog.needsRepair(declaredVisible: true, viewIsHidden: false, paneIsShowingIt: true, alphaValue: 0.5))
        XCTAssertFalse(PageVisibilityWatchdog.needsRepair(declaredVisible: true, viewIsHidden: false, paneIsShowingIt: true, alphaValue: 0.5, isFadingOut: true))
    }

    // MARK: - The checks after a trigger

    private let page = UUID()
    private let host = UUID()

    private func waitUntil(_ description: String, _ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate() {
            guard ContinuousClock.now < deadline else { return XCTFail("timed out waiting for: \(description)") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func test_theChecksRunAtAQuarterSecondOneAndAHalfAndFive() {
        XCTAssertEqual(PageVisibilityWatchdog.checkDelays, [0.25, 1.5, 5])
    }

    func test_theChecksRunOnceEachThenGoQuiet() async throws {
        var checks = 0
        let sequence = PageVisibilityCheckSequence(delays: [0.02, 0.04, 0.06])
        sequence.watch(page: page, host: host) { checks += 1 }
        XCTAssertTrue(sequence.isQuiet, "a container in no window has nothing to check")

        sequence.joinWindow()
        XCTAssertFalse(sequence.isQuiet)
        try await waitUntil("the third check") { checks == 3 }

        XCTAssertTrue(sequence.isQuiet, "a settled pane must hold no timer")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(checks, 3)
    }

    func test_anUnchangedUpdateDoesNotStartTheChecksAgainButANewPageHostOrTriggerDoes() async throws {
        var checks = 0
        let sequence = PageVisibilityCheckSequence(delays: [0.02])
        sequence.joinWindow()
        sequence.watch(page: page, host: host) { checks += 1 }
        try await waitUntil("the first check") { checks == 1 }

        sequence.watch(page: page, host: host) { checks += 100 }
        XCTAssertTrue(sequence.isQuiet, "a SwiftUI update showing the same page restarted the checks")

        let otherPage = UUID()
        sequence.watch(page: otherPage, host: host) { checks += 1 }
        XCTAssertFalse(sequence.isQuiet, "a different page must be checked")
        try await waitUntil("the check of the new page") { checks == 2 }

        sequence.watch(page: otherPage, host: UUID()) { checks += 1 }
        try await waitUntil("the check for the new host") { checks == 3 }

        sequence.restart()
        try await waitUntil("the check after a window event") { checks == 4 }
        XCTAssertTrue(sequence.isQuiet)
    }

    func test_leavingTheWindowEndsTheChecks() async throws {
        var checks = 0
        let sequence = PageVisibilityCheckSequence(delays: [0.02])
        sequence.joinWindow()
        sequence.watch(page: page, host: host) { checks += 1 }

        sequence.leaveWindow()

        XCTAssertTrue(sequence.isQuiet)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(checks, 0)
    }

    func test_theEngineRecordsWhatThePaneDeclared() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            let contents = try await WebKitLiveEngineHost.makeContents()
            defer { contents.close() }
            XCTAssertNil(contents.declaredVisibility, "nothing declared yet")
            contents.setVisible(true)
            XCTAssertEqual(contents.declaredVisibility, true)
            contents.setVisible(false)
            XCTAssertEqual(contents.declaredVisibility, false)
        }
    }
}
