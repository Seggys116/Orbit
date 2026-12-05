import Foundation
import XCTest

final class ReaderExtractionTests: XCTestCase {

    // MARK: - helpers

    private func seq(_ items: Any...) -> [Any] { items }

    private let emptyList: [Any] = []

    private func filler(_ count: Int = 45) -> [String: Any] {
        ["t": "p", "c": [ReaderFixtures.words(count)]]
    }

    private func payload(blocks: [[String: Any]], extra: [String: Any] = [:]) -> [String: Any] {
        var object: [String: Any] = ["url": "https://example.com/post", "title": "A Title", "blocks": blocks]
        for (key, value) in extra { object[key] = value }
        return object
    }

    private func parse(_ object: [String: Any], file: StaticString = #filePath, line: UInt = #line) throws -> ReaderDocument {
        let data = try JSONSerialization.data(withJSONObject: object)
        return try XCTUnwrap(ReaderExtraction.parse(json: data), "the payload was rejected", file: file, line: line)
    }

    private func parsedBlock(_ block: [String: Any], file: StaticString = #filePath, line: UInt = #line) throws -> ReaderBlock {
        let document = try parse(payload(blocks: [block, filler()]), file: file, line: line)
        return try XCTUnwrap(document.blocks.first, "no block came out", file: file, line: line)
    }

    private func wordBlock(_ count: Int) -> [String: Any] {
        ["t": "p", "c": [Array(repeating: "word", count: count).joined(separator: " ")]]
    }

    // MARK: - rejection

    func test_nonJSONAndNonObjectsAreRejected() {
        XCTAssertNil(ReaderExtraction.parse(json: Data("not json".utf8)))
        XCTAssertNil(ReaderExtraction.parse(json: Data("null".utf8)))
        XCTAssertNil(ReaderExtraction.parse(json: Data("[1,2,3]".utf8)))
        XCTAssertNil(ReaderExtraction.parse(json: Data("\"text\"".utf8)))
        XCTAssertNil(ReaderExtraction.parse(nil))
    }

    func test_aMissingOrBlankURLIsRejected() throws {
        var noURL = payload(blocks: [filler()])
        noURL["url"] = nil
        XCTAssertNil(ReaderExtraction.parse(json: try JSONSerialization.data(withJSONObject: noURL)))
        var blank = payload(blocks: [filler()])
        blank["url"] = "   "
        XCTAssertNil(ReaderExtraction.parse(json: try JSONSerialization.data(withJSONObject: blank)))
        XCTAssertNotNil(ReaderExtraction.parse(json: try JSONSerialization.data(withJSONObject: payload(blocks: [filler()]))), "control: the same payload with a URL is accepted")
    }

    func test_aPageUnderFortyWordsIsRejectedAndFortyIsAccepted() throws {
        XCTAssertEqual(ReaderExtraction.minimumWords, 40)
        let tooShort = try JSONSerialization.data(withJSONObject: payload(blocks: [wordBlock(39)]))
        XCTAssertNil(ReaderExtraction.parse(json: tooShort))
        let enough = try JSONSerialization.data(withJSONObject: payload(blocks: [wordBlock(40)]))
        XCTAssertNotNil(ReaderExtraction.parse(json: enough))
    }

    func test_imagesAndDividersDoNotCountTowardsTheWordMinimum() throws {
        let blocks: [[String: Any]] = [
            wordBlock(39),
            ["t": "img", "s": "https://example.com/a.jpg", "a": "one two three four five six seven eight nine ten"],
            ["t": "hr"]
        ]
        XCTAssertNil(ReaderExtraction.parse(json: try JSONSerialization.data(withJSONObject: payload(blocks: blocks))))
    }

    func test_wordsInListsAndTablesCountTowardsTheMinimum() throws {
        let items = (0..<40).map { _ in seq("word") }
        let list: [String: Any] = ["t": "ul", "i": items]
        XCTAssertNotNil(ReaderExtraction.parse(json: try JSONSerialization.data(withJSONObject: payload(blocks: [list]))))
    }

