// unit tests for the layout category and the copy for ai prompts, compiled directly with their sources.

import XCTest

final class OrbitInspectLighthouseLayoutTests: XCTestCase {
    private let card = LHLayoutNode(selector: ".card", nodeID: 7, snippet: "<div class=\"card\">")
    private let other = LHLayoutNode(selector: ".other", nodeID: 9, snippet: "<p class=\"other\">")

    private func result(_ id: String, _ m: LHLayoutMeasurements) throws -> LHAuditResult {
        var bundle = LHBundle()
        bundle.layout = m
        return try XCTUnwrap(OrbitLighthouseLogic.layoutAudits(bundle: bundle).first { $0.id == id }, id)
    }

    func testLayoutScore_isOneWithoutOffendersOrCandidates() {
        XCTAssertEqual(OrbitLighthouseLogic.layoutScore(offenders: 0, candidates: 10), 1)
        XCTAssertEqual(OrbitLighthouseLogic.layoutScore(offenders: 3, candidates: 0), 1)
    }

    func testLayoutScore_fallsWithTheShareOfOffenders() {
        XCTAssertEqual(OrbitLighthouseLogic.layoutScore(offenders: 1, candidates: 100), 0.985, accuracy: 0.0001)
        XCTAssertEqual(OrbitLighthouseLogic.layoutScore(offenders: 1, candidates: 4), 0.625, accuracy: 0.0001)
        XCTAssertEqual(OrbitLighthouseLogic.layoutScore(offenders: 1, candidates: 2), 0.25, accuracy: 0.0001)
        XCTAssertEqual(OrbitLighthouseLogic.layoutScore(offenders: 5, candidates: 5), 0)
        XCTAssertEqual(OrbitLighthouseLogic.layoutScore(offenders: 9, candidates: 5), 0, "never below zero")
    }

    func testEmptyMeasurements_makeEveryAuditNotApplicableAndLeaveNoScore() {
        var bundle = LHBundle()
        bundle.mode = .snapshot
        bundle.layout = LHLayoutMeasurements()
        let report = OrbitLighthouseLogic.score(bundle: bundle)
        let layout = report.audits.filter { $0.category == .layout }
        XCTAssertEqual(layout.count, 14)
        XCTAssertTrue(layout.allSatisfy { $0.status == .notApplicable && $0.score == nil }, "\(layout.map { "\($0.id) \($0.status)" })")
        XCTAssertNil(report.scores.layout)
    }

    func testNoMeasurements_leaveTheCategoryOut() {
        var bundle = LHBundle()
        bundle.mode = .snapshot
        let report = OrbitLighthouseLogic.score(bundle: bundle)
        XCTAssertTrue(report.audits.filter { $0.category == .layout }.isEmpty)
        XCTAssertNil(report.scores.layout)
    }

    func testLayoutCategory_canBeDisabled() {
        var bundle = LHBundle()
        bundle.mode = .snapshot
        bundle.layout = cleanMeasurements()
        bundle.enabledCategories = [.performance, .seo]
        let report = OrbitLighthouseLogic.score(bundle: bundle)
        XCTAssertNil(report.scores.layout)
        XCTAssertTrue(report.audits.filter { $0.category == .layout }.isEmpty)
    }

    private func cleanMeasurements() -> LHLayoutMeasurements {
        var m = LHLayoutMeasurements()
        m.viewportWidth = 1350
        m.viewportHeight = 940
        m.padding = LHLayoutProbe(candidates: 5, records: [])
        m.edges = LHLayoutProbe(candidates: 12, records: [])
        m.spacing = LHLayoutProbe(candidates: 30, records: [
            LHLayoutSpacingFixture.usage("padding", 16, 20), LHLayoutSpacingFixture.usage("margin", 24, 10),
        ])
        m.rhythm = LHLayoutProbe(candidates: 3, records: [])
        m.alignment = LHLayoutProbe(candidates: 8, records: [])
        m.clipping = LHLayoutProbe(candidates: 2, records: [])
        m.overlaps = LHLayoutProbe(candidates: 20, records: [])
        m.textBlocksTwoLines = 4
        m.textBlocksThreeLines = 3
        m.typeCharacters = 600
        m.fontSizes = [LHTypeUsage(node: card, size: 16, characters: 400), LHTypeUsage(node: card, size: 28, characters: 200)]
        m.fontFamilies = [LHTypeUsage(node: card, family: "Inter", characters: 600)]
        m.targets = LHLayoutProbe(candidates: 2, records: [])
        m.images = LHLayoutProbe(candidates: 1, records: [])
        m.fixedBars = [LHFixedBar(node: card, top: 0, bottom: 64, width: 1350, anchor: "top")]
        m.headings = LHLayoutProbe(candidates: 3, records: [])
        return m
    }

    func testCleanPage_passesEveryLayoutAuditAndScoresOneHundred() {
        var bundle = LHBundle()
        bundle.mode = .snapshot
        bundle.layout = cleanMeasurements()
        let report = OrbitLighthouseLogic.score(bundle: bundle)
        let layout = report.audits.filter { $0.category == .layout }
        XCTAssertEqual(layout.count, 14)
        XCTAssertTrue(layout.allSatisfy { $0.status == .pass && $0.score == 1 }, "\(layout.filter { $0.status != .pass }.map(\.id))")
        XCTAssertEqual(report.scores.layout, 100)
        XCTAssertTrue(layout.allSatisfy { $0.items.isEmpty })
    }

    func testFlawedPage_lowersTheScoreAndExplainsEachFailure() throws {
        var m = cleanMeasurements()
        m.padding = LHLayoutProbe(candidates: 2, records: [
            LHPaddingRecord(node: card, fontSize: 16, left: 2, right: 8, top: 6, bottom: 6, width: 120, height: 40),
        ])
        var bundle = LHBundle()
        bundle.mode = .snapshot
        bundle.layout = m
        let report = OrbitLighthouseLogic.score(bundle: bundle)
        let audit = try XCTUnwrap(report.audits.first { $0.id == "layout-text-padding" })
        XCTAssertEqual(audit.status, .warning)
        XCTAssertNotNil(audit.howToFix, "a warning explains how to fix it")
        let score = try XCTUnwrap(report.scores.layout)
        XCTAssertLessThan(score, 100)
        XCTAssertEqual(score, OrbitLighthouseLogic.categoryScore(report.audits, category: .layout))
    }

    func testEveryLayoutAuditHasGuidanceWhenFlagged() {
        let ids = ["layout-text-padding", "layout-edge-gutters", "layout-spacing-scale", "layout-sibling-rhythm", "layout-alignment",
                   "layout-clipped-text", "layout-overlap", "layout-line-length", "layout-line-height", "layout-type-scale",
                   "layout-target-spacing", "layout-image-distortion", "layout-fixed-coverage", "layout-heading-proximity"]
        for id in ids {
            let audit = LHAuditResult(id: id, category: .layout, title: id, description: "", status: .warning, score: 0.5, weight: 1,
                                      displayValue: "", items: [])
            XCTAssertNotNil(OrbitLighthouseLogic.withGuidance(audit).howToFix, id)
        }
    }

    private func padding(font: Double = 16, left: Double = 12, right: Double = 12, top: Double = 8, bottom: Double = 8) -> LHPaddingRecord {
        LHPaddingRecord(node: card, fontSize: font, left: left, right: right, top: top, bottom: bottom, width: 120, height: 40)
    }

