import XCTest

final class PublicSuffixListTests: XCTestCase {

    private func site(_ host: String) -> String { PublicSuffixList.registrableDomain(ofHost: host) }

    func testOrdinaryDomainsKeepTheLabelBeforeTheSuffix() {
        XCTAssertEqual(site("example.com"), "example.com")
        XCTAssertEqual(site("www.example.com"), "example.com")
        XCTAssertEqual(site("a.b.c.example.org"), "example.org")
    }

    func testMultiLabelPublicSuffixesAreRespected() {
        XCTAssertEqual(site("www.example.co.uk"), "example.co.uk")
        XCTAssertEqual(site("example.com.au"), "example.com.au")
        XCTAssertEqual(site("shop.example.co.jp"), "example.co.jp")
    }

    func testTenantsOfASharedHostingSuffixAreSeparateSites() {
        XCTAssertEqual(site("alice.github.io"), "alice.github.io")
        XCTAssertEqual(site("evil.github.io"), "evil.github.io")
        XCTAssertNotEqual(site("alice.github.io"), site("evil.github.io"))
        XCTAssertEqual(site("www.alice.github.io"), "alice.github.io")
        XCTAssertNotEqual(site("one.herokuapp.com"), site("two.herokuapp.com"))
        XCTAssertNotEqual(site("one.vercel.app"), site("two.vercel.app"))
        XCTAssertNotEqual(site("one.netlify.app"), site("two.netlify.app"))
        XCTAssertNotEqual(site("one.pages.dev"), site("two.pages.dev"))
    }

    func testAPublicSuffixAloneIsItsOwnSite() {
        XCTAssertEqual(site("github.io"), "github.io")
        XCTAssertEqual(site("co.uk"), "co.uk")
        XCTAssertEqual(site("com"), "com")
    }

    func testWildcardAndExceptionRules() {
        // "*.ck" makes every second-level label a public suffix, except "www.ck".
        XCTAssertEqual(site("foo.bar.ck"), "foo.bar.ck")
        XCTAssertEqual(site("bar.ck"), "bar.ck")
        XCTAssertEqual(site("www.ck"), "www.ck")
        XCTAssertEqual(site("sub.www.ck"), "www.ck")
    }

    func testAnUnlistedTopLevelDomainIsAOneLabelSuffix() {
        XCTAssertEqual(site("host.example.invalidtld"), "example.invalidtld")
        XCTAssertEqual(site("localhost"), "localhost")
        XCTAssertEqual(site("intranet"), "intranet")
    }

    func testIPAddressesAndCaseAndTrailingDotAreHandled() {
        XCTAssertEqual(site("127.0.0.1"), "127.0.0.1")
        XCTAssertEqual(site("192.168.1.20"), "192.168.1.20")
        XCTAssertEqual(site("::1"), "::1")
        XCTAssertEqual(site("WWW.Example.COM"), "example.com")
        XCTAssertEqual(site("www.example.com."), "example.com")
    }

    // the straightforward label-array form of the algorithm, kept here as the reference for every bundled rule
    private func referenceDomain(_ rawHost: String, _ rules: Set<String>, _ wildcards: Set<String>, _ exceptions: Set<String>) -> String {
        var host = rawHost.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        if host.contains(":") || host.allSatisfy({ $0.isNumber || $0 == "." }) { return host }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard labels.count > 1, !labels.contains("") else { return host }
        let count = labels.count
        var suffixLabels = 1
        for index in 0..<count {
            let candidate = labels[index...].joined(separator: ".")
            if exceptions.contains(candidate) {
                suffixLabels = count - index - 1
                break
            }
            if rules.contains(candidate) {
                suffixLabels = count - index
                break
            }
            if index + 1 < count, wildcards.contains(labels[(index + 1)...].joined(separator: ".")) {
                suffixLabels = count - index
                break
            }
        }
        guard count > suffixLabels else { return host }
        return labels[(count - suffixLabels - 1)...].joined(separator: ".")
    }

    func testEveryBundledRuleResolvesLikeTheReferenceAlgorithm() {
        var rules: Set<String> = []
        var wildcards: Set<String> = []
        var exceptions: Set<String> = []
        var suffixes: [String] = []
        for line in PublicSuffixData.rules.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("!") {
                exceptions.insert(String(line.dropFirst()))
                suffixes.append(String(line.dropFirst()))
            } else if line.hasPrefix("*.") {
                wildcards.insert(String(line.dropFirst(2)))
                suffixes.append(String(line.dropFirst(2)))
            } else {
                rules.insert(String(line))
                suffixes.append(String(line))
            }
        }
        XCTAssertGreaterThan(suffixes.count, 5_000)

        var mismatches: [String] = []
        for suffix in suffixes {
            for host in [suffix, "a.\(suffix)", "c.b.a.\(suffix)", "A.\(suffix.uppercased()).", "a..\(suffix)", ".\(suffix)"] {
                if site(host) != referenceDomain(host, rules, wildcards, exceptions) { mismatches.append(host) }
            }
        }
        XCTAssertEqual(mismatches, [])
    }

    func testMalformedHostsAreReturnedUnchanged() {
        XCTAssertEqual(site(""), "")
        XCTAssertEqual(site("a..b.com"), "a..b.com")
    }
}
