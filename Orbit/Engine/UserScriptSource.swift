import Foundation

// the javascript a UserScript runs as in a page: a stylesheet becomes a style element, and a script limited to some
// hosts returns early everywhere else. shared by the mac engine and the iOS pages so both inject exactly the same.
nonisolated enum UserScriptSource {

    // a tag marks the style element with data-orbit-user-script so a later edit can replace it in a live page.
    static func wrapped(_ script: UserScript, tag: String? = nil) -> String {
        guard script.kind == .stylesheet else {
            return scoped(script.source, patterns: script.matchPatterns)
        }
        let encoded = literal(script.source)
        let marking = tag.map { "style.setAttribute('data-orbit-user-script',\(literal($0)));" } ?? ""
        let injection = "(function(){var style=document.createElement('style');\(marking)style.textContent=\(encoded);(document.head||document.documentElement).appendChild(style);})();"
        return scoped(injection, patterns: script.matchPatterns)
    }

    // swaps the tagged style elements in a page already showing for the new css, or removes them for an empty one.
    static func liveStylesheetReplacement(tag: String, css: String) -> String {
        """
        (function(){var tag=\(literal(tag));var css=\(literal(css));\
        document.querySelectorAll('style[data-orbit-user-script]').forEach(function(s){if(s.getAttribute('data-orbit-user-script')===tag){s.remove();}});\
        if(!css){return true;}\
        var style=document.createElement('style');style.setAttribute('data-orbit-user-script',tag);style.textContent=css;\
        (document.head||document.documentElement).appendChild(style);return true;})();
        """
    }

    // a host-limited script must not run on every page.
    static func scoped(_ source: String, patterns: [String]) -> String {
        if patterns.contains("<all_urls>") || patterns.contains("*://*/*") { return source }
        var seen = Set<String>()
        let tests = patterns.compactMap(hostTest).filter { seen.insert($0).inserted }
        guard !tests.isEmpty else { return source }
        return "(function(){var h=location.hostname;if(!(\(tests.joined(separator: "||"))))return;\(source)})();"
    }

    struct PatternHost: Equatable {
        var host: String
        var includesSubdomains: Bool
    }

    // "https://*.example.com/*" covers example.com and every subdomain of it; "https://example.com/*" only that host.
    static func patternHost(_ pattern: String) -> PatternHost? {
        guard let scheme = pattern.range(of: "://") else { return nil }
        var rest = pattern[scheme.upperBound...]
        var includesSubdomains = false
        if rest.hasPrefix("*.") {
            includesSubdomains = true
            rest = rest.dropFirst(2)
        }
        let host = rest.prefix { $0 != "/" && $0 != "*" && $0 != ":" }
        guard !host.isEmpty else { return nil }
        return PatternHost(host: String(host), includesSubdomains: includesSubdomains)
    }

    private static func hostTest(_ pattern: String) -> String? {
        guard let parsed = patternHost(pattern) else { return nil }
        let exact = "h===\(literal(parsed.host))"
        guard parsed.includesSubdomains else { return exact }
        return "(\(exact)||h.endsWith(\(literal("." + parsed.host))))"
    }

    static func literal(_ value: String) -> String {
        guard let data = try? JSONEncoder().encode(value), let text = String(data: data, encoding: .utf8) else { return "\"\"" }
        return text
    }
}
