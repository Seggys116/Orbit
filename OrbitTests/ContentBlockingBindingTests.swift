import XCTest

@MainActor
final class ContentBlockingBindingTests: XCTestCase {

    private var createdDirectories: [URL] = []

    override func tearDown() {
        for directory in createdDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        createdDirectories = []
        super.tearDown()
    }

    @MainActor
    private final class RecordingBinding: ContentBlockerBinding {
        var supportsContentBlocking: Bool
        var canCountBlockedRequests: Bool
        private(set) var applied: [ContentBlocker?] = []

        init(supports: Bool, counts: Bool = false) {
            supportsContentBlocking = supports
            canCountBlockedRequests = counts
        }

        func applyContentBlocker(_ blocker: ContentBlocker?) async {
            applied.append(blocker)
        }
    }

    private func makeController() -> ContentBlockingController {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrbitTests-ContentBlockingBinding-\(UUID().uuidString)", isDirectory: true)
        createdDirectories.append(directory)
        let defaults = UserDefaults(suiteName: "OrbitTests.ContentBlockingBinding.\(UUID().uuidString)")!
        // no enabled lists, so a refresh has nothing to download.
        defaults.set([String](), forKey: "contentBlocking.enabledLists")
        return ContentBlockingController(store: FilterListStore(directory: directory), defaults: defaults)
    }

    // MARK: binding

    func testAttachingABindingPushesTheBlockerAndMirrorsItsCapabilities() async {
        let controller = makeController()
        let binding = RecordingBinding(supports: true, counts: true)

        await controller.attach(binding: binding)

        XCTAssertEqual(binding.applied.count, 1)
        XCTAssertTrue(binding.applied[0] === controller.blocker)
        XCTAssertTrue(controller.engineSupportsContentBlocking)
        XCTAssertTrue(controller.engineCanCountBlockedRequests)
        XCTAssertNotNil(controller.blockedRequestCount)
    }

    func testABindingThatCannotBlockIsNeverPushedTo() async {
        let controller = makeController()
        let binding = RecordingBinding(supports: false)

        await controller.attach(binding: binding)
        _ = await controller.setAllowlisted(true, for: URL(string: "https://example.com/")!)

        XCTAssertTrue(binding.applied.isEmpty)
        XCTAssertNil(controller.blockedRequestCount)
    }

    func testTurningTheBlockerOffPushesNilAndAnAllowlistChangePushesTheBlockerAgain() async {
        let controller = makeController()
        let binding = RecordingBinding(supports: true)
        await controller.attach(binding: binding)

        _ = await controller.setAllowlisted(true, for: URL(string: "https://www.example.com/page")!)
        XCTAssertEqual(binding.applied.count, 2)
        XCTAssertTrue(binding.applied[1] === controller.blocker)
        XCTAssertEqual(controller.blocker.allowlistedHosts, ["example.com"])

        await controller.setEnabled(false)
        XCTAssertEqual(binding.applied.count, 3)
        XCTAssertNil(binding.applied[2] ?? nil)
    }

    func testAttachingASecondBindingReplacesTheFirst() async {
        let controller = makeController()
        let first = RecordingBinding(supports: true)
        let second = RecordingBinding(supports: true)
        await controller.attach(binding: first)
        await controller.attach(binding: second)

        _ = await controller.setAllowlisted(true, for: URL(string: "https://example.com/")!)

        XCTAssertEqual(first.applied.count, 1)
        XCTAssertEqual(second.applied.count, 2)
    }

    // MARK: launch settling

    func testRefreshWhenLaunchSettlesRunsAfterTheFirstCommit() async {
        let controller = makeController()
        LaunchGate.shared.pageDidCommit()

        await controller.refreshWhenLaunchSettles(deferral: .seconds(30))

        XCTAssertNotNil(controller.lastUpdatedAt)
        XCTAssertFalse(controller.isUpdating)
    }

    func testLaunchGateWaitsForTheCommitAndThenReleasesEveryWaiter() async {
        let gate = LaunchGate()
        var released = 0
        let first = Task { @MainActor in
            await gate.waitForFirstCommit(timeout: .seconds(30))
            released += 1
        }
        let second = Task { @MainActor in
            await gate.waitForFirstCommit(timeout: .seconds(30))
            released += 1
        }
        await Task.yield()
        await Task.yield()
        XCTAssertEqual(released, 0)

        gate.pageDidCommit()
        await first.value
        await second.value

        XCTAssertEqual(released, 2)
        XCTAssertTrue(gate.hasFirstPageCommitted)
        await gate.waitForFirstCommit(timeout: .seconds(30))
    }

    func testLaunchGateGivesUpAfterItsTimeoutWhenNoPageCommits() async {
        let gate = LaunchGate()
        await gate.waitForFirstCommit(timeout: .milliseconds(30))
        XCTAssertFalse(gate.hasFirstPageCommitted)
    }

    func testReadinessWaitReturnsWhenTheWorkFinishesBeforeTheTimeout() async {
        let work = Task<Void, Never> { try? await Task.sleep(for: .milliseconds(20)) }
        let started = ContinuousClock.now
        await ContentBlockingReadiness.wait(for: work, timeout: .seconds(30))
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(10))
    }

    func testReadinessWaitReturnsAtTheTimeoutWithoutCancellingTheWork() async {
        let work = Task<Void, Never> { try? await Task.sleep(for: .seconds(30)) }
        await ContentBlockingReadiness.wait(for: work, timeout: .milliseconds(30))
        XCTAssertFalse(work.isCancelled)
        work.cancel()
    }

    // MARK: allowed sites

    func testAllowedSiteAcceptsABareHostAndAPastedAddress() {
        XCTAssertEqual(AllowedSite.url(from: "example.com")?.host(), "example.com")
        XCTAssertEqual(AllowedSite.url(from: "  News.Example.co.uk  ")?.host()?.lowercased(), "news.example.co.uk")
        XCTAssertEqual(AllowedSite.url(from: "https://www.example.com/a/b?c=d#e")?.host(), "www.example.com")
        XCTAssertEqual(AllowedSite.url(from: "http://example.com:8080/")?.host(), "example.com")
    }

    func testAllowedSiteRejectsWhatIsNotAHostName() {
        for text in ["", "   ", "localhost", "two words.com", "ftp://example.com", ".example.com", "example.com.", "https://"] {
            XCTAssertNil(AllowedSite.url(from: text), "\(text.debugDescription) must not become an allowed site")
        }
    }

    func testAllowedSiteFeedsTheControllerTheSameBaseDomainTheMacStores() async {
        let controller = makeController()
        let url = AllowedSite.url(from: "https://m.example.co.uk/path")!

        await controller.setAllowlisted(true, for: url)
        XCTAssertEqual(controller.allowlistedHosts, [ContentBlockerRuleSet.baseDomain(of: "m.example.co.uk")])
        XCTAssertTrue(controller.isAllowlisted(URL(string: "https://www.example.co.uk/")!))

        await controller.setAllowlisted(false, for: AllowedSite.url(from: controller.allowlistedHosts.first!)!)
        XCTAssertTrue(controller.allowlistedHosts.isEmpty)
    }
}
