import XCTest

@MainActor
final class FloatingVideoTests: XCTestCase {
    func testVideoContinuesAcrossTabsAndReturnsAtTheSeekPosition() throws {
        continueAfterFailure = false
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "FloatingVideo", withExtension: "html"))
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-OrbitDemo", "YES", "-OrbitAppearance", "light", "-OrbitScene", "page",
                               "-OrbitPage", url.absoluteString, "-floatVideoWhenLeavingTab", "YES"]
        app.launch()
        let play = app.buttons["Play fixture"]
        XCTAssertTrue(play.waitForExistence(timeout: 30))
        play.tap()
        let state = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Playing '")).firstMatch
        XCTAssertTrue(state.waitForExistence(timeout: 10))
        let overview = app.buttons["Tab Overview"].firstMatch
        if overview.exists && overview.isHittable {
            overview.tap()
        } else {
            let address = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Address'")).firstMatch
            address.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)),
                       withVelocity: .default, thenHoldForDuration: 0)
        }
        let cards = app.buttons.matching(identifier: "TabCard")
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 10))
        let other = try XCTUnwrap(cards.allElementsBoundByIndex.first { !$0.isSelected && $0.isHittable })
        other.tap()
        XCTAssertTrue(cards.firstMatch.waitForNonExistence(timeout: 8))

        let player = app.buttons["FloatingVideo"]
        XCTAssertTrue(player.waitForExistence(timeout: 8))
        let position = app.sliders["FloatingVideoPosition"]
        // the controls fade a moment after they show; a tap brings them back.
        func showControls() {
            for _ in 0..<4 where !position.exists {
                player.tap()
                if position.waitForExistence(timeout: 1.5) { return }
            }
        }
        func reach(_ seconds: Int, within timeout: TimeInterval) throws -> Int {
            let deadline = Date.now.addingTimeInterval(timeout)
            var latest = -1
            while Date.now < deadline {
                showControls()
                latest = time(position) ?? latest
                if latest >= seconds { return latest }
                RunLoop.current.run(until: Date.now.addingTimeInterval(0.08))
            }
            XCTFail("the video is at \(latest), not \(seconds)")
            return latest
        }
        let start = try reach(0, within: 6)
        let beforeSkip = try reach(start + 1, within: 6)
        showControls()
        app.buttons["Forward 10 seconds"].tap()
        // nine seconds of play alone would take longer than this.
        _ = try reach(beforeSkip + 9, within: 5)
        showControls()
        app.buttons["Back to tab"].tap()
        XCTAssertTrue(state.waitForExistence(timeout: 10))
        XCTAssertFalse(position.exists)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(Int(state.label.dropFirst("Playing ".count))), beforeSkip + 9)
    }

    private func time(_ slider: XCUIElement) -> Int? {
        guard slider.exists, let parts = (slider.value as? String)?.split(separator: ":").compactMap({ Int($0) }), parts.count >= 2 else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }
}
