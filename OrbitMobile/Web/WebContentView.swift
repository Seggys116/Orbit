import SwiftUI
import UIKit
import WebKit

// hosts whichever WKWebView belongs to the shown tab; switching tabs swaps the child view, it never reloads a page.
struct WebContentView: UIViewRepresentable {
    var webTab: WebTab
    var obscuredInsets: EdgeInsets
    // camera cut-outs over the page, in this view's coordinate space, in points; the page is refitted around them.
    var cameraExclusions: [CGRect] = []

    func makeUIView(context: Context) -> WebContainerView {
        WebContainerView()
    }

    func updateUIView(_ container: WebContainerView, context: Context) {
        container.webTab = webTab
        container.show(webTab.webView)
        container.onWidthChange = { [weak webTab] in
            guard let webTab else { return }
            PageFitCoordinator.shared.viewportDidChange(webTab)
            CameraWrapCoordinator.shared.viewportDidChange(webTab)
            webTab.sampleTopColor()
        }
        webTab.setBaseContentInsets(UIEdgeInsets(
            top: obscuredInsets.top,
            left: obscuredInsets.leading,
            bottom: obscuredInsets.bottom,
            right: obscuredInsets.trailing
        ))
        CameraWrapCoordinator.shared.setExclusions(cameraExclusions, baseTopInset: obscuredInsets.top, for: webTab)
    }
}

final class WebContainerView: UIView, UIGestureRecognizerDelegate {
    private weak var current: WKWebView?
    private weak var standIn: UIView?
    weak var webTab: WebTab?
    private var lastWidth: CGFloat = 0
    var onWidthChange: (() -> Void)?

    // a swipe that starts this close to either side of the page goes back (from the left) or forward (from the
    // right), the page following the finger over a dimmed backdrop.
    private static let edgeZone: CGFloat = 24
    private let edgePan = UIPanGestureRecognizer()
    private let backdrop = UIView()
    private var swipeDirection: CGFloat = 0
    private var swipeToken = 0
    private let feedback = UIImpactFeedbackGenerator(style: .light)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backdrop.backgroundColor = UIColor.black.withAlphaComponent(0.18)
        backdrop.alpha = 0
        backdrop.isUserInteractionEnabled = false
        edgePan.delegate = self
        edgePan.maximumNumberOfTouches = 1
        edgePan.addTarget(self, action: #selector(edgePanned(_:)))
        addGestureRecognizer(edgePan)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: edge swipe

    private func isLeftToRight() -> Bool { effectiveUserInterfaceLayoutDirection == .leftToRight }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard recognizer === edgePan, let webView = current else { return super.gestureRecognizerShouldBegin(recognizer) }
        let start = edgePan.location(in: self).x - edgePan.translation(in: self).x
        let velocity = edgePan.velocity(in: self)
        guard abs(velocity.x) > abs(velocity.y) * 1.2 else { return false }
        if start <= Self.edgeZone, velocity.x > 0 {
            return isLeftToRight() ? webView.canGoBack : webView.canGoForward
        }
        if start >= bounds.width - Self.edgeZone, velocity.x < 0 {
            return isLeftToRight() ? webView.canGoForward : webView.canGoBack
        }
        return false
    }

