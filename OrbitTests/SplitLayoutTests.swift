import Foundation
import XCTest

final class SplitLayoutTests: XCTestCase {
    private struct LegacyGroup: Codable {
        var id: UUID
        var tabIDs: [TabID]
        var fractions: [Double]
        var axis: SplitGroup.Axis

        init(id: UUID = UUID(), tabIDs: [TabID], fractions: [Double], axis: SplitGroup.Axis) {
            self.id = id
            self.tabIDs = tabIDs
            self.fractions = fractions
            self.axis = axis
        }

        private enum ReleasedKeys: String, CodingKey {
            case id, tabIDs, fractions, axis
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: ReleasedKeys.self)
            id = try container.decode(UUID.self, forKey: .id)
            tabIDs = try container.decode([TabID].self, forKey: .tabIDs)
            fractions = try container.decode([Double].self, forKey: .fractions)
            axis = try container.decodeIfPresent(SplitGroup.Axis.self, forKey: .axis) ?? .horizontal
        }
    }

    private struct SeededNumbers: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    private func check(_ tree: SplitLayout, parent: SplitGroup.Axis? = nil) -> [TabID] {
        switch tree {
        case .pane(let id): return [id]
        case .stack(let axis, let children, let weights):
            XCTAssertNotEqual(axis, parent)
            XCTAssertGreaterThan(children.count, 1)
            XCTAssertEqual(children.count, weights.count)
            XCTAssertTrue(weights.allSatisfy { $0.isFinite && $0 > 0 })
            XCTAssertEqual(weights.reduce(0, +), 1, accuracy: 1e-10)
            return children.flatMap { check($0, parent: axis) }
        }
    }

    private func checkTiling(_ tree: SplitLayout, size: CGSize, gap: CGFloat) {
        let geometry = SplitGeometry(tree, size: size, dividerThickness: gap)
        let tiles = Array(geometry.frames.values) + geometry.dividers.map(\.frame)
        XCTAssertEqual(geometry.frames.count, tree.tabIDs.count)
        XCTAssertEqual(geometry.dividers.count, tree.tabIDs.count - 1)
        for (index, frame) in tiles.enumerated() {
            XCTAssertGreaterThanOrEqual(frame.minX, 0)
            XCTAssertGreaterThanOrEqual(frame.minY, 0)
            XCTAssertLessThanOrEqual(frame.maxX, size.width + 1e-7)
            XCTAssertLessThanOrEqual(frame.maxY, size.height + 1e-7)
            for other in tiles.prefix(index) {
                let overlap = frame.intersection(other)
                XCTAssertTrue(overlap.isNull || overlap.width * overlap.height < 1e-7)
            }
        }
        XCTAssertEqual(tiles.reduce(0) { $0 + $1.width * $1.height }, size.width * size.height, accuracy: 1e-6)
    }

    func testRandomEditsPreserveMembersNormalFormAndTiling() throws {
        var rng = SeededNumbers(state: 0x7755_1985)
        for _ in 0..<40 {
            var expected = Set([UUID(), UUID()])
            var group = SplitGroup(tabIDs: Array(expected))
            for _ in 0..<75 {
                let ids = group.tabIDs
                let tab = try XCTUnwrap(ids.randomElement(using: &rng))
                let direction = try XCTUnwrap(SplitDirection.allCases.randomElement(using: &rng))
                let axis = direction.orientation
                let size = CGSize(width: Int.random(in: 120...1600, using: &rng), height: Int.random(in: 120...1200, using: &rng))
                let tree = try XCTUnwrap(group.layout)
                switch Int.random(in: 0..<7, using: &rng) {
                case 0, 1:
                    let new = UUID()
                    let added = group.split(tab, adding: new, axis: axis, before: direction.insertsBefore)
                    XCTAssertEqual(added, ids.count < 4)
                    if added { expected.insert(new) }
                case 2 where ids.count > 2:
                    group.tabIDs.removeAll { $0 == tab }
                    expected.remove(tab)
                case 3:
                    group.convertStack(containing: tab, to: axis)
                case 4:
                    let geometry = SplitGeometry(tree, size: size, dividerThickness: 6)
                    let divider = try XCTUnwrap(geometry.dividers.randomElement(using: &rng))
                    group.resize(divider, by: CGFloat.random(in: -900...900, using: &rng), minimum: 0.15)
                case 5:
                    let target = try XCTUnwrap(ids.filter { $0 != tab }.randomElement(using: &rng))
                    group.rearrange(tab, beside: target, axis: axis, before: direction.insertsBefore)
                default:
                    group.move(tab, toward: direction)
                }
                let result = try XCTUnwrap(group.layout)
                let leaves = check(result)
                XCTAssertEqual(leaves, group.tabIDs)
                XCTAssertEqual(Set(leaves), expected)
                XCTAssertEqual(leaves.count, expected.count)
                XCTAssertEqual(group.fractions.reduce(0, +), 1, accuracy: 1e-10)
                checkTiling(result, size: size, gap: 0)
                checkTiling(result, size: size, gap: 6)
                XCTAssertEqual(try JSONDecoder().decode(SplitGroup.self, from: JSONEncoder().encode(group)), group)
            }
        }
    }

    func testLegacyAndMixedRoundTrips() throws {
        let (a, b, c) = (UUID(), UUID(), UUID())
        let old = LegacyGroup(tabIDs: [a, b], fractions: [0.6, 0.4], axis: .vertical)
        let data = try JSONEncoder().encode(old)
        var group = try JSONDecoder().decode(SplitGroup.self, from: data)
        XCTAssertEqual(group.layout, .stack(axis: .vertical, children: [.pane(a), .pane(b)], fractions: old.fractions))
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        document.removeValue(forKey: "axis")
        let oldest = try JSONDecoder().decode(SplitGroup.self, from: JSONSerialization.data(withJSONObject: document))
        XCTAssertEqual(oldest.axis, .horizontal)
        XCTAssertTrue(group.split(b, adding: c, axis: .horizontal, before: true))
        let mixed = try JSONEncoder().encode(group)
        let fallback = try JSONDecoder().decode(LegacyGroup.self, from: mixed)
        XCTAssertEqual(fallback.id, old.id)
        XCTAssertEqual(fallback.axis, .vertical)
        XCTAssertEqual(fallback.tabIDs, [a, c, b])
        XCTAssertEqual(fallback.fractions, [0.6, 0.2, 0.2])
        XCTAssertEqual(try JSONDecoder().decode(SplitGroup.self, from: mixed), group)
    }

    func testSyncRepairPreservesSurvivingStacksAndAuthoritativeOrder() throws {
        let (a, b, c, d, e) = (UUID(), UUID(), UUID(), UUID(), UUID())
        var group = SplitGroup(tabIDs: [a, b, c, d])
        group.apply(.grid)
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(group)) as? [String: Any])
        document["tabIDs"] = [a, c, d, e, e].map(\.uuidString)
        let repaired = try JSONDecoder().decode(SplitGroup.self, from: JSONSerialization.data(withJSONObject: document))
        XCTAssertEqual(repaired.tabIDs, [a, c, d, e])
        XCTAssertEqual(repaired.stackAxis(for: a), .vertical)
        XCTAssertEqual(repaired.stackAxis(for: d), .horizontal)
        group.tabIDs = [a, c, d]
        XCTAssertEqual(group.fractions, [0.5, 0.25, 0.25])
        group.tabIDs = [a, d, c]
        XCTAssertEqual(group.tabIDs, [a, d, c])
        XCTAssertEqual(group.stackAxis(for: d), .horizontal)
        group.tabIDs = [e, b, a, d]
        XCTAssertEqual(group.tabIDs, [e, b, a, d])
        XCTAssertEqual(check(try XCTUnwrap(group.layout)), group.tabIDs)
    }

    func testGridNeighborsAndJunctionResize() throws {
        let (a, b, c, d) = (UUID(), UUID(), UUID(), UUID())
        var group = SplitGroup(tabIDs: [a, b, c, d])
        group.apply(.grid)
        let tree = try XCTUnwrap(group.layout)
        XCTAssertEqual(tree.neighbor(of: a, toward: .bottom), c)
        XCTAssertEqual(tree.neighbor(of: c, toward: .right), d)
        XCTAssertNil(tree.neighbor(of: b, toward: .right))
        let size = CGSize(width: 1006, height: 806)
        let geometry = SplitGeometry(tree, size: size, dividerThickness: 6)
        let root = try XCTUnwrap(geometry.dividers.first { $0.path.isEmpty })
        let junction = geometry.meeting(root, at: CGPoint(x: 503, y: 403))
        XCTAssertEqual(junction.count, 3)
        XCTAssertEqual(geometry.meeting(root, at: CGPoint(x: 200, y: 403)).count, 1)
        for handle in junction {
            group.resize(handle, by: handle.axis == .horizontal ? 100 : -80, minimum: 0.15)
        }
        let moved = SplitGeometry(try XCTUnwrap(group.layout), size: size, dividerThickness: 6)
        XCTAssertEqual(moved.frames[a], CGRect(x: 0, y: 0, width: 600, height: 320))
        XCTAssertEqual(moved.frames[d], CGRect(x: 606, y: 326, width: 400, height: 480))
        group.equalizeStack(at: [0])
        let even = SplitGeometry(try XCTUnwrap(group.layout), size: size, dividerThickness: 6)
        XCTAssertEqual(even.frames[a]?.width, 500)
        XCTAssertEqual(even.frames[d], moved.frames[d])
        group.move(a, toward: .bottom)
        XCTAssertEqual(group.tabIDs, [c, b, a, d])
    }

    func testResizeClampsOnlyNeighborsAndConversionFlattensMatchingStacks() throws {
        let (a, b, c, d) = (UUID(), UUID(), UUID(), UUID())
        var group = SplitGroup(tabIDs: [a, b, c], fractions: [0.25, 0.35, 0.4])
        let geometry = SplitGeometry(try XCTUnwrap(group.layout), size: CGSize(width: 900, height: 600))
        group.resize(try XCTUnwrap(geometry.dividers.first), by: -900, minimum: 0.15)
        XCTAssertEqual(group.fractions[0], 0.15, accuracy: 1e-10)
        XCTAssertEqual(group.fractions[1], 0.45, accuracy: 1e-10)
        XCTAssertEqual(group.fractions[2], 0.4)
        XCTAssertTrue(group.split(c, adding: d, axis: .vertical, before: false))
        group.convertStack(containing: d, to: .horizontal)
        XCTAssertEqual(group.tabIDs, [a, b, c, d])
        XCTAssertTrue(try XCTUnwrap(group.layout).isFlat)
        XCTAssertEqual(Array(group.fractions.suffix(2)), [0.2, 0.2])
    }

    func testMalformedTreeIsPrunedFlattenedAndReweighted() throws {
        let (a, b, c, stale) = (UUID(), UUID(), UUID(), UUID())
        let group = SplitGroup(tabIDs: [a, b, c])
        let bad = SplitLayout.stack(axis: .horizontal, children: [
            .stack(axis: .horizontal, children: [.pane(a), .pane(b), .pane(a)], fractions: [0, 0, 0]),
            .stack(axis: .vertical, children: [.pane(c), .pane(stale)], fractions: []),
            .stack(axis: .vertical, children: [], fractions: [])
        ], fractions: [-1, 0, 2])
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(group)) as? [String: Any])
        document["layout"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(bad))
        let repaired = try JSONDecoder().decode(SplitGroup.self, from: JSONSerialization.data(withJSONObject: document))
        let tree = try XCTUnwrap(repaired.layout)
        XCTAssertEqual(check(tree), [a, b, c])
        XCTAssertTrue(tree.isFlat)
        XCTAssertEqual(repaired.fractions, [0.25, 0.25, 0.5])
    }

    func testPresetsRequireMatchingCountsAndKeepReadingOrder() throws {
        for count in 2...4 {
            let ids = (0..<count).map { _ in UUID() }
            for preset in SplitPreset.allCases {
                let expected: Bool
                switch preset {
                case .sideBySide, .stacked: expected = true
                case .oneAndTwo, .twoAndOne: expected = count == 3
                case .grid: expected = count == 4
                }
                XCTAssertEqual(preset.supports(count), expected)
                let original = SplitGroup(tabIDs: ids)
                var group = original
                group.apply(preset)
                if !expected { XCTAssertEqual(group, original) }
                XCTAssertEqual(check(try XCTUnwrap(group.layout)), ids)
            }
        }
    }
}
