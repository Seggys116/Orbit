import Foundation
import FoundationModels
import OSLog

@Generable
enum PageFitProperty {
    case maxWidth
    case width
    case minWidth
    case marginInline
    case paddingInline
    case gridTemplateColumns
    case columnCount
    case fontSize
    case height
    case display

    var cssName: String {
        switch self {
        case .maxWidth: "max-width"
        case .width: "width"
        case .minWidth: "min-width"
        case .marginInline: "margin-inline"
        case .paddingInline: "padding-inline"
        case .gridTemplateColumns: "grid-template-columns"
        case .columnCount: "column-count"
        case .fontSize: "font-size"
        case .height: "height"
        case .display: "display"
        }
    }
}

@Generable
struct PageFitRule {
    @Guide(description: "The index i of the finding this rule changes.")
    var findingIndex: Int
    @Guide(description: "The CSS property to set on that finding's element.")
    var property: PageFitProperty
    @Guide(description: "A single CSS value such as 100%, min(100%, 72rem), 0, auto, 12px, 1.05em or repeat(2, minmax(0, 1fr)). No semicolons, braces, urls or quotes.")
    var value: String
}

@Generable
struct PageFitPlan {
    @Guide(description: "At most 12 rules that make the page use the screen well.", .maximumCount(12))
    var rules: [PageFitRule]
}

nonisolated struct PageFitValidatedRule: Equatable, Sendable {
    let findingIndex: Int
    let property: String
    let value: String
}

nonisolated enum PageFitValueValidator {
    private static let length = #"(?:0|\d{1,4}(?:\.\d{1,3})?(?:px|%|em|rem|vw|vh|ch))"#
    private static let lengthOrAuto = "(?:auto|\(length))"
    private static let capped = "min\\(100%, ?\(length)\\)"
    private static let forbidden = [";", "{", "}", "url(", "expression", "@", "<", "\"", "'", "\\", "`", "var(", "calc(", "/*", "\n", "\r"]

    private static func pattern(for property: String) -> String? {
        switch property {
        case "width": "^(?:auto|fit-content|\(length)|\(capped))$"
        case "max-width": "^(?:none|fit-content|\(length)|\(capped))$"
        case "min-width": "^\(length)$"
        case "margin-inline": "^\(lengthOrAuto)(?: \(lengthOrAuto))?$"
        case "padding-inline": "^\(length)(?: \(length))?$"
        case "grid-template-columns": #"^(?:1fr|minmax\(0, ?1fr\)|repeat\([1-6], ?(?:minmax\(0, ?1fr\)|1fr)\))$"#
        case "column-count": "^(?:auto|[1-4])$"
        case "font-size": #"^\d{1,2}(?:\.\d{1,3})?(?:px|em|rem|%)$"#
        case "height": "^(?:auto|\(length)|min\\(\(length), ?\(length)\\))$"
        case "display": "^(?:none|block|flex|grid)$"
        default: nil
        }
    }

    static func isValid(_ value: String, forProperty property: String) -> Bool {
        let value = value.trimmingCharacters(in: .whitespaces)
        let lowered = value.lowercased()
        guard !value.isEmpty, value.count <= 60, !forbidden.contains(where: { lowered.contains($0) }) else { return false }
        guard let pattern = pattern(for: property) else { return false }
        return value.range(of: pattern, options: .regularExpression) != nil
    }

    // hiding is only accepted for a bar that covers a large part of the screen, never for content or navigation-sized chrome.
    static func allowsHiding(_ finding: PageFitFinding, viewportHeight: Int) -> Bool {
        let fixedLike = finding.position == "fixed" || finding.position == "sticky"
        let isBar = finding.problem == .tallFixedHeader || finding.problem == .tallFixedFooter
        return fixedLike && isBar && Double(finding.h) > Double(viewportHeight) * 0.4
    }

    static func validate(
        _ proposals: [(index: Int, property: String, value: String)],
        findings: [PageFitFinding],
        allowedIndices: Set<Int>,
        viewportHeight: Int
    ) -> [PageFitValidatedRule] {
        var seen = Set<String>()
        var rules: [PageFitValidatedRule] = []
        for proposal in proposals.prefix(12) {
            guard allowedIndices.contains(proposal.index), findings.indices.contains(proposal.index) else { continue }
            let value = proposal.value.trimmingCharacters(in: .whitespaces)
            guard isValid(value, forProperty: proposal.property) else { continue }
            if proposal.property == "display", value == "none",
               !allowsHiding(findings[proposal.index], viewportHeight: viewportHeight) { continue }
            guard PageFitFixer.isSafeSelector(findings[proposal.index].selector),
                  seen.insert("\(proposal.index)|\(proposal.property)").inserted else { continue }
            rules.append(PageFitValidatedRule(findingIndex: proposal.index, property: proposal.property, value: value))
        }
        return rules
    }

    static func css(for rules: [PageFitValidatedRule], findings: [PageFitFinding]) -> PageFitCSS {
        var out = PageFitCSS.empty
        let grouped = Dictionary(grouping: rules, by: \.findingIndex)
        for index in grouped.keys.sorted() {
            let declarations = grouped[index, default: []].map { "\($0.property):\($0.value) !important" }
            out.text += PageFitFixer.rule(selector: findings[index].selector, declarations: declarations)
            out.ruleCount += declarations.count
        }
        return out
    }
}

