import CoreGraphics
import Foundation

nonisolated public indirect enum SplitLayout: Hashable, Codable, Sendable {
    case pane(TabID)
    case stack(axis: SplitGroup.Axis, children: [SplitLayout], fractions: [Double])

    var tabIDs: [TabID] {
        switch self {
        case .pane(let id): [id]
        case .stack(_, let children, _): children.flatMap(\.tabIDs)
        }
    }

    var axis: SplitGroup.Axis? {
        guard case .stack(let axis, _, _) = self else { return nil }
        return axis
    }

    var paneFractions: [Double] {
        switch self {
        case .pane: return [1]
        case .stack(_, let children, let fractions):
            return zip(children, fractions).flatMap { child, fraction in
                child.paneFractions.map { $0 * fraction }
            }
        }
    }

    private static func weights(_ values: [Double], count: Int) -> [Double] {
        let sum = values.reduce(0, +)
        guard count > 0, values.count == count, sum.isFinite, values.allSatisfy({ $0 > 0 }) else {
            return Array(repeating: 1 / Double(max(count, 1)), count: count)
        }
        if abs(sum - 1) < 1e-14 { return values }
        return values.map { max(.leastNormalMagnitude, $0 / sum) }
    }

    private static func joined(_ axis: SplitGroup.Axis, _ children: [SplitLayout], _ weights: [Double]) -> SplitLayout? {
        guard children.count > 1 else { return children.first }
        var nodes: [SplitLayout] = []
        var shares: [Double] = []
        for (child, weight) in zip(children, Self.weights(weights, count: children.count)) {
            if case .stack(axis, let nested, let fractions) = child {
                nodes += nested
                shares += fractions.map { $0 * weight }
            } else {
                nodes.append(child)
                shares.append(weight)
            }
        }
        return .stack(axis: axis, children: nodes, fractions: Self.weights(shares, count: nodes.count))
    }

    private func keeping(_ allowed: inout Set<TabID>) -> SplitLayout? {
        switch self {
        case .pane(let id):
            return allowed.remove(id) == nil ? nil : self
        case .stack(let axis, let children, let fractions):
            var nodes: [SplitLayout] = []
            var shares: [Double] = []
            for (child, weight) in zip(children, Self.weights(fractions, count: children.count)) {
                if let kept = child.keeping(&allowed) {
                    nodes.append(kept)
                    shares.append(weight)
                }
            }
            return Self.joined(axis, nodes, shares)
        }
    }

    static func reconciled(_ tree: SplitLayout?, with ids: [TabID], axis: SplitGroup.Axis, fractions: [Double]? = nil) -> SplitLayout? {
        var allowed = Set<TabID>()
        let ordered = ids.filter { allowed.insert($0).inserted }
        guard var result = tree?.keeping(&allowed) else {
            return joined(axis, ordered.map(Self.pane), fractions ?? [])
        }
        let known = ordered.filter { !allowed.contains($0) }
        if known != result.tabIDs {
            let mapping = Dictionary(uniqueKeysWithValues: zip(result.tabIDs, known))
            let oldWeights = Dictionary(uniqueKeysWithValues: zip(result.tabIDs, result.paneFractions))
            result = result.replacingIDs(mapping)
            if result.isFlat { result = result.weighted(by: oldWeights) }
        }
        for (index, tab) in ordered.enumerated() where allowed.contains(tab) {
            let target = index > 0 ? ordered[index - 1] : known[0]
            result = result.inserting(tab, beside: target, axis: result.parent(of: target)?.axis ?? axis, before: index == 0)
        }
        return result
    }

    var isFlat: Bool {
        guard case .stack(_, let children, _) = self else { return true }
        return children.allSatisfy { $0.axis == nil }
    }

    func weighted(by weights: [TabID: Double]) -> SplitLayout {
        guard case .stack(let axis, let children, _) = self else { return self }
        let shares = children.map { $0.tabIDs.reduce(0) { $0 + (weights[$1] ?? 0) } }
        return .stack(axis: axis, children: children.map { $0.weighted(by: weights) },
                      fractions: Self.weights(shares, count: children.count))
    }

    func parent(of tab: TabID) -> (path: [Int], axis: SplitGroup.Axis, index: Int)? {
        guard case .stack(let axis, let children, _) = self else { return nil }
        for (index, child) in children.enumerated() {
            if child == .pane(tab) { return ([], axis, index) }
            if let parent = child.parent(of: tab) {
                return ([index] + parent.path, parent.axis, parent.index)
            }
        }
        return nil
    }

    private func editing(_ path: ArraySlice<Int>, _ change: (inout SplitGroup.Axis, inout [SplitLayout], inout [Double]) -> Void) -> SplitLayout {
        guard case .stack(var axis, var children, var fractions) = self else { return self }
        if let index = path.first {
            guard children.indices.contains(index) else { return self }
            children[index] = children[index].editing(path.dropFirst(), change)
        } else {
            change(&axis, &children, &fractions)
        }
        return Self.joined(axis, children, fractions) ?? self
    }

    func convertingStack(at path: [Int], to newAxis: SplitGroup.Axis) -> SplitLayout {
        editing(path[...]) { axis, _, _ in axis = newAxis }
    }

    func equalizing(at path: [Int]) -> SplitLayout {
        editing(path[...]) { _, _, weights in weights = [] }
    }

    func resizing(_ divider: SplitGeometry.Divider, by delta: CGFloat, minimum: Double) -> SplitLayout {
        guard divider.available > 0, delta.isFinite else { return self }
        return editing(divider.path[...]) { axis, _, fractions in
            let index = divider.index
            guard axis == divider.axis, fractions.indices.contains(index), fractions.indices.contains(index + 1) else { return }
            let span = fractions[index] + fractions[index + 1]
            let limit = min(span / 2, max(minimum, .ulpOfOne))
            let first = min(span - limit, max(limit, fractions[index] + Double(delta / divider.available)))
            fractions[index] = first
            fractions[index + 1] = span - first
        }
    }

    func inserting(_ tab: TabID, beside target: TabID, axis: SplitGroup.Axis, before: Bool) -> SplitLayout {
        let pair = before ? [Self.pane(tab), .pane(target)] : [.pane(target), .pane(tab)]
        let split = Self.stack(axis: axis, children: pair, fractions: [0.5, 0.5])
        guard let parent = parent(of: target) else { return self == .pane(target) ? split : self }
        return editing(parent.path[...]) { _, children, _ in children[parent.index] = split }
    }

    private func replacingIDs(_ mapping: [TabID: TabID]) -> SplitLayout {
        switch self {
        case .pane(let id): .pane(mapping[id] ?? id)
        case .stack(let axis, let children, let weights):
            .stack(axis: axis, children: children.map { $0.replacingIDs(mapping) }, fractions: weights)
        }
    }

    func swapping(_ tab: TabID, _ other: TabID) -> SplitLayout {
        guard let a = parent(of: tab), let b = parent(of: other) else { return self }
        guard a.path == b.path else { return replacingIDs([tab: other, other: tab]) }
        return editing(a.path[...]) { _, children, weights in
            children.swapAt(a.index, b.index)
            weights.swapAt(a.index, b.index)
        }
    }

    func rearranging(_ tab: TabID, beside target: TabID, axis: SplitGroup.Axis, before: Bool) -> SplitLayout {
        guard let source = parent(of: tab), let destination = parent(of: target) else { return self }
        if source.path == destination.path, source.axis == axis {
            let index = destination.index + (before ? 0 : 1) - (source.index < destination.index ? 1 : 0)
            return editing(source.path[...]) { _, children, weights in
                children.insert(children.remove(at: source.index), at: index)
                weights.insert(weights.remove(at: source.index), at: index)
            }
        }
        var remaining = Set(tabIDs)
        remaining.remove(tab)
        guard let pruned = keeping(&remaining) else { return self }
        return pruned.inserting(tab, beside: target, axis: axis, before: before)
    }
}

