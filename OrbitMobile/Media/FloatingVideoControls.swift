import UIKit

final class FloatingVideoControls: UIView {
    private let close = UIButton(type: .system)
    private let back = UIButton(type: .system)
    private let mute = UIButton(type: .system)
    private let rewind = UIButton(type: .system)
    private let play = UIButton(type: .system)
    private let forward = UIButton(type: .system)
    private let elapsed = UILabel()
    private let remaining = UILabel()
    private let slider = UISlider()
    private var playback = PictureInPicturePlayback()
    var visibilityChanged: ((Bool) -> Void)?
    private var visible = false {
        didSet { visibilityChanged?(visible) }
    }
    private var scrubbing = false
    private var clock: Task<Void, Never>?
    private var fade: Task<Void, Never>?
    var hovering = false {
        didSet {
            if hovering { show() } else { scheduleFade() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.black.withAlphaComponent(0.47)
        tintColor = .white
        alpha = 0
        configure(close, "xmark", "Close floating video") { MobileFloatingVideo.shared.close() }
        configure(back, "pip.exit", "Back to tab") { MobileFloatingVideo.shared.backToTab() }
        configure(mute, "speaker.wave.2.fill", "Mute") { MobileFloatingVideo.shared.command("mute") }
        configure(rewind, "gobackward.10", "Back 10 seconds") { MobileFloatingVideo.shared.command("seekBy", value: -10) }
        configure(play, "play.fill", "Play") { [weak self] in
            guard let self else { return }
            MobileFloatingVideo.shared.command(self.playback.isPaused ? "play" : "pause")
        }
        configure(forward, "goforward.10", "Forward 10 seconds") { MobileFloatingVideo.shared.command("seekBy", value: 10) }
        for label in [elapsed, remaining] {
            label.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .monospacedDigitSystemFont(ofSize: 11, weight: .medium))
            label.adjustsFontForContentSizeCategory = true
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.32
            label.textColor = .white
            label.textAlignment = .center
            label.isAccessibilityElement = false
            addSubview(label)
        }
        slider.accessibilityLabel = "Video position"
        slider.accessibilityIdentifier = "FloatingVideoPosition"
        slider.minimumTrackTintColor = .white
        slider.maximumTrackTintColor = .white.withAlphaComponent(0.4)
        slider.addTarget(self, action: #selector(beginScrub), for: .touchDown)
        slider.addTarget(self, action: #selector(changed), for: .valueChanged)
        slider.addTarget(self, action: #selector(endScrub), for: [.touchUpInside, .touchUpOutside])
        slider.addTarget(self, action: #selector(cancelScrub), for: .touchCancel)
        slider.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(highlight)))
        addSubview(slider)
        NotificationCenter.default.addObserver(self, selector: #selector(voiceOverChanged),
                                               name: UIAccessibility.voiceOverStatusDidChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    private func configure(_ button: UIButton, _ icon: String, _ label: String, action: @escaping @MainActor () -> Void) {
        button.accessibilityLabel = label
        button.setImage(UIImage(systemName: icon), for: .normal)
        button.isPointerInteractionEnabled = true
        button.layer.cornerRadius = 22
        button.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(highlight)))
        button.addAction(UIAction { [weak self] _ in
            self?.scheduleFade()
            action()
        }, for: .touchUpInside)
        addSubview(button)
    }

    @objc private func highlight(_ hover: UIHoverGestureRecognizer) {
        hover.view?.backgroundColor = hover.state == .began || hover.state == .changed ? .white.withAlphaComponent(0.22) : .clear
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let mid = bounds.midX
        let spacing = min(74, max(44, bounds.width * 0.24))
        close.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        back.frame = CGRect(x: bounds.maxX - 44, y: 0, width: 44, height: 44)
        mute.frame = CGRect(x: bounds.maxX - 88, y: 0, width: 44, height: 44)
        play.frame = CGRect(x: mid - 22, y: bounds.midY - 22, width: 44, height: 44)
        rewind.frame = play.frame.offsetBy(dx: -spacing, dy: 0)
        forward.frame = play.frame.offsetBy(dx: spacing, dy: 0)
        let side = min(78, max(44, bounds.width * 0.22))
        elapsed.frame = CGRect(x: 4, y: bounds.maxY - 44, width: side - 8, height: 44)
        remaining.frame = elapsed.frame.offsetBy(dx: bounds.width - side, dy: 0)
        slider.frame = CGRect(x: side, y: bounds.maxY - 44, width: max(44, bounds.width - 2 * side), height: 44)
    }

    func update(_ state: PictureInPicturePlayback) {
        let first = playback.reportedAt == .distantPast
        let changed = playback.isPaused != state.isPaused || playback.isWaiting != state.isWaiting || playback.rate != state.rate
        playback = state
        play.accessibilityLabel = state.isPaused ? "Play" : "Pause"
        play.setImage(UIImage(systemName: state.isPaused ? "play.fill" : "pause.fill"), for: .normal)
        mute.accessibilityLabel = state.isMuted ? "Unmute" : "Mute"
        mute.setImage(UIImage(systemName: state.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"), for: .normal)
        slider.isHidden = state.span == nil
        remaining.isHidden = state.span == nil
        rewind.isEnabled = state.span != nil
        forward.isEnabled = state.span != nil
        if let span = state.span {
            slider.minimumValue = Float(span.lowerBound)
            slider.maximumValue = Float(span.upperBound)
        }
        if first || (state.isPaused && changed) { show() }
        if changed && visible { scheduleFade() }
        refresh()
    }

    @objc private func voiceOverChanged() {
        if UIAccessibility.isVoiceOverRunning { show() } else { scheduleFade() }
    }

    func toggle() {
        if visible && !UIAccessibility.isVoiceOverRunning { hide() } else { show() }
    }

    func hide() {
        visible = false
        clock?.cancel()
        clock = nil
        fade?.cancel()
        fade = nil
        UIView.animate(withDuration: 0.22, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) { self.alpha = 0 }
    }

    func show() {
        guard !isHidden else { return }
        visible = true
        UIView.animate(withDuration: 0.16, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) { self.alpha = 1 }
        refresh()
        scheduleFade()
    }

    private func scheduleFade() {
        fade?.cancel()
        guard visible, !hovering, !scrubbing, !playback.isPaused, !playback.isWaiting,
              playback.rate != 0, !UIAccessibility.isVoiceOverRunning else { return }
        fade = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(2500)) } catch { return }
            self?.hide()
        }
    }

    private func refresh() {
        clock?.cancel()
        clock = nil
        guard visible, !scrubbing else { return }
        setTime(playback.time(at: .now))
        guard !playback.isPaused, !playback.isWaiting, !playback.hasEnded, playback.rate != 0 else { return }
        clock = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard let self else { return }
                self.setTime(self.playback.time(at: .now))
            }
        }
    }

    private func setTime(_ value: Double) {
        elapsed.text = PictureInPicturePlayback.clock(value - (playback.span?.lowerBound ?? 0))
        guard let span = playback.span else { return }
        remaining.text = "−" + PictureInPicturePlayback.clock(span.upperBound - value)
        if !scrubbing { slider.value = Float(value) }
        slider.accessibilityValue = elapsed.text
    }

    @objc private func beginScrub() {
        scrubbing = true
        refresh()
        scheduleFade()
    }

    @objc private func changed() {
        setTime(Double(slider.value))
        if !scrubbing { endScrub() }
    }

    @objc private func endScrub() {
        MobileFloatingVideo.shared.command("seekTo", value: Double(slider.value))
        cancelScrub()
    }

    @objc private func cancelScrub() {
        scrubbing = false
        refresh()
        scheduleFade()
    }
}
