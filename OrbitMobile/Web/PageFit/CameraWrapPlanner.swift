import Foundation
import FoundationModels
import OSLog

@Generable
enum CameraWrapChoiceStrategy {
    case wrapText
    case padRow
    case scrollRow
    case shiftControl
    case insetPage

    var strategy: CameraWrapStrategy {
        switch self {
        case .wrapText: .wrapText
        case .padRow: .padRow
        case .scrollRow: .scrollRow
        case .shiftControl: .shiftControl
        case .insetPage: .insetPage
        }
    }
}

@Generable
struct CameraWrapChoice {
    @Guide(description: "The index i of the camera the element sits under.")
    var cameraIndex: Int
    @Guide(description: "The index k of the element under that camera.")
    var elementIndex: Int
    @Guide(description: "How that element makes room for the camera.")
    var strategy: CameraWrapChoiceStrategy
    @Guide(description: "The space kept between the camera and the content, in pixels, such as 4px, 6px or 10px.")
    var gap: String
}

@Generable
struct CameraWrapPlan {
    @Guide(description: "One choice per element.", .maximumCount(16))
    var choices: [CameraWrapChoice]
}

nonisolated enum CameraWrapFixer {
    static let defaultGap: Double = 6

    // the facts alone pick the strategy when no model is available.
    static func strategy(for target: CameraWrapTarget) -> CameraWrapStrategy {
        if target.floating, target.controls { return .shiftControl }
        if target.isRow, target.controls { return target.scrolls || target.crowded ? .scrollRow : .padRow }
        if target.pinned, target.controls { return .padRow }
        if !target.pinned, target.isBlock, target.flows { return .wrapText }
        return .insetPage
    }

    static func decisions(for result: CameraWrapProbeResult) -> [CameraWrapDecision] {
        result.spots.flatMap { spot in
            spot.targets.map { CameraWrapDecision(index: spot.i, element: $0.k, strategy: strategy(for: $0), gap: defaultGap) }
        }
    }
}

nonisolated enum CameraWrapValidator {
    private static let gapPattern = #"^\d{1,2}(?:\.\d{1,2})?px$"#
    static let gapRange: ClosedRange<Double> = 2...16

    static func gap(from value: String) -> Double? {
        let value = value.trimmingCharacters(in: .whitespaces).lowercased()
        guard value.count <= 8, value.range(of: gapPattern, options: .regularExpression) != nil,
              let number = Double(value.dropLast(2)), gapRange.contains(number) else { return nil }
        return number
    }

    // a strategy is only accepted where the element has what it acts on.
    static func allows(_ strategy: CameraWrapStrategy, for target: CameraWrapTarget) -> Bool {
        switch strategy {
        case .insetPage:
            return true
        case .wrapText:
            return !target.pinned && target.isBlock && target.flows
        case .padRow:
            return target.controls && (target.isRow || target.pinned)
        case .scrollRow:
            return target.controls && target.isRow
        case .shiftControl:
            return target.controls && target.floating
        }
    }

    // anything refused or missing falls back to the fixer's choice for that element.
    static func validate(
        _ proposals: [(index: Int, element: Int, strategy: CameraWrapStrategy, gap: String)],
        result: CameraWrapProbeResult
    ) -> [CameraWrapDecision] {
        var targets: [CameraWrapElementID: CameraWrapTarget] = [:]
        for spot in result.spots {
            for target in spot.targets { targets[CameraWrapElementID(index: spot.i, element: target.k)] = target }
        }
        var chosen: [CameraWrapElementID: CameraWrapDecision] = [:]
        for proposal in proposals.prefix(16) {
            let id = CameraWrapElementID(index: proposal.index, element: proposal.element)
            guard let target = targets[id], chosen[id] == nil, allows(proposal.strategy, for: target) else { continue }
            let validGap = gap(from: proposal.gap) ?? CameraWrapFixer.defaultGap
            chosen[id] = CameraWrapDecision(index: id.index, element: id.element, strategy: proposal.strategy, gap: validGap)
        }
        return result.spots.flatMap { spot in
            spot.targets.map { target in
                chosen[CameraWrapElementID(index: spot.i, element: target.k)]
                    ?? CameraWrapDecision(index: spot.i, element: target.k, strategy: CameraWrapFixer.strategy(for: target), gap: CameraWrapFixer.defaultGap)
            }
        }
    }
}