    private func paddingAudit(_ records: [LHPaddingRecord], candidates: Int = 4) throws -> LHAuditResult {
        var m = LHLayoutMeasurements()
        m.padding = LHLayoutProbe(candidates: candidates, records: records)
        return try result("layout-text-padding", m)
    }

    func testPadding_flagsTextCloserThanAThirdOfAnEmHorizontally() throws {
        let audit = try paddingAudit([padding(left: 2)])
        XCTAssertEqual(audit.status, .warning)
        XCTAssertEqual(audit.category, .layout)
        let item = try XCTUnwrap(audit.items.first)
        XCTAssertEqual(item.nodeID, 7)
        XCTAssertEqual(item.selector, ".card")
        XCTAssertEqual(item.snippet, "<div class=\"card\">")
        XCTAssertTrue(item.label?.contains("2 px from the left edge") == true, item.label ?? "")
    }

    func testPadding_passesWhenThereIsRoom() throws {
        XCTAssertEqual(try paddingAudit([]).status, .pass)
        XCTAssertEqual(try paddingAudit([padding()]).status, .pass, "12 px sides and 8 px top and bottom around 16 px text")
    }

    func testPadding_thresholdScalesWithTheFontSize() throws {
        // 16 px text needs 5.6 px at the sides; 5 px is short of it by more than rounding, 5.5 is not.
        XCTAssertEqual(try paddingAudit([padding(font: 16, left: 5)]).status, .warning)
        XCTAssertEqual(try paddingAudit([padding(font: 16, left: 5.5)]).status, .pass)
        // 10 px text needs only the 4 px floor.
        XCTAssertEqual(try paddingAudit([padding(font: 10, left: 4.5, right: 4.5)]).status, .pass)
        XCTAssertEqual(try paddingAudit([padding(font: 10, left: 2, right: 4.5)]).status, .warning)
    }

    func testPadding_flagsTightTopAndBottom() throws {
        let audit = try paddingAudit([padding(font: 10, top: 0, bottom: 6)])
        XCTAssertEqual(audit.status, .warning)
        XCTAssertTrue(audit.items.first?.label?.contains("top edge") == true)
        XCTAssertEqual(try paddingAudit([padding(font: 10, top: 1, bottom: 1)]).status, .pass, "1 px is the floor for small text; line height supplies the rest")
    }

    func testPadding_textRunningPastItsBoxIsDescribedAsOverflow() throws {
        let audit = try paddingAudit([padding(right: -3)])
        XCTAssertTrue(audit.items.first?.label?.contains("runs 3 px past the right edge") == true, audit.items.first?.label ?? "")
    }

    func testPadding_scoreIsTheShareOfCrampedBoxes() throws {
        let audit = try paddingAudit([padding(left: 1)], candidates: 4)
        XCTAssertEqual(try XCTUnwrap(audit.score), 0.625, accuracy: 0.0001)
        XCTAssertEqual(audit.numericValue, 1)
    }

    func testPadding_noCandidatesIsNotApplicable() throws {
        let audit = try paddingAudit([], candidates: 0)
        XCTAssertEqual(audit.status, .notApplicable)
        XCTAssertNil(audit.score)
    }

    func testItems_areCappedAtFifteen() throws {
        let records = (0 ..< 40).map { index in
            LHPaddingRecord(node: LHLayoutNode(selector: ".b\(index)", nodeID: index + 1), fontSize: 16, left: 1, right: 12, top: 8,
                            bottom: 8, width: 100, height: 30)
        }
        let audit = try paddingAudit(records, candidates: 50)
        XCTAssertEqual(audit.items.count, 15)
        XCTAssertEqual(audit.numericValue, 40, "the count of offenders is not capped, only the list")
    }

    func testScaledOffenders_growsTheKeptCountToWhatThePageMatched() {
        XCTAssertEqual(OrbitLighthouseLogic.scaledOffenders(kept: 40, records: 40, matched: 300, candidates: 400), 300)
        XCTAssertEqual(OrbitLighthouseLogic.scaledOffenders(kept: 20, records: 40, matched: 300, candidates: 400), 150, "half the kept records passed the checks")
        XCTAssertEqual(OrbitLighthouseLogic.scaledOffenders(kept: 3, records: 40, matched: 100, candidates: 400), 8, "7.5 rounds up")
    }

    func testScaledOffenders_neverFallsBelowTheKeptCountOrPassesTheCandidates() {
        XCTAssertEqual(OrbitLighthouseLogic.scaledOffenders(kept: 40, records: 40, matched: 300, candidates: 120), 120)
        XCTAssertEqual(OrbitLighthouseLogic.scaledOffenders(kept: 40, records: 40, matched: 300, candidates: 10), 40, "the kept records are real offenders")
    }

    func testScaledOffenders_isTheKeptCountWhenNothingWasTrimmedOrTheCountIsMissing() {
        XCTAssertEqual(OrbitLighthouseLogic.scaledOffenders(kept: 5, records: 5, matched: 5, candidates: 50), 5)
        XCTAssertEqual(OrbitLighthouseLogic.scaledOffenders(kept: 5, records: 5, matched: 0, candidates: 50), 5, "a page that did not send the count")
        XCTAssertEqual(OrbitLighthouseLogic.scaledOffenders(kept: 0, records: 40, matched: 300, candidates: 400), 0)
        XCTAssertEqual(OrbitLighthouseLogic.scaledOffenders(kept: 0, records: 0, matched: 300, candidates: 400), 0)
    }

    func testPadding_aTrimmedListStillCountsEveryCrampedBox() throws {
        let records = (0 ..< 40).map { index in
            LHPaddingRecord(node: LHLayoutNode(selector: ".b\(index)", nodeID: index + 1), fontSize: 16, left: 1, right: 12, top: 8,
                            bottom: 8, width: 100, height: 30)
        }
        var m = LHLayoutMeasurements()
        m.padding = LHLayoutProbe(candidates: 300, records: records, matched: 300)
        let audit = try result("layout-text-padding", m)
        XCTAssertEqual(audit.displayValue, "300 cramped")
        XCTAssertEqual(audit.numericValue, 300)
        XCTAssertEqual(try XCTUnwrap(audit.score), 0, "every box is cramped, so the audit cannot score 0.8")
        XCTAssertEqual(audit.items.count, 15, "the list stays capped")
    }