nonisolated enum SplitDirection: CaseIterable, Sendable {
    case left, right, top, bottom

    var orientation: SplitGroup.Axis {
        switch self {
        case .left, .right: .horizontal
        case .top, .bottom: .vertical
        }
    }

    var insertsBefore: Bool { self == .left || self == .top }
}

nonisolated enum SplitPreset: CaseIterable, Sendable {
    case sideBySide, stacked, oneAndTwo, twoAndOne, grid

    func supports(_ count: Int) -> Bool {
        switch self {
        case .sideBySide, .stacked: (2...SplitGroup.maximumPanes).contains(count)
        case .oneAndTwo, .twoAndOne: count == 3
        case .grid: count == 4
        }
    }

    func layout(for ids: [TabID]) -> SplitLayout? {
        guard supports(ids.count) else { return nil }
        let panes = ids.map(SplitLayout.pane)
        func pair(_ axis: SplitGroup.Axis, _ a: SplitLayout, _ b: SplitLayout) -> SplitLayout {
            .stack(axis: axis, children: [a, b], fractions: [0.5, 0.5])
        }
        switch self {
        case .sideBySide, .stacked:
            return .stack(axis: self == .stacked ? .vertical : .horizontal, children: panes,
                          fractions: Array(repeating: 1 / Double(ids.count), count: ids.count))
        case .oneAndTwo:
            return pair(.horizontal, panes[0], pair(.vertical, panes[1], panes[2]))
        case .twoAndOne:
            return pair(.horizontal, pair(.vertical, panes[0], panes[1]), panes[2])
        case .grid:
            return pair(.vertical, pair(.horizontal, panes[0], panes[1]), pair(.horizontal, panes[2], panes[3]))
        }
    }
}