nonisolated struct CameraWrapDigest: Encodable {
    struct Item: Encodable {
        let i: Int
        let side: String
        let scrolled: Bool
        let camera: CameraWrapRect
        let elements: [CameraWrapTarget]
    }

    let screenWidth: Int
    let screenHeight: Int
    let items: [Item]

    // geometry, tags and layout facts only; no page text is included.
    static func json(for result: CameraWrapProbeResult) -> String? {
        let digest = CameraWrapDigest(
            screenWidth: result.viewportWidth,
            screenHeight: result.viewportHeight,
            items: result.spots.map { Item(i: $0.i, side: $0.side.rawValue, scrolled: $0.view ?? false, camera: $0.cam, elements: $0.targets) }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(digest) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

enum CameraWrapPlanner {
    private static let logger = Logger(subsystem: "com.orbit.browser", category: "PageFit")
    private static let timeout: Duration = .seconds(8)

    private static func instructions(for result: CameraWrapProbeResult) -> String {
        """
        A phone screen of \(result.viewportWidth) by \(result.viewportHeight) CSS pixels has a camera cut-out, with \
        the status bar's time and indicators beside it, over part of a web page. You decide how each page element \
        under it makes room so nothing stays hidden and every control can still be used. You receive JSON with one \
        item per camera: its index i, its side, whether it looks at the page as scrolled now rather than at its top \
        (scrolled), its rectangle, and the elements under it, top to bottom. Each element \
        has its index k, tag, CSS display and position, whether it is pinned (fixed or sticky), whether it holds \
        controls such as links, buttons or fields, whether it holds flowing text (flows), whether it already scrolls \
        sideways (scrolls), whether its contents would no longer fit once room is made (crowded), whether it is a \
        small floating element (floating), the pixels it must give up (need), its text length and rectangle. Choose \
        one strategy per element. wrapText makes flowing text wrap around the camera, only for an element that is \
        not pinned and flows. padRow pads a header or toolbar row on the camera's side so its controls move clear, \
        for a row or pinned bar with controls that still fits. scrollRow makes a row of controls end short of the \
        camera and scroll sideways, for a row that scrolls or is crowded, such as tabs or a navigation list. \
        shiftControl moves a small floating control out from under the camera. insetPage pushes the whole page below \
        the camera, for images, video or anything else; for a scrolled item it leaves the element as it is. Give a gap between 2px and 16px. Use each pair of i and k once.
        """
    }

    // nil means the model was unavailable, failed or timed out.
    static func plan(for result: CameraWrapProbeResult) async -> [CameraWrapDecision]? {
        guard result.spots.contains(where: { !$0.targets.isEmpty }) else { return [] }
        guard let digest = CameraWrapDigest.json(for: result) else { return nil }
        do {
            let plan = try await generate(prompt: digest, instructions: instructions(for: result))
            let proposals = plan.choices.map { (index: $0.cameraIndex, element: $0.elementIndex, strategy: $0.strategy.strategy, gap: $0.gap) }
            return CameraWrapValidator.validate(proposals, result: result)
        } catch PageFitError.timedOut {
            logger.error("camera wrap model pass timed out")
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            logger.error("camera wrap model pass failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private static func generate(prompt: String, instructions: String) async throws -> CameraWrapPlan {
        let timeout = Self.timeout
        return try await withThrowingTaskGroup(of: CameraWrapPlan?.self) { group in
            group.addTask { @MainActor in
                let session = LanguageModelSession(instructions: instructions)
                return try await session.respond(to: prompt, generating: CameraWrapPlan.self).content
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let plan = first else { throw PageFitError.timedOut }
            return plan
        }
    }
}
