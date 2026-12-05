// middle-clicking a link in a page, as the engine reports it, opens the tab after the page's own tab

import XCTest
@testable import Orbit

@MainActor
final class BackgroundTabPlacementEnvironmentTests: XCTestCase {

    private lazy var env: AppEnvironment = AppEnvironment.demo

    func testMiddleClickingALinkOpensItAfterThePageItWasClickedIn() throws {
        let spaceID = env.createSpace(name: "Middle click", icon: "circle", iconIsEmoji: false, theme: SpaceTheme(), profileID: env.createDefaultProfileIfNeeded())
        let a = env.openTab(url: URL(string: "https://a.example.com/")!, in: spaceID, activate: false)
        let b = env.openTab(url: URL(string: "https://b.example.com/")!, in: spaceID, activate: false)
        let c = env.openTab(url: URL(string: "https://c.example.com/")!, in: spaceID, activate: false)
        let page = MockWebContents()
        env._test_attachWebContents(page, for: a)

        func middleClick(_ name: String) -> Bool {
            env.webContents(page, requestsNewContent: NewContentRequest(url: URL(string: "https://\(name).example.com/")!, disposition: .newBackgroundTab, isUserGesture: true))
        }
        XCTAssertTrue(middleClick("one"))
        XCTAssertTrue(middleClick("two"))

        let today = try XCTUnwrap(env.space(spaceID)).today
        XCTAssertEqual(today.count, 5)
        XCTAssertEqual(Array(today.prefix(1)), [a])
        XCTAssertEqual(today.suffix(2), [b, c], "the new tabs went to the bottom")
        let opened = today[1...2].compactMap { env.tab($0)?.url.host() }
        XCTAssertEqual(opened, ["one.example.com", "two.example.com"], "a run of middle-clicks must keep its order")
        env._test_detachWebContents(for: a)
    }
}
