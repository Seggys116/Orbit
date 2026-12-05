import Foundation
import XCTest

final class ReaderNoiseFilterCleanTests: XCTestCase {

    private func prose(_ words: Int, offset: Int = 0) -> ReaderBlock {
        ReaderFixtures.paragraph(ReaderFixtures.words(words, offset: offset))
    }

    private func page(_ blocks: [ReaderBlock], removed: Int = 0) -> ReaderDocument {
        ReaderFixtures.document(blocks: blocks, removed: removed)
    }

    private func linkList(_ titles: String...) -> ReaderBlock {
        .list(ordered: false, items: titles.map { [ReaderFixtures.link("https://example.com/\($0.count)", $0)] })
    }

    func test_newsletterAffiliateAndShareNoiseIsRemovedAndCounted() {
        let kept1 = prose(60)
        let kept2 = prose(60, offset: 3)
        let document = page([
            ReaderFixtures.heading(2, "Why sourdough works"),
            kept1,
            ReaderFixtures.paragraph("Subscribe to our newsletter for weekly recipes"),
            ReaderFixtures.paragraph("Share this post"),
            ReaderFixtures.paragraph("This post contains affiliate links. As an Amazon Associate I earn from qualifying purchases."),
            ReaderFixtures.heading(2, "Related posts"),
            linkList("Ten starter mistakes", "Rye for beginners"),
            ReaderFixtures.heading(2, "Final thoughts"),
            kept2
        ])
        let cleaned = ReaderNoiseFilter.clean(document)
        XCTAssertEqual(cleaned.blocks, [
            ReaderFixtures.heading(2, "Why sourdough works"),
            kept1,
            ReaderFixtures.heading(2, "Final thoughts"),
            kept2
        ])
        XCTAssertEqual(cleaned.removedNoiseCount, 5)
    }

    func test_removalsAddToTheCountTheExtractorAlreadyReported() {
        let document = page([prose(60), ReaderFixtures.paragraph("Share this post")], removed: 4)
        XCTAssertEqual(ReaderNoiseFilter.clean(document).removedNoiseCount, 5)
    }

    func test_aCleanPageComesBackUnchanged() {
        let document = page([ReaderFixtures.heading(2, "Method"), prose(50), prose(50, offset: 5)], removed: 2)
        XCTAssertEqual(ReaderNoiseFilter.clean(document), document)
    }

    func test_anEmptyDocumentComesBackUnchanged() {
        let document = page([])
        XCTAssertEqual(ReaderNoiseFilter.clean(document), document)
    }

    func test_aHeadingThatStillIntroducesKeptContentIsKept() {
        let body = prose(60)
        let cleaned = ReaderNoiseFilter.clean(page([
            ReaderFixtures.heading(2, "Method"),
            body,
            ReaderFixtures.paragraph("Share this recipe")
        ]))
        XCTAssertEqual(cleaned.blocks, [ReaderFixtures.heading(2, "Method"), body])
    }

    func test_aHeadingWhoseContentWasAllRemovedGoesWithIt() {
        let body = prose(60)
        let cleaned = ReaderNoiseFilter.clean(page([
            ReaderFixtures.heading(2, "Ingredients"),
            body,
            ReaderFixtures.heading(2, "Stay in touch"),
            ReaderFixtures.paragraph("Sign up for our newsletter to get updates")
        ]))
        XCTAssertEqual(cleaned.blocks, [ReaderFixtures.heading(2, "Ingredients"), body])
        XCTAssertEqual(cleaned.removedNoiseCount, 2)
    }

    func test_aHeadingThatNeverHadContentStays() {
        let document = page([ReaderFixtures.heading(2, "Part one"), ReaderFixtures.heading(2, "Part two"), prose(60)])
        XCTAssertEqual(ReaderNoiseFilter.clean(document), document)
    }

    func test_neverRemovesMoreThanFortyPercentOfTheWords() {
        XCTAssertEqual(ReaderNoiseFilter.maximumRemovedShare, 0.4)
        let noise = "Subscribe to our newsletter " + Array(repeating: "tip", count: 36).joined(separator: " ")
        XCTAssertEqual(noise.split(separator: " ").count, 40)
        XCTAssertLessThan(noise.count, 280)
        let document = page([prose(30), ReaderFixtures.paragraph(noise)])
        let cleaned = ReaderNoiseFilter.clean(document)
        XCTAssertEqual(cleaned, document, "40 of 70 words is 57%, so the whole pass must be skipped")
        XCTAssertEqual(cleaned.removedNoiseCount, 0)
    }

