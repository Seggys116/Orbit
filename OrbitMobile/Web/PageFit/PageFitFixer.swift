import Foundation

nonisolated struct PageFitCSS: Equatable, Sendable {
    var text: String
    var ruleCount: Int
    // also lay the page out at the device width by giving it the viewport tag it lacks.
    var reflows = false
    // the viewport tag is there to reflow a desktop page's text, not only to scale the page to the view.
    var reflowsText = false

    static let empty = PageFitCSS(text: "", ruleCount: 0)

    var isEmpty: Bool { text.isEmpty && !reflows }

    mutating func append(_ other: PageFitCSS) {
        text += other.text
        ruleCount += other.ruleCount
        reflows = reflows || other.reflows
        reflowsText = reflowsText || other.reflowsText
    }
}

nonisolated enum PageFitFixer {
    // selectors come from the page, so anything that could end a rule or open another is refused.
    static func isSafeSelector(_ selector: String) -> Bool {
        guard !selector.isEmpty, selector.count <= 240 else { return false }
        return selector.rangeOfCharacter(from: CharacterSet(charactersIn: "{};<\"'@/\n\r")) == nil
    }

    static func rule(selector: String, declarations: [String]) -> String {
        "\(selector){\(declarations.joined(separator: ";"))}"
    }

    static func css(for result: PageFitProbeResult) -> PageFitCSS {
        var out = PageFitCSS.empty
        if result.wantsReflow {
            // a page built for 980 px keeps fixed widths, wide images and nowrap tables that only reflow with help.
            out.reflows = true
            out.reflowsText = true
            out.text += "img,video,iframe,embed,object{max-width:100% !important;height:auto !important}"
                + "table,td,th,div,center{max-width:100% !important;box-sizing:border-box !important}"
                + "table[width],td[width],th[width]{width:auto !important}"
                + "body{overflow-wrap:break-word !important;margin-left:12px !important;margin-right:12px !important}"
            out.ruleCount += 4
        } else if result.wantsDeviceWidth {
            out.reflows = true
        }
        if result.overflowsHorizontally {
            out.text += "html,body{overflow-x:hidden !important}"
            out.ruleCount += 1
        }
        for finding in result.findings where isSafeSelector(finding.selector) {
            let declarations: [String]
            switch finding.problem {
            case .wideMedia:
                declarations = ["max-width:100% !important", "height:auto !important"]
            case .wideTable:
                declarations = ["display:block !important", "overflow-x:auto !important", "max-width:100% !important"]
            case .fixedWidthTooWide, .overflowsViewport:
                declarations = ["max-width:100% !important", "min-width:0 !important", "box-sizing:border-box !important"]
            case .narrowCentredColumn, .tallFixedHeader, .tallFixedFooter:
                continue
            }
            out.text += rule(selector: finding.selector, declarations: declarations)
            out.ruleCount += 1
        }
        return out
    }
}
