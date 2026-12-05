// the setting that switches the temporary Space on and off, and the one that opens into it

import XCTest
@testable import Orbit

@MainActor
final class TemporarySpaceEnvironmentTests: XCTestCase {

    private lazy var env: AppEnvironment = AppEnvironment.demo

    override func tearDown() {
        OrbitDefaults.standard.removeObject(forKey: TemporarySpaceSettings.enabledKey)
        OrbitDefaults.standard.removeObject(forKey: TemporarySpaceSettings.opensAtLaunchKey)
        super.tearDown()
    }

    func testItIsOnUntilSomeoneTurnsItOff() {
        OrbitDefaults.standard.removeObject(forKey: TemporarySpaceSettings.enabledKey)
        XCTAssertTrue(TemporarySpaceSettings.isEnabled)
        XCTAssertFalse(TemporarySpaceSettings.opensAtLaunch)
    }

    func testTurningItOnMakesTheSpaceAndTurningItOffRemovesItWithItsTabs() throws {
        OrbitDefaults.standard.set(true, forKey: TemporarySpaceSettings.enabledKey)
        env.applyTemporarySpacePreference()
        let temporary = try XCTUnwrap(env.store.temporarySpace)
        let tabID = env.openTab(url: URL(string: "https://example.com/")!, in: temporary.id, activate: false)
        XCTAssertNotNil(env.tab(tabID))

        OrbitDefaults.standard.set(false, forKey: TemporarySpaceSettings.enabledKey)
        env.applyTemporarySpacePreference()

        XCTAssertNil(env.store.temporarySpace)
        XCTAssertNil(env.tab(tabID))
    }

    func testTurningItOffWhileInsideItLandsOnAnotherSpace() throws {
        OrbitDefaults.standard.set(true, forKey: TemporarySpaceSettings.enabledKey)
        env.applyTemporarySpacePreference()
        let temporary = try XCTUnwrap(env.store.temporarySpace)
        env.selectSpace(temporary.id, animated: false)
        XCTAssertEqual(env.activeSpace?.id, temporary.id)

        OrbitDefaults.standard.set(false, forKey: TemporarySpaceSettings.enabledKey)
        env.applyTemporarySpacePreference()

        XCTAssertNotNil(env.activeSpace)
        XCTAssertNotEqual(env.activeSpace?.isTemporary, true)
    }

    func testOpeningIntoItHappensAtLaunchOnlyAndOnlyWhenAsked() throws {
        OrbitDefaults.standard.set(true, forKey: TemporarySpaceSettings.enabledKey)
        let home = try XCTUnwrap(env.activeSpace)

        env.applyTemporarySpacePreference(atLaunch: true)
        XCTAssertEqual(env.activeSpace?.id, home.id, "off by default: launch stays where it was")

        OrbitDefaults.standard.set(true, forKey: TemporarySpaceSettings.opensAtLaunchKey)
        env.applyTemporarySpacePreference()
        XCTAssertEqual(env.activeSpace?.id, home.id, "not at launch, so no switch")

        env.applyTemporarySpacePreference(atLaunch: true)
        XCTAssertEqual(env.activeSpace?.isTemporary, true)
    }

    func testDeletingItFromTheEnvironmentDoesNothing() throws {
        OrbitDefaults.standard.set(true, forKey: TemporarySpaceSettings.enabledKey)
        env.applyTemporarySpacePreference()
        let temporary = try XCTUnwrap(env.store.temporarySpace)
        env.deleteSpace(temporary.id)
        XCTAssertNotNil(env.store.temporarySpace)
    }

    func testItNeverSyncs() throws {
        let store = BrowserStore(stateStore: StateStore(rootDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("OrbitAppTests-TemporarySync-\(UUID().uuidString)")), autoArchiveInterval: nil)
        let temporaryID = store.ensureTemporarySpace()
        let tab = store.openTab(url: URL(string: "https://t.example.com")!, in: temporaryID)
        let scoped = SyncScope.syncable(store.state)
        XCTAssertNil(scoped.spaces.first { $0.id == temporaryID })
        XCTAssertNil(scoped.tabs[tab])
        XCTAssertFalse(scoped.spaces.isEmpty)
    }

    func testTheMenuHelperDropsItemsAndTheDividersTheyLeaveBehind() {
        let entries: [OrbitContextMenuEntry] = [
            .item(OrbitContextMenuItem(title: "Keep")),
            .divider(),
            .item(OrbitContextMenuItem(title: "Drop")),
            .divider(),
            .item(OrbitContextMenuItem(title: "Also Keep")),
            .divider(),
            .item(OrbitContextMenuItem(title: "Drop Last")),
        ]
        let titles = entries.removingItems(titled: ["Drop", "Drop Last"]).map { entry -> String in
            if case .item(let item) = entry { return item.title }
            return "-"
        }
        XCTAssertEqual(titles, ["Keep", "-", "Also Keep"])
    }
}