    func testScaling_appliesToEveryAuditThatCountsKeptRecords() throws {
        let nodes = (0 ..< 40).map { LHLayoutNode(selector: ".n\($0)", nodeID: $0 + 1) }
        var m = LHLayoutMeasurements()
        m.edges = LHLayoutProbe(candidates: 500, records: nodes.map { LHEdgeRecord(node: $0, side: "left", gap: 3) }, matched: 200)
        m.alignment = LHLayoutProbe(candidates: 500, records: nodes.map {
            LHAlignmentRecord(node: $0, axis: "x", delta: -2, shared: 5, minority: 1, centered: false)
        }, matched: 200)
        m.clipping = LHLayoutProbe(candidates: 500, records: nodes.map { LHClipRecord(node: $0, edge: "right", cut: 20, content: 150, box: 100) }, matched: 200)
        m.overlaps = LHLayoutProbe(candidates: 500, records: nodes.map { LHOverlapRecord(node: $0, other: other, fraction: 0.5, width: 30, height: 10) }, matched: 200)
        m.images = LHLayoutProbe(candidates: 500, records: nodes.map {
            LHImageRecord(node: $0, naturalWidth: 400, naturalHeight: 300, width: 300, height: 120)
        }, matched: 200)
        m.headings = LHLayoutProbe(candidates: 500, records: nodes.map { LHHeadingGapRecord(node: $0, level: 2, above: 4, below: 20) }, matched: 200)
        m.rhythm = LHLayoutProbe(candidates: 500, records: nodes.map {
            LHRhythmRecord(node: $0, axis: "v", signature: "li.item", gaps: [16, 16, 40])
        }, matched: 200)
        m.targets = LHLayoutProbe(candidates: 500, records: nodes.map {
            LHTargetRecord(node: $0, width: 20, height: 20, other: other, otherWidth: 20, otherHeight: 20, gap: 2)
        }, matched: 200)
        for (id, shown) in [("layout-edge-gutters", "200 too close"), ("layout-alignment", "200 off by a few px"),
                            ("layout-clipped-text", "200 cut off"), ("layout-overlap", "200 overlapping"),
                            ("layout-image-distortion", "200 stretched"), ("layout-heading-proximity", "200 to review"),
                            ("layout-sibling-rhythm", "200 uneven"), ("layout-target-spacing", "200 crowded")] {
            let audit = try result(id, m)
            XCTAssertEqual(audit.displayValue, shown, id)
            XCTAssertEqual(audit.numericValue, 200, id)
        }
    }

    func testScaling_usesTheShareOfKeptRecordsTheChecksAccept() throws {
        let kept = (0 ..< 40).map { index in
            LHPaddingRecord(node: LHLayoutNode(selector: ".b\(index)", nodeID: index + 1), fontSize: 16, left: index < 20 ? 1 : 12,
                            right: 12, top: 8, bottom: 8, width: 100, height: 30)
        }
        var m = LHLayoutMeasurements()
        m.padding = LHLayoutProbe(candidates: 500, records: kept, matched: 200)
        XCTAssertEqual(try result("layout-text-padding", m).displayValue, "100 cramped")
    }

    func testScaling_lineLengthAndLineHeightScaleTheTextBlocks() throws {
        let blocks = (0 ..< 40).map { index in
            LHTextBlockRecord(node: LHLayoutNode(selector: ".t\(index)", nodeID: index + 1), lines: 5, characters: 650, width: 600,
                              fontSize: 16, lineHeightRatio: 1.5, isHeading: false)
        }
        var m = LHLayoutMeasurements()
        m.textBlocksTwoLines = 400
        m.textBlocksThreeLines = 300
        m.textBlocksMatched = 150
        m.textBlocks = blocks
        XCTAssertEqual(try result("layout-line-length", m).displayValue, "150 to review")
        XCTAssertEqual(try result("layout-line-height", m).status, .pass, "none of the kept blocks has a bad line height")
    }

    func testScaling_aSmallPageIsNotInflated() throws {
        var m = LHLayoutMeasurements()
        m.padding = LHLayoutProbe(candidates: 4, records: [padding(left: 1)], matched: 1)
        XCTAssertEqual(try result("layout-text-padding", m).displayValue, "1 cramped")
    }

    private func edgeAudit(_ records: [LHEdgeRecord], candidates: Int = 10) throws -> LHAuditResult {
        var m = LHLayoutMeasurements()
        m.edges = LHLayoutProbe(candidates: candidates, records: records)
        return try result("layout-edge-gutters", m)
    }

    func testEdges_flagTextCloserThanTwelvePixels() throws {
        XCTAssertEqual(try edgeAudit([LHEdgeRecord(node: card, side: "left", gap: 6)]).status, .warning)
        XCTAssertEqual(try edgeAudit([LHEdgeRecord(node: card, side: "right", gap: 11.9)]).status, .warning)
        XCTAssertEqual(try edgeAudit([LHEdgeRecord(node: card, side: "left", gap: 12)]).status, .pass)
        XCTAssertEqual(try edgeAudit([LHEdgeRecord(node: card, side: "left", gap: 16)]).status, .pass)
    }

    func testEdges_oneElementTouchingBothSidesIsOneOffenderWithItsWorstGap() throws {
        let audit = try edgeAudit([LHEdgeRecord(node: card, side: "left", gap: 6), LHEdgeRecord(node: card, side: "right", gap: 3)])
        XCTAssertEqual(audit.numericValue, 1)
        XCTAssertEqual(audit.items.count, 1)
        XCTAssertTrue(audit.items.first?.label?.contains("3 px from the right edge") == true, audit.items.first?.label ?? "")
    }

    func testSpacingScale_membership() {
        for value in [0.0, 0.3, 1, 1.4, 2, 4, 6, 8, 10, 11.8, 12, 16, 20, 24, 4.3, 31.8] {
            XCTAssertTrue(OrbitLighthouseLogic.isOnSpacingScale(value), "\(value)")
        }
        for value in [3.0, 5, 7, 9, 11, 13, 14, 15, 18, 22, 17.6, 25] {
            XCTAssertFalse(OrbitLighthouseLogic.isOnSpacingScale(value), "\(value)")
        }
    }

    private func spacingAudit(_ records: [LHSpacingUsage]) throws -> LHAuditResult {
        var m = LHLayoutMeasurements()
        m.spacing = LHLayoutProbe(candidates: records.reduce(0) { $0 + $1.count }, records: records)
        return try result("layout-spacing-scale", m)
    }

    func testSpacingScale_warnsWhenManyDistinctValuesAreMostlyOffScale() throws {
        let on = [2.0, 4, 8, 12, 16, 24].map { LHLayoutSpacingFixture.usage("padding", $0, 10) }
        let off = [3.0, 5, 7, 9, 11, 13, 15, 17, 19].map { LHLayoutSpacingFixture.usage("margin", $0, 10) }
        let audit = try spacingAudit(on + off)
        XCTAssertEqual(audit.status, .warning)
        XCTAssertEqual(audit.items.count, 9)
        XCTAssertTrue(audit.items.first?.label?.contains("used 10 times") == true)
        XCTAssertEqual(audit.displayValue, "60% off the scale")
    }

    func testSpacingScale_aFewDistinctValuesNeverWarn() throws {
        let records = [2.0, 3, 5, 7, 9, 11, 13, 15, 17, 19, 21, 22, 23, 25].map { LHLayoutSpacingFixture.usage("padding", $0, 10) }
        XCTAssertEqual(records.count, 14)
        XCTAssertEqual(try spacingAudit(records).status, .pass, "14 distinct values is not above the limit")
    }

    func testSpacingScale_aSmallOffScaleShareNeverWarns() throws {
        let on = (1 ... 12).map { LHLayoutSpacingFixture.usage("padding", Double($0) * 4, 20) }
        let audit = try spacingAudit(on + [LHLayoutSpacingFixture.usage("margin", 3, 1)])
        XCTAssertEqual(audit.status, .pass)
    }

    func testSpacingScale_noUsageIsNotApplicable() throws {
        XCTAssertEqual(try spacingAudit([]).status, .notApplicable)
    }

