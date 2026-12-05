import Foundation
import FoundationModels
import OSLog

@Generable
enum CameraWrapChoiceStrategy {
    case wrapText
    case padRow
    case insetPage

    var strategy: CameraWrapStrategy {
        switch self {
        case .wrapText: .wrapText
        case .padRow: .padRow
        case .insetPage: .insetPage
        }
    }
}

@Generable
struct CameraWrapChoice {
    @Guide(description: "The index i of the camera this choice is for.")
    var cameraIndex: Int
    @Guide(description: "How the page makes room for that camera.")
    var strategy: CameraWrapChoiceStrategy
    @Guide(description: "The space kept between the camera and the content, in pixels, such as 4px, 6px or 10px.")
    var gap: String
}

@Generable
struct CameraWrapPlan {
    @Guide(description: "One choice per camera.", .maximumCount(4))
    var choices: [CameraWrapChoice]
}

nonisolated enum CameraWrapFixer {
    static let defaultGap: Double = 6

    // the facts alone pick the strategy when no model is available.
    static func strategy(for spot: CameraWrapSpot) -> CameraWrapStrategy {
        guard let target = spot.target else { return .insetPage }
        if target.isRow, target.controls { return .padRow }
        if !target.pinned, target.isBlock, target.flows { return .wrapText }
        return .insetPage
    }

    static func decisions(for result: CameraWrapProbeResult) -> [CameraWrapDecision] {
        result.spots.map { CameraWrapDecision(index: $0.i, strategy: strategy(for: $0), gap: defaultGap) }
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

    // a strategy is only accepted where the page has what it acts on.
    static func allows(_ strategy: CameraWrapStrategy, for spot: CameraWrapSpot) -> Bool {
        switch strategy {
        case .insetPage:
            return true
        case .wrapText:
            guard let target = spot.target else { return false }
            return !target.pinned && target.isBlock && target.flows
        case .padRow:
            guard let target = spot.target else { return false }
            return target.controls && (target.isRow || target.pinned)
        }
    }

    // anything refused or missing falls back to the fixer's choice for that camera.
    static func validate(
        _ proposals: [(index: Int, strategy: CameraWrapStrategy, gap: String)],
        result: CameraWrapProbeResult
    ) -> [CameraWrapDecision] {
        let spots = Dictionary(result.spots.map { ($0.i, $0) }, uniquingKeysWith: { first, _ in first })
        var chosen: [Int: CameraWrapDecision] = [:]
        for proposal in proposals.prefix(4) {
            guard let spot = spots[proposal.index], chosen[proposal.index] == nil,
                  allows(proposal.strategy, for: spot) else { continue }
            let validGap = gap(from: proposal.gap) ?? CameraWrapFixer.defaultGap
            chosen[proposal.index] = CameraWrapDecision(index: proposal.index, strategy: proposal.strategy, gap: validGap)
        }
        return result.spots.map { spot in
            chosen[spot.i] ?? CameraWrapDecision(index: spot.i, strategy: CameraWrapFixer.strategy(for: spot), gap: CameraWrapFixer.defaultGap)
        }
    }
}

nonisolated struct CameraWrapDigest: Encodable {
    struct Item: Encodable {
        let i: Int
        let side: String
        let camera: CameraWrapRect
        let element: CameraWrapTarget?
    }

    let screenWidth: Int
    let screenHeight: Int
    let items: [Item]

    // geometry, tags and layout facts only; no page text is included.
    static func json(for result: CameraWrapProbeResult) -> String? {
        let digest = CameraWrapDigest(
            screenWidth: result.viewportWidth,
            screenHeight: result.viewportHeight,
            items: result.spots.map { Item(i: $0.i, side: $0.side.rawValue, camera: $0.cam, element: $0.target) }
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
        A phone screen of \(result.viewportWidth) by \(result.viewportHeight) CSS pixels has a camera cut-out over \
        part of a web page. You decide how the page makes room so the camera hides nothing. You receive JSON with \
        one item per camera: its index i, its side, its rectangle, and the page element under it with its tag, CSS \
        display, position, whether it is pinned (fixed or sticky), whether it holds controls such as links, buttons \
        or fields, whether it holds flowing text (flows), its text length and rectangle; element is null when \
        nothing is under the camera. Choose one strategy per camera. wrapText makes flowing text wrap around the \
        camera, only for an element that is not pinned and flows. padRow pads a header or toolbar row on the \
        camera's side so its controls move clear of the camera, for a flex, grid or table row or a pinned bar that has \
        controls. insetPage pushes the whole page below the camera, for anything else such as images, video, a bar \
        without controls or nothing. Give a gap between 2px and 16px. Use each index i once.
        """
    }

    // nil means the model was unavailable, failed or timed out.
    static func plan(for result: CameraWrapProbeResult) async -> [CameraWrapDecision]? {
        guard !result.spots.isEmpty else { return [] }
        guard let digest = CameraWrapDigest.json(for: result) else { return nil }
        do {
            let plan = try await generate(prompt: digest, instructions: instructions(for: result))
            let proposals = plan.choices.map { (index: $0.cameraIndex, strategy: $0.strategy.strategy, gap: $0.gap) }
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
