import SwiftUI

struct TopTabIndexLayout: Equatable {
    struct Content: Equatable {
        var today: Int
        var bookmarks: Bool
        var favorites: Int = 0
        var pinned: Int = 0
        var player = false
        var expanded = false

        var favoritesHeight: CGFloat {
            let lines = (favorites + 3) / 4
            return lines == 0 ? 0 : 26 + 4 + CGFloat(lines) * 55 - 6 + 15
        }

        var leadingHeight: CGFloat {
            (bookmarks ? favoritesHeight + 26 + CGFloat(pinned) * 36 : 0) + (player ? 80 : 0)
        }
    }

    static let row: CGFloat = 36
    static let gap: CGFloat = 17
    /// Beside each list. The scroll bar stands in it, so that nothing moves over when there is one.
    static let inset: CGFloat = 10
    let size: CGSize
    let columns: Int
    let compact: Bool
    let leadingWidth: CGFloat
    let capacity: Int
    let slots: Int
    let pinnedSlots: Int
    let header: CGFloat
    let footer: CGFloat
    let listHeight: CGFloat
    let leadingHeight: CGFloat
    let prefix: CGFloat
    let documentHeight: CGFloat

    var bodyHeight: CGFloat { max(0, size.height - header - footer - 21) }
    var overflow: Bool { documentHeight > listHeight + 0.5 }
    var columnWidth: CGFloat {
        max(0, (size.width - leadingWidth - 2 * Self.inset - (columns > 1 ? Self.gap : 0)) / CGFloat(columns))
    }

    init(available: CGSize, content: Content, frozen: TopTabLayoutFreeze.Snapshot? = nil) {
        let limit = min(available.height, 509)
        compact = available.width < 650 || (available.width <= 760 && limit <= 430 && (content.today > 8 || (frozen?.slots ?? 0) > 8))
        let two = !compact && available.width >= (content.bookmarks ? 900 : 702) && content.today > 10
        columns = compact ? 1 : (frozen?.columns ?? (two ? 2 : 1))
        let width = min(available.width, frozen?.width ?? (columns > 1 ? 1000 : 702))
        leadingWidth = !compact && (content.bookmarks || content.player) ? 242 : 0
        header = compact ? 46 : 56
        footer = compact ? 40 : 46
        let player: CGFloat = content.player ? 80 : 0
        prefix = !compact ? 0 : player + (content.bookmarks ? 30 + (content.expanded ? content.leadingHeight - player : 0) : 0)
        slots = max(frozen?.slots ?? 0, content.today)
        pinnedSlots = content.pinned
        let rows = min(10, max(1, (slots + columns - 1) / columns))
        let leading = compact ? 0 : content.leadingHeight
        let ideal = max(leading, prefix + 26 + CGFloat(rows) * Self.row) + header + footer + 21
        let height = min(limit, frozen?.height ?? max(ideal, 252))
        size = CGSize(width: width, height: height)
        let body = max(0, height - header - footer - 21)
        leadingHeight = max(0, body - (content.player ? 80 : 0))
        listHeight = max(0, body - (compact ? 0 : 26))
        capacity = max(1, min(rows, Int(max(0, body - 26) / Self.row)))
        let page = columns * capacity
        let lines = (slots / page) * capacity + min(capacity, slots % page)
        documentHeight = CGFloat(lines) * Self.row + (compact ? prefix + 26 : 0)
    }

    static let spare = 2

    func builds(_ index: Int, scrolledTo line: Int) -> Bool {
        let top = CGFloat(line) * Self.row
        let y = todayY(index)
        let spare = CGFloat(Self.spare) * Self.row
        return y + Self.row > top - spare && y < top + Self.row + listHeight + spare
    }

    // fill a screen down the left, then down the right, before the next screen
    func location(_ index: Int) -> (column: Int, row: Int) {
        let page = capacity * columns
        return (index % page / capacity, index / page * capacity + index % capacity)
    }

    func horizontal(from index: Int, by delta: Int, count: Int) -> Int? {
        let next = location(index).column + delta
        guard next >= 0, next < columns else { return nil }
        let start = index - index % capacity + delta * capacity
        guard start < count else { return nil }
        return min(start + index % capacity, count - 1)
    }

    func todayY(_ index: Int) -> CGFloat {
        CGFloat(location(index).row) * Self.row + (compact ? prefix + 26 : 0)
    }

    /// The first and last tab at least half in view, numbered from one. Headings have no number.
    func numbers(at offset: CGFloat, tabs: [Bool]) -> ClosedRange<Int>? {
        let shown = tabs.indices.filter { index in
            let middle = todayY(index) + Self.row / 2
            return tabs[index] && middle >= offset && middle <= offset + listHeight
        }
        guard let first = shown.first, let last = shown.last else { return nil }
        let before = tabs[..<first].count { $0 }
        return before + 1...before + tabs[first...last].count { $0 }
    }

    static func reveal(_ y: CGFloat, height: CGFloat = row, offset: CGFloat, viewport: CGFloat, document: CGFloat) -> CGFloat {
        min(max(0, document - viewport), max(0, min(y, max(offset, y + height - viewport))))
    }
}

struct TopTabIndexSizing: Layout {
    let content: TopTabIndexLayout.Content
    let frozen: TopTabLayoutFreeze.Snapshot?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        TopTabIndexLayout(available: proposal.replacingUnspecifiedDimensions(by: CGSize(width: 1000, height: 509)),
                          content: content, frozen: frozen).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews { view.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size)) }
    }
}

/// Today, down the left and then the right. One layout for both, so a tab that changes column stays the same view.
struct TopTabIndexColumns: Layout {
    let layout: TopTabIndexLayout

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let columns = CGFloat(layout.columns)
        let rows = subviews.indices.map { layout.location($0).row + 1 }.max() ?? 0
        return CGSize(width: columns * layout.columnWidth + (columns - 1) * TopTabIndexLayout.gap, height: CGFloat(rows) * TopTabIndexLayout.row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, view) in subviews.enumerated() {
            let place = layout.location(index)
            view.place(at: CGPoint(x: bounds.minX + CGFloat(place.column) * (layout.columnWidth + TopTabIndexLayout.gap),
                                   y: bounds.minY + CGFloat(place.row) * TopTabIndexLayout.row),
                       proposal: ProposedViewSize(width: layout.columnWidth, height: TopTabIndexLayout.row))
        }
    }
}
