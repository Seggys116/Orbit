import AppKit

/// The controls over the floating video. They show while the pointer is over the window and nothing here runs otherwise.
@MainActor
final class PictureInPictureControls: NSView {
    enum Command: Equatable {
        case play, pause, close, returnToTab, previousTrack, nextTrack
        case skip(Double)
        case seek(Double)
        case rate(Double)
        case mute(Bool)
    }

    var onCommand: ((Command) -> Void)?
    var isUserInteractionStopped = false { didSet { if isUserInteractionStopped { setShown(false) } } }
    var title = "" { didSet { if title != oldValue { titleLabel.stringValue = title } } }
    var playback = PictureInPicturePlayback() { didSet { if playback != oldValue { refresh() } } }

    /// Muting silences the whole tab, which a video in an embedded frame does not report about itself.
    var isTabMuted = false { didSet { if isTabMuted != oldValue { refresh() } } }
    var isMuted: Bool { isTabMuted || playback.isMuted }

    static let skipInterval = 10.0
    private static let rates: [Double] = [1, 1.25, 1.5, 1.75, 2, 0.5, 0.75]
    private static let idleDelay: TimeInterval = 2.5

    private(set) var isShown = false
    private let shade = CAGradientLayer()
    let closeButton = PictureInPictureButton(symbol: "xmark", label: "Close", diameter: 28)
    let returnButton = PictureInPictureButton(symbol: "pip.exit", label: "Back to Tab", diameter: 28)
    let previousButton = PictureInPictureButton(symbol: "backward.end.fill", label: "Previous", diameter: 32)
    let backButton = PictureInPictureButton(symbol: "gobackward.10", label: "Back 10 Seconds", diameter: 42)
    let playButton = PictureInPictureButton(symbol: "pause.fill", label: "Pause", diameter: 54)
    let forwardButton = PictureInPictureButton(symbol: "goforward.10", label: "Forward 10 Seconds", diameter: 42)
    let nextButton = PictureInPictureButton(symbol: "forward.end.fill", label: "Next", diameter: 32)
    let muteButton = PictureInPictureButton(symbol: "speaker.wave.2.fill", label: "Mute", diameter: 26)
    let rateButton = PictureInPictureButton(text: "1×", label: "Playback Speed", diameter: 26)
    let scrubber = PictureInPictureScrubber()
    private let titleLabel = PictureInPictureControls.label(.systemFont(ofSize: 12, weight: .semibold), .center)
    private let elapsedLabel = PictureInPictureControls.label(.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .left)
    private let remainingLabel = PictureInPictureControls.label(.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .right)
    private let spinner = NSProgressIndicator()
    private var hasPrevious = false
    private var hasNext = false
    private var clock: Timer?
    private var idle: Timer?
    var isClockRunning: Bool { clock != nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        alphaValue = 0
        shade.colors = [0.62, 0.22, 0.22, 0.7].map { NSColor.black.withAlphaComponent($0).cgColor }
        shade.locations = [0, 0.3, 0.6, 1]
        layer?.addSublayer(shade)
        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.appearance = NSAppearance(named: .darkAqua)
        spinner.isDisplayedWhenStopped = false
        let views: [NSView] = [
            titleLabel, elapsedLabel, remainingLabel, scrubber, closeButton, returnButton, previousButton, backButton,
            playButton, forwardButton, nextButton, muteButton, rateButton, spinner,
        ]
        views.forEach(addSubview)
        closeButton.action = { [weak self] in self?.onCommand?(.close) }
        returnButton.action = { [weak self] in self?.onCommand?(.returnToTab) }
        previousButton.action = { [weak self] in self?.onCommand?(.previousTrack) }
        nextButton.action = { [weak self] in self?.onCommand?(.nextTrack) }
        backButton.action = { [weak self] in self?.skip(-Self.skipInterval) }
        forwardButton.action = { [weak self] in self?.skip(Self.skipInterval) }
        playButton.action = { [weak self] in self?.togglePlay() }
        muteButton.action = { [weak self] in
            guard let self else { return }
            onCommand?(.mute(!isMuted))
        }
        rateButton.action = { [weak self] in
            guard let self else { return }
            let index = Self.rates.firstIndex { abs($0 - self.playback.rate) < 0.01 } ?? 0
            onCommand?(.rate(Self.rates[(index + 1) % Self.rates.count]))
        }
        scrubber.onSeek = { [weak self] time in self?.seek(to: time) }
        scrubber.onScrubbing = { [weak self] time in self?.elapsedLabel.stringValue = self?.elapsedText(at: time) ?? "" }
        scrubber.onScrubEnd = { [weak self] in
            guard let self else { return }
            isPointerInside ? wake() : setShown(false)
        }
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self
        ))
        setAccessibilityElement(false)
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private static func label(_ font: NSFont, _ alignment: NSTextAlignment) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = font
        label.textColor = .white
        label.alignment = alignment
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    func setTracks(previous: Bool, next: Bool) {
        guard previous != hasPrevious || next != hasNext else { return }
        (hasPrevious, hasNext) = (previous, next)
        needsLayout = true
    }

    // MARK: Commands

    private func togglePlay() {
        let plays = playback.isPaused || playback.hasEnded
        settle { $0.isPaused = !plays; $0.hasEnded = false }
        onCommand?(plays ? .play : .pause)
    }

    private func skip(_ seconds: Double) {
        settle { state in
            let target = state.time + seconds
            state.time = state.span.map { min(max(target, $0.lowerBound), $0.upperBound) } ?? max(0, target)
        }
        onCommand?(.skip(seconds))
        wake()
    }

    private func seek(to time: Double) {
        settle { $0.time = time }
        onCommand?(.seek(time))
    }

    /// Shows a command's result at once; the page's own report follows and has the last word.
    private func settle(_ change: (inout PictureInPicturePlayback) -> Void) {
        var next = playback
        let now = Date()
        next.time = playback.time(at: now)
        next.reportedAt = now
        change(&next)
        playback = next
    }

    // MARK: Drawing state

    private func refresh() {
        let plays = playback.isPaused || playback.hasEnded
        playButton.set(symbol: playback.hasEnded ? "arrow.counterclockwise" : plays ? "play.fill" : "pause.fill", label: plays ? "Play" : "Pause")
        muteButton.set(symbol: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", label: isMuted ? "Unmute" : "Mute")
        rateButton.set(text: "\(playback.rate.formatted(.number.precision(.fractionLength(0...2))))×")
        playback.isWaiting ? spinner.startAnimation(nil) : spinner.stopAnimation(nil)
        playButton.isHidden = playback.isWaiting
        scrubber.span = playback.span
        updateTime()
        updateClock()
        needsLayout = true
    }

    private func updateTime() {
        let time = playback.time(at: Date())
        scrubber.time = time
        guard !scrubber.isScrubbing else { return }
        elapsedLabel.stringValue = elapsedText(at: time)
        remainingLabel.stringValue = playback.duration.map { "-" + PictureInPicturePlayback.clock($0 - time) } ?? (playback.isLive ? "LIVE" : "")
    }

    private func elapsedText(at time: Double) -> String {
        guard playback.duration == nil, let span = playback.span else { return PictureInPicturePlayback.clock(time) }
        return "-" + PictureInPicturePlayback.clock(span.upperBound - time)
    }

    private func updateClock() {
        let runs = isShown && !playback.isPaused && !playback.hasEnded && !playback.isWaiting
        guard runs != (clock != nil) else { return }
        clock?.invalidate()
        clock = nil
        guard runs else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.updateTime() } }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
    }

    func stop() {
        [clock, idle].forEach { $0?.invalidate() }
        clock = nil
        idle = nil
        spinner.stopAnimation(nil)
    }

    // MARK: Showing on hover

    func setShown(_ shown: Bool) {
        guard shown != isShown, !(shown && isUserInteractionStopped) else { return }
        isShown = shown
        if shown { updateTime() }
        updateClock()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = shown ? 0.14 : 0.22
            animator().alphaValue = shown ? 1 : 0
        }
    }

    /// The controls leave a resting pointer alone while the video plays, unless it rests on one of them.
    private func wake() {
        setShown(true)
        idle?.invalidate()
        let timer = Timer(timeInterval: Self.idleDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.playback.isPaused, !self.scrubber.isScrubbing, !self.isPointerOverAControl else { return }
                self.setShown(false)
            }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        idle = timer
    }

    private var isPointerInside: Bool {
        window.map { bounds.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false
    }

    private var isPointerOverAControl: Bool {
        guard let window else { return false }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return subviews.contains { !$0.isHidden && ($0 is PictureInPictureButton || $0 is PictureInPictureScrubber) && $0.frame.contains(point) }
    }

    override func mouseEntered(with event: NSEvent) { wake() }

    override func mouseMoved(with event: NSEvent) {
        wake()
        cursor(at: convert(event.locationInWindow, from: nil)).set()
    }

    override func mouseExited(with event: NSEvent) {
        idle?.invalidate()
        idle = nil
        NSCursor.arrow.set()
        if !scrubber.isScrubbing, drag == nil { setShown(false) }
    }

    // MARK: Moving and resizing

    private enum Drag {
        case move(offset: NSPoint)
        case resize(keeping: PictureInPicturePanel.Corner, horizontal: Bool)
    }

    private var drag: Drag?
    private var samples: [(time: TimeInterval, point: NSPoint)] = []
    private static let edge: CGFloat = 7
    private static let cornerReach: CGFloat = 18

    private struct Edges {
        var left = false, right = false, top = false, bottom = false
        var isEmpty: Bool { !(left || right || top || bottom) }
    }

    private func edges(at point: NSPoint) -> Edges {
        var found = Edges(
            left: point.x < Self.edge, right: point.x > bounds.width - Self.edge,
            top: point.y > bounds.height - Self.edge, bottom: point.y < Self.edge
        )
        guard !found.isEmpty else { return found }
        if found.top || found.bottom {
            found.left = found.left || point.x < Self.cornerReach
            found.right = found.right || point.x > bounds.width - Self.cornerReach
        }
        if found.left || found.right {
            found.top = found.top || point.y > bounds.height - Self.cornerReach
            found.bottom = found.bottom || point.y < Self.cornerReach
        }
        return found
    }

    private func cursor(at point: NSPoint) -> NSCursor {
        let edges = edges(at: point)
        guard !edges.isEmpty else { return .arrow }
        let position: NSCursor.FrameResizePosition = switch (edges.left, edges.right, edges.top, edges.bottom) {
        case (true, _, true, _): .topLeft
        case (_, true, true, _): .topRight
        case (true, _, _, true): .bottomLeft
        case (_, true, _, true): .bottomRight
        case (true, _, _, _): .left
        case (_, true, _, _): .right
        case (_, _, true, _): .top
        default: .bottom
        }
        return .frameResize(position: position, directions: .all)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard !isUserInteractionStopped else { return }
        if event.clickCount == 2 {
            onCommand?(.returnToTab)
            return
        }
        let edges = edges(at: convert(event.locationInWindow, from: nil))
        samples = []
        if edges.isEmpty {
            drag = .move(offset: event.locationInWindow)
        } else {
            let keepsLeft = edges.right || !edges.left
            let keepsTop = edges.bottom || !edges.top
            let corner: PictureInPicturePanel.Corner = keepsTop ? (keepsLeft ? .topLeft : .topRight) : (keepsLeft ? .bottomLeft : .bottomRight)
            drag = .resize(keeping: corner, horizontal: edges.left || edges.right)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let panel = window as? PictureInPicturePanel, let drag else { return }
        let mouse = NSEvent.mouseLocation
        switch drag {
        case .move(let offset):
            samples = samples.filter { event.timestamp - $0.time < 0.1 } + [(event.timestamp, mouse)]
            panel.setFrameOrigin(NSPoint(x: mouse.x - offset.x, y: mouse.y - offset.y))
        case .resize(let corner, let horizontal):
            let width = horizontal
                ? (corner.isLeft ? mouse.x - panel.frame.minX : panel.frame.maxX - mouse.x)
                : (corner.isTop ? panel.frame.maxY - mouse.y : mouse.y - panel.frame.minY) * panel.aspect
            panel.resize(toWidth: width, keeping: corner)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let panel = window as? PictureInPicturePanel, let ended = drag else { return }
        drag = nil
        if case .move = ended, let first = samples.first, let last = samples.last {
            let elapsed = max(last.time - first.time, 0.001)
            let isStill = event.timestamp - last.time > 0.08 || samples.count < 2
            panel.settle(velocity: isStill ? .zero : CGVector(dx: (last.point.x - first.point.x) / elapsed, dy: (last.point.y - first.point.y) / elapsed))
        } else if case .resize = ended {
            panel.remember()
        }
        if !bounds.contains(convert(event.locationInWindow, from: nil)) { setShown(false) }
    }

    override func magnify(with event: NSEvent) {
        guard let panel = window as? PictureInPicturePanel, let visible = panel.screen?.visibleFrame else { return }
        panel.resize(toWidth: panel.frame.width * (1 + event.magnification), keeping: .nearest(to: panel.frame, in: visible))
        if event.phase == .ended { panel.remember() }
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade.frame = bounds
        CATransaction.commit()
        let (width, height) = (bounds.width, bounds.height)
        let isSmall = width < 330 || height < 170
        let inset: CGFloat = 10

        closeButton.setFrameOrigin(NSPoint(x: inset, y: height - inset - closeButton.frame.height))
        returnButton.setFrameOrigin(NSPoint(x: width - inset - returnButton.frame.width, y: height - inset - returnButton.frame.height))
        let titleInset = inset * 2 + closeButton.frame.width
        titleLabel.frame = NSRect(x: titleInset, y: height - inset - 22, width: max(0, width - titleInset * 2), height: 16)

        let showsTracks = !isSmall
        previousButton.isHidden = !(showsTracks && hasPrevious)
        nextButton.isHidden = !(showsTracks && hasNext)
        let gap: CGFloat = isSmall ? 14 : 22
        let middle = NSPoint(x: width / 2, y: height / 2 + (isSmall ? 0 : 4))
        func centre(_ view: NSView, _ x: CGFloat) {
            view.setFrameOrigin(NSPoint(x: (x - view.frame.width / 2).rounded(), y: (middle.y - view.frame.height / 2).rounded()))
        }
        centre(playButton, middle.x)
        spinner.setFrameSize(NSSize(width: 32, height: 32))
        centre(spinner, middle.x)
        let reach = playButton.frame.width / 2 + gap + backButton.frame.width / 2
        centre(backButton, middle.x - reach)
        centre(forwardButton, middle.x + reach)
        let outer = reach + backButton.frame.width / 2 + gap * 0.8 + previousButton.frame.width / 2
        centre(previousButton, middle.x - outer)
        centre(nextButton, middle.x + outer)

        let hasSpan = playback.span != nil
        scrubber.isHidden = !hasSpan
        scrubber.frame = NSRect(x: inset, y: 6, width: width - inset * 2, height: 18)
        let row = hasSpan ? scrubber.frame.maxY + 2 : inset
        rateButton.isHidden = isSmall || playback.isLive
        muteButton.setFrameOrigin(NSPoint(x: width - inset - muteButton.frame.width, y: row - 4))
        rateButton.setFrameOrigin(NSPoint(x: muteButton.frame.minX - 4 - rateButton.frame.width, y: row - 4))
        elapsedLabel.isHidden = !hasSpan
        elapsedLabel.frame = NSRect(x: inset + 2, y: row, width: 70, height: 15)
        remainingLabel.isHidden = width < 300
        let remainingEnd = rateButton.isHidden ? muteButton.frame.minX : rateButton.frame.minX
        remainingLabel.frame = NSRect(x: remainingEnd - 78, y: row, width: 70, height: 15)
    }
}

/// A round control that lights up and grows under the pointer and gives under a press.
@MainActor
final class PictureInPictureButton: NSView {
    var action: (() -> Void)?
    private(set) var isHovering = false
    private var isPressed = false
    private let disc = CALayer()
    private let icon = NSImageView()
    private let text = NSTextField(labelWithString: "")
    private var symbol: String?
    private let diameter: CGFloat

    init(symbol: String? = nil, text: String? = nil, label: String, diameter: CGFloat) {
        self.diameter = diameter
        super.init(frame: NSRect(x: 0, y: 0, width: text == nil ? diameter : diameter + 14, height: diameter))
        wantsLayer = true
        disc.frame = bounds
        disc.cornerRadius = diameter / 2
        layer?.addSublayer(disc)
        icon.frame = bounds
        icon.contentTintColor = .white
        icon.imageScaling = .scaleNone
        self.text.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        self.text.textColor = .white
        self.text.alignment = .center
        self.text.frame = NSRect(x: 0, y: (diameter - 14) / 2, width: bounds.width, height: 14)
        addSubview(icon)
        addSubview(self.text)
        if let symbol { set(symbol: symbol, label: label) }
        if let text { set(text: text) }
        name(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        paint(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func name(_ label: String) {
        toolTip = label
        setAccessibilityLabel(label)
    }

    func set(symbol: String, label: String) {
        guard symbol != self.symbol else { return }
        self.symbol = symbol
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: diameter * 0.42, weight: .semibold))
        name(label)
    }

    func set(text value: String) {
        text.stringValue = value
        setAccessibilityValue(value)
    }

    private func paint(animated: Bool = true) {
        let scale: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : isPressed ? 0.92 : isHovering ? 1.1 : 1
        let fill = isPressed ? NSColor.white.withAlphaComponent(0.42) : isHovering ? NSColor.white.withAlphaComponent(0.3) : NSColor.black.withAlphaComponent(0.34)
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 0.14 : 0)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1))
        disc.backgroundColor = fill.cgColor
        let centre = CGPoint(x: bounds.midX, y: bounds.midY)
        var transform = CATransform3DMakeTranslation(centre.x, centre.y, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        layer?.sublayerTransform = CATransform3DTranslate(transform, -centre.x, -centre.y, 0)
        CATransaction.commit()
    }

    override var isHidden: Bool { didSet { if isHidden { isHovering = false; isPressed = false; paint(animated: false) } } }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        paint()
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        paint()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        paint()
    }

    override func mouseDragged(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        guard inside != isPressed else { return }
        isPressed = inside
        paint()
    }

    override func mouseUp(with event: NSEvent) {
        let fires = isPressed
        isPressed = false
        paint()
        if fires { action?() }
    }

    override func accessibilityPerformPress() -> Bool {
        action?()
        return true
    }
}