nonisolated struct SplitGeometry {
    struct Divider: Identifiable {
        let path: [Int]
        let index: Int
        let axis: SplitGroup.Axis
        let frame: CGRect
        let available: CGFloat

        var id: [Int] { path + [index] }
    }

    private(set) var frames: [TabID: CGRect] = [:]
    private(set) var dividers: [Divider] = []

    init(_ layout: SplitLayout, size: CGSize, dividerThickness: CGFloat = 0) {
        place(layout, in: CGRect(origin: .zero, size: size), path: [], thickness: dividerThickness)
    }

    private mutating func place(_ layout: SplitLayout, in frame: CGRect, path: [Int], thickness: CGFloat) {
        switch layout {
        case .pane(let tab):
            frames[tab] = frame
        case .stack(let axis, let children, let weights):
            let horizontal = axis == .horizontal
            let length = horizontal ? frame.width : frame.height
            let count = CGFloat(children.count - 1)
            let gap = min(thickness, length / max(1, count))
            let available = max(0, length - gap * count)
            var start = horizontal ? frame.minX : frame.minY
            let end = horizontal ? frame.maxX : frame.maxY
            func slice(_ origin: CGFloat, _ extent: CGFloat) -> CGRect {
                horizontal ? CGRect(x: origin, y: frame.minY, width: extent, height: frame.height)
                           : CGRect(x: frame.minX, y: origin, width: frame.width, height: extent)
            }
            for (index, child) in children.enumerated() {
                let last = index == children.count - 1
                let extent = last ? max(0, end - start) : available * weights[index]
                place(child, in: slice(start, extent), path: path + [index], thickness: thickness)
                if !last {
                    start += extent
                    dividers.append(Divider(path: path, index: index, axis: axis,
                                            frame: slice(start, gap), available: available))
                    start += gap
                }
            }
        }
    }

    func meeting(_ divider: Divider, at point: CGPoint) -> [Divider] {
        let tolerance = max(4, min(divider.frame.width, divider.frame.height))
        let nearby = dividers.filter { $0.frame.insetBy(dx: -tolerance, dy: -tolerance).contains(point) }
        guard nearby.contains(where: { $0.axis != divider.axis }) else { return [divider] }
        return nearby
    }
}

nonisolated extension SplitLayout {
    func neighbor(of tab: TabID, toward direction: SplitDirection) -> TabID? {
        let frames = SplitGeometry(self, size: CGSize(width: 1, height: 1)).frames
        guard let origin = frames[tab] else { return nil }
        let horizontal = direction.orientation == .horizontal
        var best: (id: TabID, overlap: CGFloat, distance: CGFloat)?
        for id in tabIDs where id != tab {
            guard let other = frames[id] else { continue }
            let gap: CGFloat
            switch direction {
            case .left: gap = origin.minX - other.maxX
            case .right: gap = other.minX - origin.maxX
            case .top: gap = origin.minY - other.maxY
            case .bottom: gap = other.minY - origin.maxY
            }
            guard abs(gap) < 1e-9 else { continue }
            let overlap = horizontal
                ? min(origin.maxY, other.maxY) - max(origin.minY, other.minY)
                : min(origin.maxX, other.maxX) - max(origin.minX, other.minX)
            guard overlap > 1e-9 else { continue }
            let distance = horizontal ? abs(origin.midY - other.midY) : abs(origin.midX - other.midX)
            if let best, (overlap, -distance) <= (best.overlap, -best.distance) { continue }
            best = (id, overlap, distance)
        }
        return best?.id
    }
}