    func test_theSameNoiseIsRemovedWhenItIsASmallShare() {
        let noise = "Subscribe to our newsletter " + Array(repeating: "tip", count: 36).joined(separator: " ")
        let cleaned = ReaderNoiseFilter.clean(page([prose(200), ReaderFixtures.paragraph(noise)]))
        XCTAssertEqual(cleaned.blocks.count, 1)
        XCTAssertEqual(cleaned.removedNoiseCount, 1)
    }

    func test_aDividerLeftDanglingByTheRemovalIsDropped() {
        let body = prose(60)
        let cleaned = ReaderNoiseFilter.clean(page([body, .divider, ReaderFixtures.paragraph("Share this post")]))
        XCTAssertEqual(cleaned.blocks, [body])
        XCTAssertEqual(cleaned.removedNoiseCount, 1, "a divider is not counted as removed content")
    }

    func test_aParagraphThatIsOnlyALinkIsNavigationNotContent() {
        let body = prose(60)
        let onlyLink = ReaderBlock.paragraph([ReaderFixtures.link("https://example.com/story", "Read our other story about bread")])
        XCTAssertEqual(ReaderNoiseFilter.clean(page([body, onlyLink])).blocks, [body])
    }

    func test_aParagraphWithOneLinkInsideProseStays() {
        let mixed = ReaderBlock.paragraph([
            .text(ReaderFixtures.words(40) + " and see "),
            ReaderFixtures.link("https://example.com/more", "the longer guide"),
            .text(" for detail.")
        ])
        let document = page([prose(60), mixed])
        XCTAssertEqual(ReaderNoiseFilter.clean(document), document)
    }

    func test_cookieNoticesAreRemoved() {
        let body = prose(80)
        let cleaned = ReaderNoiseFilter.clean(page([body, ReaderFixtures.paragraph("We use cookies to improve your experience on this site.")]))
        XCTAssertEqual(cleaned.blocks, [body])
    }

    func test_aRelatedLeadTakesTheLinkListAfterItWithIt() {
        let first = prose(60)
        let last = prose(60, offset: 4)
        let list = linkList("Ten sourdough mistakes to avoid")
        let cleaned = ReaderNoiseFilter.clean(page([first, ReaderFixtures.paragraph("Related:"), list, last]))
        XCTAssertEqual(cleaned.blocks, [first, last])
    }

    func test_theSameLinkListWithoutARelatedLeadStays() {
        let list = linkList("Ten sourdough mistakes to avoid")
        let document = page([prose(60), list, prose(60, offset: 4)])
        XCTAssertEqual(ReaderNoiseFilter.clean(document), document)
    }

    func test_aTrailingAuthorBioSectionIsRemoved() {
        let blocks: [ReaderBlock] = [
            ReaderFixtures.heading(2, "Intro"),
            prose(60), prose(60, offset: 2), prose(60, offset: 4),
            ReaderFixtures.heading(2, "About the author"),
            ReaderFixtures.paragraph("Jane writes about bread.")
        ]
        let cleaned = ReaderNoiseFilter.clean(page(blocks))
        XCTAssertEqual(cleaned.blocks, Array(blocks.prefix(4)))
        XCTAssertEqual(cleaned.removedNoiseCount, 2)
    }

    func test_anAuthorBioHeadingEarlyInThePageIsNotTreatedAsABio() {
        let blocks: [ReaderBlock] = [
            ReaderFixtures.heading(2, "About the author"),
            ReaderFixtures.paragraph("Jane writes about bread."),
            prose(60), prose(60, offset: 2), prose(60, offset: 4), prose(60, offset: 6), prose(60, offset: 8), prose(60, offset: 10)
        ]
        let document = page(blocks)
        XCTAssertEqual(ReaderNoiseFilter.clean(document), document)
    }

    func test_aCallToActionRepeatedOnThePageIsRemovedEveryTime() {
        let one = prose(60)
        let two = prose(60, offset: 5)
        let cleaned = ReaderNoiseFilter.clean(page([
            one,
            ReaderFixtures.paragraph("Download our free guide today"),
            two,
            ReaderFixtures.paragraph("Download our free guide today!")
        ]))
        XCTAssertEqual(cleaned.blocks, [one, two])
    }

