import Foundation
import XCTest

// MARK: - fixup validation

final class SiteDarkModeFixupTests: XCTestCase {

    func test_ordinarySelectorsAreValid() {
        for selector in [".logo", "img.brand-logo", "#hero > svg", "header .brand, footer .brand", "a[href^='https']", "html.dark .logo", ".a *"] {
            XCTAssertTrue(SiteDarkModeFixup.isValidSelector(selector), selector)
        }
    }

    func test_everyCharacterThatCouldEscapeARuleIsRejected() {
        for selector in ["a{b", "a}b", "a;b", "a<b", "a@b", "a\\b", "a\nb", "a\rb"] {
            XCTAssertFalse(SiteDarkModeFixup.isValidSelector(selector), selector.debugDescription)
        }
    }

    func test_urlFunctionsAreRejectedInAnyCase() {
        XCTAssertFalse(SiteDarkModeFixup.isValidSelector(#"div[style*="url("]"#))
        XCTAssertFalse(SiteDarkModeFixup.isValidSelector(#"div[style*="URL("]"#))
    }

    func test_selectorsThatWouldRecolourTheWholePageAreRejected() {
        for selector in ["html", "body", ":root", "*", "html body", "html > body", " BODY ", "HTML", ".a, body", "body, .a", ".a, *"] {
            XCTAssertFalse(SiteDarkModeFixup.isValidSelector(selector), selector)
        }
    }

    func test_emptySelectorsAndEmptyListEntriesAreRejected() {
        for selector in ["", "   ", ",", ".a,,.b", ".a,", ",.a"] {
            XCTAssertFalse(SiteDarkModeFixup.isValidSelector(selector), selector.debugDescription)
        }
    }

    func test_selectorLengthIsCappedAtTwoHundred() {
        XCTAssertEqual(SiteDarkModeFixup.maximumSelectorLength, 200)
        XCTAssertTrue(SiteDarkModeFixup.isValidSelector("." + String(repeating: "a", count: 199)))
        XCTAssertFalse(SiteDarkModeFixup.isValidSelector("." + String(repeating: "a", count: 200)))
    }

    func test_validatedKeepsTheValidOnesInOrder() {
        let fixups = [
            SiteDarkModeFixup(selector: ".a", treatment: .invert),
            SiteDarkModeFixup(selector: "body", treatment: .dim),
            SiteDarkModeFixup(selector: "x{}", treatment: .keepOriginal),
            SiteDarkModeFixup(selector: ".b", treatment: .lightBackdrop)
        ]
        XCTAssertEqual(SiteDarkModeFixup.validated(fixups).map(\.selector), [".a", ".b"])
        XCTAssertTrue(fixups[0].isValid)
        XCTAssertFalse(fixups[1].isValid)
    }

    func test_aPositionBasedSelectorIsStructural() {
        XCTAssertTrue(SiteDarkModeFixup(selector: "body > div:nth-of-type(2) > img", treatment: .invert).isStructural)
        XCTAssertFalse(SiteDarkModeFixup(selector: "#logo", treatment: .invert).isStructural)
        XCTAssertFalse(SiteDarkModeFixup(selector: ".brand img", treatment: .invert).isStructural)
    }

    func test_treatmentsKeepTheirStoredNames() throws {
        XCTAssertEqual(
            SiteDarkModeFixup.Treatment.allCases.map(\.rawValue),
            ["keepOriginal", "invert", "dim", "lightBackdrop", "preserveBrandColor"]
        )
        let decoded = try JSONDecoder().decode(SiteDarkModeFixup.self, from: Data(#"{"selector":".a","treatment":"invert"}"#.utf8))
        XCTAssertEqual(decoded, SiteDarkModeFixup(selector: ".a", treatment: .invert))
        let encoded = try JSONEncoder().encode([decoded])
        XCTAssertEqual(try JSONDecoder().decode([SiteDarkModeFixup].self, from: encoded), [decoded])
    }
}

// MARK: - store

private final class DarkModeNotificationLog: @unchecked Sendable {
    var hosts: [String] = []
    var userInfoHosts: [String] = []
}

final class SiteDarkModeStoreTests: XCTestCase {

    private var suiteName: String!
    private var suite: UserDefaults!
    private let log = DarkModeNotificationLog()
    private var observer: NSObjectProtocol?
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    override func setUp() {
        super.setUp()
        suiteName = "SiteDarkModeStoreTests-\(UUID().uuidString)"
        suite = UserDefaults(suiteName: suiteName)
        SiteDarkModeStore.defaults = suite
        let log = self.log
        observer = NotificationCenter.default.addObserver(
            forName: SiteDarkModeStore.didChangeNotification, object: nil, queue: nil
        ) { note in
            log.hosts.append(note.object as? String ?? "")
            log.userInfoHosts.append(note.userInfo?[SiteDarkModeStore.hostUserInfoKey] as? String ?? "")
        }
    }

    override func tearDown() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        SiteDarkModeStore.defaults = OrbitDefaults.standard
        suite.removePersistentDomain(forName: suiteName)
        suite = nil
        suiteName = nil
        super.tearDown()
    }

    private func fixup(_ selector: String, _ treatment: SiteDarkModeFixup.Treatment = .invert) -> SiteDarkModeFixup {
        SiteDarkModeFixup(selector: selector, treatment: treatment)
    }

    // MARK: host identity

    func test_wwwAndTheBareHostAreTheSameSite() {
        XCTAssertEqual(SiteDarkModeStore.normalizedHost("www.example.com"), "example.com")
        XCTAssertEqual(SiteDarkModeStore.normalizedHost("WWW.EXAMPLE.COM"), "example.com")
        XCTAssertEqual(SiteDarkModeStore.normalizedHost("Example.COM."), "example.com")
        XCTAssertEqual(SiteDarkModeStore.normalizedHost("  example.com "), "example.com")
        XCTAssertEqual(SiteDarkModeStore.normalizedHost("blog.example.com"), "blog.example.com")
        XCTAssertEqual(SiteDarkModeStore.normalizedHost("wwwfoo.com"), "wwwfoo.com")
    }

    func test_hostKeyAcceptsOnlyHTTPAndHTTPSAddresses() throws {
        XCTAssertEqual(SiteDarkModeStore.hostKey(for: try XCTUnwrap(URL(string: "https://www.Example.com/path?q=1"))), "example.com")
        XCTAssertEqual(SiteDarkModeStore.hostKey(for: try XCTUnwrap(URL(string: "HTTP://example.com"))), "example.com")
        for raw in ["ftp://example.com/a", "file:///tmp/a.html", "about:blank", "data:text/html,hi", "orbit://settings"] {
            XCTAssertNil(SiteDarkModeStore.hostKey(for: try XCTUnwrap(URL(string: raw))), raw)
        }
    }

    func test_pathDropsQueryFragmentAndTrailingSlash() throws {
        let table: [(String, String)] = [
            ("https://example.com", "/"),
            ("https://example.com/", "/"),
            ("https://example.com/a/b/?q=1#f", "/a/b"),
            ("https://example.com/a/", "/a"),
            ("https://example.com/a//", "/a")
        ]
        for (raw, expected) in table {
            XCTAssertEqual(SiteDarkModeStore.path(for: try XCTUnwrap(URL(string: raw))), expected, raw)
        }
    }

    // MARK: enabled

    func test_enableAndDisableRoundTripAcrossWwwAndBareHost() {
        XCTAssertFalse(SiteDarkModeStore.isEnabled(forHost: "example.com"))
        SiteDarkModeStore.setEnabled(true, forHost: "www.example.com")
        XCTAssertTrue(SiteDarkModeStore.isEnabled(forHost: "example.com"))
        XCTAssertTrue(SiteDarkModeStore.isEnabled(forHost: "EXAMPLE.com"))
        XCTAssertFalse(SiteDarkModeStore.isEnabled(forHost: "blog.example.com"))
        XCTAssertFalse(SiteDarkModeStore.isEnabled(forHost: "other.com"))
        XCTAssertEqual(SiteDarkModeStore.allEnabledHosts(), ["example.com"])

        SiteDarkModeStore.setEnabled(false, forHost: "www.example.com")
        XCTAssertFalse(SiteDarkModeStore.isEnabled(forHost: "example.com"))
        XCTAssertEqual(SiteDarkModeStore.allEnabledHosts(), [])
    }

    func test_enabledHostsAreSortedAndPersistedInTheSuite() throws {
        SiteDarkModeStore.setEnabled(true, forHost: "b.com")
        SiteDarkModeStore.setEnabled(true, forHost: "a.com")
        XCTAssertEqual(SiteDarkModeStore.allEnabledHosts(), ["a.com", "b.com"])

        let reopened = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        SiteDarkModeStore.defaults = reopened
        XCTAssertTrue(SiteDarkModeStore.isEnabled(forHost: "a.com"))
        XCTAssertEqual(SiteDarkModeStore.allEnabledHosts(), ["a.com", "b.com"])
    }

    func test_anEmptyHostIsIgnored() {
        SiteDarkModeStore.setEnabled(true, forHost: "")
        SiteDarkModeStore.setEnabled(true, forHost: "   ")
        XCTAssertEqual(SiteDarkModeStore.allEnabledHosts(), [])
        XCTAssertTrue(log.hosts.isEmpty)
    }

    func test_aMalformedStoredPayloadReadsAsEmptyAndIsReplacedOnTheNextWrite() {
        suite.set("garbage", forKey: SiteDarkModeStore.defaultsKey)
        XCTAssertFalse(SiteDarkModeStore.isEnabled(forHost: "example.com"))
        XCTAssertNil(SiteDarkModeStore.fixups(forHost: "example.com"))
        SiteDarkModeStore.setEnabled(true, forHost: "example.com")
        XCTAssertTrue(SiteDarkModeStore.isEnabled(forHost: "example.com"))
    }

    // MARK: caching

    func test_aWriteThatBypassesTheStoreIsSeenByTheNextRead() {
        SiteDarkModeStore.setEnabled(true, forHost: "a.com")
        XCTAssertTrue(SiteDarkModeStore.isEnabled(forHost: "a.com"))

        suite.set(["enabled": ["b.com"]], forKey: SiteDarkModeStore.defaultsKey)
        XCTAssertFalse(SiteDarkModeStore.isEnabled(forHost: "a.com"))
        XCTAssertTrue(SiteDarkModeStore.isEnabled(forHost: "b.com"))

        suite.removeObject(forKey: SiteDarkModeStore.defaultsKey)
        XCTAssertFalse(SiteDarkModeStore.isEnabled(forHost: "b.com"))
        XCTAssertTrue(SiteDarkModeStore.hasNoEnabledHosts)
    }

    func test_switchingSuitesNeverAnswersFromThePreviousOne() throws {
        SiteDarkModeStore.setEnabled(true, forHost: "a.com")
        SiteDarkModeStore.setFixups([fixup(".x")], forHost: "a.com", now: t0)
        XCTAssertEqual(SiteDarkModeStore.fixups(forHost: "a.com", now: t0), [fixup(".x")])

        let otherName = suiteName + "-other"
        let other = try XCTUnwrap(UserDefaults(suiteName: otherName))
        defer { other.removePersistentDomain(forName: otherName) }
        SiteDarkModeStore.defaults = other

        XCTAssertFalse(SiteDarkModeStore.isEnabled(forHost: "a.com"))
        XCTAssertNil(SiteDarkModeStore.fixups(forHost: "a.com", now: t0))
        XCTAssertTrue(SiteDarkModeStore.hasNoEnabledHosts)

        SiteDarkModeStore.defaults = suite
        XCTAssertTrue(SiteDarkModeStore.isEnabled(forHost: "a.com"))
        XCTAssertEqual(SiteDarkModeStore.fixups(forHost: "a.com", now: t0), [fixup(".x")])
    }

    func test_cachedFixupsFollowEveryMutationAndStillExpire() {
        XCTAssertNil(SiteDarkModeStore.fixups(forHost: "a.com", path: "/p", now: t0))
        SiteDarkModeStore.setFixups([fixup(".x"), fixup("p:nth-of-type(2)")], forHost: "a.com", path: "/p", now: t0)
        XCTAssertEqual(SiteDarkModeStore.fixups(forHost: "a.com", path: "/p", now: t0)?.count, 2)
        XCTAssertNil(SiteDarkModeStore.fixups(forHost: "a.com", path: "/p", now: t0.addingTimeInterval(SiteDarkModeStore.fixupsLifetime)))

        SiteDarkModeStore.clearFixups(forHost: "a.com")
        XCTAssertNil(SiteDarkModeStore.fixups(forHost: "a.com", path: "/p", now: t0))
    }

    // MARK: notifications

    func test_changingTheEnabledStatePostsTheNormalisedHostOnce() {
        SiteDarkModeStore.setEnabled(true, forHost: "www.Example.com")
        XCTAssertEqual(log.hosts, ["example.com"])
        XCTAssertEqual(log.userInfoHosts, ["example.com"])

        SiteDarkModeStore.setEnabled(true, forHost: "example.com")
        XCTAssertEqual(log.hosts, ["example.com"], "enabling an enabled site is not a change")

        SiteDarkModeStore.setEnabled(false, forHost: "other.com")
        XCTAssertEqual(log.hosts, ["example.com"], "disabling a site that was never on is not a change")

        SiteDarkModeStore.setEnabled(false, forHost: "example.com")
        XCTAssertEqual(log.hosts, ["example.com", "example.com"])
    }

    func test_removeAllPostsOncePerAffectedHostInOrder() {
        SiteDarkModeStore.setEnabled(true, forHost: "b.com")
        SiteDarkModeStore.setEnabled(true, forHost: "a.com")
        SiteDarkModeStore.setFixups([fixup(".x")], forHost: "c.com", now: t0)
        log.hosts.removeAll()

        SiteDarkModeStore.removeAll()
        XCTAssertEqual(log.hosts, ["a.com", "b.com", "c.com"])
        XCTAssertFalse(SiteDarkModeStore.isEnabled(forHost: "a.com"))
        XCTAssertNil(SiteDarkModeStore.fixups(forHost: "c.com", now: t0))
    }

    // MARK: fixups

    func test_fixupsRoundTripAndDropInvalidSelectorsOnSave() {
        let saved = [fixup(".logo"), fixup("body", .dim), fixup("a{b", .keepOriginal), fixup("#hero img", .lightBackdrop)]
        SiteDarkModeStore.setFixups(saved, forHost: "www.example.com", now: t0)
        XCTAssertEqual(
            SiteDarkModeStore.fixups(forHost: "example.com", now: t0),
            [fixup(".logo"), fixup("#hero img", .lightBackdrop)]
        )
    }

    func test_noFixupsAreCachedForAnUnseenHost() {
        XCTAssertNil(SiteDarkModeStore.fixups(forHost: "example.com", now: t0))
        SiteDarkModeStore.setFixups([], forHost: "example.com", now: t0)
        XCTAssertEqual(SiteDarkModeStore.fixups(forHost: "example.com", now: t0), [], "an empty answer is a cached answer")
    }

    func test_fixupsExpireAfterThirtyDays() {
        SiteDarkModeStore.setFixups([fixup(".logo")], forHost: "example.com", now: t0)
        XCTAssertNotNil(SiteDarkModeStore.fixups(forHost: "example.com", now: t0.addingTimeInterval(2_592_000 - 1)))
        XCTAssertNil(SiteDarkModeStore.fixups(forHost: "example.com", now: t0.addingTimeInterval(2_592_000)))
        XCTAssertNil(SiteDarkModeStore.fixups(forHost: "example.com", now: t0.addingTimeInterval(2_592_000 + day)))
    }

    private func writeRawEntry(version: Int, data: Any, host: String = "example.com") {
        let entry: [String: Any] = ["version": version, "savedAt": t0.timeIntervalSince1970, "data": data]
        suite.set(["fixups": [host: entry]], forKey: SiteDarkModeStore.defaultsKey)
    }

    func test_aCacheFromAnotherVersionIsRejected() {
        let json = #"[{"selector":".logo","treatment":"invert"}]"#
        let current = SiteDarkModeStore.fixupsVersion
        writeRawEntry(version: current, data: json)
        XCTAssertEqual(SiteDarkModeStore.fixups(forHost: "example.com", now: t0), [fixup(".logo")], "control: the layout is read")
        for other in [current - 1, current + 1, 0, 99] {
            writeRawEntry(version: other, data: json)
            XCTAssertNil(SiteDarkModeStore.fixups(forHost: "example.com", now: t0), "version \(other)")
        }
    }

    func test_aCorruptCacheEntryIsRejected() {
        writeRawEntry(version: SiteDarkModeStore.fixupsVersion, data: "not json")
        XCTAssertNil(SiteDarkModeStore.fixups(forHost: "example.com", now: t0))
        writeRawEntry(version: SiteDarkModeStore.fixupsVersion, data: 5)
        XCTAssertNil(SiteDarkModeStore.fixups(forHost: "example.com", now: t0))
    }

    func test_aStoredSelectorThatIsNowInvalidIsFilteredOnRead() {
        writeRawEntry(version: SiteDarkModeStore.fixupsVersion, data: #"[{"selector":"body","treatment":"dim"},{"selector":".ok","treatment":"dim"}]"#)
        XCTAssertEqual(SiteDarkModeStore.fixups(forHost: "example.com", now: t0), [fixup(".ok", .dim)])
    }

    func test_enabledFlagsAndFixupsDoNotEraseEachOther() {
        SiteDarkModeStore.setEnabled(true, forHost: "example.com")
        SiteDarkModeStore.setFixups([fixup(".logo")], forHost: "example.com", now: t0)
        XCTAssertTrue(SiteDarkModeStore.isEnabled(forHost: "example.com"))
        SiteDarkModeStore.setEnabled(false, forHost: "example.com")
        XCTAssertEqual(SiteDarkModeStore.fixups(forHost: "example.com", now: t0), [fixup(".logo")])
    }

    // MARK: structural fixups

    private let anchored = SiteDarkModeFixup(selector: "#logo", treatment: .invert)
    private let structural = SiteDarkModeFixup(selector: "body > div:nth-of-type(2) > img", treatment: .lightBackdrop)

    func test_structuralFixupsApplyOnlyToThePageTheyWereTakenFrom() {
        SiteDarkModeStore.setFixups([anchored, structural], forHost: "example.com", path: "/a", now: t0)
        XCTAssertEqual(SiteDarkModeStore.fixups(forHost: "example.com", now: t0), [anchored])
        XCTAssertEqual(SiteDarkModeStore.fixups(forHost: "example.com", path: "/a", now: t0), [anchored, structural])
        XCTAssertEqual(SiteDarkModeStore.fixups(forHost: "example.com", path: "/b", now: t0), [anchored])
    }

    func test_structuralFixupsSavedWithoutAPathAreDropped() {
        SiteDarkModeStore.setFixups([anchored, structural], forHost: "example.com", now: t0)
        XCTAssertEqual(SiteDarkModeStore.fixups(forHost: "example.com", path: "/a", now: t0), [anchored])
    }

    func test_savingAPageWithNoStructuralFixupsClearsItsEarlierOnes() {
        SiteDarkModeStore.setFixups([anchored, structural], forHost: "example.com", path: "/a", now: t0)
        SiteDarkModeStore.setFixups([anchored], forHost: "example.com", path: "/a", now: t0)
        XCTAssertEqual(SiteDarkModeStore.fixups(forHost: "example.com", path: "/a", now: t0), [anchored])
    }

    func test_aPagesStructuralFixupsExpireOnTheirOwn() {
        SiteDarkModeStore.setFixups([anchored, structural], forHost: "example.com", path: "/a", now: t0)
        let later = t0.addingTimeInterval(20 * day)
        SiteDarkModeStore.setFixups([anchored], forHost: "example.com", now: later)

        XCTAssertEqual(SiteDarkModeStore.fixups(forHost: "example.com", path: "/a", now: t0.addingTimeInterval(10 * day)), [anchored, structural])
        XCTAssertEqual(
            SiteDarkModeStore.fixups(forHost: "example.com", path: "/a", now: t0.addingTimeInterval(31 * day)),
            [anchored],
            "the page entry is 31 days old, the site-wide one only 11"
        )
    }

    // MARK: clearing

    func test_clearFixupsRemovesTheHostAndEveryPageOnIt() {
        SiteDarkModeStore.setFixups([anchored, structural], forHost: "example.com", path: "/a", now: t0)
        SiteDarkModeStore.setFixups([anchored], forHost: "other.com", now: t0)
        log.hosts.removeAll()

        SiteDarkModeStore.clearFixups(forHost: "www.example.com")
        XCTAssertNil(SiteDarkModeStore.fixups(forHost: "example.com", now: t0))
        XCTAssertNil(SiteDarkModeStore.fixups(forHost: "example.com", path: "/a", now: t0))
        XCTAssertEqual(SiteDarkModeStore.fixups(forHost: "other.com", now: t0), [anchored])
        XCTAssertEqual(log.hosts, ["example.com"])

        SiteDarkModeStore.clearFixups(forHost: "example.com")
        XCTAssertEqual(log.hosts, ["example.com"], "clearing nothing posts nothing")
    }

    func test_allFixupHostsListsEachHostOnceSorted() {
        SiteDarkModeStore.setFixups([anchored, structural], forHost: "b.com", path: "/a", now: t0)
        SiteDarkModeStore.setFixups([anchored], forHost: "a.com", now: t0)
        XCTAssertEqual(SiteDarkModeStore.allFixupHosts(), ["a.com", "b.com"])
    }

    func test_clearAllFixupsKeepsTheEnabledSitesAndNotifiesEachHost() {
        SiteDarkModeStore.setEnabled(true, forHost: "a.com")
        SiteDarkModeStore.setFixups([anchored, structural], forHost: "b.com", path: "/a", now: t0)
        SiteDarkModeStore.setFixups([anchored], forHost: "a.com", now: t0)
        log.hosts.removeAll()

        SiteDarkModeStore.clearAllFixups()
        XCTAssertEqual(SiteDarkModeStore.allFixupHosts(), [])
        XCTAssertNil(SiteDarkModeStore.fixups(forHost: "b.com", path: "/a", now: t0))
        XCTAssertTrue(SiteDarkModeStore.isEnabled(forHost: "a.com"))
        XCTAssertEqual(log.hosts, ["a.com", "b.com"])

        log.hosts.removeAll()
        SiteDarkModeStore.clearAllFixups()
        XCTAssertTrue(log.hosts.isEmpty, "nothing was left to clear")
    }
}

// MARK: - probe digest and picks

final class SiteDarkModeIntelligenceHelperTests: XCTestCase {

    private func item(_ i: Int, _ selector: String) -> SiteDarkModeProbeDigest.Item {
        SiteDarkModeProbeDigest.Item(i: i, sel: selector)
    }

    func test_parseDigestReadsTheProbeJSON() throws {
        let json = ##"{"mode":"theme","items":[{"i":0,"sel":"header .logo","tag":"img","why":"logo","bgFrom":"#ffffff","bgTo":"#181a1b","w":120,"h":40}]}"##
        let digest = try XCTUnwrap(SiteDarkModeIntelligence.parseDigest(json))
        XCTAssertEqual(digest.mode, "theme")
        XCTAssertEqual(digest.items.count, 1)
        XCTAssertEqual(digest.items[0].sel, "header .logo")
        XCTAssertEqual(digest.items[0].w, 120)
    }

    func test_parseDigestRejectsWhatIsNotAProbeDigest() {
        XCTAssertNil(SiteDarkModeIntelligence.parseDigest("garbage"))
        XCTAssertNil(SiteDarkModeIntelligence.parseDigest(#"{"mode":"theme"}"#))
        XCTAssertNil(SiteDarkModeIntelligence.parseDigest(""))
    }

    func test_validatedKeepsOnlyKnownElementsOnceEachWithAValidSelector() {
        // a dark logo that went invisible on the dark page is the one case invert is for.
        let darkLogo = SiteDarkModeProbeDigest.Item(i: 0, sel: ".logo", bgTo: "#181a1b", fillTo: "#111111")
        let items = [darkLogo, item(1, "body"), item(2, "a;b"), item(3, ".ok")]
        let picks: [SiteDarkModeIntelligence.Pick] = [
            .init(index: 0, treatment: .invert), .init(index: 1, treatment: .dim), .init(index: 2, treatment: .keepOriginal),
            .init(index: 3, treatment: .dim), .init(index: 3, treatment: .invert), .init(index: 7, treatment: .invert)
        ]
        XCTAssertEqual(
            SiteDarkModeIntelligence.validated(picks, items: items),
            [SiteDarkModeFixup(selector: ".logo", treatment: .invert), SiteDarkModeFixup(selector: ".ok", treatment: .dim)]
        )
    }

    func test_validatedRejectsInvertingALightLogoOnAColouredBar() {
        let lightLogo = SiteDarkModeProbeDigest.Item(i: 0, sel: "svg.logo", bgTo: "#2385dc", fillTo: "#ffffff")
        let picks = [SiteDarkModeIntelligence.Pick(index: 0, treatment: .invert)]
        XCTAssertEqual(SiteDarkModeIntelligence.validated(picks, items: [lightLogo]), [])
    }

    func test_validatedStopsAtTwentyFixups() {
        let items = (0..<25).map { item($0, ".e\($0)") }
        let picks = (0..<25).map { SiteDarkModeIntelligence.Pick(index: $0, treatment: .dim) }
        let result = SiteDarkModeIntelligence.validated(picks, items: items)
        XCTAssertEqual(SiteDarkModeIntelligence.maximumFixups, 20)
        XCTAssertEqual(result.map(\.selector), (0..<20).map { ".e\($0)" })
    }

    func test_aRepeatedIndexInTheDigestKeepsItsFirstSelector() {
        let items = [item(0, ".first"), item(0, ".second")]
        let result = SiteDarkModeIntelligence.validated([.init(index: 0, treatment: .dim)], items: items)
        XCTAssertEqual(result.map(\.selector), [".first"])
    }

    func test_promptListsEachElementWithItsFacts() {
        let full = SiteDarkModeProbeDigest.Item(
            i: 0, sel: "header .logo", tag: "img", role: nil, why: "logo",
            bgFrom: "#ffffff", bgTo: "#181a1b", fgFrom: "#000000", fgTo: "#e8e6e3", w: 120, h: 40
        )
        let prompt = SiteDarkModeIntelligence.prompt(host: "example.com", items: [full, item(1, ".bare")])
        XCTAssertEqual(
            prompt,
            "Site: example.com\nElements:\ni=0 tag=img kind=logo background #ffffff -> #181a1b text #000000 -> #e8e6e3 size 120x40 selector header .logo\ni=1 selector .bare"
        )
    }

    func test_promptCutsALongSelectorAtOneHundredCharacters() {
        let prompt = SiteDarkModeIntelligence.prompt(host: "example.com", items: [item(0, String(repeating: "a", count: 150))])
        XCTAssertTrue(prompt.contains(String(repeating: "a", count: 100)))
        XCTAssertFalse(prompt.contains(String(repeating: "a", count: 101)))
    }
}

// MARK: - ensureFixups persistence

private final class DarkModeProbeCounter: @unchecked Sendable {
    var count = 0
}

final class SiteDarkModeEnsureFixupsTests: XCTestCase {

    private var suiteName: String!
    private var suite: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "SiteDarkModeEnsureFixupsTests-\(UUID().uuidString)"
        suite = UserDefaults(suiteName: suiteName)
        SiteDarkModeStore.defaults = suite
        ReaderSettings.defaults = suite
    }

    override func tearDown() {
        SiteDarkModeStore.defaults = OrbitDefaults.standard
        ReaderSettings.defaults = OrbitDefaults.standard
        suite.removePersistentDomain(forName: suiteName)
        suite = nil
        suiteName = nil
        super.tearDown()
    }

    // a probe with no elements finishes the refinement without asking any model, on every route.
    private let emptyDigest = #"{"mode":"theme","items":[]}"#
    private let fallback = PageTextFallback(name: "assist", complete: { _, _, _ in throw PageIntelligenceError.emptyReply })

    func test_persistTrueRecordsTheAnswerInTheStore() async {
        let intelligence = SiteDarkModeIntelligence()
        let digest = emptyDigest
        let result = await intelligence.ensureFixups(
            host: "example.com", path: "/a", persist: true, probe: { digest }, fallback: fallback
        )
        XCTAssertEqual(result, [])
        XCTAssertEqual(SiteDarkModeStore.fixups(forHost: "example.com", path: "/a"), [], "control: the empty answer is cached")
        XCTAssertEqual(SiteDarkModeStore.allFixupHosts(), ["example.com"])
    }

    func test_persistFalseNeverWritesTheStoreAndAnswersTheSecondCallFromMemory() async {
        let intelligence = SiteDarkModeIntelligence()
        let counter = DarkModeProbeCounter()
        let digest = emptyDigest
        let probe: () async -> String? = {
            counter.count += 1
            return digest
        }

        let first = await intelligence.ensureFixups(host: "example.com", path: "/a", persist: false, probe: probe, fallback: fallback)
        XCTAssertEqual(first, [])
        XCTAssertEqual(counter.count, 1)
        XCTAssertNil(SiteDarkModeStore.fixups(forHost: "example.com"))
        XCTAssertNil(SiteDarkModeStore.fixups(forHost: "example.com", path: "/a"))
        XCTAssertEqual(SiteDarkModeStore.allFixupHosts(), [])
        XCTAssertNil(suite.dictionary(forKey: SiteDarkModeStore.defaultsKey), "something was written to the suite")

        let second = await intelligence.ensureFixups(host: "example.com", path: "/a", persist: false, probe: probe, fallback: fallback)
        XCTAssertEqual(second, [])
        XCTAssertEqual(counter.count, 1, "the session answer was not reused")
        XCTAssertNil(suite.dictionary(forKey: SiteDarkModeStore.defaultsKey))
    }
}

// MARK: - reader settings

final class ReaderSettingsTests: XCTestCase {

    private var suiteName: String!
    private var suite: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "ReaderSettingsTests-\(UUID().uuidString)"
        suite = UserDefaults(suiteName: suiteName)
        ReaderSettings.defaults = suite
    }

    override func tearDown() {
        ReaderSettings.defaults = OrbitDefaults.standard
        suite.removePersistentDomain(forName: suiteName)
        suite = nil
        suiteName = nil
        super.tearDown()
    }

    func test_defaults() {
        XCTAssertEqual(ReaderSettings.appearance, .standard)
        XCTAssertTrue(ReaderSettings.usesSmartTemplates)
        XCTAssertTrue(ReaderSettings.describesImages)
        XCTAssertTrue(ReaderSettings.filtersNoise)
        XCTAssertFalse(ReaderSettings.opensWithVoiceOver)
        XCTAssertTrue(ReaderSettings.refinesDarkModeWithIntelligence)
        XCTAssertEqual(ReaderSettings.speechRate, 1.0)
        XCTAssertNil(ReaderSettings.speechVoiceIdentifier)
    }

    func test_theStandardAppearance() {
        let standard = ReaderAppearance.standard
        XCTAssertEqual(standard.theme, .automatic)
        XCTAssertEqual(standard.typeface, .system)
        XCTAssertEqual(standard.fontSize, 19)
        XCTAssertEqual(standard.layout, .wide)
        XCTAssertEqual(standard.safeAreaInsets, [0, 0, 0, 0])
    }

    func test_flagsRoundTrip() {
        ReaderSettings.usesSmartTemplates = false
        ReaderSettings.describesImages = false
        ReaderSettings.filtersNoise = false
        ReaderSettings.opensWithVoiceOver = true
        ReaderSettings.refinesDarkModeWithIntelligence = false
        XCTAssertFalse(ReaderSettings.usesSmartTemplates)
        XCTAssertFalse(ReaderSettings.describesImages)
        XCTAssertFalse(ReaderSettings.filtersNoise)
        XCTAssertTrue(ReaderSettings.opensWithVoiceOver)
        XCTAssertFalse(ReaderSettings.refinesDarkModeWithIntelligence)
    }

    func test_appearanceRoundTripsAndABrokenValueFallsBackToStandard() {
        let custom = ReaderAppearance(theme: .sepia, typeface: .serif, fontSize: 22, layout: .compact, safeAreaInsets: [1, 2, 3, 4])
        ReaderSettings.appearance = custom
        XCTAssertEqual(ReaderSettings.appearance, custom)

        suite.set(Data("not json".utf8), forKey: ReaderSettings.appearanceKey)
        XCTAssertEqual(ReaderSettings.appearance, .standard)
    }

    func test_speechVoiceRoundTripsAndClears() {
        ReaderSettings.speechVoiceIdentifier = "com.apple.voice.compact.en-US.Samantha"
        XCTAssertEqual(ReaderSettings.speechVoiceIdentifier, "com.apple.voice.compact.en-US.Samantha")
        ReaderSettings.speechVoiceIdentifier = nil
        XCTAssertNil(ReaderSettings.speechVoiceIdentifier)
    }

    func test_speechRateIsClampedToHalfSpeedThroughDouble() {
        XCTAssertEqual(ReaderSettings.minimumSpeechRate, 0.5)
        XCTAssertEqual(ReaderSettings.maximumSpeechRate, 2.0)

        ReaderSettings.speechRate = 5
        XCTAssertEqual(ReaderSettings.speechRate, 2.0)
        XCTAssertEqual(suite.double(forKey: ReaderSettings.speechRateKey), 2.0, "the clamp is applied on write too")
        ReaderSettings.speechRate = 0.1
        XCTAssertEqual(ReaderSettings.speechRate, 0.5)
        ReaderSettings.speechRate = 1.25
        XCTAssertEqual(ReaderSettings.speechRate, 1.25)
    }

    func test_aStoredRateOutsideTheRangeOrOfTheWrongTypeIsRepaired() {
        suite.set(9.0, forKey: ReaderSettings.speechRateKey)
        XCTAssertEqual(ReaderSettings.speechRate, 2.0)
        suite.set(0.0, forKey: ReaderSettings.speechRateKey)
        XCTAssertEqual(ReaderSettings.speechRate, 0.5)
        suite.set("fast", forKey: ReaderSettings.speechRateKey)
        XCTAssertEqual(ReaderSettings.speechRate, 1.0)
    }

    func test_keyNamesAreStable() {
        XCTAssertEqual(ReaderSettings.appearanceKey, "OrbitReaderAppearance.v1")
        XCTAssertEqual(ReaderSettings.smartTemplatesKey, "OrbitReaderSmartTemplates")
        XCTAssertEqual(ReaderSettings.describeImagesKey, "OrbitReaderDescribeImages")
        XCTAssertEqual(ReaderSettings.filterNoiseKey, "OrbitReaderFilterNoise")
        XCTAssertEqual(ReaderSettings.openWithVoiceOverKey, "OrbitReaderOpensWithVoiceOver")
        XCTAssertEqual(ReaderSettings.speechRateKey, "OrbitReadAloudRate")
        XCTAssertEqual(ReaderSettings.speechVoiceKey, "OrbitReadAloudVoice")
        XCTAssertEqual(ReaderSettings.darkModeIntelligenceKey, "OrbitSiteDarkModeIntelligence")
        XCTAssertEqual(SiteDarkModeStore.defaultsKey, "OrbitSiteDarkMode.v1")
    }
}