    func testRhythm_unevenGaps() {
        XCTAssertTrue(OrbitLighthouseLogic.isUnevenRhythm([16, 16, 16, 40]))
        XCTAssertTrue(OrbitLighthouseLogic.isUnevenRhythm([16, 16, 16, 21]))
        XCTAssertTrue(OrbitLighthouseLogic.isUnevenRhythm([8, 8, 8, 14]))
    }

    func testRhythm_aSpreadFarBeyondTheUsualGapIsADeliberateLayout() {
        XCTAssertFalse(OrbitLighthouseLogic.isUnevenRhythm([8, 8, 8, 40]), "five times the gap is a pushed item, not unevenness")
        XCTAssertFalse(OrbitLighthouseLogic.isUnevenRhythm([4, 39, 178]), "space-between style rows vary widely on purpose")
    }

    func testRhythm_evenOrNearlyEvenGapsPass() {
        XCTAssertFalse(OrbitLighthouseLogic.isUnevenRhythm([16, 16, 16, 17]), "1 px apart is rounding")
        XCTAssertFalse(OrbitLighthouseLogic.isUnevenRhythm([16, 16, 19]), "3 px is under the 4 px floor")
        XCTAssertFalse(OrbitLighthouseLogic.isUnevenRhythm([100, 100, 100, 105]), "5 px is under a quarter of the median")
        XCTAssertFalse(OrbitLighthouseLogic.isUnevenRhythm([16]), "a single gap has nothing to compare with")
    }

    func testRhythm_oneVeryLargeGapIsADeliberatePush() {
        XCTAssertFalse(OrbitLighthouseLogic.isUnevenRhythm([16, 16, 16, 300]))
    }

    func testRhythm_auditNamesTheGapsAndTheSignature() throws {
        var m = LHLayoutMeasurements()
        m.rhythm = LHLayoutProbe(candidates: 2, records: [
            LHRhythmRecord(node: card, axis: "v", signature: "li.item", gaps: [16, 16, 40]),
            LHRhythmRecord(node: other, axis: "h", signature: "a.tab", gaps: [8, 8, 8]),
        ])
        let audit = try result("layout-sibling-rhythm", m)
        XCTAssertEqual(audit.status, .warning)
        XCTAssertEqual(audit.items.count, 1)
        XCTAssertTrue(audit.items[0].label?.contains("4 li.item items in a stack") == true, audit.items[0].label ?? "")
        XCTAssertTrue(audit.items[0].label?.contains("16 to 40 px") == true)
    }

    private func miss(delta: Double = -2, shared: Int = 5, minority: Int = 1, centered: Bool = false, axis: String = "x") -> LHAlignmentRecord {
        LHAlignmentRecord(node: card, axis: axis, delta: delta, shared: shared, minority: minority, centered: centered)
    }

    func testAlignment_nearMissesOfOneToThreePixels() {
        XCTAssertTrue(OrbitLighthouseLogic.isNearMiss(miss(delta: -2)))
        XCTAssertTrue(OrbitLighthouseLogic.isNearMiss(miss(delta: 1)))
        XCTAssertTrue(OrbitLighthouseLogic.isNearMiss(miss(delta: 3)))
    }

    func testAlignment_intentionalOrAmbiguousEdgesAreNotNearMisses() {
        XCTAssertFalse(OrbitLighthouseLogic.isNearMiss(miss(delta: 0.5)), "half a pixel is rounding")
        XCTAssertFalse(OrbitLighthouseLogic.isNearMiss(miss(delta: 4)), "4 px reads as an indent")
        XCTAssertFalse(OrbitLighthouseLogic.isNearMiss(miss(shared: 2)), "the dominant edge needs three elements")
        XCTAssertFalse(OrbitLighthouseLogic.isNearMiss(miss(minority: 3)), "three on the same other edge is a group, not a stray")
        XCTAssertFalse(OrbitLighthouseLogic.isNearMiss(miss(centered: true)), "centred items of different widths differ at the left edge")
    }

    func testAlignment_isAlwaysAWarning() throws {
        var m = LHLayoutMeasurements()
        m.alignment = LHLayoutProbe(candidates: 6, records: [miss(delta: -3, minority: 1), miss(delta: 2, axis: "y")])
        let audit = try result("layout-alignment", m)
        XCTAssertEqual(audit.status, .warning)
        XCTAssertEqual(audit.items.count, 2)
        XCTAssertTrue(audit.items[0].label?.contains("Left edge sits 3 px left") == true, audit.items[0].label ?? "")
        XCTAssertTrue(audit.items[1].label?.contains("Top edge sits 2 px down") == true, audit.items[1].label ?? "")
    }

    func testClippedText_cutMoreThanOnePixelFails() throws {
        var m = LHLayoutMeasurements()
        m.clipping = LHLayoutProbe(candidates: 3, records: [
            LHClipRecord(node: card, edge: "right", cut: 38, content: 158, box: 120),
            LHClipRecord(node: other, edge: "bottom", cut: 1, content: 31, box: 30),
        ])
        let audit = try result("layout-clipped-text", m)
        XCTAssertEqual(audit.status, .fail)
        XCTAssertEqual(audit.items.count, 1, "a 1 px cut is rounding")
        XCTAssertTrue(audit.items[0].label?.contains("cut off by 38 px at the right") == true, audit.items[0].label ?? "")
        XCTAssertTrue(audit.items[0].subLabel?.contains("158 px wide in a 120 px box") == true)
    }

    func testClippedText_nothingCutPasses() throws {
        var m = LHLayoutMeasurements()
        m.clipping = LHLayoutProbe(candidates: 3, records: [])
        XCTAssertEqual(try result("layout-clipped-text", m).status, .pass)
    }

    private func overlapAudit(_ fraction: Double) throws -> LHAuditResult {
        var m = LHLayoutMeasurements()
        m.overlaps = LHLayoutProbe(candidates: 8, records: [LHOverlapRecord(node: card, other: other, fraction: fraction, width: 40, height: 12)])
        return try result("layout-overlap", m)
    }

    func testOverlap_flagsMoreThanTwentyPercentOfTheSmallerText() throws {
        let audit = try overlapAudit(0.45)
        XCTAssertEqual(audit.status, .fail)
        XCTAssertTrue(audit.items.first?.label?.contains("Overlaps .other by 45%") == true, audit.items.first?.label ?? "")
        XCTAssertEqual(try overlapAudit(0.21).status, .fail)
        XCTAssertEqual(try overlapAudit(0.20).status, .pass)
        XCTAssertEqual(try overlapAudit(0.12).status, .pass)
    }

    private func block(lines: Int, chars: Int, width: Double = 600, ratio: Double = 1.5, heading: Bool = false) -> LHTextBlockRecord {
        LHTextBlockRecord(node: card, lines: lines, characters: chars, width: width, fontSize: 16, lineHeightRatio: ratio, isHeading: heading)
    }

    private func blocksAudit(_ id: String, _ blocks: [LHTextBlockRecord]) throws -> LHAuditResult {
        var m = LHLayoutMeasurements()
        m.textBlocksTwoLines = 6
        m.textBlocksThreeLines = 4
        m.textBlocks = blocks
        return try result(id, m)
    }

    func testLineLength_tooLong() throws {
        let audit = try blocksAudit("layout-line-length", [block(lines: 5, chars: 650)])
        XCTAssertEqual(audit.status, .warning)
        XCTAssertTrue(audit.items.first?.label?.contains("About 130 characters per line over 5 lines, too long") == true, audit.items.first?.label ?? "")
    }

