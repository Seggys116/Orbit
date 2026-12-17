// turns one finding from a dev tools pane into a prompt a person can paste into an ai assistant.

import Foundation

struct OrbitAIPrompt: Equatable {
    struct Section: Equatable {
        var title: String
        var body: String
        var language: String? = nil
    }

    var problem: String
    var pageURL: String = ""
    var sections: [Section] = []
    var request: String = OrbitAIPrompt.defaultRequest

    static let defaultRequest = "Explain the likely cause, then give the smallest concrete change that fixes it. Show the code or markup to change. If something above is not enough to be sure, say what else you need to see."

    /// a longer section body is cut in the middle, so a huge dump cannot bury the rest.
    static let sectionLimit = 6_000

    func markdown() -> String {
        var out = ["I am debugging a web page and need help with this: \(problem.trimmingCharacters(in: .whitespacesAndNewlines))"]
        let page = pageURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !page.isEmpty { out.append("Page: \(page)") }
        for section in sections {
            let body = Self.clipped(section.body).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            out.append("## \(section.title)\n\(Self.fenced(body, language: section.language))")
        }
        out.append("## What I need\n\(request)")
        return out.joined(separator: "\n\n")
    }

    static func clipped(_ text: String, limit: Int = sectionLimit) -> String {
        guard text.count > limit else { return text }
        let keep = limit / 2
        let omitted = text.count - keep * 2
        return String(text.prefix(keep)) + "\n[\(omitted) characters omitted]\n" + String(text.suffix(keep))
    }

    static func fenced(_ body: String, language: String?) -> String {
        guard let language else { return body }
        var ticks = 3
        while body.contains(String(repeating: "`", count: ticks)) { ticks += 1 }
        let fence = String(repeating: "`", count: ticks)
        return "\(fence)\(language)\n\(body)\n\(fence)"
    }
}
