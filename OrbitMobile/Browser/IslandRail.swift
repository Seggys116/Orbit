import SwiftUI

// an iphone in landscape: the dynamic island grows along its column into one black capsule carrying the controls,
// the sidebar above the island and the page actions below it, centred on the island so it grows evenly both ways.
// it reads as the island itself expanding: the same black, the island's own rounding, springing open from the
// island's size. the address stays on the page's own pill.
struct IslandRail: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.screenGeometry) private var screen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var space: Space
    var width: CGFloat
    var edge: HorizontalEdge
    var onToggleSidebar: () -> Void

    static let buttonSize: CGFloat = 44
    private static let capsuleWidth: CGFloat = 46
    private static let gap: CGFloat = 6

    @State private var isOpen = false

    var body: some View {
        // sized by the column it is given, never by the window, so it cannot stretch the row it sits in.
        GeometryReader { proxy in
            content(height: proxy.size.height, top: proxy.frame(in: .global).minY)
        }
        .frame(width: width)
        .onAppear {
            guard !isOpen else { return }
            if reduceMotion {
                isOpen = true
            } else {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.78).delay(0.05)) { isOpen = true }
            }
        }
    }

    private func content(height: CGFloat, top: CGFloat) -> some View {
        let island = islandFrame(height: height, top: top)
        let reach = Self.buttonSize + Self.gap
        let capsuleHeight = isOpen ? island.height + 2 * reach : island.height
        let centreY = island.midY
        return ZStack {
            Capsule(style: .continuous)
                .fill(.black)
                .frame(width: isOpen ? Self.capsuleWidth : island.width, height: capsuleHeight)
                .position(x: island.midX, y: centreY)
            VStack(spacing: 0) {
                Button(action: onToggleSidebar) {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: Self.buttonSize, height: Self.buttonSize)
                        .contentShape(.circle)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Show Sidebar")
                Color.clear.frame(height: island.height + 2 * Self.gap)
                RailActionsButton(tab: browser.activeTab, inIsland: true)
            }
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
            .frame(width: Self.capsuleWidth)
            .position(x: island.midX, y: island.midY)
            .opacity(isOpen ? 1 : 0)
            .scaleEffect(isOpen ? 1 : 0.6, anchor: .center)
        }
        .frame(width: width, height: height)
    }

    // the island in this column's coordinates: as the os reports it where it can, else where every island iphone
    // puts it in landscape, centred on the screen's height near the edge.
    // the island itself: centred where the os reports the cut-out, but never larger than the island hardware, since
    // the reported region can include room around it.
    private func islandFrame(height: CGFloat, top: CGFloat) -> CGRect {
        let reported = screen.landscapeIsland(onLeading: edge == .leading, fallbackHeight: height + top)
        let size = CGSize(width: min(reported.width, Self.islandSize.width), height: min(reported.height, Self.islandSize.height))
        let midX = edge == .leading ? reported.midX : reported.midX - (screen.windowSize.width - width)
        return CGRect(x: midX - size.width / 2, y: reported.midY - top - size.height / 2, width: size.width, height: size.height)
    }

    private static let islandSize = CGSize(width: 37, height: 126)
}