    func test_aCallToActionThatAppearsOnceStays() {
        let document = page([prose(60), ReaderFixtures.paragraph("Download our free guide today"), prose(60, offset: 5)])
        XCTAssertEqual(ReaderNoiseFilter.clean(document), document)
    }
}

final class ReaderNoiseFilterVerdictTests: XCTestCase {

    private func prose(_ words: Int, offset: Int = 0) -> ReaderBlock {
        ReaderFixtures.paragraph(ReaderFixtures.words(words, offset: offset))
    }

    private func image(caption: String?) -> ReaderBlock {
        .image(ReaderImage(source: "https://example.com/a.jpg", alt: nil, caption: caption, width: nil, height: nil, generatedDescription: nil))
    }

    func test_indicesOutsideTheDocumentAreIgnored() {
        let blocks: [ReaderBlock] = [prose(80), prose(10, offset: 3), prose(80, offset: 6)]
        let document = ReaderFixtures.document(blocks: blocks)
        let cleaned = ReaderNoiseFilter.applyModelVerdict(document, dropping: [1, 99, -1, 3])
        XCTAssertEqual(cleaned.blocks, [blocks[0], blocks[2]])
        XCTAssertEqual(cleaned.removedNoiseCount, 1)
    }

    func test_anEmptyVerdictChangesNothing() {
        let document = ReaderFixtures.document(blocks: [prose(80), prose(80, offset: 2)], removed: 3)
        XCTAssertEqual(ReaderNoiseFilter.applyModelVerdict(document, dropping: []), document)
    }

    func test_aCaptionedImageIsProtectedButAnUncaptionedOneIsNot() {
        let captioned = image(caption: "A loaf cooling on a rack")
        let bare = image(caption: nil)
        let blank = image(caption: "   ")
        let blocks: [ReaderBlock] = [prose(100), captioned, bare, blank, prose(100, offset: 4)]
        let cleaned = ReaderNoiseFilter.applyModelVerdict(ReaderFixtures.document(blocks: blocks), dropping: [1, 2, 3])
        XCTAssertEqual(cleaned.blocks, [blocks[0], captioned, blocks[4]])
        XCTAssertEqual(cleaned.removedNoiseCount, 2)
    }

    func test_aHeadingIsKeptWhileAnyOfItsSectionSurvives() {
        let blocks: [ReaderBlock] = [
            prose(100),
            ReaderFixtures.heading(2, "Recipe"),
            prose(10, offset: 2),
            prose(100, offset: 4)
        ]
        let cleaned = ReaderNoiseFilter.applyModelVerdict(ReaderFixtures.document(blocks: blocks), dropping: [1, 2])
        XCTAssertEqual(cleaned.blocks, [blocks[0], blocks[1], blocks[3]])
        XCTAssertEqual(cleaned.removedNoiseCount, 1)
    }

    func test_aHeadingGoesWhenItsWholeSectionIsDropped() {
        let blocks: [ReaderBlock] = [
            prose(100), prose(100, offset: 2), prose(100, offset: 4),
            ReaderFixtures.heading(2, "Rant"),
            prose(10, offset: 6)
        ]
        let cleaned = ReaderNoiseFilter.applyModelVerdict(ReaderFixtures.document(blocks: blocks), dropping: [3, 4])
        XCTAssertEqual(cleaned.blocks, Array(blocks.prefix(3)))
        XCTAssertEqual(cleaned.removedNoiseCount, 2)
    }

    func test_aKeptSubheadingProtectsTheHeadingAboveIt() {
        let blocks: [ReaderBlock] = [
            prose(100),
            ReaderFixtures.heading(2, "Part"),
            ReaderFixtures.heading(3, "Detail"),
            prose(100, offset: 3)
        ]
        let cleaned = ReaderNoiseFilter.applyModelVerdict(ReaderFixtures.document(blocks: blocks), dropping: [1])
        XCTAssertEqual(cleaned.blocks, blocks)
        XCTAssertEqual(cleaned.removedNoiseCount, 0)
    }

    func test_aVerdictThatWouldRemoveMostOfThePageIsDiscarded() {
        let document = ReaderFixtures.document(blocks: [prose(30), prose(60, offset: 3)])
        XCTAssertEqual(ReaderNoiseFilter.applyModelVerdict(document, dropping: [1]), document)
    }
}
