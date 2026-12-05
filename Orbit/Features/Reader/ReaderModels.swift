import Foundation

// shared by the mac and ios apps: extraction output, smart templates and what the reader renders.

nonisolated indirect enum ReaderInline: Codable, Equatable, Sendable {
    case text(String)
    case strong([ReaderInline])
    case emphasis([ReaderInline])
    case code(String)
    case link(href: String, content: [ReaderInline])
    case lineBreak

    var plainText: String {
        switch self {
        case .text(let text): return text
        case .strong(let children), .emphasis(let children): return children.plainText
        case .code(let text): return text
        case .link(_, let content): return content.plainText
        case .lineBreak: return "\n"
        }
    }
}

nonisolated extension Array where Element == ReaderInline {
    var plainText: String { map(\.plainText).joined() }
}

nonisolated struct ReaderImage: Codable, Equatable, Sendable {
    /// absolute http(s) or data url; the extractor resolves relative sources against the page.
    var source: String
    /// the page's own alt text; empty or missing means the image needs a description.
    var alt: String?
    var caption: String?
    var width: Double?
    var height: Double?
    /// filled on device when the page gave no alt text.
    var generatedDescription: String?

    var needsDescription: Bool {
        (alt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty && generatedDescription == nil
    }

    /// what assistive tech should read for this image.
    var accessibleDescription: String? {
        if let alt = alt?.trimmingCharacters(in: .whitespacesAndNewlines), !alt.isEmpty { return alt }
        return generatedDescription
    }
}

nonisolated struct ReaderTable: Codable, Equatable, Sendable {
    var caption: String?
    var header: [String]
    var rows: [[String]]
}

nonisolated enum ReaderBlock: Codable, Equatable, Sendable {
    case heading(level: Int, content: [ReaderInline])
    case paragraph([ReaderInline])
    case list(ordered: Bool, items: [[ReaderInline]])
    case quote([ReaderInline])
    case code(language: String?, text: String)
    case image(ReaderImage)
    case table(ReaderTable)
    case divider

    var plainText: String {
        switch self {
        case .heading(_, let content), .paragraph(let content), .quote(let content):
            return content.plainText
        case .list(_, let items):
            return items.map(\.plainText).joined(separator: "\n")
        case .code(_, let text):
            return text
        case .image(let image):
            return [image.caption, image.accessibleDescription].compactMap { $0 }.joined(separator: " ")
        case .table(let table):
            return ([table.header] + table.rows).map { $0.joined(separator: " ") }.joined(separator: "\n")
        case .divider:
            return ""
        }
    }

    var isHeading: Bool {
        if case .heading = self { return true }
        return false
    }
}

/// schema.org data the page declared itself (json-ld or microdata), passed through as loosely typed json
/// so the template builders can read recipe, howto, product, review, faq, qa and event shapes.
nonisolated struct ReaderStructuredData: Codable, Equatable, Sendable {
    /// lowercased schema.org @type names found on the page, e.g. "recipe", "howto", "product".
    var types: [String]
    /// each item is one json-ld object serialised back to json text.
    var items: [String]

    static let empty = ReaderStructuredData(types: [], items: [])
}

nonisolated struct ReaderDocument: Codable, Equatable, Sendable {
    var url: String
    var title: String
    var byline: String?
    var siteName: String?
    var published: String?
    /// bcp-47 language tag from the page, used for lang= and the speech voice.
    var language: String?
    var isRightToLeft: Bool
    var leadImage: ReaderImage?
    var excerpt: String?
    var blocks: [ReaderBlock]
    var structuredData: ReaderStructuredData
    /// blocks the extractor dropped as boilerplate, ads, share bars, newsletter prompts and similar.
    var removedNoiseCount: Int

    var plainText: String {
        blocks.map(\.plainText).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    var wordCount: Int {
        plainText.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    /// minutes at 230 words a minute, never less than one.
    var readingMinutes: Int {
        max(1, Int((Double(wordCount) / 230).rounded()))
    }

    var host: String? { URL(string: url)?.host }
}

// MARK: - smart templates

nonisolated enum ReaderTemplateKind: String, Codable, CaseIterable, Sendable {
    case article
    case recipe
    case guide
    case review
    case questionAnswer
    case event
    case discussion
    case documentation

    var displayName: String {
        switch self {
        case .article: return "Article"
        case .recipe: return "Recipe"
        case .guide: return "Guide"
        case .review: return "Review"
        case .questionAnswer: return "Q&A"
        case .event: return "Event"
        case .discussion: return "Discussion"
        case .documentation: return "Documentation"
        }
    }

    var symbolName: String {
        switch self {
        case .article: return "doc.text"
        case .recipe: return "fork.knife"
        case .guide: return "list.number"
        case .review: return "star.leadinghalf.filled"
        case .questionAnswer: return "questionmark.bubble"
        case .event: return "calendar"
        case .discussion: return "bubble.left.and.bubble.right"
        case .documentation: return "chevron.left.forwardslash.chevron.right"
        }
    }
}

nonisolated struct RecipeIngredient: Codable, Equatable, Sendable {
    /// parsed amount so the reader can scale servings; nil when the line has no number.
    var quantity: Double?
    var unit: String?
    var item: String
    var note: String?
    /// the line as the page wrote it, shown when the parse is unsure.
    var original: String
}

nonisolated struct RecipeIngredientGroup: Codable, Equatable, Sendable {
    var name: String?
    var ingredients: [RecipeIngredient]
}

nonisolated struct RecipeStepGroup: Codable, Equatable, Sendable {
    var name: String?
    var steps: [String]
}

nonisolated struct ReaderLabeledValue: Codable, Equatable, Sendable {
    var label: String
    var value: String
}

nonisolated struct RecipeSummary: Codable, Equatable, Sendable {
    var title: String
    var summary: String?
    var servings: Int?
    var yieldText: String?
    var times: [ReaderLabeledValue]
    var ingredientGroups: [RecipeIngredientGroup]
    var stepGroups: [RecipeStepGroup]
    var tips: [String]
    var nutrition: [ReaderLabeledValue]
}

nonisolated struct GuideStep: Codable, Equatable, Sendable {
    var title: String?
    var detail: String
    var warning: String?
}

nonisolated struct GuideSummary: Codable, Equatable, Sendable {
    var title: String
    var summary: String?
    var difficulty: String?
    var duration: String?
    var requirements: [String]
    var steps: [GuideStep]
    var warnings: [String]
    var tips: [String]
}

nonisolated struct ReviewSummary: Codable, Equatable, Sendable {
    var subject: String
    var verdict: String?
    var rating: Double?
    var ratingScale: Double?
    var price: String?
    var bestFor: String?
    var pros: [String]
    var cons: [String]
    var specs: [ReaderLabeledValue]
}

nonisolated struct ReaderAnswer: Codable, Equatable, Sendable {
    var summary: String
    var author: String?
    var votes: Int?
    var isAccepted: Bool
}

nonisolated struct QuestionAnswerSummary: Codable, Equatable, Sendable {
    /// a single question page (stack exchange style) or empty when the page is a faq list.
    var question: String?
    var shortAnswer: String?
    var answers: [ReaderAnswer]
    var faq: [ReaderLabeledValue]
}

nonisolated struct EventSummary: Codable, Equatable, Sendable {
    var name: String
    var summary: String?
    var starts: String?
    var ends: String?
    var venue: String?
    var address: String?
    var price: String?
    var organizer: String?
    var ticketURL: String?
}

nonisolated struct DiscussionSummary: Codable, Equatable, Sendable {
    var topic: String
    var summary: String?
    var viewpoints: [String]
    var consensus: String?
    var notableReplies: [ReaderAnswer]
}

nonisolated struct DocumentationSummary: Codable, Equatable, Sendable {
    var subject: String
    var summary: String?
    var keyPoints: [String]
    /// section headings in page order, used for the on-page contents list.
    var sections: [String]
}

nonisolated struct ArticleSummary: Codable, Equatable, Sendable {
    var tldr: String?
    var keyPoints: [String]
}

nonisolated enum ReaderTemplateContent: Codable, Equatable, Sendable {
    case article(ArticleSummary)
    case recipe(RecipeSummary)
    case guide(GuideSummary)
    case review(ReviewSummary)
    case questionAnswer(QuestionAnswerSummary)
    case event(EventSummary)
    case discussion(DiscussionSummary)
    case documentation(DocumentationSummary)

    var kind: ReaderTemplateKind {
        switch self {
        case .article: return .article
        case .recipe: return .recipe
        case .guide: return .guide
        case .review: return .review
        case .questionAnswer: return .questionAnswer
        case .event: return .event
        case .discussion: return .discussion
        case .documentation: return .documentation
        }
    }
}

/// where a template's content came from, shown in the reader so a summary is never mistaken for the page.
nonisolated enum ReaderTemplateSource: String, Codable, Sendable {
    /// built only from schema.org data the page declared.
    case pageData
    /// apple intelligence on this device.
    case onDevice
    /// the assist provider configured in settings (mac only).
    case assist
}

nonisolated struct ReaderTemplateResult: Codable, Equatable, Sendable {
    var content: ReaderTemplateContent
    var source: ReaderTemplateSource
}

nonisolated enum ReaderTheme: String, Codable, CaseIterable, Sendable {
    case automatic
    case light
    case sepia
    case dark

    var displayName: String {
        switch self {
        case .automatic: return "Automatic"
        case .light: return "Light"
        case .sepia: return "Sepia"
        case .dark: return "Dark"
        }
    }
}

nonisolated enum ReaderTypeface: String, Codable, CaseIterable, Sendable {
    case system
    case serif
    case rounded
    case monospaced

    var displayName: String {
        switch self {
        case .system: return "System"
        case .serif: return "Serif"
        case .rounded: return "Rounded"
        case .monospaced: return "Monospaced"
        }
    }
}

nonisolated enum ReaderLayoutClass: String, Codable, Sendable {
    /// iphone portrait and the narrow outer screen of the duo.
    case compact
    /// iphone landscape, ipad slide over and split view thirds.
    case regular
    /// ipad full screen, mac windows and the open duo.
    case wide
}

nonisolated struct ReaderAppearance: Codable, Equatable, Sendable {
    var theme: ReaderTheme
    var typeface: ReaderTypeface
    /// css pixels for body text, clamped by the renderer to 14...30.
    var fontSize: Double
    var layout: ReaderLayoutClass
    /// space to keep clear of hardware cutouts and bars, in css pixels, as top/right/bottom/left.
    var safeAreaInsets: [Double]

    static let standard = ReaderAppearance(
        theme: .automatic,
        typeface: .system,
        fontSize: 19,
        layout: .wide,
        safeAreaInsets: [0, 0, 0, 0]
    )
}
