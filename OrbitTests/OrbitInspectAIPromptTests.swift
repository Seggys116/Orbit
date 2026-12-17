// unit tests for orbitaiprompt; orbitinspectaiprompt.swift is compiled directly into the test bundle.

import XCTest

final class OrbitInspectAIPromptTests: XCTestCase {
    func test_fenced_withoutLanguage_leavesTextPlain() {
        XCTAssertEqual(OrbitAIPrompt.fenced("plain text", language: nil), "plain text")
    }

    func test_fenced_withLanguage_wrapsInThreeBackticks() {
        XCTAssertEqual(OrbitAIPrompt.fenced("a { b: c }", language: "css"), "```css\na { b: c }\n```")
    }

    func test_fenced_bodyWithTripleBackticks_usesALongerFence() {
        let body = "before\n```\ninner\n```\nafter"
        let fenced = OrbitAIPrompt.fenced(body, language: "text")
        XCTAssertTrue(fenced.hasPrefix("````text\n"))
        XCTAssertTrue(fenced.hasSuffix("\n````"))
        XCTAssertTrue(fenced.contains(body))
    }

    func test_fenced_bodyWithLongerRun_outgrowsIt() {
        let fenced = OrbitAIPrompt.fenced("x ````` y", language: "text")
        XCTAssertTrue(fenced.hasPrefix("``````text\n"))
        XCTAssertTrue(fenced.hasSuffix("\n``````"))
    }

    func test_clipped_underTheLimit_isUnchanged() {
        XCTAssertEqual(OrbitAIPrompt.clipped("short", limit: 20), "short")
        XCTAssertEqual(OrbitAIPrompt.clipped(String(repeating: "a", count: 20), limit: 20), String(repeating: "a", count: 20))
    }

    func test_clipped_overTheLimit_cutsTheMiddleAndCountsWhatWasOmitted() {
        let text = String(repeating: "A", count: 50) + String(repeating: "B", count: 50)
        let clipped = OrbitAIPrompt.clipped(text, limit: 20)
        XCTAssertEqual(clipped, "AAAAAAAAAA\n[80 characters omitted]\nBBBBBBBBBB")
    }

    func test_markdown_startsWithTheProblemAndEndsWithTheRequest() {
        let prompt = OrbitAIPrompt(problem: "the page is blank", request: "Find the cause.")
        let text = prompt.markdown()
        XCTAssertTrue(text.hasPrefix("I am debugging a web page and need help with this: the page is blank"))
        XCTAssertTrue(text.hasSuffix("## What I need\nFind the cause."))
    }

    func test_markdown_defaultRequestIsUsedWhenNoneIsGiven() {
        let text = OrbitAIPrompt(problem: "x").markdown()
        XCTAssertTrue(text.hasSuffix("## What I need\n" + OrbitAIPrompt.defaultRequest))
    }

    func test_markdown_pageURLIsListedOnlyWhenPresent() {
        XCTAssertTrue(OrbitAIPrompt(problem: "x", pageURL: "https://example.com/a").markdown().contains("Page: https://example.com/a"))
        XCTAssertFalse(OrbitAIPrompt(problem: "x", pageURL: "  ").markdown().contains("Page:"))
    }

    func test_markdown_skipsEmptyAndWhitespaceSections() {
        let prompt = OrbitAIPrompt(problem: "x", sections: [
            .init(title: "Empty", body: ""),
            .init(title: "Blank", body: " \n\t ", language: "text"),
            .init(title: "Kept", body: "value")
        ])
        let text = prompt.markdown()
        XCTAssertFalse(text.contains("## Empty"))
        XCTAssertFalse(text.contains("## Blank"))
        XCTAssertTrue(text.contains("## Kept\nvalue"))
    }

    func test_markdown_fencesOnlySectionsWithALanguage() {
        let prompt = OrbitAIPrompt(problem: "x", sections: [
            .init(title: "Code", body: "let a = 1", language: "swift"),
            .init(title: "Note", body: "just words")
        ])
        let text = prompt.markdown()
        XCTAssertTrue(text.contains("## Code\n```swift\nlet a = 1\n```"))
        XCTAssertTrue(text.contains("## Note\njust words"))
        XCTAssertFalse(text.contains("```\njust words"))
    }

    func test_markdown_clipsASectionLongerThanTheSectionLimit() {
        let long = String(repeating: "z", count: OrbitAIPrompt.sectionLimit + 1_000)
        let text = OrbitAIPrompt(problem: "x", sections: [.init(title: "Big", body: long, language: "text")]).markdown()
        XCTAssertTrue(text.contains("characters omitted"))
        XCTAssertLessThan(text.count, long.count)
    }

    func test_markdown_sectionsKeepTheirOrder() {
        let text = OrbitAIPrompt(problem: "x", sections: [
            .init(title: "First", body: "1"),
            .init(title: "Second", body: "2")
        ]).markdown()
        let first = text.range(of: "## First")
        let second = text.range(of: "## Second")
        XCTAssertNotNil(first)
        XCTAssertNotNil(second)
        if let first, let second { XCTAssertLessThan(first.lowerBound, second.lowerBound) }
    }
}