    // MARK: - inline runs

    func test_everyInlineRunKindIsMapped() throws {
        let runs: [Any] = [
            "Hello ",
            seq("b", seq("bold")),
            " and ",
            seq("i", seq("ital ", seq("b", seq("both")))),
            " ",
            seq("c", "code()"),
            " ",
            seq("a", "https://example.com/x", seq("link")),
            seq("br"),
            "tail"
        ]
        let block = try parsedBlock(["t": "p", "c": runs])
        XCTAssertEqual(block, .paragraph([
            .text("Hello "),
            .strong([.text("bold")]),
            .text(" and "),
            .emphasis([.text("ital "), .strong([.text("both")])]),
            .text(" "),
            .code("code()"),
            .text(" "),
            .link(href: "https://example.com/x", content: [.text("link")]),
            .lineBreak,
            .text("tail")
        ]))
    }

    func test_whitespaceIsCollapsedAndEdgesTrimmed() throws {
        XCTAssertEqual(
            try parsedBlock(["t": "p", "c": ["  a  b\n c\u{00A0}d  "]]),
            .paragraph([.text("a b c d")])
        )
        XCTAssertEqual(
            try parsedBlock(["t": "p", "c": ["  Hello  ", seq("b", seq("  world  "))]]),
            .paragraph([.text("Hello "), .strong([.text("world")])])
        )
    }

    func test_zeroWidthCharactersAreRemoved() throws {
        XCTAssertEqual(
            try parsedBlock(["t": "p", "c": ["a\u{200B}b\u{FEFF}c"]]),
            .paragraph([.text("abc")])
        )
    }

    func test_emptyAndMalformedRunsAreDropped() throws {
        let block = try parsedBlock(["t": "p", "c": [
            "keep ",
            seq("b", emptyList),
            seq("a", "https://example.com/x"),
            seq("zzz", "unknown"),
            seq("c", ""),
            seq("c", 5),
            42,
            "me"
        ]])
        XCTAssertEqual(block, .paragraph([.text("keep me")]))
    }

    func test_aParagraphWithNoTextIsDropped() throws {
        let document = try parse(payload(blocks: [["t": "p", "c": ["   "]], ["t": "p", "c": emptyList], filler()]))
        XCTAssertEqual(document.blocks.count, 1)
    }

    func test_inlineNestingDeeperThanTheLimitKeepsItsTextWithoutCrashing() throws {
        var nested: [Any] = ["deep"]
        for _ in 0..<30 { nested = [seq("b", nested)] }
        let block = try parsedBlock(["t": "p", "c": ["shallow "] + nested])
        XCTAssertEqual(block.plainText, "shallow deep")
    }

    func test_aBlockIsCutAtTwentyThousandCharacters() throws {
        let huge = Array(repeating: "word", count: 6_000).joined(separator: " ")
        let block = try parsedBlock(["t": "p", "c": [huge]])
        XCTAssertTrue((19_999...20_000).contains(block.plainText.count), "kept \(block.plainText.count) characters")
    }

    func test_maxBlocksCapsHowManyBlocksAreRead() throws {
        let blocks: [[String: Any]] = (0..<5).map { ["t": "p", "c": [ReaderFixtures.words(45, offset: $0)]] }
        let data = try JSONSerialization.data(withJSONObject: payload(blocks: blocks))
        XCTAssertEqual(ReaderExtraction.parse(json: data)?.blocks.count, 5)
        XCTAssertEqual(ReaderExtraction.parse(json: data, maxBlocks: 2)?.blocks.count, 2)
        XCTAssertEqual(ReaderExtraction.parse(json: data, maxBlocks: 0)?.blocks.count, 1, "a limit below one still reads one block")
        XCTAssertEqual(ReaderExtraction.defaultMaxBlocks, 1200)
    }