/// The bar under the video: it thickens under the pointer, and follows a drag with the video seeking along.
@MainActor
final class PictureInPictureScrubber: NSView {
    var onSeek: ((Double) -> Void)?
    var onScrubbing: ((Double) -> Void)?
    var onScrubEnd: (() -> Void)?
    var span: ClosedRange<Double>? { didSet { if span != oldValue { draw() } } }
    var time: Double = 0 { didSet { if !isScrubbing { draw(gliding: abs(time - oldValue) < 1.5) } } }
    private(set) var isScrubbing = false
    private var isHovering = false
    private var scrubTime: Double = 0
    private var lastSent: TimeInterval = 0
    private let track = CALayer()
    private let played = CALayer()
    private let knob = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        track.backgroundColor = NSColor.white.withAlphaComponent(0.32).cgColor
        played.backgroundColor = NSColor.white.cgColor
        knob.backgroundColor = NSColor.white.cgColor
        [track, played, knob].forEach { layer?.addSublayer($0) }
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("Position")
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var fraction: CGFloat {
        guard let span, span.upperBound > span.lowerBound else { return 0 }
        return CGFloat(min(max(((isScrubbing ? scrubTime : time) - span.lowerBound) / (span.upperBound - span.lowerBound), 0), 1))
    }

    private func draw(gliding: Bool = false) {
        let isRaised = isHovering || isScrubbing
        let height: CGFloat = isRaised ? 6 : 3
        let diameter: CGFloat = isRaised ? 12 : 0
        let x = bounds.width * fraction
        CATransaction.begin()
        CATransaction.setAnimationDuration(isScrubbing ? 0 : gliding ? 0.5 : 0.14)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: gliding ? .linear : .easeOut))
        track.frame = CGRect(x: 0, y: bounds.midY - height / 2, width: bounds.width, height: height)
        played.frame = CGRect(x: 0, y: bounds.midY - height / 2, width: x, height: height)
        knob.frame = CGRect(x: min(max(x - diameter / 2, 0), bounds.width - diameter), y: bounds.midY - diameter / 2, width: diameter, height: diameter)
        track.cornerRadius = height / 2
        played.cornerRadius = height / 2
        knob.cornerRadius = diameter / 2
        CATransaction.commit()
        setAccessibilityValue(PictureInPicturePlayback.clock(isScrubbing ? scrubTime : time))
    }

    override func layout() {
        super.layout()
        draw()
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        draw()
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        draw()
    }

    private func follow(_ event: NSEvent, isLast: Bool) {
        guard let span, bounds.width > 0 else { return }
        let x = min(max(convert(event.locationInWindow, from: nil).x / bounds.width, 0), 1)
        scrubTime = span.lowerBound + Double(x) * (span.upperBound - span.lowerBound)
        onScrubbing?(scrubTime)
        draw()
        // a page asked to seek on every pixel falls behind the finger
        guard isLast || event.timestamp - lastSent > 0.15 else { return }
        lastSent = event.timestamp
        onSeek?(scrubTime)
    }

    override func mouseDown(with event: NSEvent) {
        guard span != nil else { return }
        isScrubbing = true
        follow(event, isLast: false)
    }

    override func mouseDragged(with event: NSEvent) {
        if isScrubbing { follow(event, isLast: false) }
    }

    override func mouseUp(with event: NSEvent) {
        guard isScrubbing else { return }
        follow(event, isLast: true)
        time = scrubTime
        isScrubbing = false
        draw()
        onScrubEnd?()
    }

    override func accessibilityPerformIncrement() -> Bool { step(10) }
    override func accessibilityPerformDecrement() -> Bool { step(-10) }

    private func step(_ seconds: Double) -> Bool {
        guard let span else { return false }
        onSeek?(min(max(time + seconds, span.lowerBound), span.upperBound))
        return true
    }
}
