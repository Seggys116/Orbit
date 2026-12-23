import UIKit
import WebKit

final class FloatingVideoPlayer: UIView, UIGestureRecognizerDelegate {
    private let web: WKWebView
    private let pageOrigin: CGPoint
    private let surface = UIView()
    private let crop = UIView()
    private let controls = FloatingVideoControls()
    private let handle = UIButton(type: .system)
    private var video: CGRect
    private var corner = FloatingVideoGeometry.Corner(right: true, bottom: true)
    private var preferredWidth: CGFloat
    private var tucked = false
    private var inactive = false
    private var moving = false
    private var animator: UIViewPropertyAnimator?
    private var host: FloatingVideoHost? { superview as? FloatingVideoHost }

    init(webView: WKWebView, rect: CGRect, host: FloatingVideoHost) {
        web = webView
        video = rect
        pageOrigin = webView.convert(.zero, to: host)
        let width = host.bounds.width
        preferredWidth = host.traitCollection.userInterfaceIdiom == .pad ? min(420, max(320, width * 0.4)) : width * 0.55
        super.init(frame: .zero)
        accessibilityIdentifier = "FloatingVideo"
        accessibilityLabel = "Show video controls"
        accessibilityTraits = .button
        controls.visibilityChanged = { [weak self] visible in
            guard let self else { return }
            self.isAccessibilityElement = !visible && !self.tucked
        }
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 5)
        layer.shadowOpacity = 0.32
        layer.shadowRadius = 14
        surface.backgroundColor = .black
        surface.layer.cornerCurve = .continuous
        surface.layer.cornerRadius = 18
        surface.clipsToBounds = true
        addSubview(surface)
        crop.isUserInteractionEnabled = false
        crop.accessibilityElementsHidden = true
        crop.clipsToBounds = true
        surface.addSubview(crop)
        surface.addSubview(controls)
        handle.tintColor = .white
        handle.backgroundColor = .darkGray
        handle.isPointerInteractionEnabled = true
        handle.accessibilityLabel = "Show floating video"
        handle.addAction(UIAction { [weak self] _ in self?.restore() }, for: .touchUpInside)
        handle.isHidden = true
        surface.addSubview(handle)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(drag))
        pan.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(resize))
        let tap = UITapGestureRecognizer(target: self, action: #selector(toggle))
        let double = UITapGestureRecognizer(target: self, action: #selector(skip))
        double.numberOfTapsRequired = 2
        tap.require(toFail: double)
        for gesture in [pan, pinch, tap, double] as [UIGestureRecognizer] {
            gesture.delegate = self
            addGestureRecognizer(gesture)
        }
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover)))
        host.addSubview(self)
        web.translatesAutoresizingMaskIntoConstraints = true
        web.autoresizingMask = []
        crop.addSubview(web)
        reposition()
        layoutIfNeeded()
        alpha = 0
        UIView.animate(withDuration: 0.18) { self.alpha = 1 }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    private func size(in geometry: FloatingVideoGeometry) -> CGSize {
        if tucked { return CGSize(width: 44, height: 80) }
        return geometry.size(width: preferredWidth, aspect: video.width / video.height)
    }

    func reposition() {
        guard !moving, animator == nil, let geometry = host?.available, !geometry.area.isEmpty else { return }
        frame = geometry.frame(size: size(in: geometry), at: corner)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        surface.frame = bounds
        handle.frame = bounds
        controls.frame = bounds
        guard !tucked, web.superview === crop else { return }
        let transform = FloatingVideoGeometry.transform(from: video, to: bounds)
        crop.frame = video.applying(transform)
        web.transform = CGAffineTransform(scaleX: transform.a, y: transform.d)
        web.center = CGPoint(x: (web.bounds.midX - video.minX) * transform.a,
                             y: (web.bounds.midY - video.minY) * transform.d)
    }

    func update(_ playback: PictureInPicturePlayback, rect: CGRect?) {
        if let rect, rect != video {
            video = rect
            reposition()
            setNeedsLayout()
        }
        controls.update(playback)
    }

    func deactivate() {
        inactive = true
        controls.hide()
        controls.isHidden = true
    }

    func activate() {
        guard inactive else { return }
        inactive = false
        controls.isHidden = tucked
        if !tucked { controls.show() }
    }

    func releasePage(returning: Bool) {
        controls.hide()
        interrupt()
        if web.superview === crop { web.removeFromSuperview() }
        web.transform = .identity
        if returning && !tucked { animateReturn() }
        removeFromSuperview()
    }

    private func animateReturn() {
        if MobileMotion.reduceMotion {
            web.alpha = 0
            UIView.animate(withDuration: 0.22) { self.web.alpha = 1 }
            return
        }
        let target = crop.convert(crop.bounds, to: superview).offsetBy(dx: -pageOrigin.x, dy: -pageOrigin.y)
        let start = FloatingVideoGeometry.transform(from: video, to: target)
        let midpoint = CGPoint(x: web.bounds.midX, y: web.bounds.midY)
        let center = midpoint.applying(start)
        let transform = CGAffineTransform(translationX: center.x - midpoint.x, y: center.y - midpoint.y)
            .scaledBy(x: start.a, y: start.d)
        let mask = CALayer()
        mask.backgroundColor = UIColor.black.cgColor
        mask.frame = video
        mask.cornerRadius = 18 / max(start.a, 0.01)
        web.layer.mask = mask
        web.transform = transform
        UIView.animate(withDuration: 0.38, delay: 0, usingSpringWithDamping: 0.92, initialSpringVelocity: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.web.transform = .identity
            mask.frame = self.web.bounds
            mask.cornerRadius = 0
        } completion: { _ in
            if self.web.layer.mask === mask { self.web.layer.mask = nil }
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer is UIPinchGestureRecognizer { return !tucked }
        if tucked { return gestureRecognizer is UIPanGestureRecognizer }
        var view = touch.view
        while let current = view, current !== self {
            if current is UIControl { return false }
            view = current.superview
        }
        return true
    }

    func interrupt() {
        guard let animator else { return }
        let position = layer.presentation()?.frame ?? frame
        animator.stopAnimation(true)
        self.animator = nil
        frame = position
        alpha = 1
    }

    @objc private func drag(_ pan: UIPanGestureRecognizer) {
        guard let host else { return }
        let geometry = host.available
        switch pan.state {
        case .began:
            interrupt()
            moving = true
            if tucked {
                let origin = frame
                showHandle(false)
                bounds.size = size(in: geometry)
                center = CGPoint(x: corner.right ? origin.maxX - bounds.midX : origin.minX + bounds.midX, y: origin.midY)
            }
            controls.hide()
            fallthrough
        case .changed:
            let offset = pan.translation(in: host)
            center.x += offset.x
            center.y += offset.y
            pan.setTranslation(.zero, in: host)
        case .ended, .cancelled, .failed:
            let velocity = pan.velocity(in: host)
            let edge = geometry.area
            corner = geometry.corner(center: center, velocity: velocity)
            let beyond = corner.right ? frame.maxX - edge.maxX : edge.minX - frame.minX
            let outward = corner.right ? velocity.x : -velocity.x
            if pan.state == .ended, beyond > bounds.width * 0.48 || (beyond > 4 && outward > 850) {
                showHandle(true)
            }
            moving = false
            settle(velocity)
        default: break
        }
    }

    @objc private func resize(_ pinch: UIPinchGestureRecognizer) {
        guard let geometry = host?.available else { return }
        switch pinch.state {
        case .began:
            interrupt()
            moving = true
            controls.hide()
        case .changed:
            preferredWidth = bounds.width * pinch.scale
            bounds.size = size(in: geometry)
            preferredWidth = bounds.width
            pinch.scale = 1
        case .ended, .cancelled, .failed:
            corner = geometry.corner(center: center, velocity: .zero)
            moving = false
            settle(.zero)
        default: break
        }
    }

    private func showHandle(_ show: Bool) {
        tucked = show
        isAccessibilityElement = !show
        handle.isHidden = !show
        controls.isHidden = show || inactive
        handle.setImage(UIImage(systemName: corner.right ? "chevron.left" : "chevron.right"), for: .normal)
        setNeedsLayout()
    }

    private func restore() {
        interrupt()
        showHandle(false)
        settle(.zero)
        controls.show()
    }

    private func settle(_ velocity: CGPoint) {
        guard let geometry = host?.available else { return }
        let target = geometry.frame(size: size(in: geometry), at: corner)
        if MobileMotion.reduceMotion {
            frame = target
            alpha = 0
            UIView.animate(withDuration: 0.18) { self.alpha = 1 }
            return
        }
        func relative(_ speed: CGFloat, _ distance: CGFloat) -> CGFloat {
            abs(distance) < 1 ? 0 : min(16, max(-16, speed / distance))
        }
        let initial = CGVector(dx: relative(velocity.x, target.midX - center.x),
                               dy: relative(velocity.y, target.midY - center.y))
        let timing = UISpringTimingParameters(dampingRatio: 0.87, initialVelocity: initial)
        let spring = UIViewPropertyAnimator(duration: 0.38, timingParameters: timing)
        spring.isUserInteractionEnabled = true
        spring.addAnimations { [weak self] in
            self?.frame = target
            self?.layoutIfNeeded()
        }
        spring.addCompletion { [weak self] _ in
            self?.animator = nil
            self?.reposition()
        }
        animator = spring
        spring.startAnimation()
    }

    @objc private func toggle() { controls.toggle() }

    override func accessibilityActivate() -> Bool {
        controls.show()
        return true
    }

    @objc private func hover(_ hover: UIHoverGestureRecognizer) {
        guard !tucked else { return }
        if hover.state == .began { controls.hovering = true }
        if hover.state == .ended || hover.state == .cancelled { controls.hovering = false }
    }

    @objc private func skip(_ tap: UITapGestureRecognizer) {
        let x = tap.location(in: self).x / bounds.width
        guard x < 1 / 3 || x > 2 / 3 else { toggle(); return }
        let forward = x > 0.5
        MobileFloatingVideo.shared.command("seekBy", value: forward ? 10 : -10)
        let ripple = UIImageView(image: UIImage(systemName: forward ? "goforward.10" : "gobackward.10"))
        ripple.tintColor = .white
        ripple.contentMode = .center
        ripple.backgroundColor = UIColor.black.withAlphaComponent(0.52)
        ripple.layer.cornerRadius = 25
        ripple.clipsToBounds = true
        ripple.frame.size = CGSize(width: 50, height: 50)
        ripple.center = CGPoint(x: (forward ? 0.8 : 0.2) * bounds.width, y: bounds.midY)
        surface.addSubview(ripple)
        UIView.animate(withDuration: 0.45, delay: 0.05, options: .curveEaseOut) {
            if !MobileMotion.reduceMotion { ripple.transform = CGAffineTransform(scaleX: 1.4, y: 1.4) }
            ripple.alpha = 0
        } completion: { _ in ripple.removeFromSuperview() }
    }
}