    func test_listsAndTablesAreBounded() throws {
        let items = (0..<600).map { _ in seq("x") }
        XCTAssertEqual(
            try parsedBlock(["t": "ul", "i": items]),
            .list(ordered: false, items: Array(repeating: [.text("x")], count: 500))
        )
        let rows = (0..<250).map { _ in Array(repeating: "c", count: 40) }
        guard case .table(let table) = try parsedBlock(["t": "tbl", "h": Array(repeating: "h", count: 40), "r": rows]) else {
            return XCTFail("not a table")
        }
        XCTAssertEqual(table.rows.count, 200)
        XCTAssertEqual(table.rows[0].count, 30)
        XCTAssertEqual(table.header.count, 30)
    }

    func test_longMetadataIsTruncated() throws {
        let document = try parse(payload(blocks: [filler()], extra: [
            "title": String(repeating: "t", count: 400),
            "byline": String(repeating: "b", count: 400),
            "site": String(repeating: "s", count: 400),
            "excerpt": String(repeating: "e", count: 1_500)
        ]))
        XCTAssertEqual(document.title.count, 300)
        XCTAssertEqual(document.byline?.count, 150)
        XCTAssertEqual(document.siteName?.count, 120)
        XCTAssertEqual(document.excerpt?.count, 1_000)
    }

    // MARK: - link validation

    func test_unsafeLinkTargetsLoseTheLinkButKeepTheText() throws {
        let hrefs = [
            "javascript:alert(1)", "JAVASCRIPT:alert(1)", "data:text/html,<b>x</b>", "file:///etc/passwd",
            "//evil.example/x", "ftp://example.com/a", "https://", "/relative/path", "vbscript:x", "mailto:", "#fragment"
        ]
        for href in hrefs {
            let block = try parsedBlock(["t": "p", "c": [seq("a", href, seq("click here"))]])
            XCTAssertEqual(block, .paragraph([.text("click here")]), "\(href) stayed a link")
        }
    }

    func test_safeLinkTargetsAreKeptUnchanged() throws {
        let hrefs = [
            "https://example.com/a?b=1#c", "http://example.com", "mailto:me@example.com",
            "MAILTO:me@example.com", "HTTPS://Example.com/Path"
        ]
        for href in hrefs {
            let block = try parsedBlock(["t": "p", "c": [seq("a", href, seq("click here"))]])
            XCTAssertEqual(block, .paragraph([.link(href: href, content: [.text("click here")])]), href)
        }
    }

    func test_aPaddedLinkTargetIsTrimmed() {
        XCTAssertEqual(ReaderExtraction.linkURL("  https://example.com/a \n"), "https://example.com/a")
    }

    func test_linkURL_directly() {
        XCTAssertNil(ReaderExtraction.linkURL("javascript:alert(1)"))
        XCTAssertNil(ReaderExtraction.linkURL("mailto:"))
        XCTAssertNil(ReaderExtraction.linkURL(""))
        XCTAssertEqual(ReaderExtraction.linkURL("mailto:a@b.co"), "mailto:a@b.co")
    }

    // MARK: - image validation

    func test_imageURL_acceptsWebAndDataImagesOnly() {
        XCTAssertEqual(ReaderExtraction.imageURL("https://cdn.example.com/a.jpg"), "https://cdn.example.com/a.jpg")
        XCTAssertEqual(ReaderExtraction.imageURL(" https://cdn.example.com/a.png "), "https://cdn.example.com/a.png")
        XCTAssertEqual(ReaderExtraction.imageURL("http://cdn.example.com/a.png"), "http://cdn.example.com/a.png")
        XCTAssertEqual(ReaderExtraction.imageURL("data:image/png;base64,AAAA"), "data:image/png;base64,AAAA")
        XCTAssertEqual(ReaderExtraction.imageURL("DATA:IMAGE/png;base64,AAAA"), "DATA:IMAGE/png;base64,AAAA")

        XCTAssertNil(ReaderExtraction.imageURL(nil))
        XCTAssertNil(ReaderExtraction.imageURL(""))
        XCTAssertNil(ReaderExtraction.imageURL("   "))
        XCTAssertNil(ReaderExtraction.imageURL("javascript:alert(1)"))
        XCTAssertNil(ReaderExtraction.imageURL("data:text/html;base64,AAAA"))
        XCTAssertNil(ReaderExtraction.imageURL("//cdn.example.com/a.jpg"))
        XCTAssertNil(ReaderExtraction.imageURL("file:///tmp/a.png"))
        XCTAssertNil(ReaderExtraction.imageURL("/img/a.png"))
    }

