import Foundation

/// Which part of a host a single party controls, from the Public Suffix List. A saved login is only ever offered within one registrable domain, so `alice.github.io` and `evil.github.io` are different sites even though both sit under `github.io`.
nonisolated enum PublicSuffixList {

    // slices of the bundled list, so building the tables copies no rule
    private struct Tables {
        var rules: Set<Substring> = []
        var wildcards: Set<Substring> = []
        var exceptions: Set<Substring> = []
    }

    private static let tables: Tables = {
        var tables = Tables()
        let lines = PublicSuffixData.rules.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
        tables.rules.reserveCapacity(lines.count)
        for bytes in lines {
            let line = Substring(bytes)
            if bytes.first == UInt8(ascii: "!") {
                tables.exceptions.insert(line.dropFirst())
            } else if bytes.starts(with: "*.".utf8) {
                tables.wildcards.insert(line.dropFirst(2))
            } else {
                tables.rules.insert(line)
            }
        }
        return tables
    }()

    /// The host itself when it is an IP address, a single label, or a public suffix; otherwise the public suffix plus one label. Lower case, no trailing dot.
    static func registrableDomain(ofHost rawHost: String) -> String {
        var host = rawHost.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        if host.contains(":") || host.allSatisfy({ $0.isNumber || $0 == "." }) { return host }

        var count = 1
        var labelIsEmpty = true
        for character in host {
            if character != "." {
                labelIsEmpty = false
                continue
            }
            if labelIsEmpty { return host }
            count += 1
            labelIsEmpty = true
        }
        guard count > 1, !labelIsEmpty else { return host }

        // An unlisted top-level domain is a public suffix of one label, the list's default rule.
        var suffixLabels = 1
        var candidate = host[...]
        var index = 0
        while true {
            if tables.exceptions.contains(candidate) {
                suffixLabels = count - index - 1
                break
            }
            if tables.rules.contains(candidate) {
                suffixLabels = count - index
                break
            }
            guard let dot = candidate.firstIndex(of: ".") else { break }
            let parent = candidate[candidate.index(after: dot)...]
            if tables.wildcards.contains(parent) {
                suffixLabels = count - index
                break
            }
            candidate = parent
            index += 1
        }
        guard count > suffixLabels else { return host }

        var domain = host[...]
        for _ in 0..<(count - suffixLabels - 1) {
            guard let dot = domain.firstIndex(of: ".") else { break }
            domain = domain[domain.index(after: dot)...]
        }
        return String(domain)
    }
}