    // the page's own scrolling waits for the edge swipe to fail, which it does at once away from the edges.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        recognizer === edgePan && other.view is UIScrollView
    }

    @objc private func edgePanned(_ pan: UIPanGestureRecognizer) {
        guard let webView = current else { return }
        let dx = pan.translation(in: self).x
        switch pan.state {
        case .began:
            // the side it started from sets the direction; the first movement can still read zero.
            let start = pan.location(in: self).x - dx
            swipeDirection = start <= bounds.width / 2 ? 1 : -1
            swipeToken = webTab?.beginHistorySwipe(back: (swipeDirection > 0) == isLeftToRight()) ?? 0
            insertSubview(backdrop, belowSubview: webView)
            backdrop.frame = bounds
            feedback.prepare()
        case .changed:
            let travel = swipeDirection > 0 ? max(dx, 0) : min(dx, 0)
            webView.transform = CGAffineTransform(translationX: travel, y: 0)
            backdrop.alpha = 1 - min(abs(travel) / max(bounds.width, 1), 1)
            webTab?.moveHistorySwipe(abs(travel) / max(bounds.width, 1))
        case .ended, .cancelled, .failed:
            let travel = webView.transform.tx
            let velocity = pan.velocity(in: self).x
            let committed = pan.state == .ended
                && (abs(travel) > bounds.width * 0.33 || (abs(velocity) > 500 && velocity.sign == travel.sign))
                && travel != 0
            if committed {
                feedback.impactOccurred()
                let goesBack = (swipeDirection > 0) == isLeftToRight()
                let token = swipeToken
                guard let swipingTab = webTab else { return }
                swipingTab.releaseHistorySwipe(committed: true, duration: 0.22)
                UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut]) {
                    webView.transform = CGAffineTransform(translationX: self.swipeDirection * self.bounds.width, y: 0)
                    self.backdrop.alpha = 0
                } completion: { _ in
                    guard self.current === webView, webView.superview === self, self.window != nil,
                          swipingTab.isLive, swipingTab.registry?.isOnScreen(swipingTab.id) == true else {
                        // a view reparented into the floating player owns its own scale transform
                        if webView.superview === self || webView.superview == nil {
                            webView.transform = .identity
                        }
                        swipingTab.landHistorySwipe(committed: false, token: token)
                        self.backdrop.removeFromSuperview()
                        return
                    }
                    swipingTab.landHistorySwipe(committed: true, token: token)
                    if goesBack { webView.goBack() } else { webView.goForward() }
                    webView.alpha = 0
                    webView.transform = .identity
                    UIView.animate(withDuration: 0.2, delay: 0.05) { webView.alpha = 1 }
                    self.backdrop.removeFromSuperview()
                }
            } else {
                let token = swipeToken
                webTab?.releaseHistorySwipe(committed: false, duration: 0.28)
                UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0) {
                    webView.transform = .identity
                    self.backdrop.alpha = 0
                } completion: { _ in
                    self.webTab?.landHistorySwipe(committed: false, token: token)
                    self.backdrop.removeFromSuperview()
                }
            }
        default:
            break
        }
    }

    // folding, unfolding, rotating and resizing an ipad window all land here.
    override func layoutSubviews() {
        super.layoutSubviews()
        guard abs(bounds.width - lastWidth) > 0.5 else { return }
        let hadWidth = lastWidth > 0
        lastWidth = bounds.width
        if hadWidth { onWidthChange?() }
    }

    func leaveStandIn() {
        guard let webView = current, webView.superview === self, let picture = webView.snapshotView(afterScreenUpdates: false) else { return }
        picture.frame = webView.frame
        picture.isUserInteractionEnabled = false
        insertSubview(picture, belowSubview: webView)
        standIn?.removeFromSuperview()
        standIn = picture
        current = nil
    }

    // the page stays live here while the switch away from it is still drawn, and is parked only as this container goes.
    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil, let window { park(in: window) }
    }

    private func park(in window: UIWindow) {
        guard let webTab, current === webTab.webView, webTab.webView.superview === self, webTab.isLive else { return }
        PageParking.shared.park(webTab, in: window)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, let webTab, webTab.webView.superview !== self, current === webTab.webView {
            adopt(webTab.webView)
            return
        }
        guard let webTab, webTab.webView.superview === self else { return }
        if window == nil {
            webTab.state.needsRepaint = webTab.state.hasDrawnFirstFrame
        } else if webTab.state.hasDrawnFirstFrame {
            webTab.awaitRepaint()
        }
    }

    func show(_ webView: WKWebView) {
        guard current !== webView else { return }
        // a container on its way out is still updated; it must not take the page back from the floating player.
        if let webTab, MobileFloatingVideo.shared.isFloating(webTab.id), webTab.registry?.isOnScreen(webTab.id) != true { return }
        if current?.superview === self { current?.removeFromSuperview() }
        current = webView
        webTab?.willShow()
        if window != nil || webView.window == nil { adopt(webView) }
    }

    private func adopt(_ webView: WKWebView) {
        let staysInWindow = webView.window != nil && webView.window === window
        if let id = webTab?.id { PageParking.shared.didUnpark(id) }
        webView.transform = .identity
        webView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(webView)
        standIn?.removeFromSuperview()
        standIn = nil
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
            webView.topAnchor.constraint(equalTo: topAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        if !staysInWindow, window != nil, let webTab {
            webTab.state.needsRepaint = webTab.state.hasDrawnFirstFrame
            if webTab.state.hasDrawnFirstFrame { webTab.awaitRepaint() }
        }
    }
}

extension WebTab {
    // two animation frames inside the page: layout and composite have committed for display.
    private static let repaintScript = """
    await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r())));
    """

    func awaitRepaint() {
        guard state.needsRepaint else { return }
        state.repaintGeneration += 1
        let generation = state.repaintGeneration
        let finish = { [weak self] in
            guard let self, state.repaintGeneration == generation, webView.window != nil else { return }
            state.repaintGeneration += 1
            state.needsRepaint = false
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await webView.callAsyncJavaScript(Self.repaintScript, contentWorld: .world(name: "OrbitChrome"))
                finish()
            } catch {
                // a page that cannot run the check is uncovered by the timeout below instead.
            }
        }
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            finish()
        }
    }
}