    func test_imageURL_capsADataImageAtFourHundredThousandCharacters() {
        let prefix = "data:image/png;base64,"
        let atLimit = prefix + String(repeating: "A", count: 400_000 - prefix.count)
        let overLimit = atLimit + "A"
        XCTAssertEqual(atLimit.count, 400_000)
        XCTAssertEqual(ReaderExtraction.imageURL(atLimit), atLimit)
        XCTAssertNil(ReaderExtraction.imageURL(overLimit))
    }

    // MARK: - block types

    func test_headingLevelIsClampedToOneThroughSix() throws {
        for (raw, expected) in [(0, 1), (1, 1), (2, 2), (3, 3), (6, 6), (7, 6), (99, 6), (-5, 1)] {
            let block = try parsedBlock(["t": "h", "l": raw, "c": ["Title"]])
            XCTAssertEqual(block, .heading(level: expected, content: [.text("Title")]), "level \(raw)")
        }
        XCTAssertEqual(
            try parsedBlock(["t": "h", "c": ["No level"]]),
            .heading(level: 2, content: [.text("No level")])
        )
    }

    func test_anEmptyHeadingIsDropped() throws {
        let document = try parse(payload(blocks: [["t": "h", "l": 2, "c": ["  "]], filler()]))
        XCTAssertEqual(document.blocks.count, 1)
    }

    func test_quotes() throws {
        XCTAssertEqual(try parsedBlock(["t": "q", "c": ["Said ", seq("i", seq("so"))]]), .quote([.text("Said "), .emphasis([.text("so")])]))
    }

    func test_listsKeepTheirOrderednessAndDropEmptyItems() throws {
        let items: [Any] = [seq("one"), seq("two ", seq("b", seq("bold"))), emptyList]
        XCTAssertEqual(
            try parsedBlock(["t": "ul", "i": items]),
            .list(ordered: false, items: [[.text("one")], [.text("two "), .strong([.text("bold")])]])
        )
        XCTAssertEqual(
            try parsedBlock(["t": "ol", "i": [seq("first"), seq("second")]]),
            .list(ordered: true, items: [[.text("first")], [.text("second")]])
        )
    }

    func test_aListWithOnlyEmptyItemsIsDropped() throws {
        let document = try parse(payload(blocks: [["t": "ul", "i": [emptyList, emptyList]], filler()]))
        XCTAssertEqual(document.blocks.count, 1)
    }

    func test_codeNormalisesLineEndingsAndTrimsBlankEdges() throws {
        XCTAssertEqual(
            try parsedBlock(["t": "code", "l": "Swift", "x": "\r\nlet a = 1\r\nprint(a)\n\n  "]),
            .code(language: "swift", text: "let a = 1\nprint(a)")
        )
    }

    func test_codeLanguageIsAcceptedOnlyWhenItLooksLikeOne() throws {
        let cases: [(Any?, String?)] = [
            ("C++", "c++"), ("c#", "c#"), ("objective-c", "objective-c"), ("bad lang!", nil),
            (String(repeating: "a", count: 31), nil), (String(repeating: "a", count: 30), String(repeating: "a", count: 30)),
            ("", nil), (nil, nil)
        ]
        for (raw, expected) in cases {
            var entry: [String: Any] = ["t": "code", "x": "x = 1"]
            entry["l"] = raw
            XCTAssertEqual(try parsedBlock(entry), .code(language: expected, text: "x = 1"), "\(String(describing: raw))")
        }
    }

    func test_emptyCodeIsDropped() throws {
        let document = try parse(payload(blocks: [["t": "code", "x": " \n "], filler()]))
        XCTAssertEqual(document.blocks.count, 1)
    }

