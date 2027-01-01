import SwiftUI

/// The scroll view writes its position while it lays out, so the index must not read that or it would lay out without end.
@MainActor
@Observable
final class TopTabIndexTrack {
    struct Target: Equatable {
        let y: CGFloat
        let request: Int
    }

    var offset: CGFloat = 0 {
        didSet {
            let next = Int(max(0, offset) / TopTabIndexLayout.row)
            if next != line { line = next }
        }
    }
    private(set) var line = 0
    private(set) var target: Target?
    @ObservationIgnored private var requests = 0

    func scroll(to y: CGFloat) {
        requests += 1
        target = Target(y: y, request: requests)
    }

    // or a scroll view that comes back later would go there again
    func reached(_ reached: Target) {
        if target == reached { target = nil }
    }
}

struct TopTabIndexScroll<Content: View>: View {
    let viewport: CGFloat
    let document: CGFloat
    let dark: Bool
    let track: TopTabIndexTrack
    let freeze: TopTabLayoutFreeze
    let content: Content
    @State private var position = ScrollPosition(edge: .top)

    init(viewport: CGFloat, document: CGFloat, dark: Bool, track: TopTabIndexTrack, freeze: TopTabLayoutFreeze,
         @ViewBuilder content: () -> Content) {
        self.viewport = viewport
        self.document = document
        self.dark = dark
        self.track = track
        self.freeze = freeze
        self.content = content()
    }

    var body: some View {
        let overflow = document > viewport + 0.5
        content
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: max(viewport, document), alignment: .top)
            .topTabRowLive { plain in
                ScrollView(.vertical) { plain }
                    .scrollIndicators(.never)
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollPosition($position)
                    .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, next in
                        track.offset = next
                        if position.isPositionedByUser && freeze.isFrozen { freeze.reset() }
                    }
                    .topTabAutoScroll(axis: .vertical) { direction in
                        scroll(to: track.offset + CGFloat(direction) * 36)
                    }
            }
            .frame(height: viewport, alignment: .top)
            .clipped()
            .overlay(alignment: .trailing) {
                if overflow {
                    TopTabIndexTrackScroller(track: track, viewport: viewport, document: document, dark: dark, move: scroll)
                        .offset(x: TopTabIndexLayout.inset)
                }
            }
            .onChange(of: track.target, initial: true) { _, target in
                guard let target else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { position.scrollTo(y: target.y) }
                track.reached(target)
            }
    }

    private func scroll(to y: CGFloat) {
        freeze.reset()
        position.scrollTo(y: max(0, min(y, document - viewport)))
    }
}

private struct TopTabIndexTrackScroller: View {
    let track: TopTabIndexTrack
    let viewport: CGFloat
    let document: CGFloat
    let dark: Bool
    let move: (CGFloat) -> Void

    var body: some View {
        SidebarInteractiveSurface {
            TopTabIndexScroller(offset: track.offset, viewport: viewport, document: document, dark: dark, move: move)
        }
        .frame(width: OrbitScrollerMetrics.thickness, height: viewport)
    }
}

private struct TopTabIndexScroller: NSViewRepresentable {
    let offset: CGFloat
    let viewport: CGFloat
    let document: CGFloat
    let dark: Bool
    let move: (CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> OrbitScroller {
        let scroller = OrbitScroller(frame: CGRect(x: 0, y: 0, width: OrbitScrollerMetrics.thickness, height: viewport))
        scroller.scrollerStyle = .legacy
        scroller.target = context.coordinator
        scroller.action = #selector(Coordinator.changed(_:))
        return scroller
    }

    func updateNSView(_ scroller: OrbitScroller, context: Context) {
        context.coordinator.owner = self
        scroller.knobStyle = dark ? .light : .dark
        scroller.knobProportion = viewport / document
        scroller.doubleValue = Double(offset / (document - viewport))
        scroller.isEnabled = true
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: OrbitScroller, context: Context) -> CGSize? {
        CGSize(width: OrbitScrollerMetrics.thickness, height: viewport)
    }

    @MainActor
    final class Coordinator: NSObject {
        var owner: TopTabIndexScroller
        init(_ owner: TopTabIndexScroller) { self.owner = owner }

        @objc func changed(_ scroller: NSScroller) {
            switch scroller.hitPart {
            case .decrementPage: owner.move(owner.offset - owner.viewport)
            case .incrementPage: owner.move(owner.offset + owner.viewport)
            case .decrementLine: owner.move(owner.offset - 36)
            case .incrementLine: owner.move(owner.offset + 36)
            default: owner.move(CGFloat(scroller.doubleValue) * (owner.document - owner.viewport))
            }
        }
    }
}
