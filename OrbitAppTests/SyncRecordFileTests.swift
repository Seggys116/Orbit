import CoreGraphics
import XCTest
@testable import Orbit

@MainActor
final class SyncRecordFileTests: XCTestCase {

    private nonisolated struct Entry: Codable, Equatable, Sendable {
        var hash: String
        var fields: Data
    }

    private var directory: URL!
    private var base: URL { directory.appendingPathComponent("record-cache.json") }
    private var changes: URL { directory.appendingPathComponent("record-cache.changes") }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("SyncRecordFile-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        directory = nil
    }

    private func makeEntries(_ count: Int) -> [String: Entry] {
        var entries: [String: Entry] = [:]
        for index in 0..<count {
            entries["record-\(index)"] = Entry(hash: "hash-\(index)", fields: Data(repeating: UInt8(index % 251), count: 2_400))
        }
        return entries
    }

    private func makeFile(changesLimit: Int = 2_000_000) -> SyncRecordFile<Entry> {
        SyncRecordFile(url: base, changesLimit: changesLimit)
    }

    private func readBase() throws -> [String: Entry] {
        try JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: base))
    }

    private func fileNumber(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int
    }

    private var changesExist: Bool { FileManager.default.fileExists(atPath: changes.path) }

    func testOneChangedRecordWritesOnlyThatRecord() throws {
        var entries = makeEntries(4_000)
        let file = makeFile()
        file.save(entries)
        let whole = try Data(contentsOf: base)
        let number = try fileNumber(base)
        XCTAssertFalse(changesExist)

        entries["record-7"]?.hash = "changed"
        file.save(entries)
        XCTAssertEqual(try fileNumber(base), number, "One changed record rewrote the whole file.")
        let written = try Data(contentsOf: changes).count
        XCTAssertGreaterThan(whole.count, 12_000_000)
        XCTAssertLessThan(written, 5_000)

        file.save(entries)
        XCTAssertEqual(try Data(contentsOf: changes).count, written, "Nothing changed, but something was written.")
    }

    func testChangesAndRemovalsComeBackAfterACrash() throws {
        var entries = makeEntries(20)
        let file = makeFile()
        file.save(entries)
        entries["record-3"]?.hash = "first"
        entries["added"] = Entry(hash: "new", fields: Data())
        file.save(entries)
        entries["record-3"]?.hash = "second"
        entries["added"] = nil
        entries["record-4"] = nil
        file.save(entries)

        let relaunched = makeFile()
        XCTAssertEqual(relaunched.load(), entries)
        entries["record-5"]?.hash = "after"
        relaunched.save(entries)
        XCTAssertFalse(changesExist)
        XCTAssertEqual(try readBase(), entries)
    }

    func testAnOrdinaryQuitLeavesOneWholeFile() throws {
        var entries = makeEntries(20)
        let file = makeFile()
        file.save(entries)
        entries["record-3"] = nil
        file.save(entries)
        file.compact()
        XCTAssertFalse(changesExist)
        XCTAssertEqual(try readBase(), entries)

        let relaunched = makeFile()
        XCTAssertEqual(relaunched.load(), entries)
        let whole = try fileNumber(base)
        entries["record-5"]?.hash = "after"
        relaunched.save(entries)
        XCTAssertEqual(try fileNumber(base), whole, "The first change after a launch rewrote the whole file.")
        XCTAssertEqual(makeFile().load(), entries)
    }

    func testAQuitStraightAfterACrashStillLeavesOneWholeFile() throws {
        var entries = makeEntries(20)
        let file = makeFile()
        file.save(entries)
        entries["record-3"]?.hash = "changed"
        file.save(entries)

        let relaunched = makeFile()
        XCTAssertEqual(relaunched.load(), entries)
        relaunched.compact()
        XCTAssertFalse(changesExist)
        XCTAssertEqual(try readBase(), entries)
    }

    func testAChangeCutShortIsLeftOutAndTheOnesBeforeItAreKept() throws {
        var entries = makeEntries(20)
        let file = makeFile()
        file.save(entries)
        entries["record-3"]?.hash = "kept"
        file.save(entries)
        let kept = entries
        let intact = try Data(contentsOf: changes).count
        entries["record-4"]?.hash = "lost"
        file.save(entries)
        let whole = try Data(contentsOf: changes)

        for length in [intact, intact + 1, whole.count - 1] {
            try whole.prefix(length).write(to: changes)
            XCTAssertEqual(makeFile().load(), kept)
        }
        try whole.prefix(10).write(to: changes)
        XCTAssertEqual(makeFile().load(), try readBase())
        try Data().write(to: changes)
        XCTAssertEqual(makeFile().load(), try readBase())
    }

    func testChangesToAnotherFileAreIgnored() throws {
        var entries = makeEntries(20)
        let file = makeFile()
        file.save(entries)
        entries["record-3"]?.hash = "changed"
        file.save(entries)

        var other = makeEntries(20)
        other["record-3"]?.hash = "from another version"
        try JSONEncoder().encode(other).write(to: base)
        let relaunched = makeFile()
        XCTAssertEqual(relaunched.load(), other)

        other["record-4"]?.hash = "later"
        relaunched.save(other)
        XCTAssertEqual(makeFile().load(), other)
    }

    func testAMissingOrDamagedFileIsWrittenWhole() throws {
        var entries = makeEntries(20)
        let file = makeFile()
        file.save(entries)
        try FileManager.default.removeItem(at: base)
        entries["record-3"]?.hash = "changed"
        file.save(entries)
        XCTAssertEqual(try readBase(), entries)

        try Data("{".utf8).write(to: base)
        let relaunched = makeFile()
        XCTAssertNil(relaunched.load())
        relaunched.save(entries)
        XCTAssertEqual(try readBase(), entries)
    }

    func testAChangeThatCannotBeAddedWritesTheWholeFile() throws {
        var entries = makeEntries(20)
        let file = makeFile()
        file.save(entries)
        entries["record-3"]?.hash = "changed"
        file.save(entries)
        try FileManager.default.removeItem(at: changes)
        entries["record-4"]?.hash = "changed"
        file.save(entries)
        XCTAssertFalse(changesExist)
        XCTAssertEqual(try readBase(), entries)
    }

    func testCompactingAfterTheFilesWereRemovedBringsNothingBack() throws {
        var entries = makeEntries(20)
        let file = makeFile()
        file.save(entries)
        entries["record-3"]?.hash = "changed"
        file.save(entries)
        try FileManager.default.removeItem(at: base)
        try FileManager.default.removeItem(at: changes)
        file.compact()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testTheChangesAreFoldedInWhenTheyGrowLarge() throws {
        let file = makeFile(changesLimit: 10_000)
        var entries = makeEntries(20)
        file.save(entries)
        var states: [Bool] = []
        for round in 0..<6 {
            entries["record-3"]?.hash = "round \(round)"
            file.save(entries)
            XCTAssertEqual(makeFile().load(), entries)
            states.append(changesExist)
        }
        XCTAssertTrue(states.contains(true))
        XCTAssertTrue(states.contains(false))
    }

    func testGoingBackToTheFirstRecordsIsKeptEvenWhenTheChangesCouldNotBeRemovedAtFirst() throws {
        let first = makeEntries(20)
        let file = makeFile()
        file.save(first)
        var entries = first
        entries["added"] = Entry(hash: "new", fields: Data())
        file.save(entries)

        // locked, the changes can be neither added to nor removed
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: changes.path)
        file.save(first)
        XCTAssertTrue(changesExist)
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: changes.path)
        file.save(first)
        XCTAssertFalse(changesExist)
        XCTAssertEqual(makeFile().load(), first)
    }

    func testACompanionFileIsRewrittenOnlyWhenItChanged() throws {
        let writer = SyncCacheWriter()
        let target = directory.appendingPathComponent("tombstones.json")
        func save(_ text: String) {
            writer.writeIfChanged(to: target) { Data(text.utf8) }
            writer.flush()
        }
        save("one")
        let first = try fileNumber(target)
        save("one")
        XCTAssertEqual(try fileNumber(target), first)
        save("two")
        XCTAssertNotEqual(try fileNumber(target), first)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "two")
        writer.remove([target])
        save("two")
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "two")
    }

    // MARK: hashing

    private static let day = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeState(tabCount: Int) -> OrbitState {
        let profile = Profile(name: "Personal", createdAt: Self.day)
        var space = Space(name: "Work", profileID: profile.id, createdAt: Self.day)
        var state = OrbitState()
        state.profiles = [profile]
        for index in 0..<tabCount {
            let isOpen = index < 20
            let tab = Tab(
                spaceID: space.id, section: isOpen ? .today : .archived,
                url: URL(string: "https://example.com/page/\(index)")!, title: "Page \(index)",
                lastAccessedAt: Self.day.addingTimeInterval(Double(index)), createdAt: Self.day,
                archivedAt: isOpen ? nil : Self.day.addingTimeInterval(Double(index)), isUnloaded: !isOpen
            )
            state.tabs[tab.id] = tab
            if isOpen { space.today.append(tab.id) }
        }
        state.spaces = [space]
        return state
    }

    private func makeVariedState() -> OrbitState {
        var state = makeState(tabCount: 30)
        let tabID = state.spaces[0].today[0]
        state.tabs[tabID]?.customTitle = "Caf\u{E9} | notes=1"
        state.tabs[tabID]?.faviconURL = URL(string: "https://example.com/icon.png")
        state.tabs[tabID]?.zoomFactor = 1.25
        state.tabs[tabID]?.lastAccessedAt = Self.day.addingTimeInterval(0.734)
        let pinned = Tab(spaceID: state.spaces[0].id, section: .pinned, url: URL(string: "https://example.com/pinned")!, title: "Pinned", createdAt: Self.day)
        state.tabs[pinned.id] = pinned
        state.spaces[0].pinned = [.folder(Folder(name: "Reading", children: [.tab(pinned.id)]))]
        state.spaces[0].favorites = [Favorite(url: URL(string: "https://favorite.example")!, title: "Favorite")]
        state.boosts = [Boost(name: "Dark", host: "example.com", zappedSelectors: [".ad"], customCSS: "a{}", createdAt: Self.day, updatedAt: Self.day)]
        state.easels = [Easel(title: "Board", items: [EaselItem(frame: .zero, content: .text("hello"))], createdAt: Self.day, updatedAt: Self.day)]
        state.notes = [Note(title: "Note", bodyData: Data("body".utf8), createdAt: Self.day, updatedAt: Self.day)]
        state.routingRules = [RoutingRule(pattern: "example.com", destination: .application(bundleID: "com.example"))]
        state.devices = [DevicePresence(name: "Phone", platform: .iPhone, lastActiveAt: Date())]
        return state
    }

    func testRememberedHashesAreExactlyTheOnesComputedAfresh() throws {
        let memo = ContentHashMemo()
        let varied = makeVariedState()
        let tabID = varied.spaces[0].today[0]
        let changes: [(String, (inout OrbitState) -> Void)] = [
            ("nothing", { _ in }),
            ("nothing again", { _ in }),
            ("a title", { $0.tabs[tabID]?.title = "Caf\u{E9}" }),
            ("the same title in other bytes", { $0.tabs[tabID]?.title = "Cafe\u{301}" }),
            ("a date within its second", { $0.tabs[tabID]?.lastAccessedAt = Self.day.addingTimeInterval(0.9) }),
            ("a later date", { $0.tabs[tabID]?.lastAccessedAt = Self.day.addingTimeInterval(5) }),
            ("a loaded page", { $0.tabs[tabID]?.isUnloaded.toggle() }),
            ("a space name", { $0.spaces[0].name = "Home" }),
            ("a folder", { $0.spaces[0].pinned = [] }),
            ("a favorite icon", { $0.spaces[0].favorites[0].customIcon = "star" }),
            ("a boost", { $0.boosts[0].customCSS = "b{}" }),
            ("an easel origin", { $0.easels[0].viewportOrigin = CGPoint(x: -0.0, y: 0) }),
            ("a tint of zero", { $0.profiles[0].tint.red = 0.0 }),
            ("a tint of minus zero", { $0.profiles[0].tint.red = -0.0 }),
            ("a theme of zeros", { $0.spaces[0].theme = SpaceTheme(colors: [ThemeColor(red: 0, green: 0, blue: 0)], angle: 0.0, grain: 0.0) }),
            ("a theme angle of minus zero", { $0.spaces[0].theme.angle = -0.0 }),
            ("a theme color of minus zero", { $0.spaces[0].theme.colors[0].blue = -0.0 }),
            ("a zoom of zero", { $0.tabs[tabID]?.zoomFactor = 0.0 }),
            ("a zoom of minus zero", { $0.tabs[tabID]?.zoomFactor = -0.0 }),
            ("a boost color of zero", { $0.boosts[0].textColor = ThemeColor(red: 0, green: 0, blue: 0) }),
            ("a boost color of minus zero", { $0.boosts[0].textColor = ThemeColor(red: 0, green: -0.0, blue: 0) }),
            ("an easel item rotated by minus zero", { $0.easels[0].items[0].rotation = -0.0 }),
            ("an easel item moved to minus zero", { $0.easels[0].items[0].frame.origin.x = -0.0 }),
            ("an easel item", { $0.easels[0].items = [] }),
            ("a note", { $0.notes[0].bodyData = Data("changed".utf8) }),
            ("a rule", { $0.routingRules[0].isEnabled = false }),
            ("a device", { $0.devices[0].activeTitle = "Reading" }),
        ]
        var state = varied
        for (what, change) in changes {
            change(&state)
            let desired = CloudSyncEngine.desiredPushes(from: state)
            XCTAssertGreaterThan(desired.count, 50)
            for (name, push) in desired {
                XCTAssertEqual(
                    memo.hash(of: push.payload, name: name), StableHash.hex(CloudSyncEngine.hashInput(for: push.payload)),
                    "After changing \(what), a remembered \(push.recordType) hash differs from the computed one."
                )
            }
        }
    }

    func testOnlyChangedRecordsAreHashedAgain() throws {
        let memo = ContentHashMemo()
        var state = makeState(tabCount: 200)
        func pass() -> Int {
            let before = memo.computedCount
            let desired = CloudSyncEngine.desiredPushes(from: state)
            for (name, push) in desired { _ = memo.hash(of: push.payload, name: name) }
            memo.forget(notIn: desired)
            XCTAssertEqual(memo.count, desired.count)
            return memo.computedCount - before
        }
        XCTAssertGreaterThan(pass(), 200)
        XCTAssertEqual(pass(), 0)
        let tabID = state.spaces[0].today[0]
        state.tabs[tabID]?.title = "Changed"
        XCTAssertEqual(pass(), 1)
        let archived = try XCTUnwrap(state.tabs.values.first { $0.section == .archived })
        state.tabs[archived.id] = nil
        XCTAssertEqual(pass(), 0)
    }
}