    func test_imageBlockKeepsAltCaptionAndPositiveSizes() throws {
        let block = try parsedBlock(["t": "img", "s": "https://example.com/a.jpg", "a": "  A  cat ", "c": "Cap", "w": 640, "h": 0])
        XCTAssertEqual(block, .image(ReaderImage(
            source: "https://example.com/a.jpg", alt: "A cat", caption: "Cap", width: 640, height: nil, generatedDescription: nil
        )))
    }

    func test_imageWithoutAltHasNoAltAndNeedsADescription() throws {
        guard case .image(let image) = try parsedBlock(["t": "img", "s": "https://example.com/a.jpg"]) else {
            return XCTFail("not an image")
        }
        XCTAssertNil(image.alt)
        XCTAssertTrue(image.needsDescription)
    }

    func test_imageWithAnUnsafeSourceIsDropped() throws {
        let document = try parse(payload(blocks: [["t": "img", "s": "javascript:alert(1)", "a": "x"], filler()]))
        XCTAssertEqual(document.blocks.count, 1)
        guard case .paragraph = document.blocks[0] else { return XCTFail("the image survived") }
    }

    func test_tableKeepsHeaderCaptionAndNonEmptyRows() throws {
        let block = try parsedBlock([
            "t": "tbl", "cap": "Prices", "h": ["Item", "Cost"],
            "r": [["Tea", "2"], ["", ""], ["Coffee", "3"]]
        ])
        XCTAssertEqual(block, .table(ReaderTable(caption: "Prices", header: ["Item", "Cost"], rows: [["Tea", "2"], ["Coffee", "3"]])))
    }

    func test_aTableWithNoRowsIsDropped() throws {
        let document = try parse(payload(blocks: [["t": "tbl", "h": ["A"], "r": [["", ""]]], filler()]))
        XCTAssertEqual(document.blocks.count, 1)
    }

    func test_dividersLeadingTrailingAndRepeatedAreRemoved() throws {
        let document = try parse(payload(blocks: [
            ["t": "hr"], ["t": "p", "c": ["first"]], ["t": "hr"], ["t": "hr"], ["t": "p", "c": [ReaderFixtures.words(45)]], ["t": "hr"]
        ]))
        XCTAssertEqual(document.blocks.count, 3)
        XCTAssertEqual(document.blocks[0], .paragraph([.text("first")]))
        XCTAssertEqual(document.blocks[1], .divider)
        guard case .paragraph = document.blocks[2] else { return XCTFail("last block is not the paragraph") }
    }

    func test_unknownTagsAndNonObjectEntriesAreIgnored() throws {
        let object = payload(blocks: [["t": "marquee", "c": ["x"]], ["c": ["no tag"]], filler()])
        var withJunk = object
        withJunk["blocks"] = (object["blocks"] as? [Any] ?? []) + ["a string", 7, [1, 2]]
        let document = try parse(withJunk)
        XCTAssertEqual(document.blocks.count, 1)
    }

    // MARK: - document fields

    func test_titleFallsBackToTheFirstHeadingThenTheHost() throws {
        var withHeading = payload(blocks: [["t": "h", "l": 1, "c": ["  The   Heading "]], filler()])
        withHeading["title"] = "  "
        XCTAssertEqual(try parse(withHeading).title, "The Heading")

        var withNone = payload(blocks: [filler()])
        withNone["title"] = ""
        XCTAssertEqual(try parse(withNone).title, "example.com")

        var noHost = payload(blocks: [filler()])
        noHost["title"] = ""
        noHost["url"] = "not a url"
        XCTAssertEqual(try parse(noHost).title, "Untitled")
    }

    func test_bylineDropsALeadingBy() throws {
        XCTAssertEqual(try parse(payload(blocks: [filler()], extra: ["byline": "By Jane Doe"])).byline, "Jane Doe")
        XCTAssertEqual(try parse(payload(blocks: [filler()], extra: ["byline": "by  jane"])).byline, "jane")
        XCTAssertEqual(try parse(payload(blocks: [filler()], extra: ["byline": "Byron Smith"])).byline, "Byron Smith")
        XCTAssertNil(try parse(payload(blocks: [filler()], extra: ["byline": "   "])).byline)
    }