nonisolated struct PageFitDigest: Encodable {
    struct Item: Encodable {
        let i: Int
        let sel: String
        let tag: String
        let x: Int
        let y: Int
        let w: Int
        let h: Int
        let pos: String
        let problem: String
    }

    let screenWidth: Int
    let screenHeight: Int
    let scrollWidth: Int
    var items: [Item]

    static let characterLimit = 6000

    // geometry, tags, class and id names and problem codes only; trailing items drop until it fits the cap.
    static func json(for result: PageFitProbeResult, indices: [Int], limit: Int = characterLimit) -> String? {
        var digest = PageFitDigest(
            screenWidth: result.viewportWidth,
            screenHeight: result.viewportHeight,
            scrollWidth: result.scrollWidth,
            items: indices.compactMap { index in
                guard result.findings.indices.contains(index) else { return nil }
                let f = result.findings[index]
                return Item(i: index, sel: f.selector, tag: f.tag, x: f.x, y: f.y, w: f.w, h: f.h, pos: f.position, problem: f.problem.rawValue)
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        while !digest.items.isEmpty {
            if let data = try? encoder.encode(digest), let text = String(data: data, encoding: .utf8), text.count <= limit {
                return text
            }
            digest.items.removeLast()
        }
        return nil
    }
}

nonisolated enum PageFitIntelligenceStatus: Equatable, Sendable {
    case available
    case unavailable(reason: String)
}

enum PageFitIntelligence {
    static var status: PageFitIntelligenceStatus {
        switch SystemLanguageModel.default.availability {
        case .available:
            return .available
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return .unavailable(reason: "This device is not eligible for Apple Intelligence.")
            case .appleIntelligenceNotEnabled:
                return .unavailable(reason: "Apple Intelligence is not turned on. Enable it in Settings.")
            case .modelNotReady:
                return .unavailable(reason: "The Apple Intelligence model is still downloading.")
            @unknown default:
                return .unavailable(reason: "Apple Intelligence is not available right now.")
            }
        }
    }

    static var isAvailable: Bool { status == .available }
}

enum PageFitPlanner {
    private static let logger = Logger(subsystem: "com.orbit.browser", category: "PageFit")
    private static let timeout: Duration = .seconds(8)

    private static func instructions(for result: PageFitProbeResult) -> String {
        """
        You adjust the layout of a web page so it fits the screen it is shown on. The screen is \
        \(result.viewportWidth) by \(result.viewportHeight) points. It may be the outer or inner screen of a \
        foldable phone, so its shape can be tall and narrow or nearly square. You receive JSON describing \
        elements that waste space or are too large: each has an index i, a selector, a tag, its rectangle and a \
        problem code. Reply with CSS rules for those elements. Goals: let the main content use the full width of \
        the screen, shrink oversized fixed or sticky bars by capping their height, never hide navigation, never \
        hide primary content. Only use findings by their index i. Prefer few, small, safe rules.
        """
    }

    // findings the deterministic pass leaves alone are the ones worth a model's judgement.
    static func candidateIndices(in result: PageFitProbeResult) -> [Int] {
        result.findings.indices.filter {
            switch result.findings[$0].problem {
            case .narrowCentredColumn, .tallFixedHeader, .tallFixedFooter: true
            default: false
            }
        }
    }

    // nil means the model was unavailable, failed or timed out; an empty array means it ran and proposed nothing usable.
    static func plan(for result: PageFitProbeResult, indices: [Int]) async -> [PageFitValidatedRule]? {
        guard !indices.isEmpty else { return [] }
        var limit = PageFitDigest.characterLimit
        for attempt in 0..<2 {
            guard let digest = PageFitDigest.json(for: result, indices: indices, limit: limit) else { return [] }
            do {
                let plan = try await generate(prompt: digest, instructions: instructions(for: result))
                let proposals = plan.rules.map { (index: $0.findingIndex, property: $0.property.cssName, value: $0.value) }
                return PageFitValueValidator.validate(
                    proposals,
                    findings: result.findings,
                    allowedIndices: Set(indices),
                    viewportHeight: result.viewportHeight
                )
            } catch LanguageModelSession.GenerationError.exceededContextWindowSize where attempt == 0 {
                limit = PageFitDigest.characterLimit / 2
            } catch PageFitError.timedOut {
                logger.error("model pass timed out")
                return nil
            } catch is CancellationError {
                return nil
            } catch {
                logger.error("model pass failed: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        return nil
    }

    private static func generate(prompt: String, instructions: String) async throws -> PageFitPlan {
        let timeout = Self.timeout
        return try await withThrowingTaskGroup(of: PageFitPlan?.self) { group in
            group.addTask { @MainActor in
                let session = LanguageModelSession(instructions: instructions)
                return try await session.respond(to: prompt, generating: PageFitPlan.self).content
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw PageFitError.timedOut }
            guard let plan = first else { throw PageFitError.timedOut }
            return plan
        }
    }
}