    func testLineLength_atTheLimitPasses() throws {
        XCTAssertEqual(try blocksAudit("layout-line-length", [block(lines: 5, chars: 475)]).status, .pass, "exactly 95 per line")
        XCTAssertEqual(try blocksAudit("layout-line-length", [block(lines: 2, chars: 400)]).status, .pass, "two lines are not a block")
    }

    func testLineLength_tooShortOnlyInANarrowColumnOfSixLines() throws {
        XCTAssertEqual(try blocksAudit("layout-line-length", [block(lines: 6, chars: 72, width: 180)]).status, .warning)
        XCTAssertEqual(try blocksAudit("layout-line-length", [block(lines: 6, chars: 72, width: 220)]).status, .pass)
        XCTAssertEqual(try blocksAudit("layout-line-length", [block(lines: 5, chars: 40, width: 150)]).status, .pass, "five lines is not enough to judge")
        XCTAssertEqual(try blocksAudit("layout-line-length", [block(lines: 6, chars: 120, width: 180)]).status, .pass, "20 characters a line is fine")
    }

    func testLineLength_noBlocksIsNotApplicable() throws {
        var m = LHLayoutMeasurements()
        m.textBlocksTwoLines = 2
        XCTAssertEqual(try result("layout-line-length", m).status, .notApplicable, "no block of three lines was seen")
    }

    func testLineHeight_veryTightFailsAndTightWarns() throws {
        XCTAssertEqual(try blocksAudit("layout-line-height", [block(lines: 3, chars: 100, ratio: 1.0)]).status, .fail)
        XCTAssertEqual(try blocksAudit("layout-line-height", [block(lines: 3, chars: 100, ratio: 1.2)]).status, .warning)
        XCTAssertEqual(try blocksAudit("layout-line-height", [block(lines: 3, chars: 100, ratio: 1.25)]).status, .pass)
        XCTAssertEqual(try blocksAudit("layout-line-height", [block(lines: 3, chars: 100, ratio: 1.5)]).status, .pass)
    }

    func testLineHeight_tooLooseWarns() throws {
        let audit = try blocksAudit("layout-line-height", [block(lines: 3, chars: 100, ratio: 2.5)])
        XCTAssertEqual(audit.status, .warning)
        XCTAssertTrue(audit.items.first?.label?.contains("2.50 times the text size, too loose") == true, audit.items.first?.label ?? "")
        XCTAssertEqual(try blocksAudit("layout-line-height", [block(lines: 3, chars: 100, ratio: 2.4)]).status, .pass)
    }

    func testLineHeight_shortHeadingsMayBeTight() throws {
        XCTAssertEqual(try blocksAudit("layout-line-height", [block(lines: 2, chars: 40, ratio: 1.1, heading: true)]).status, .pass)
        XCTAssertEqual(try blocksAudit("layout-line-height", [block(lines: 2, chars: 40, ratio: 1.0, heading: true)]).status, .fail)
        XCTAssertEqual(try blocksAudit("layout-line-height", [block(lines: 3, chars: 40, ratio: 1.1, heading: true)]).status, .warning)
    }

    func testLineHeight_oneLineHasNoLineHeightToJudge() throws {
        XCTAssertEqual(try blocksAudit("layout-line-height", [block(lines: 1, chars: 40, ratio: 1.0)]).status, .pass)
    }

    private func typeAudit(sizes: [(Double, Int)], families: [(String, Int)], chars: Int = 1000) throws -> LHAuditResult {
        var m = LHLayoutMeasurements()
        m.typeCharacters = chars
        m.fontSizes = sizes.map { LHTypeUsage(node: card, size: $0.0, characters: $0.1) }
        m.fontFamilies = families.map { LHTypeUsage(node: card, family: $0.0, characters: $0.1) }
        return try result("layout-type-scale", m)
    }

    func testTypeScale_tenSizesWarn() throws {
        let sizes = (0 ..< 10).map { (Double(12 + $0 * 2), 100) }
        let audit = try typeAudit(sizes: sizes, families: [("Inter", 1000)])
        XCTAssertEqual(audit.status, .warning)
        XCTAssertEqual(audit.displayValue, "10 sizes, 1 family")
        XCTAssertEqual(audit.items.count, 11, "one family and ten sizes")
    }

    func testTypeScale_nineSizesPass() throws {
        let sizes = (0 ..< 9).map { (Double(12 + $0 * 2), 110) }
        XCTAssertEqual(try typeAudit(sizes: sizes, families: [("Inter", 990)]).status, .pass)
    }

    func testTypeScale_sizesBelowOnePercentOfTheTextDoNotCount() throws {
        var sizes = (0 ..< 9).map { (Double(12 + $0 * 2), 110) }
        sizes.append((40, 5))
        XCTAssertEqual(try typeAudit(sizes: sizes, families: [("Inter", 995)]).status, .pass)
    }

    func testTypeScale_fourFamiliesWarnAndThreePass() throws {
        let four = [("Inter", 250), ("Georgia", 250), ("Menlo", 250), ("Comic Sans MS", 250)]
        XCTAssertEqual(try typeAudit(sizes: [(16, 1000)], families: four).status, .warning)
        XCTAssertEqual(try typeAudit(sizes: [(16, 1000)], families: Array(four.prefix(3))).status, .pass)
    }

    func testTypeScale_littleTextIsNotApplicable() throws {
        XCTAssertEqual(try typeAudit(sizes: [(16, 80)], families: [("Inter", 80)], chars: 80).status, .notApplicable)
    }

    private func target(width: Double, height: Double, gap: Double) -> LHTargetRecord {
        LHTargetRecord(node: card, width: width, height: height, other: other, otherWidth: 30, otherHeight: 30, gap: gap)
    }

    private func targetAudit(_ records: [LHTargetRecord], touch: Bool) throws -> LHAuditResult {
        var m = LHLayoutMeasurements()
        m.touch = touch
        m.targets = LHLayoutProbe(candidates: 4, records: records)
        return try result("layout-target-spacing", m)
    }

    func testTargets_smallTargetsCloserThanEightPixelsOnATouchScreen() throws {
        let audit = try targetAudit([target(width: 30, height: 30, gap: 2)], touch: true)
        XCTAssertEqual(audit.status, .warning)
        XCTAssertTrue(audit.items.first?.label?.contains("30 \u{00D7} 30 px, 2 px from the next target") == true, audit.items.first?.label ?? "")
        XCTAssertEqual(try targetAudit([target(width: 30, height: 30, gap: 8)], touch: true).status, .pass)
        XCTAssertEqual(try targetAudit([target(width: 48, height: 48, gap: 2)], touch: true).status, .pass, "48 px is large enough")
        XCTAssertEqual(try targetAudit([target(width: 60, height: 30, gap: 2)], touch: true).status, .warning, "either side under 48 counts")
    }

    func testTargets_withoutTouchTheSizeFloorIsTwentyFourPixels() throws {
        XCTAssertEqual(try targetAudit([target(width: 30, height: 30, gap: 2)], touch: false).status, .pass)
        XCTAssertEqual(try targetAudit([target(width: 20, height: 20, gap: 2)], touch: false).status, .warning)
    }

