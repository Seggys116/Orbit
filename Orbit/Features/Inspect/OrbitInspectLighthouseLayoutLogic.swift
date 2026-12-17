// foundation-only so it compiles into the unit-test bundle with orbitinspectlighthouselogic.swift.
// the page measures; every threshold and verdict for the layout category is decided here.

import Foundation

struct LHLayoutNode: Equatable {
    var selector: String = ""
    var nodeID: Int = 0
    var snippet: String = ""
}

/// elements examined by one audit, and the worst-first records the page kept
struct LHLayoutProbe<Record: Equatable>: Equatable {
    var candidates: Int = 0
    var records: [Record] = []
    /// records the page's own test matched before it kept only the worst; zero when the page did not say
    var matched: Int = 0
}

struct LHPaddingRecord: Equatable {
    var node: LHLayoutNode
    var fontSize: Double
    /// css px from the element's own text to the matching edge of its border box
    var left: Double
    var right: Double
    var top: Double
    var bottom: Double
    var width: Double
    var height: Double
}

struct LHEdgeRecord: Equatable {
    var node: LHLayoutNode
    /// "left" or "right"
    var side: String
    var gap: Double
}

struct LHSpacingUsage: Equatable {
    var node: LHLayoutNode
    var property: String
    var value: Double
    var count: Int
}

struct LHRhythmRecord: Equatable {
    var node: LHLayoutNode
    /// "v" for a stack, "h" for a row
    var axis: String
    var signature: String
    var gaps: [Double]
}

struct LHAlignmentRecord: Equatable {
    var node: LHLayoutNode
    /// "x" for left edges, "y" for tops
    var axis: String
    /// signed distance from the dominant edge
    var delta: Double
    /// elements on the dominant edge, and elements on this element's own edge
    var shared: Int
    var minority: Int
    var centered: Bool
}

struct LHClipRecord: Equatable {
    var node: LHLayoutNode
    /// "left", "right", "top" or "bottom"
    var edge: String
    var cut: Double
    var content: Double
    var box: Double
}

struct LHOverlapRecord: Equatable {
    var node: LHLayoutNode
    var other: LHLayoutNode
    /// overlap area as a share of the smaller text rectangle
    var fraction: Double
    var width: Double
    var height: Double
}

struct LHTextBlockRecord: Equatable {
    var node: LHLayoutNode
    var lines: Int
    var characters: Int
    var width: Double
    var fontSize: Double
    /// line height divided by font size
    var lineHeightRatio: Double
    var isHeading: Bool
}

struct LHTypeUsage: Equatable {
    var node: LHLayoutNode
    var size: Double = 0
    var family: String = ""
    var characters: Int
}

struct LHTargetRecord: Equatable {
    var node: LHLayoutNode
    var width: Double
    var height: Double
    var other: LHLayoutNode
    var otherWidth: Double
    var otherHeight: Double
    var gap: Double
}

struct LHImageRecord: Equatable {
    var node: LHLayoutNode
    var naturalWidth: Double
    var naturalHeight: Double
    var width: Double
    var height: Double
}

struct LHFixedBar: Equatable {
    var node: LHLayoutNode
    /// viewport-relative extent the bar covers, or will cover once stuck
    var top: Double
    var bottom: Double
    var width: Double
    var anchor: String
}

struct LHHeadingGapRecord: Equatable {
    var node: LHLayoutNode
    var level: Int
    var above: Double
    var below: Double
}

/// everything the layout probe measured in one run, in css px at the viewport the run emulated
struct LHLayoutMeasurements: Equatable {
    var viewportWidth: Double = 0
    var viewportHeight: Double = 0
    var touch = false
    var scanned = 0
    /// the page was too large to measure in full within the probe's time budget
    var truncated = false

    var padding = LHLayoutProbe<LHPaddingRecord>()
    var edges = LHLayoutProbe<LHEdgeRecord>()
    var spacing = LHLayoutProbe<LHSpacingUsage>()
    var rhythm = LHLayoutProbe<LHRhythmRecord>()
    var alignment = LHLayoutProbe<LHAlignmentRecord>()
    var clipping = LHLayoutProbe<LHClipRecord>()
    var overlaps = LHLayoutProbe<LHOverlapRecord>()
    /// blocks examined with two or more and three or more lines; `textBlocks` are the ones worth a look
    var textBlocksTwoLines = 0
    var textBlocksThreeLines = 0
    var textBlocksMatched = 0
    var textBlocks: [LHTextBlockRecord] = []
    var typeCharacters = 0
    var fontSizes: [LHTypeUsage] = []
    var fontFamilies: [LHTypeUsage] = []
    var targets = LHLayoutProbe<LHTargetRecord>()
    var images = LHLayoutProbe<LHImageRecord>()
    var fixedBars: [LHFixedBar] = []
    var headings = LHLayoutProbe<LHHeadingGapRecord>()
}

