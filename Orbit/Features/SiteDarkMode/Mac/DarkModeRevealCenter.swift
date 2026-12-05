import AppKit
import Observation
import SwiftUI

// the effect that plays when someone turns Dark Mode on or off for the page they are looking at. the page wipes itself
// in a view transition, so nothing is captured; this only owns the metallic rim drawn over the page while it runs.
@MainActor
@Observable
final class DarkModeRevealCenter {
    static let shared = DarkModeRevealCenter()

    enum Origin {
        case center
        case topTrailing
    }

    struct Reveal: Identifiable {
        let id = UUID()
        let origin: Origin
    }

    // the rim is taken down at the latest after this, whatever happens to the animation.
    static let safetyTimeout: Duration = .seconds(2)
    private static let toolbarCornerInset: CGFloat = 40

    private(set) var reveals: [TabID: Reveal] = [:]

    init() {}

    // `origin` is where the effect starts: the middle of the page from the menu, the toolbar corner from site controls.
    func toggle(tabID: TabID, env: AppEnvironment, origin: Origin) {
        guard let url = env.tab(tabID)?.url, let contents = env.webContents[tabID] else { return }
        discard(tabID)
        let size = contents.view.bounds.size
        let fraction = Self.fraction(for: origin, in: size)
        // the rim starts when the page reports that its own wipe is about to start; any other outcome shows no rim
        let reveal = SiteDarkModeRuntime.Reveal(contents: contents, originX: fraction.x, originY: fraction.y) { [weak self] outcome in
            guard outcome == "transition" else { return }
            self?.start(tabID: tabID, origin: origin)
        }
        SiteDarkModeRuntime.shared.toggle(for: url, session: contents.session, reveal: reveal)
    }

    private func start(tabID: TabID, origin: Origin) {
        let started = Reveal(origin: origin)
        reveals[tabID] = started
        Task { [weak self] in
            try? await Task.sleep(for: Self.safetyTimeout)
            self?.finish(tabID: tabID, revealID: started.id)
        }
    }

    func finish(tabID: TabID, revealID: UUID) {
        guard reveals[tabID]?.id == revealID else { return }
        reveals[tabID] = nil
    }

    func discard(_ tabID: TabID) {
        reveals[tabID] = nil
    }

    // the origin as fractions of the page's viewport, the form the page's own wipe takes.
    static func fraction(for origin: Origin, in size: CGSize) -> CGPoint {
        guard size.width > 0, size.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        switch origin {
        case .center: return CGPoint(x: 0.5, y: 0.5)
        case .topTrailing: return CGPoint(x: max(size.width - toolbarCornerInset, 0) / size.width, y: 0)
        }
    }
}

// sits over one pane's page, under the reader; it never takes a click.
struct DarkModeRevealHost: View {
    var tab: Tab

    var body: some View {
        let center = DarkModeRevealCenter.shared
        ZStack {
            if let reveal = center.reveals[tab.id] {
                GeometryReader { proxy in
                    DarkModeRevealOverlay(
                        origin: Self.point(for: reveal.origin, in: proxy.size),
                        onFinished: { center.finish(tabID: tab.id, revealID: reveal.id) }
                    )
                }
                .id(reveal.id)
            }
        }
        .allowsHitTesting(false)
    }

    private static func point(for origin: DarkModeRevealCenter.Origin, in size: CGSize) -> CGPoint {
        let fraction = DarkModeRevealCenter.fraction(for: origin, in: size)
        return CGPoint(x: size.width * fraction.x, y: size.height * fraction.y)
    }
}
