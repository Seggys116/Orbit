// foundation-only so it compiles into the unit-test bundle.

import Foundation

extension OrbitLighthouseLogic {
    static let aiPromptItemLimit = 15
    static let aiPromptItemLimitPerAudit = 5
    static let aiPromptAuditLimit = 25

    /// heaviest first; equal weights keep their report order
    static func issues(in report: LHReport) -> [LHAuditResult] {
        report.audits.enumerated()
            .filter { $0.element.band == .failed || $0.element.band == .warning }
            .sorted { lhs, rhs in
                lhs.element.weight != rhs.element.weight ? lhs.element.weight > rhs.element.weight : lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    static func aiPrompt(for audit: LHAuditResult, report: LHReport) -> OrbitAIPrompt {
        var sections = [OrbitAIPrompt.Section(title: "What Lighthouse measured", body: findingText(audit, report: report))]
        let elements = itemLines(audit.items, limit: aiPromptItemLimit)
        if !elements.isEmpty {
            sections.append(OrbitAIPrompt.Section(title: "Affected elements", body: elements, language: "text"))
        }
        if let fix = audit.howToFix, !fix.isEmpty {
            sections.append(OrbitAIPrompt.Section(title: "Built-in guidance", body: fix))
        }
        return OrbitAIPrompt(
            problem: "Orbit's Lighthouse audit \"\(audit.title)\" \(audit.band == .failed ? "failed" : "has a warning"), in the \(audit.category.title) category (\(audit.displayValue)).",
            pageURL: report.url,
            sections: sections,
            request: "Explain why the page shows this problem and give the smallest concrete change that fixes it for the elements above, as the exact CSS or markup to change. Keep the rest of the design as it is. If what is listed is not enough to be sure, say what else you need to see."
        )
    }

    static func aiPrompt(forAllIssuesIn report: LHReport) -> OrbitAIPrompt {
        let list = issues(in: report)
        let failed = list.filter { $0.band == .failed }.count
        var sections = [OrbitAIPrompt.Section(title: "Device", body: deviceLine(report))]
        for (index, audit) in list.prefix(aiPromptAuditLimit).enumerated() {
            var body = findingText(audit, report: report, includeDevice: false)
            let elements = itemLines(audit.items, limit: aiPromptItemLimitPerAudit)
            if !elements.isEmpty { body += "\nAffected elements:\n" + elements }
            if let fix = audit.howToFix, !fix.isEmpty { body += "\nBuilt-in guidance: " + fix }
            sections.append(OrbitAIPrompt.Section(title: "\(index + 1). \(audit.title) (\(statusWord(audit)))", body: body))
        }
        if list.count > aiPromptAuditLimit {
            sections.append(OrbitAIPrompt.Section(title: "Not listed", body: "\(list.count - aiPromptAuditLimit) lighter issues were left out to keep this short."))
        }
        let problem = list.isEmpty
            ? "Orbit's Lighthouse audit of this page found no failed or warning audits."
            : "Orbit's Lighthouse audit of this page found \(list.count) \(list.count == 1 ? "issue" : "issues") (\(failed) failed, \(list.count - failed) with warnings)."
        return OrbitAIPrompt(
            problem: problem,
            pageURL: report.url,
            sections: sections,
            request: "Work through these issues from the most important down. For each, explain the likely cause and give the smallest concrete change that fixes it, as the exact CSS or markup to change, and group fixes that share a cause. If something above is not enough to be sure, say what else you need to see."
        )
    }

    private static func statusWord(_ audit: LHAuditResult) -> String {
        audit.band == .failed ? "Failed" : "Warning"
    }

    private static func findingText(_ audit: LHAuditResult, report: LHReport, includeDevice: Bool = true) -> String {
        var lines = [
            "Audit: \(audit.title)",
            "Category: \(audit.category.title)",
            "Result: \(statusWord(audit)), \(audit.displayValue)",
            "What it checks: \(audit.description)",
        ]
        if includeDevice { lines.append("Device: \(deviceLine(report))") }
        return lines.joined(separator: "\n")
    }

    /// one numbered entry per element; those past the limit are counted, not listed
    private static func itemLines(_ items: [LHAuditItem], limit: Int) -> String {
        var entries: [String] = []
        for item in items {
            var parts: [String] = []
            if let selector = item.selector, !selector.isEmpty { parts.append(selector) }
            if let url = item.url, !url.isEmpty { parts.append("URL: \(url)") }
            if let label = item.label, !label.isEmpty { parts.append(label) }
            if let sub = item.subLabel, !sub.isEmpty { parts.append(sub) }
            if let snippet = item.snippet, !snippet.isEmpty { parts.append(snippet) }
            guard !parts.isEmpty else { continue }
            let number = entries.count + 1
            entries.append(parts.enumerated().map { $0.offset == 0 ? "\(number). \($0.element)" : "   \($0.element)" }.joined(separator: "\n"))
        }
        var shown = Array(entries.prefix(limit))
        if entries.count > limit { shown.append("... and \(entries.count - limit) more not shown") }
        return shown.joined(separator: "\n")
    }
}