extension OrbitLighthouseLogic {
    static let layoutItemLimit = 15
    /// rounding slack in css px, so 5.58 against a need of 5.6 is not a shortfall
    static let layoutSlack = 0.25
    static let edgeGutter = 12.0
    static let spacingOffScaleShare = 0.50
    static let spacingMinDistinct = 14
    static let rhythmMinSpread = 4.0
    static let rhythmMinSpreadShare = 0.25
    static let overlapShare = 0.20
    static let lineLengthMax = 95.0
    static let lineLengthMin = 14.0
    static let lineHeightFail = 1.1
    static let lineHeightWarn = 1.25
    static let lineHeightLoose = 2.4
    static let typeMinShare = 0.01
    static let typeMaxSizes = 9
    static let typeMaxFamilies = 3
    static let typeMinCharacters = 100
    static let targetSpacing = 8.0
    static let imageDistortion = 0.05
    static let fixedCoverageLimit = 0.35
    static let headingMinLead = 4.0

    /// one offender among many costs little; two thirds or more scores zero
    static func layoutScore(offenders: Int, candidates: Int) -> Double {
        guard candidates > 0, offenders > 0 else { return 1 }
        let share = min(1, Double(offenders) / Double(candidates))
        return max(0, 1 - 1.5 * share)
    }

    /// the page keeps its worst records only, so survivors are scaled by how many it matched
    static func scaledOffenders(kept: Int, records: Int, matched: Int, candidates: Int) -> Int {
        guard kept > 0, records > 0, matched > records else { return kept }
        let scaled = Int((Double(kept) * Double(matched) / Double(records)).rounded())
        return max(kept, min(candidates, scaled))
    }

    static func scaledOffenders<Record: Equatable>(kept: Int, in probe: LHLayoutProbe<Record>) -> Int {
        scaledOffenders(kept: kept, records: probe.records.count, matched: probe.matched, candidates: probe.candidates)
    }

    /// empty when the page sent no layout measurements
    static func layoutAudits(bundle: LHBundle) -> [LHAuditResult] {
        guard let m = bundle.layout else { return [] }
        let audits = [
            textPaddingAudit(m), edgeGuttersAudit(m), spacingScaleAudit(m), siblingRhythmAudit(m), alignmentAudit(m),
            clippedTextAudit(m), overlapAudit(m), lineLengthAudit(m), lineHeightAudit(m), typeScaleAudit(m),
            targetSpacingAudit(m), imageDistortionAudit(m), fixedCoverageAudit(m), headingProximityAudit(m),
        ]
        guard m.truncated else { return audits }
        return audits.map { audit in
            var audit = audit
            audit.description += " The page was too large to measure in full, so only part of it was checked."
            return audit
        }
    }

    private static func layoutNumber(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded() ? String(Int(clamping: rounded)) : String(format: "%.1f", rounded)
    }

    private static func layoutItem(_ node: LHLayoutNode, label: String, sub: String? = nil) -> LHAuditItem {
        LHAuditItem(nodeID: node.nodeID > 0 ? node.nodeID : nil,
                    selector: node.selector.isEmpty ? nil : node.selector,
                    label: label,
                    snippet: node.snippet.isEmpty ? nil : node.snippet,
                    subLabel: sub)
    }

    private static func uniqueNodeCount(_ nodes: [LHLayoutNode]) -> Int {
        Set(nodes.map { "\($0.selector)#\($0.nodeID)" }).count
    }

    private static func layoutResult(
        _ id: String, _ title: String, _ detail: String, weight: Double, severity: LHAuditStatus,
        candidates: Int, offenders: Int, clear: String, flagged: String,
        items: [LHAuditItem], score: Double? = nil
    ) -> LHAuditResult {
        guard candidates > 0 else {
            return LHAuditResult(id: id, category: .layout, title: title, description: detail, status: .notApplicable,
                                 score: nil, weight: weight, numericValue: nil, displayValue: "n/a", items: [])
        }
        guard offenders > 0 else {
            return LHAuditResult(id: id, category: .layout, title: title, description: detail, status: .pass, score: 1,
                                 weight: weight, numericValue: 0, displayValue: clear, items: [])
        }
        return LHAuditResult(id: id, category: .layout, title: title, description: detail, status: severity,
                             score: score ?? layoutScore(offenders: offenders, candidates: candidates), weight: weight,
                             numericValue: Double(offenders), displayValue: flagged, items: Array(items.prefix(layoutItemLimit)))
    }

    static func paddingNeeds(fontSize: Double) -> (horizontal: Double, vertical: Double) {
        (max(4, 0.35 * fontSize), max(1, 0.1 * fontSize))
    }

    /// the side that falls shortest of what it needs, or nil when both axes have room
    static func paddingShortfall(_ record: LHPaddingRecord) -> (side: String, gap: Double, need: Double, deficit: Double)? {
        let needs = paddingNeeds(fontSize: record.fontSize)
        let horizontal = record.left <= record.right ? ("left", record.left) : ("right", record.right)
        let vertical = record.top <= record.bottom ? ("top", record.top) : ("bottom", record.bottom)
        var worst: (side: String, gap: Double, need: Double, deficit: Double)?
        for (side, gap, need) in [(horizontal.0, horizontal.1, needs.horizontal), (vertical.0, vertical.1, needs.vertical)] {
            let deficit = need - gap
            guard deficit > layoutSlack else { continue }
            if worst == nil || deficit > worst!.deficit { worst = (side, gap, need, deficit) }
        }
        return worst
    }

