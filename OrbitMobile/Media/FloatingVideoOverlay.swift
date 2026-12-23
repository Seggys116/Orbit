import SwiftUI
import UIKit

struct FloatingVideoOverlay: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.screenGeometry) private var screen
    @Environment(\.layoutDirection) private var direction
    @Environment(\.verticalSizeClass) private var vertical
    @Environment(\.duoPosture) private var posture
    @AppStorage(MobileFloatingVideo.settingsKey, store: OrbitDefaults.standard) private var enabled = true

    var body: some View {
        GeometryReader { proxy in
            let safe = proxy.safeAreaInsets
            let size = CGSize(width: proxy.size.width + safe.leading + safe.trailing,
                              height: proxy.size.height + safe.top + safe.bottom)
            let frame = proxy.frame(in: .global)
            VideoHostView(browser: browser, geometry: layout(in: frame, size: size, safe: safe))
        }
        .onChange(of: enabled) {
            if !enabled { MobileFloatingVideo.shared.close() }
        }
    }

    private func layout(in frame: CGRect, size: CGSize, safe: EdgeInsets) -> FloatingVideoGeometry {
        let rtl = direction == .rightToLeft
        var area = CGRect(origin: .zero, size: frame.size)
        if let fold = posture.fold {
            let panes = DuoPanes<EmptyView, EmptyView>.frames(fold: fold, size: size, mirrored: rtl)
            let pane: CGRect
            switch fold.axis {
            case .sideBySide: pane = rtl ? panes.first : panes.second
            case .stacked: pane = panes.first
            }
            area = area.intersection(pane.offsetBy(dx: -frame.minX, dy: -frame.minY))
        } else if browser.usesPhoneBar {
            let temporary = browser.activeSpace.map { browser.showsTemporaryHome(in: $0, showing: browser.activeTab) } ?? false
            area.size.height -= temporary ? 122 : 64
        } else {
            let docked = SidebarBrowserView.docksByDefault(width: size.width, verticalSizeClass: vertical)
                ? !browser.isSidebarCollapsed : browser.isSidebarPresented
            let column = SideColumn.resolve(screen: screen, safe: safe, size: size, isRightToLeft: rtl)
            if docked && size.width >= BrowserRootView.sidebarMinimumWidth {
                let sidebar = min(320, max(264, size.width * 0.27))
                if !rtl { area.origin.x += sidebar }
                area.size.width -= sidebar
            } else if column != .none {
                let extra = max(0, column.width - (column.isLeading ? safe.leading : safe.trailing))
                if column.isLeading != rtl { area.origin.x += extra }
                area.size.width -= extra
            } else {
                area.origin.y += 56
                area.size.height -= 56
            }
        }
        if area.isNull || area.width < 176 || area.height < 132 { area = CGRect(origin: .zero, size: frame.size) }
        return FloatingVideoGeometry(area: area.insetBy(dx: 10, dy: 10), exclusions: screen.cameraExclusions(in: frame))
    }
}

private struct VideoHostView: UIViewRepresentable {
    var browser: MobileBrowser
    var geometry: FloatingVideoGeometry

    func makeUIView(context: Context) -> FloatingVideoHost {
        let host = FloatingVideoHost()
        host.browser = browser
        MobileFloatingVideo.shared.register(host, for: browser)
        return host
    }

    func updateUIView(_ host: FloatingVideoHost, context: Context) {
        host.geometry = geometry
    }

    static func dismantleUIView(_ host: FloatingVideoHost, coordinator: ()) {
        MobileFloatingVideo.shared.unregister(host)
    }
}

final class FloatingVideoHost: UIView {
    weak var browser: MobileBrowser?
    var geometry = FloatingVideoGeometry(area: .zero, exclusions: []) {
        didSet {
            if oldValue.area != geometry.area || oldValue.exclusions != geometry.exclusions { setNeedsLayout() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sceneChanged), name: UIScene.willDeactivateNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneChanged), name: UIScene.didActivateNotification, object: nil)
        keyboardLayoutGuide.followsUndockedKeyboard = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    @objc private func sceneChanged(_ note: Notification) {
        guard let browser, let scene = note.object as? UIScene, scene === window?.windowScene else { return }
        if note.name == UIScene.willDeactivateNotification {
            MobileFloatingVideo.shared.resign(browser)
        } else {
            MobileFloatingVideo.shared.resume(browser)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for case let player as FloatingVideoPlayer in subviews { player.reposition() }
    }

    var available: FloatingVideoGeometry {
        var result = geometry
        let keyboard = keyboardLayoutGuide.layoutFrame
        if keyboard.intersects(result.area) {
            if keyboard.width >= bounds.width * 0.9 {
                result.area.size.height = max(1, keyboard.minY - result.area.minY - 10)
            } else {
                result.exclusions.append(keyboard)
            }
        }
        return result
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        for case let player as FloatingVideoPlayer in subviews {
            guard (player.layer.presentation()?.frame ?? player.frame).contains(point) else { continue }
            if event?.type == .touches { player.interrupt() }
            return player.hitTest(player.convert(point, from: self), with: event)
        }
        return nil
    }
}
