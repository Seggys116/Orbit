import UIKit
import WebKit

// briefly parks pages in the window behind the browser: a web view that stays in its window needs no repaint when shown.
@MainActor
final class PageParking {
    static let shared = PageParking()

    // devices below 8 gb keep the tighter park limit to avoid webcontent jetsam
    static let capacity = ProcessInfo.processInfo.physicalMemory >= 7 * 1024 * 1024 * 1024 ? 6 : 3
    static let grace: Duration = .seconds(15)

    private struct Entry {
        weak var tab: WebTab?
        var expiry: Task<Void, Never>
    }

    private var entries: [TabID: Entry] = [:]
    private var order: [TabID] = []
    private var lots: [ObjectIdentifier: PageParkingView] = [:]

    // moves a page behind the browser without it leaving the window. `size` is the page area it will be shown in.
    func park(_ tab: WebTab, in window: UIWindow?, size: CGSize? = nil) {
        let webView = tab.webView
        guard let window = window ?? webView.window, UIApplication.shared.applicationState == .active else { return }
        let lot = lot(in: window)
        if webView.superview !== lot {
            let wasInWindow = webView.window === window
            let size = size ?? (webView.bounds.width > 1 ? webView.bounds.size : window.bounds.size)
            webView.transform = .identity
            webView.translatesAutoresizingMaskIntoConstraints = true
            webView.autoresizingMask = []
            lot.addSubview(webView)
            webView.frame = CGRect(origin: .zero, size: size)
            if !wasInWindow, tab.state.hasDrawnFirstFrame {
                tab.state.needsRepaint = true
                tab.awaitRepaint()
            }
        }
        entries[tab.id]?.expiry.cancel()
        order.removeAll { $0 == tab.id }
        order.append(tab.id)
        entries[tab.id] = Entry(tab: tab, expiry: Task { [weak self] in
            try? await Task.sleep(for: Self.grace, tolerance: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.release(tab.id)
        })
        while order.count > Self.capacity { release(order[0]) }
    }

    // a container has taken the page.
    func didUnpark(_ id: TabID) {
        entries.removeValue(forKey: id)?.expiry.cancel()
        order.removeAll { $0 == id }
    }

    func release(_ id: TabID) {
        guard let entry = entries[id] else { return }
        didUnpark(id)
        guard let tab = entry.tab, tab.webView.superview is PageParkingView else { return }
        tab.state.needsRepaint = tab.state.hasDrawnFirstFrame
        tab.webView.removeFromSuperview()
    }

    func releaseAll() {
        for id in order { release(id) }
    }

    private func lot(in window: UIWindow) -> PageParkingView {
        lots = lots.filter { $0.value.superview != nil }
        if let lot = lots[ObjectIdentifier(window)] { return lot }
        let lot = PageParkingView(frame: window.bounds)
        lot.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        lot.isUserInteractionEnabled = false
        lot.accessibilityElementsHidden = true
        lot.clipsToBounds = true
        window.insertSubview(lot, at: 0)
        lots[ObjectIdentifier(window)] = lot
        return lot
    }
}

final class PageParkingView: UIView {}