    func test_languageTagIsNormalisedAndValidated() throws {
        let table: [(String, String?)] = [
            ("en", "en"), ("en_US", "en-US"), ("fr-CA", "fr-CA"), ("zh-Hant-TW", "zh-Hant-TW"),
            ("english", nil), ("e", nil), ("<script>", nil), ("en--US", nil), ("", nil)
        ]
        for (raw, expected) in table {
            XCTAssertEqual(try parse(payload(blocks: [filler()], extra: ["lang": raw])).language, expected, raw)
        }
    }

    func test_directionFlag() throws {
        XCTAssertTrue(try parse(payload(blocks: [filler()], extra: ["rtl": true])).isRightToLeft)
        XCTAssertTrue(try parse(payload(blocks: [filler()], extra: ["rtl": 1])).isRightToLeft)
        XCTAssertFalse(try parse(payload(blocks: [filler()])).isRightToLeft)
        XCTAssertFalse(try parse(payload(blocks: [filler()], extra: ["rtl": "yes"])).isRightToLeft)
    }

    func test_leadImageNeedsASafeSource() throws {
        let good = try parse(payload(blocks: [filler()], extra: ["lead": ["s": "https://example.com/lead.jpg", "a": "Alt"]]))
        XCTAssertEqual(good.leadImage?.source, "https://example.com/lead.jpg")
        XCTAssertEqual(good.leadImage?.alt, "Alt")
        let bad = try parse(payload(blocks: [filler()], extra: ["lead": ["s": "javascript:alert(1)"]]))
        XCTAssertNil(bad.leadImage)
    }

    func test_siteExcerptAndPublishedAreKept() throws {
        let document = try parse(payload(blocks: [filler()], extra: [
            "site": " Daily  Ledger ", "excerpt": "A summary.", "pub": "2026-03-14T09:30:00Z"
        ]))
        XCTAssertEqual(document.siteName, "Daily Ledger")
        XCTAssertEqual(document.excerpt, "A summary.")
        XCTAssertEqual(document.published, "2026-03-14T09:30:00Z")
    }

    func test_removedNoiseCountIsNeverNegativeAndIgnoresNonNumbers() throws {
        XCTAssertEqual(try parse(payload(blocks: [filler()], extra: ["removed": 7])).removedNoiseCount, 7)
        XCTAssertEqual(try parse(payload(blocks: [filler()], extra: ["removed": -4])).removedNoiseCount, 0)
        XCTAssertEqual(try parse(payload(blocks: [filler()], extra: ["removed": "3"])).removedNoiseCount, 0)
        XCTAssertEqual(try parse(payload(blocks: [filler()])).removedNoiseCount, 0)
    }

    // MARK: - structured data

    func test_structuredTypesAreLowercasedTrimmedAndDeduplicated() throws {
        let types: [Any] = ["Recipe", " recipe ", "Product", String(repeating: "x", count: 81), "", 5]
        let document = try parse(payload(blocks: [filler()], extra: ["sd": ["types": types, "items": emptyList]]))
        XCTAssertEqual(document.structuredData.types, ["recipe", "product"])
    }

    func test_structuredItemsKeepStringsAndStayUnderTheByteBudget() throws {
        let small = #"{"@type":"Recipe"}"#
        let big = "{\"x\":\"" + String(repeating: "a", count: 150_000) + "\"}"
        let items: [Any] = [small, big, big, "", 7, #"{"@type":"Product"}"#]
        let document = try parse(payload(blocks: [filler()], extra: ["sd": ["types": emptyList, "items": items]]))
        XCTAssertEqual(document.structuredData.items, [small, big, #"{"@type":"Product"}"#])
    }

    func test_missingStructuredDataIsEmpty() throws {
        XCTAssertEqual(try parse(payload(blocks: [filler()])).structuredData, .empty)
        XCTAssertEqual(try parse(payload(blocks: [filler()], extra: ["sd": "nope"])).structuredData, .empty)
    }
}