    static func textPaddingAudit(_ m: LHLayoutMeasurements) -> LHAuditResult {
        let found = m.padding.records.compactMap { record in paddingShortfall(record).map { (record, $0) } }
            .sorted { $0.1.deficit > $1.1.deficit }
        let items = found.map { record, miss -> LHAuditItem in
            let label = miss.gap < 0
                ? "Text runs \(layoutNumber(-miss.gap)) px past the \(miss.side) edge of its box"
                : "Text is \(layoutNumber(miss.gap)) px from the \(miss.side) edge of its box; about \(layoutNumber(miss.need)) px would give it room"
            return layoutItem(record.node, label: label,
                              sub: "Box \(layoutNumber(record.width)) \u{00D7} \(layoutNumber(record.height)) px, text \(layoutNumber(record.fontSize)) px")
        }
        let offenders = scaledOffenders(kept: found.count, in: m.padding)
        return layoutResult(
            "layout-text-padding", "Text has breathing room inside its box",
            "Text that sits tight against the edge of its own box looks cramped and is harder to read.",
            weight: 3, severity: .warning, candidates: m.padding.candidates, offenders: offenders,
            clear: "No cramped boxes", flagged: "\(offenders) cramped", items: items)
    }

    static func edgeGuttersAudit(_ m: LHLayoutMeasurements) -> LHAuditResult {
        var closest: [String: LHEdgeRecord] = [:]
        var order: [String] = []
        for record in m.edges.records where record.gap < edgeGutter {
            let key = "\(record.node.selector)#\(record.node.nodeID)"
            if let existing = closest[key] {
                if record.gap < existing.gap { closest[key] = record }
            } else {
                closest[key] = record
                order.append(key)
            }
        }
        let found = order.compactMap { closest[$0] }.sorted { $0.gap < $1.gap }
        let items = found.map { record in
            layoutItem(record.node, label: "Text \(record.side == "left" ? "starts" : "ends") \(layoutNumber(record.gap)) px from the \(record.side) edge of the screen")
        }
        let offenders = scaledOffenders(kept: found.count, in: m.edges)
        return layoutResult(
            "layout-edge-gutters", "Content keeps clear of the screen edges",
            "Text pressed against the edge of the screen looks accidental and is hard to read; leave at least \(Int(edgeGutter)) px.",
            weight: 3, severity: .warning, candidates: m.edges.candidates, offenders: offenders,
            clear: "Clear of the edges", flagged: "\(offenders) too close", items: items)
    }

    /// 0, 1 px, an even number below 12, or a multiple of 4 from 12 up, within 0.5 px for rem rounding
    static func isOnSpacingScale(_ value: Double) -> Bool {
        let a = abs(value)
        if a <= 0.5 || abs(a - 1) <= 0.5 { return true }
        let step = a < 12 ? 2.0 : 4.0
        return abs(a - (a / step).rounded() * step) <= 0.5
    }

    static func spacingSummary(_ m: LHLayoutMeasurements) -> (total: Int, off: Int, distinct: Int, offScale: [LHSpacingUsage]) {
        let records = m.spacing.records
        let off = records.filter { !isOnSpacingScale($0.value) }
        return (records.reduce(0) { $0 + $1.count }, off.reduce(0) { $0 + $1.count }, records.count, off)
    }

