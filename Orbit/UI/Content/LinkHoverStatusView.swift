import SwiftUI

// Must be mounted as a real NSView above the engine's own — SwiftUI overlays draw beneath a hosted NSView.
@MainActor
@Observable
final class LinkHoverStatus {

    static let shared = LinkHoverStatus()

    init() {}

    @Observable
    final class PageLink {
        var url: URL?
        var evictions = 0
    }

    @ObservationIgnored private var links: [UUID: PageLink] = [:]
    private var linksAdded = 0

    func url(forContents contentsID: UUID) -> URL? {
        guard let link = links[contentsID] else {
            _ = linksAdded
            return nil
        }
        _ = link.evictions
        return link.url
    }

    func report(_ url: URL?, forContents contentsID: UUID) {
        if let link = links[contentsID] {
            if link.url != url { link.url = url }
            return
        }
        guard let url else { return }
        let link = PageLink()
        link.url = url
        links[contentsID] = link
        linksAdded += 1
    }

    func forget(contentsID: UUID) {
        guard let link = links.removeValue(forKey: contentsID) else { return }
        link.url = nil
        link.evictions += 1
    }

    #if DEBUG
    var _test_trackedPages: Int { links.count }
    #endif
}

struct LinkHoverStatusView: View {
    var contentsID: UUID

    @State private var status = LinkHoverStatus.shared

    private let maximumWidthFraction: CGFloat = 0.6

    var body: some View {
        GeometryReader { proxy in
            if let text = displayText {
                Text(text)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(maxWidth: proxy.size.width * maximumWidthFraction, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: OrbitRadius.sm))
                    .overlay(RoundedRectangle(cornerRadius: OrbitRadius.sm).strokeBorder(.white.opacity(0.08)))
                    .padding(.leading, 8)
                    .padding(.bottom, 8)
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottomLeading)
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .orbitAnimation(OrbitMotion.quick, value: displayText)
    }

    private var displayText: String? {
        LinkHoverStatusText.text(for: status.url(forContents: contentsID))
    }
}

enum LinkHoverStatusText {
    static func text(for url: URL?) -> String? {
        guard let url else { return nil }
        let scheme = url.scheme?.lowercased()
        guard scheme == "http" || scheme == "https" else { return nil }
        return url.absoluteString
    }
}