    private func imageAudit(shownWidth: Double, shownHeight: Double) throws -> LHAuditResult {
        var m = LHLayoutMeasurements()
        m.images = LHLayoutProbe(candidates: 2, records: [
            LHImageRecord(node: card, naturalWidth: 400, naturalHeight: 300, width: shownWidth, height: shownHeight),
        ])
        return try result("layout-image-distortion", m)
    }

    func testImages_aDifferentShapeFails() throws {
        let audit = try imageAudit(shownWidth: 300, shownHeight: 120)
        XCTAssertEqual(audit.status, .fail)
        XCTAssertTrue(audit.items.first?.label?.contains("Shown at 300 \u{00D7} 120 px (2.50:1) but the file is 400 \u{00D7} 300 px (1.33:1)") == true,
                      audit.items.first?.label ?? "")
    }

    func testImages_theSameShapeOrASmallDifferencePasses() throws {
        XCTAssertEqual(try imageAudit(shownWidth: 200, shownHeight: 150).status, .pass)
        XCTAssertEqual(try imageAudit(shownWidth: 205, shownHeight: 150).status, .pass, "2.5 percent is within tolerance")
        XCTAssertEqual(try imageAudit(shownWidth: 220, shownHeight: 150).status, .fail, "10 percent is stretched")
    }

    func testImages_unknownShapesAreNotJudged() {
        XCTAssertNil(OrbitLighthouseLogic.imageStretch(LHImageRecord(node: card, naturalWidth: 0, naturalHeight: 0, width: 100, height: 50)))
        XCTAssertNil(OrbitLighthouseLogic.imageStretch(LHImageRecord(node: card, naturalWidth: 10, naturalHeight: 10, width: 0, height: 50)))
    }

    private func bar(_ top: Double, _ bottom: Double, anchor: String = "top") -> LHFixedBar {
        LHFixedBar(node: card, top: top, bottom: bottom, width: 1350, anchor: anchor)
    }

    func testFixedCoverage_isTheUnionOfTheBars() {
        XCTAssertEqual(OrbitLighthouseLogic.fixedCoverage([bar(0, 100), bar(50, 150)], viewportHeight: 800), 150.0 / 800, accuracy: 0.0001)
        XCTAssertEqual(OrbitLighthouseLogic.fixedCoverage([bar(0, 70), bar(700, 800, anchor: "bottom")], viewportHeight: 800), 170.0 / 800, accuracy: 0.0001)
        XCTAssertEqual(OrbitLighthouseLogic.fixedCoverage([bar(-20, 40)], viewportHeight: 800), 40.0 / 800, accuracy: 0.0001, "clipped to the viewport")
        XCTAssertEqual(OrbitLighthouseLogic.fixedCoverage([], viewportHeight: 800), 0)
    }

    private func fixedAudit(_ bars: [LHFixedBar], height: Double = 800) throws -> LHAuditResult {
        var m = LHLayoutMeasurements()
        m.viewportHeight = height
        m.fixedBars = bars
        return try result("layout-fixed-coverage", m)
    }

    func testFixedCoverage_warnsAboveThirtyFivePercent() throws {
        let audit = try fixedAudit([bar(0, 200), bar(500, 800, anchor: "bottom")])
        XCTAssertEqual(audit.status, .warning)
        XCTAssertEqual(audit.displayValue, "63% of the viewport")
        XCTAssertEqual(audit.items.count, 2)
        XCTAssertTrue(audit.items.first?.label?.contains("Bottom bar, 300 px tall") == true, audit.items.first?.label ?? "")
    }

    func testFixedCoverage_modestBarsPassAndNoBarsIsNotApplicable() throws {
        XCTAssertEqual(try fixedAudit([bar(0, 64)]).status, .pass)
        XCTAssertEqual(try fixedAudit([bar(0, 280)]).status, .pass, "exactly 35 percent")
        XCTAssertEqual(try fixedAudit([bar(0, 284)]).status, .warning)
        XCTAssertEqual(try fixedAudit([]).status, .notApplicable)
    }

    private func heading(above: Double, below: Double) -> LHHeadingGapRecord {
        LHHeadingGapRecord(node: card, level: 2, above: above, below: below)
    }

    private func headingAudit(_ records: [LHHeadingGapRecord]) throws -> LHAuditResult {
        var m = LHLayoutMeasurements()
        m.headings = LHLayoutProbe(candidates: 3, records: records)
        return try result("layout-heading-proximity", m)
    }

    func testHeadings_needAtLeastFourPixelsMoreSpaceAboveThanBelow() throws {
        XCTAssertEqual(try headingAudit([heading(above: 12, below: 20)]).status, .warning)
        XCTAssertEqual(try headingAudit([heading(above: 13, below: 10)]).status, .warning)
        XCTAssertEqual(try headingAudit([heading(above: 14, below: 10)]).status, .pass)
        XCTAssertEqual(try headingAudit([heading(above: 30, below: 10)]).status, .pass)
    }

    func testHeadings_labelSaysWhichBlockItSitsNearer() throws {
        let nearer = try headingAudit([heading(above: 12, below: 20)])
        XCTAssertTrue(nearer.items.first?.label?.contains("closer to the block before it") == true, nearer.items.first?.label ?? "")
        XCTAssertTrue(nearer.items.first?.label?.hasPrefix("h2 has 12 px above and 20 px below") == true)
    }

    func testTruncatedScanIsSaidInEveryDescription() {
        var m = cleanMeasurements()
        m.truncated = true
        var bundle = LHBundle()
        bundle.layout = m
        let audits = OrbitLighthouseLogic.layoutAudits(bundle: bundle)
        XCTAssertTrue(audits.allSatisfy { $0.description.contains("too large to measure in full") })
    }

