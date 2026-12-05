import Foundation

// builders shared by the reader and site dark mode suites.
enum ReaderFixtures {

    private static let vocabulary = [
        "dough", "starter", "flour", "water", "salt", "rest", "fold", "proof", "crust", "crumb", "oven", "steam"
    ]

    /// neutral prose that no noise rule matches; `offset` makes two passages differ.
    static func words(_ count: Int, offset: Int = 0) -> String {
        (0..<count).map { vocabulary[($0 + offset) % vocabulary.count] }.joined(separator: " ")
    }

    static func paragraph(_ text: String) -> ReaderBlock {
        .paragraph([.text(text)])
    }

    static func heading(_ level: Int, _ text: String) -> ReaderBlock {
        .heading(level: level, content: [.text(text)])
    }

    static func link(_ href: String, _ text: String) -> ReaderInline {
        .link(href: href, content: [.text(text)])
    }

    static func document(
        url: String = "https://example.com/post",
        title: String = "Sample Page",
        byline: String? = nil,
        siteName: String? = nil,
        published: String? = nil,
        language: String? = nil,
        isRightToLeft: Bool = false,
        leadImage: ReaderImage? = nil,
        excerpt: String? = nil,
        blocks: [ReaderBlock] = [],
        types: [String] = [],
        items: [String] = [],
        removed: Int = 0
    ) -> ReaderDocument {
        ReaderDocument(
            url: url,
            title: title,
            byline: byline,
            siteName: siteName,
            published: published,
            language: language,
            isRightToLeft: isRightToLeft,
            leadImage: leadImage,
            excerpt: excerpt,
            blocks: blocks,
            structuredData: ReaderStructuredData(types: types, items: items),
            removedNoiseCount: removed
        )
    }
}