    static func spacingScaleAudit(_ m: LHLayoutMeasurements) -> LHAuditResult {
        let summary = spacingSummary(m)
        let share = summary.total > 0 ? Double(summary.off) / Double(summary.total) : 0
        let flagged = summary.distinct > spacingMinDistinct && share > spacingOffScaleShare
        let items = summary.offScale
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.value < $1.value }
            .map { usage in
                layoutItem(usage.node, label: "\(usage.property) \(layoutNumber(usage.value)) px, used \(usage.count) \(usage.count == 1 ? "time" : "times")")
            }
        let percent = Int((share * 100).rounded())
        return layoutResult(
            "layout-spacing-scale", "Spacing follows a consistent scale",
            "Padding, margins and gaps taken from a steady scale look deliberate; many one-off values look uneven.",
            weight: 2, severity: .warning, candidates: summary.total, offenders: flagged ? summary.off : 0,
            clear: "Consistent", flagged: "\(percent)% off the scale", items: items)
    }

    static func rhythmStats(_ gaps: [Double]) -> (min: Double, max: Double, median: Double)? {
        guard gaps.count >= 2, let lo = gaps.min(), let hi = gaps.max() else { return nil }
        let sorted = gaps.sorted()
        let median = sorted.count % 2 == 0 ? (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2 : sorted[sorted.count / 2]
        return (lo, hi, median)
    }

    static let rhythmMaxSpreadShare = 1.5

    /// a spread many times the usual gap is deliberate (a pushed item, space-between), not uneven
    static func isUnevenRhythm(_ gaps: [Double]) -> Bool {
        guard let stats = rhythmStats(gaps) else { return false }
        let spread = stats.max - stats.min
        guard spread > rhythmMinSpread, spread > rhythmMinSpreadShare * stats.median else { return false }
        return stats.max <= 4 * stats.median + 24 && spread <= rhythmMaxSpreadShare * stats.median
    }

    static func siblingRhythmAudit(_ m: LHLayoutMeasurements) -> LHAuditResult {
        var seenRhythm = Set<String>()
        let found = m.rhythm.records.filter { isUnevenRhythm($0.gaps) }.filter { seenRhythm.insert("\($0.node.nodeID)|\($0.axis)|\($0.signature)").inserted }
        let items = found.map { record -> LHAuditItem in
            let stats = rhythmStats(record.gaps)!
            let what = record.axis == "h" ? "in a row" : "in a stack"
            return layoutItem(record.node,
                              label: "\(record.gaps.count + 1) \(record.signature) items \(what): gaps run from \(layoutNumber(stats.min)) to \(layoutNumber(stats.max)) px, median \(layoutNumber(stats.median)) px")
        }
        let offenders = scaledOffenders(kept: found.count, in: m.rhythm)
        return layoutResult(
            "layout-sibling-rhythm", "Repeated items are spaced evenly",
            "Items of the same kind in a row or a column should have the same space between them.",
            weight: 2, severity: .warning, candidates: m.rhythm.candidates, offenders: offenders,
            clear: "Even spacing", flagged: "\(offenders) uneven", items: items)
    }

    static func isNearMiss(_ record: LHAlignmentRecord) -> Bool {
        let distance = abs(record.delta)
        return record.shared >= 3 && record.minority <= 2 && record.minority < record.shared
            && distance >= 0.99 && distance <= 3.01 && !record.centered
    }

    static func alignmentAudit(_ m: LHLayoutMeasurements) -> LHAuditResult {
        let found = m.alignment.records.filter(isNearMiss).sorted { abs($0.delta) > abs($1.delta) }
        let items = found.map { record -> LHAuditItem in
            let edge = record.axis == "x" ? "left" : "top"
            let direction = record.axis == "x" ? (record.delta < 0 ? "left" : "right") : (record.delta < 0 ? "up" : "down")
            return layoutItem(record.node,
                              label: "\(edge.capitalized) edge sits \(layoutNumber(abs(record.delta))) px \(direction) of the edge shared by \(record.shared) other elements")
        }
        let offenders = scaledOffenders(kept: found.count, in: m.alignment)
        return layoutResult(
            "layout-alignment", "Elements that should line up do",
            "Edges that miss their neighbours by a pixel or two look like a mistake rather than a design choice.",
            weight: 1, severity: .warning, candidates: m.alignment.candidates, offenders: offenders,
            clear: "Aligned", flagged: "\(offenders) off by a few px", items: items)
    }

    static func clippedTextAudit(_ m: LHLayoutMeasurements) -> LHAuditResult {
        let found = m.clipping.records.filter { $0.cut > 1 }.sorted { $0.cut > $1.cut }
        let items = found.map { record -> LHAuditItem in
            let horizontal = record.edge == "left" || record.edge == "right"
            return layoutItem(record.node,
                              label: "Text is cut off by \(layoutNumber(record.cut)) px at the \(record.edge)",
                              sub: "Content is \(layoutNumber(record.content)) px \(horizontal ? "wide" : "tall") in a \(layoutNumber(record.box)) px box that hides overflow")
        }
        let offenders = scaledOffenders(kept: found.count, in: m.clipping)
        return layoutResult(
            "layout-clipped-text", "Text is not cut off",
            "Text that runs past a box which hides its overflow is partly lost to the reader.",
            weight: 3, severity: .fail, candidates: m.clipping.candidates, offenders: offenders,
            clear: "Nothing cut off", flagged: "\(offenders) cut off", items: items)
    }

    static func overlapAudit(_ m: LHLayoutMeasurements) -> LHAuditResult {
        let found = m.overlaps.records.filter { $0.fraction > overlapShare && $0.width >= 6 && $0.height >= 6 }.sorted { $0.fraction > $1.fraction }
        let items = found.map { record -> LHAuditItem in
            let other = record.other.selector.isEmpty ? "other text" : record.other.selector
            return layoutItem(record.node,
                              label: "Overlaps \(other) by \(Int((record.fraction * 100).rounded()))% of the smaller text (\(layoutNumber(record.width)) \u{00D7} \(layoutNumber(record.height)) px)")
        }
        let offenders = scaledOffenders(kept: found.count, in: m.overlaps)
        return layoutResult(
            "layout-overlap", "Content does not overlap other content",
            "Text drawn over other text becomes hard or impossible to read.",
            weight: 3, severity: .fail, candidates: m.overlaps.candidates, offenders: offenders,
            clear: "No overlaps", flagged: "\(offenders) overlapping", items: items)
    }

    static func averageLineLength(_ block: LHTextBlockRecord) -> Double {
        block.lines > 0 ? Double(block.characters) / Double(block.lines) : 0
    }

    static func lineLengthVerdict(_ block: LHTextBlockRecord) -> String? {
        guard block.lines >= 3 else { return nil }
        let average = averageLineLength(block)
        if average > lineLengthMax { return "long" }
        if block.lines >= 6, average < lineLengthMin, block.width < 200 { return "short" }
        return nil
    }

    static func lineLengthAudit(_ m: LHLayoutMeasurements) -> LHAuditResult {
        let found = m.textBlocks.compactMap { block in lineLengthVerdict(block).map { (block, $0) } }
        let items = found.map { block, verdict -> LHAuditItem in
            let average = Int(averageLineLength(block).rounded())
            return layoutItem(block.node,
                              label: "About \(average) characters per line over \(block.lines) lines, too \(verdict)",
                              sub: "Column \(layoutNumber(block.width)) px wide, text \(layoutNumber(block.fontSize)) px")
        }
        let offenders = scaledOffenders(kept: found.count, records: m.textBlocks.count, matched: m.textBlocksMatched,
                                        candidates: m.textBlocksThreeLines)
        return layoutResult(
            "layout-line-length", "Text lines have a comfortable length",
            "Lines far longer or shorter than about 45 to 90 characters are tiring to read.",
            weight: 2, severity: .warning, candidates: m.textBlocksThreeLines, offenders: offenders,
            clear: "Comfortable", flagged: "\(offenders) to review", items: items)
    }

    /// a heading of one or two lines may be tight down to 1.05
    static func lineHeightVerdict(_ block: LHTextBlockRecord) -> String? {
        guard block.lines >= 2 else { return nil }
        if block.isHeading, block.lines <= 2, block.lineHeightRatio >= 1.05 { return nil }
        if block.lineHeightRatio < lineHeightWarn { return "tight" }
        if block.lineHeightRatio > lineHeightLoose { return "loose" }
        return nil
    }

    static func lineHeightAudit(_ m: LHLayoutMeasurements) -> LHAuditResult {
        let found = m.textBlocks.compactMap { block in lineHeightVerdict(block).map { (block, $0) } }
        let items = found.map { block, verdict -> LHAuditItem in
            layoutItem(block.node,
                       label: "Line height is \(String(format: "%.2f", block.lineHeightRatio)) times the text size, too \(verdict)",
                       sub: "\(block.lines) lines at \(layoutNumber(block.fontSize)) px")
        }
        let defect = found.contains { $0.0.lineHeightRatio < lineHeightFail }
        let offenders = scaledOffenders(kept: found.count, records: m.textBlocks.count, matched: m.textBlocksMatched,
                                        candidates: m.textBlocksTwoLines)
        return layoutResult(
            "layout-line-height", "Line height keeps text readable",
            "Text needs room between its lines: line height much below 1.25 or above 2.4 times the text size hurts reading.",
            weight: 2, severity: defect ? .fail : .warning, candidates: m.textBlocksTwoLines, offenders: offenders,
            clear: "Readable", flagged: "\(offenders) to review", items: items)
    }

    static func typeScaleSummary(_ m: LHLayoutMeasurements) -> (sizes: [LHTypeUsage], families: [LHTypeUsage]) {
        let total = Double(max(1, m.typeCharacters))
        func carries(_ usage: LHTypeUsage) -> Bool { Double(usage.characters) / total >= typeMinShare }
        let order: (LHTypeUsage, LHTypeUsage) -> Bool = { $0.characters > $1.characters }
        return (m.fontSizes.filter(carries).sorted(by: order), m.fontFamilies.filter(carries).sorted(by: order))
    }

    static func typeScaleAudit(_ m: LHLayoutMeasurements) -> LHAuditResult {
        let summary = typeScaleSummary(m)
        let total = Double(max(1, m.typeCharacters))
        let excess = max(0, summary.sizes.count - typeMaxSizes) + max(0, summary.families.count - typeMaxFamilies)
        func share(_ usage: LHTypeUsage) -> String { "\(String(format: "%.1f", Double(usage.characters) / total * 100))% of the text" }
        let items = summary.families.map { layoutItem($0.node, label: "Font family \($0.family), \(share($0))") }
            + summary.sizes.map { layoutItem($0.node, label: "Font size \(layoutNumber($0.size)) px, \(share($0))") }
        let value = "\(summary.sizes.count) sizes, \(summary.families.count) \(summary.families.count == 1 ? "family" : "families")"
        return layoutResult(
            "layout-type-scale", "Typography is restrained",
            "A few font sizes and families give a page a clear hierarchy; many look unplanned.",
            weight: 1, severity: .warning, candidates: m.typeCharacters >= typeMinCharacters ? 1 : 0, offenders: excess,
            clear: value, flagged: value, items: items,
            score: layoutScore(offenders: excess, candidates: summary.sizes.count + summary.families.count))
    }

    static func isCrowdedTarget(_ record: LHTargetRecord, touch: Bool) -> Bool {
        let minimum = touch ? 48.0 : 24.0
        return (record.width < minimum || record.height < minimum) && record.gap < targetSpacing
    }

    static func targetSpacingAudit(_ m: LHLayoutMeasurements) -> LHAuditResult {
        let found = m.targets.records.filter { isCrowdedTarget($0, touch: m.touch) }.sorted { $0.gap < $1.gap }
        let items = found.map { record -> LHAuditItem in
            layoutItem(record.node,
                       label: "\(layoutNumber(record.width)) \u{00D7} \(layoutNumber(record.height)) px, \(layoutNumber(record.gap)) px from the next target",
                       sub: record.other.selector.isEmpty ? nil : "Next target: \(record.other.selector)")
        }
        return layoutResult(
            "layout-target-spacing", "Touch targets are spaced apart",
            m.touch
                ? "Buttons and links smaller than 48 px should have at least 8 px of space around them so a finger does not hit the wrong one."
                : "Buttons and links smaller than 24 px should have at least 8 px of space around them so a click does not hit the wrong one.",
            weight: 2, severity: .warning, candidates: m.targets.candidates,
            offenders: scaledOffenders(kept: uniqueNodeCount(found.map(\.node)), in: m.targets),
            clear: "Spaced apart", flagged: "\(scaledOffenders(kept: found.count, in: m.targets)) crowded", items: items)
    }

    /// how far the shown shape is from the file's, as a fraction; nil when either is unknown
    static func imageStretch(_ record: LHImageRecord) -> Double? {
        guard record.naturalWidth > 0, record.naturalHeight > 0, record.width > 0, record.height > 0 else { return nil }
        let shown = record.width / record.height
        let natural = record.naturalWidth / record.naturalHeight
        return abs(shown / natural - 1)
    }

    static func imageDistortionAudit(_ m: LHLayoutMeasurements) -> LHAuditResult {
        let found = m.images.records.compactMap { record in imageStretch(record).map { (record, $0) } }
            .filter { $0.1 > imageDistortion }
            .sorted { $0.1 > $1.1 }
        let items = found.map { record, stretch -> LHAuditItem in
            let shown = record.width / record.height, natural = record.naturalWidth / record.naturalHeight
            return layoutItem(record.node,
                              label: "Shown at \(layoutNumber(record.width)) \u{00D7} \(layoutNumber(record.height)) px (\(String(format: "%.2f", shown)):1) but the file is \(layoutNumber(record.naturalWidth)) \u{00D7} \(layoutNumber(record.naturalHeight)) px (\(String(format: "%.2f", natural)):1)",
                              sub: "Shape is off by \(Int((stretch * 100).rounded()))%")
        }
        let offenders = scaledOffenders(kept: found.count, in: m.images)
        return layoutResult(
            "layout-image-distortion", "Images keep their aspect ratio",
            "An image shown at a different shape from its file looks stretched or squashed.",
            weight: 2, severity: .fail, candidates: m.images.candidates, offenders: offenders,
            clear: "No stretched images", flagged: "\(offenders) stretched", items: items)
    }

    /// share of the viewport's height covered by the union of the bars
    static func fixedCoverage(_ bars: [LHFixedBar], viewportHeight: Double) -> Double {
        guard viewportHeight > 0 else { return 0 }
        let spans = bars
            .map { (max(0, $0.top), min(viewportHeight, $0.bottom)) }
            .filter { $0.1 > $0.0 }
            .sorted { $0.0 < $1.0 }
        var covered = 0.0
        var current: (Double, Double)?
        for span in spans {
            if let open = current, span.0 <= open.1 {
                current = (open.0, max(open.1, span.1))
            } else {
                if let open = current { covered += open.1 - open.0 }
                current = span
            }
        }
        if let open = current { covered += open.1 - open.0 }
        return covered / viewportHeight
    }

    static func fixedCoverageAudit(_ m: LHLayoutMeasurements) -> LHAuditResult {
        let coverage = fixedCoverage(m.fixedBars, viewportHeight: m.viewportHeight)
        let flagged = coverage > fixedCoverageLimit
        let items = m.fixedBars.sorted { ($0.bottom - $0.top) > ($1.bottom - $1.top) }.map { bar in
            layoutItem(bar.node, label: "\(bar.anchor.capitalized) bar, \(layoutNumber(bar.bottom - bar.top)) px tall and \(layoutNumber(bar.width)) px wide")
        }
        let percent = "\(Int((coverage * 100).rounded()))% of the viewport"
        let candidates = m.viewportHeight > 0 ? m.fixedBars.count : 0
        return layoutResult(
            "layout-fixed-coverage", "Fixed bars leave room for content",
            "Headers, footers and banners that stay on screen take space from the content, most of all on a phone.",
            weight: 2, severity: .warning, candidates: candidates, offenders: flagged ? m.fixedBars.count : 0,
            clear: percent, flagged: percent, items: items,
            score: max(0, 1 - (coverage - fixedCoverageLimit) / fixedCoverageLimit))
    }

    static func headingLead(_ record: LHHeadingGapRecord) -> Double { record.above - record.below }

    static func headingProximityAudit(_ m: LHLayoutMeasurements) -> LHAuditResult {
        let found = m.headings.records.filter { headingLead($0) < headingMinLead }.sorted { headingLead($0) < headingLead($1) }
        let items = found.map { record -> LHAuditItem in
            let verdict = headingLead(record) < 0 ? "closer to the block before it than to the one it introduces" : "as far from what it introduces as from the block before"
            return layoutItem(record.node,
                              label: "h\(record.level) has \(layoutNumber(record.above)) px above and \(layoutNumber(record.below)) px below, \(verdict)")
        }
        let offenders = scaledOffenders(kept: found.count, in: m.headings)
        return layoutResult(
            "layout-heading-proximity", "Headings sit closer to what they introduce",
            "A heading should be nearer the text it introduces than the text before it, so readers group it correctly.",
            weight: 1, severity: .warning, candidates: m.headings.candidates, offenders: offenders,
            clear: "Grouped correctly", flagged: "\(offenders) to review", items: items)
    }

    static let layoutGuidance: [String: String] = [
        "layout-text-padding": "Add padding inside the box, at least about 0.35em on the left and right and 0.2em on top and bottom, for example padding: 0.5em 0.9em.",
        "layout-edge-gutters": "Give the page a side gutter of at least 12 to 16 px, for example padding-inline: 16px on the main container, or use clamp() to make it grow with the screen.",
        "layout-spacing-scale": "Pick a spacing scale such as 4, 8, 12, 16, 24, 32 and 48 px, define each step once as a custom property, and use those instead of one-off values.",
        "layout-sibling-rhythm": "Set the space between repeated items with one rule, such as gap on a flex or grid container, instead of individual margins that differ from item to item.",
        "layout-alignment": "Find the element that is a pixel or two off and remove the stray margin, padding or border that moves it, so it shares its neighbours' edge.",
        "layout-clipped-text": "Let the box grow with its text: replace the fixed height or width with min-height or min-width, or change overflow so the text wraps. If cutting is intended, add text-overflow: ellipsis or -webkit-line-clamp.",
        "layout-overlap": "Stop the elements covering each other: remove the negative margins or absolute positioning that cause it, or give each a place in the normal flow.",
        "layout-line-length": "Keep paragraphs to about 45 to 90 characters per line: cap the width with max-width: 65ch, and avoid columns so narrow that only a few words fit.",
        "layout-line-height": "Set line-height to about 1.4 to 1.6 for body text, for example line-height: 1.5 on body, and keep headings near 1.1 to 1.3.",
        "layout-type-scale": "Settle on a type scale of about five sizes and two font families, and use those throughout; remove sizes that differ by only a pixel or two.",
        "layout-target-spacing": "Make small buttons and links larger or put at least 8 px between them, for example with padding on the target or a gap on the container.",
        "layout-image-distortion": "Stop the image being stretched: set only one of width or height and let the other follow with height: auto, or use object-fit: cover or contain with an aspect-ratio.",
        "layout-fixed-coverage": "Make fixed bars slimmer, hide or shrink them on small screens, let a header scroll away, or move banners into the page flow so content has room.",
        "layout-heading-proximity": "Give the heading more space above than below, for example margin-top: 1.5em and margin-bottom: 0.5em, so it belongs to the text under it.",
    ]

    static func decodeLayout(_ object: [String: Any]?) -> LHLayoutMeasurements? {
        guard let object, OrbitInspectDecode.bool(object, "ok") else { return nil }
        var m = LHLayoutMeasurements()
        m.viewportWidth = OrbitInspectDecode.number(object, "vw") ?? 0
        m.viewportHeight = OrbitInspectDecode.number(object, "vh") ?? 0
        m.touch = OrbitInspectDecode.bool(object, "touch")
        m.scanned = OrbitInspectDecode.integer(object, "scanned")
        m.truncated = OrbitInspectDecode.bool(object, "truncated")

        m.padding = decodeProbe(object, "pad") { o in
            LHPaddingRecord(node: layoutNode(o), fontSize: num(o, "fs"), left: num(o, "l"), right: num(o, "r"),
                            top: num(o, "t"), bottom: num(o, "b"), width: num(o, "w"), height: num(o, "h"))
        }
        m.edges = decodeProbe(object, "edge") { o in
            LHEdgeRecord(node: layoutNode(o), side: OrbitInspectDecode.string(o, "side"), gap: num(o, "gap"))
        }
        m.spacing = decodeProbe(object, "spacing") { o in
            LHSpacingUsage(node: layoutNode(o), property: OrbitInspectDecode.string(o, "p"), value: num(o, "v"),
                           count: OrbitInspectDecode.integer(o, "n"))
        }
        m.rhythm = decodeProbe(object, "rhythm") { o in
            LHRhythmRecord(node: layoutNode(o), axis: OrbitInspectDecode.string(o, "axis"),
                           signature: OrbitInspectDecode.string(o, "sig"), gaps: numbers(o, "gaps"))
        }
        m.alignment = decodeProbe(object, "align") { o in
            LHAlignmentRecord(node: layoutNode(o), axis: OrbitInspectDecode.string(o, "axis"), delta: num(o, "d"),
                              shared: OrbitInspectDecode.integer(o, "shared"), minority: OrbitInspectDecode.integer(o, "minor"),
                              centered: OrbitInspectDecode.bool(o, "centred"))
        }
        m.clipping = decodeProbe(object, "clip") { o in
            LHClipRecord(node: layoutNode(o), edge: OrbitInspectDecode.string(o, "axis"), cut: num(o, "cut"),
                         content: num(o, "content"), box: num(o, "box"))
        }
        m.overlaps = decodeProbe(object, "overlap") { o in
            LHOverlapRecord(node: layoutNode(o),
                            other: LHLayoutNode(selector: OrbitInspectDecode.string(o, "osel"), nodeID: OrbitInspectDecode.integer(o, "oid")),
                            fraction: num(o, "frac"), width: num(o, "w"), height: num(o, "h"))
        }
        if let blocks = OrbitInspectDecode.object(object, "blocks") {
            m.textBlocksTwoLines = OrbitInspectDecode.integer(blocks, "n")
            m.textBlocksThreeLines = OrbitInspectDecode.integer(blocks, "n3")
            m.textBlocksMatched = OrbitInspectDecode.integer(blocks, "m")
            m.textBlocks = OrbitInspectDecode.objects(blocks, "r").map { o in
                LHTextBlockRecord(node: layoutNode(o), lines: OrbitInspectDecode.integer(o, "lines"),
                                  characters: OrbitInspectDecode.integer(o, "chars"), width: num(o, "w"), fontSize: num(o, "fs"),
                                  lineHeightRatio: num(o, "lh"), isHeading: OrbitInspectDecode.bool(o, "head"))
            }
        }
        if let type = OrbitInspectDecode.object(object, "type") {
            m.typeCharacters = OrbitInspectDecode.integer(type, "chars")
            m.fontSizes = OrbitInspectDecode.objects(type, "sizes").map { o in
                LHTypeUsage(node: layoutNode(o), size: num(o, "v"), characters: OrbitInspectDecode.integer(o, "n"))
            }
            m.fontFamilies = OrbitInspectDecode.objects(type, "fams").map { o in
                LHTypeUsage(node: layoutNode(o), family: OrbitInspectDecode.string(o, "f"), characters: OrbitInspectDecode.integer(o, "n"))
            }
        }
        m.targets = decodeProbe(object, "targets") { o in
            LHTargetRecord(node: layoutNode(o), width: num(o, "w"), height: num(o, "h"),
                           other: LHLayoutNode(selector: OrbitInspectDecode.string(o, "osel"), nodeID: OrbitInspectDecode.integer(o, "oid")),
                           otherWidth: num(o, "ow"), otherHeight: num(o, "oh"), gap: num(o, "gap"))
        }
        m.images = decodeProbe(object, "images") { o in
            LHImageRecord(node: layoutNode(o), naturalWidth: num(o, "nw"), naturalHeight: num(o, "nh"),
                          width: num(o, "w"), height: num(o, "h"))
        }
        m.fixedBars = decodeProbe(object, "fixed") { o in
            LHFixedBar(node: layoutNode(o), top: num(o, "top"), bottom: num(o, "bottom"), width: num(o, "w"),
                       anchor: OrbitInspectDecode.string(o, "anchor"))
        }.records
        m.headings = decodeProbe(object, "headings") { o in
            LHHeadingGapRecord(node: layoutNode(o), level: OrbitInspectDecode.integer(o, "level"),
                               above: num(o, "above"), below: num(o, "below"))
        }
        return m
    }

    private static func num(_ object: [String: Any], _ key: String) -> Double {
        OrbitInspectDecode.number(object, key) ?? 0
    }

    private static func numbers(_ object: [String: Any], _ key: String) -> [Double] {
        (object[key] as? [Any] ?? []).compactMap { OrbitInspectDecode.number(["v": $0], "v") }
    }

    private static func layoutNode(_ object: [String: Any]) -> LHLayoutNode {
        LHLayoutNode(selector: OrbitInspectDecode.string(object, "sel"), nodeID: OrbitInspectDecode.integer(object, "id"),
                     snippet: OrbitInspectDecode.string(object, "snip"))
    }

    private static func decodeProbe<Record: Equatable>(
        _ object: [String: Any], _ key: String, _ make: ([String: Any]) -> Record
    ) -> LHLayoutProbe<Record> {
        guard let probe = OrbitInspectDecode.object(object, key) else { return LHLayoutProbe() }
        return LHLayoutProbe(candidates: OrbitInspectDecode.integer(probe, "n"),
                             records: OrbitInspectDecode.objects(probe, "r").map(make),
                             matched: OrbitInspectDecode.integer(probe, "m"))
    }
}