    func testDecode_readsEveryAuditsRecords() throws {
        let node: [String: Any] = ["sel": ".card", "id": 7, "snip": "<div class=\"card\">"]
        func with(_ extra: [String: Any]) -> [String: Any] { node.merging(extra) { _, new in new } }
        let object: [String: Any] = [
            "ok": true, "vw": 412.0, "vh": 823.0, "touch": true, "scanned": 120, "truncated": true,
            "pad": ["n": 6, "m": 90, "r": [with(["fs": 16.0, "l": 2.0, "r": 8.0, "t": 6.0, "b": 6.0, "w": 120.0, "h": 40.0])]],
            "edge": ["n": 3, "r": [with(["side": "left", "gap": 4.0])]],
            "spacing": ["n": 20, "r": [with(["p": "padding", "v": 13.0, "n": 7])]],
            "rhythm": ["n": 2, "r": [with(["axis": "v", "sig": "li.item", "gaps": [16.0, 16, 40.0]])]],
            "align": ["n": 8, "r": [with(["axis": "x", "d": -2.0, "shared": 5, "minor": 1, "centred": false])]],
            "clip": ["n": 2, "r": [with(["axis": "right", "cut": 38.0, "content": 158.0, "box": 120.0])]],
            "overlap": ["n": 9, "r": [with(["osel": ".other", "oid": 9, "frac": 0.45, "w": 40.0, "h": 12.0])]],
            "blocks": ["n": 5, "n3": 4, "m": 3, "r": [with(["lines": 5, "chars": 650, "w": 600.0, "fs": 16.0, "lh": 1.0, "head": false])]],
            "type": ["chars": 1000,
                     "sizes": [with(["v": 16.0, "n": 600])],
                     "fams": [with(["f": "Inter", "n": 1000])]],
            "targets": ["n": 4, "r": [with(["w": 30.0, "h": 30.0, "osel": ".other", "oid": 9, "ow": 30.0, "oh": 30.0, "gap": 2.0])]],
            "images": ["n": 1, "r": [with(["nw": 200, "nh": 200, "w": 300.0, "h": 120.0])]],
            "fixed": ["n": 1, "r": [with(["top": 0.0, "bottom": 64.0, "w": 412.0, "anchor": "top"])]],
            "headings": ["n": 3, "r": [with(["level": 2, "above": 12.0, "below": 20.0])]],
        ]
        let m = try XCTUnwrap(OrbitLighthouseLogic.decodeLayout(object))
        XCTAssertEqual(m.viewportWidth, 412)
        XCTAssertEqual(m.viewportHeight, 823)
        XCTAssertTrue(m.touch)
        XCTAssertTrue(m.truncated)
        XCTAssertEqual(m.scanned, 120)
        XCTAssertEqual(m.padding.candidates, 6)
        XCTAssertEqual(m.padding.matched, 90)
        XCTAssertEqual(m.edges.matched, 0, "a probe that did not send the count")
        XCTAssertEqual(m.textBlocksMatched, 3)
        XCTAssertEqual(m.padding.records, [LHPaddingRecord(node: card, fontSize: 16, left: 2, right: 8, top: 6, bottom: 6, width: 120, height: 40)])
        XCTAssertEqual(m.edges.records, [LHEdgeRecord(node: card, side: "left", gap: 4)])
        XCTAssertEqual(m.spacing.records, [LHSpacingUsage(node: card, property: "padding", value: 13, count: 7)])
        XCTAssertEqual(m.rhythm.records.first?.gaps, [16, 16, 40])
        XCTAssertEqual(m.alignment.records, [LHAlignmentRecord(node: card, axis: "x", delta: -2, shared: 5, minority: 1, centered: false)])
        XCTAssertEqual(m.clipping.records, [LHClipRecord(node: card, edge: "right", cut: 38, content: 158, box: 120)])
        XCTAssertEqual(m.overlaps.records.first?.other, LHLayoutNode(selector: ".other", nodeID: 9))
        XCTAssertEqual(m.textBlocksTwoLines, 5)
        XCTAssertEqual(m.textBlocksThreeLines, 4)
        XCTAssertEqual(m.textBlocks.first?.lineHeightRatio, 1.0)
        XCTAssertEqual(m.typeCharacters, 1000)
        XCTAssertEqual(m.fontSizes.first?.size, 16)
        XCTAssertEqual(m.fontFamilies.first?.family, "Inter")
        XCTAssertEqual(m.targets.records.first?.gap, 2)
        XCTAssertEqual(m.images.records.first?.naturalWidth, 200)
        XCTAssertEqual(m.fixedBars.first?.bottom, 64)
        XCTAssertEqual(m.headings.records.first?.below, 20)
    }

    func testDecode_aFailedOrMissingProbeGivesNothing() {
        XCTAssertNil(OrbitLighthouseLogic.decodeLayout(nil))
        XCTAssertNil(OrbitLighthouseLogic.decodeLayout(["ok": false, "err": "boom"]))
        XCTAssertEqual(OrbitLighthouseLogic.decodeLayout(["ok": true]), LHLayoutMeasurements(), "an audit that failed alone is simply empty")
    }

    func testScores_oldHistoryWithoutLayoutStillDecodes() throws {
        let json = #"{"performance":90,"accessibility":80,"bestPractices":70,"seo":60,"security":50}"#
        let decoded = try JSONDecoder().decode(LHScores.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.security, 50)
        XCTAssertNil(decoded.layout)
        XCTAssertNil(decoded[.layout])
    }

    func testReport_savedBeforeLayoutDecodesAndRoundTripsWithIt() throws {
        var report = aiReport(audits: [])
        report.enabledCategories = [.performance, .accessibility, .bestPractices, .seo, .security]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let old = try decoder.decode(LHReport.self, from: try encoder.encode(report))
        XCTAssertNil(old.scores.layout)
        XCTAssertFalse(old.enabledCategories.contains(.layout))

        report.scores.layout = 88
        report.enabledCategories.append(.layout)
        let current = try decoder.decode(LHReport.self, from: try encoder.encode(report))
        XCTAssertEqual(current.scores.layout, 88)
        XCTAssertEqual(current.scores[.layout], 88)
        XCTAssertTrue(current.enabledCategories.contains(.layout))
    }

    func testLayoutCategory_isNamedAndHasASymbol() {
        XCTAssertEqual(LHCategory.layout.title, "Layout")
        XCTAssertFalse(LHCategory.layout.symbol.isEmpty)
        XCTAssertEqual(LHCategory.layout.rawValue, "layout")
        XCTAssertTrue(LHCategory.allCases.contains(.layout))
    }

    func testSummaryAndHTML_includeTheLayoutScore() {
        var report = aiReport(audits: [])
        report.scores.layout = 72
        XCTAssertTrue(OrbitLighthouseLogic.summaryText(report).contains("Layout:         72/100"))
        let html = OrbitLighthouseLogic.generateHTMLReport(report)
        XCTAssertTrue(html.contains(">72<"), "the badge")
        XCTAssertTrue(html.contains(">Layout<"))
    }

    func testMedianReport_takesTheMiddleLayoutScore() {
        let runs = [60, 90, 70].map { score -> LHReport in
            var run = aiReport(audits: [])
            run.scores.performance = 80
            run.scores.layout = score
            return run
        }
        XCTAssertEqual(OrbitLighthouseLogic.medianReport(runs: runs).scores.layout, 70)
    }

    func testComparison_includesTheLayoutScoreWhenBothRunsHaveIt() {
        var before = aiReport(audits: [])
        var after = aiReport(audits: [])
        before.scores.layout = 60
        after.scores.layout = 85
        let comparison = OrbitLighthouseLogic.compare(base: before, target: after)
        XCTAssertEqual(comparison.scores.first { $0.category == .layout }?.delta, 25)
    }

    private func aiReport(audits: [LHAuditResult], emulation: LHEmulation? = nil) -> LHReport {
        LHReport(
            id: UUID(), url: "https://example.com/page", pageTitle: "Example", timestamp: Date(timeIntervalSince1970: 1_000_000),
            mode: .snapshot, device: .desktop, runCount: 1, enabledCategories: LHCategory.allCases, scores: LHScores(),
            metrics: LHMetrics(), audits: audits, throttlingNote: "", redistributionNote: nil, emulation: emulation
        )
    }

    private func finding(_ id: String, status: LHAuditStatus, score: Double?, weight: Double, items: [LHAuditItem] = [],
                         fix: String? = nil) -> LHAuditResult {
        var audit = LHAuditResult(id: id, category: .layout, title: "Title of \(id)", description: "Description of \(id).", status: status,
                                  score: score, weight: weight, displayValue: "value \(id)", items: items)
        audit.howToFix = fix
        return audit
    }

    func testAIPrompt_carriesTheFindingTheElementsAndThePage() {
        let audit = finding("layout-text-padding", status: .warning, score: 0.5, weight: 3,
                            items: [LHAuditItem(nodeID: 7, selector: ".card", label: "Text is 2 px from the left edge of its box",
                                                snippet: "<div class=\"card\">")],
                            fix: "Add padding inside the box.")
        let markdown = OrbitLighthouseLogic.aiPrompt(for: audit, report: aiReport(audits: [audit])).markdown()
        XCTAssertTrue(markdown.contains("https://example.com/page"))
        XCTAssertTrue(markdown.contains("Title of layout-text-padding"))
        XCTAssertTrue(markdown.contains("Description of layout-text-padding."))
        XCTAssertTrue(markdown.contains("value layout-text-padding"))
        XCTAssertTrue(markdown.contains("Layout"))
        XCTAssertTrue(markdown.contains(".card"))
        XCTAssertTrue(markdown.contains("Text is 2 px from the left edge of its box"))
        XCTAssertTrue(markdown.contains("<div class=\"card\">"))
        XCTAssertTrue(markdown.contains("Add padding inside the box."))
        XCTAssertTrue(markdown.contains("Desktop scoring, device not emulated"))
        XCTAssertTrue(markdown.contains("Warning"))
    }

    func testAIPrompt_opensByNamingTheAuditAndItsOutcomeWithoutSoundingLikeTheToolFailed() {
        let warning = finding("layout-text-padding", status: .warning, score: 0.5, weight: 3)
        let warningMarkdown = OrbitLighthouseLogic.aiPrompt(for: warning, report: aiReport(audits: [warning])).markdown()
        XCTAssertTrue(warningMarkdown.contains("Orbit's Lighthouse audit \"Title of layout-text-padding\" has a warning, in the Layout category (value layout-text-padding)."),
                      warningMarkdown)
        let failed = finding("layout-overlap", status: .fail, score: 0, weight: 3)
        let failedMarkdown = OrbitLighthouseLogic.aiPrompt(for: failed, report: aiReport(audits: [failed])).markdown()
        XCTAssertTrue(failedMarkdown.contains("Orbit's Lighthouse audit \"Title of layout-overlap\" failed, in the Layout category (value layout-overlap)."),
                      failedMarkdown)
        XCTAssertFalse(failedMarkdown.contains("Lighthouse failed for"))
    }

    func testAIPrompt_usesTheEmulatedDeviceLine() {
        let emulation = LHEmulation(device: .mobile, measuredWidth: 412, measuredHeight: 823, measuredDPR: 1.75, measuredTouchPoints: 5,
                                    measuredMobileAgent: true, documentLoadedUnderAgent: true)
        let audit = finding("layout-edge-gutters", status: .warning, score: 0.5, weight: 3)
        var report = aiReport(audits: [audit], emulation: emulation)
        report.device = .mobile
        let markdown = OrbitLighthouseLogic.aiPrompt(for: audit, report: report).markdown()
        XCTAssertTrue(markdown.contains(OrbitLighthouseLogic.deviceLine(report)))
        XCTAssertTrue(markdown.contains("412"))
    }

    func testAIPrompt_listsAtMostFifteenElementsAndSaysHowManyWereLeftOut() {
        var items: [LHAuditItem] = []
        for number in 1 ... 30 { items.append(LHAuditItem(nodeID: number, selector: ".item-\(number)", label: "label \(number)")) }
        let audit = finding("layout-text-padding", status: .warning, score: 0.5, weight: 3, items: items)
        let markdown = OrbitLighthouseLogic.aiPrompt(for: audit, report: aiReport(audits: [audit])).markdown()
        XCTAssertTrue(markdown.contains(".item-15"))
        XCTAssertFalse(markdown.contains(".item-16\n"))
        XCTAssertFalse(markdown.contains(".item-30"))
        XCTAssertTrue(markdown.contains("... and 15 more not shown"))
    }

    func testAIPrompt_listsAnAuditWithoutElementsWithoutAnEmptySection() {
        let audit = finding("layout-type-scale", status: .warning, score: 0.5, weight: 1)
        let markdown = OrbitLighthouseLogic.aiPrompt(for: audit, report: aiReport(audits: [audit])).markdown()
        XCTAssertFalse(markdown.contains("Affected elements"))
        XCTAssertFalse(markdown.contains("Built-in guidance"))
    }

    func testAIPrompt_forAllKeepsOnlyFailedAndWarningAuditsHeaviestFirst() {
        let light = finding("light", status: .warning, score: 0.5, weight: 1,
                            items: [LHAuditItem(selector: ".light-el")])
        let heavy = finding("heavy", status: .fail, score: 0, weight: 5, items: [LHAuditItem(selector: ".heavy-el")])
        let passed = finding("passed", status: .pass, score: 1, weight: 9)
        let info = finding("info", status: .informative, score: nil, weight: 0)
        let na = finding("na", status: .notApplicable, score: nil, weight: 4)
        let report = aiReport(audits: [light, passed, heavy, info, na])
        XCTAssertEqual(OrbitLighthouseLogic.issues(in: report).map(\.id), ["heavy", "light"])

        let markdown = OrbitLighthouseLogic.aiPrompt(forAllIssuesIn: report).markdown()
        XCTAssertTrue(markdown.contains("found 2 issues (1 failed, 1 with warnings)"))
        XCTAssertTrue(markdown.contains("https://example.com/page"))
        XCTAssertTrue(markdown.contains(".heavy-el"))
        XCTAssertTrue(markdown.contains(".light-el"))
        XCTAssertFalse(markdown.contains("Title of passed"))
        XCTAssertFalse(markdown.contains("Title of info"))
        XCTAssertFalse(markdown.contains("Title of na"))
        let heavyAt = markdown.range(of: "Title of heavy")?.lowerBound
        let lightAt = markdown.range(of: "Title of light")?.lowerBound
        XCTAssertNotNil(heavyAt)
        XCTAssertNotNil(lightAt)
        if let heavyAt, let lightAt { XCTAssertLessThan(heavyAt, lightAt) }
    }

    func testAIPrompt_forAllCapsTheElementsPerAuditAndTheNumberOfAudits() {
        let items = (1 ... 12).map { LHAuditItem(selector: ".el-\($0)") }
        let audits = (1 ... 30).map { finding("audit\($0)", status: .warning, score: 0.5, weight: Double($0), items: items) }
        let markdown = OrbitLighthouseLogic.aiPrompt(forAllIssuesIn: aiReport(audits: audits)).markdown()
        XCTAssertTrue(markdown.contains("Title of audit30"))
        XCTAssertFalse(markdown.contains("Title of audit5\n"), "the lightest audits are left out")
        XCTAssertTrue(markdown.contains("5 lighter issues were left out"))
        XCTAssertTrue(markdown.contains("... and 7 more not shown"))
        XCTAssertFalse(markdown.contains(".el-6\n"))
    }

    func testAIPrompt_forAllWithNothingToFixSaysSo() {
        let markdown = OrbitLighthouseLogic.aiPrompt(forAllIssuesIn: aiReport(audits: [finding("ok", status: .pass, score: 1, weight: 1)])).markdown()
        XCTAssertTrue(markdown.contains("found no failed or warning audits"))
    }
}

enum LHLayoutSpacingFixture {
    static func usage(_ property: String, _ value: Double, _ count: Int) -> LHSpacingUsage {
        LHSpacingUsage(node: LHLayoutNode(selector: ".\(property)-\(Int(value))", nodeID: Int(value) + 1), property: property, value: value, count: count)
    }
}
