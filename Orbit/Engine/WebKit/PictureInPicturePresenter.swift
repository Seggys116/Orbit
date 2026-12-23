import AppKit
import ObjectiveC
import OSLog
import WebKit

/// Moves web video from the system PIPViewController into Orbit's panel; other uses, or a changed class, keep the system window.
@MainActor
final class PictureInPicturePresenter {
    static let shared = PictureInPicturePresenter()
    private static let logger = Logger(subsystem: "com.orbit.browser", category: "PictureInPicture")

    private typealias Method = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
    private typealias SizeMethod = @convention(c) (AnyObject, Selector, NSSize) -> Void
    private static let present = NSSelectorFromString("presentViewControllerAsPictureInPicture:")
    private static let dismiss = NSSelectorFromString("dismissViewController:")
    private static let setAspectRatio = NSSelectorFromString("setAspectRatio:")

    private(set) var sessions: [PictureInPictureSession] = []
    private(set) var isInstalled = false

    func install() {
        guard !isInstalled else { return }
        dlopen("/System/Library/PrivateFrameworks/PIP.framework/PIP", RTLD_NOW)
        guard let pip = NSClassFromString("PIPViewController"),
              let presentMethod = class_getInstanceMethod(pip, Self.present),
              let dismissMethod = class_getInstanceMethod(pip, Self.dismiss),
              let aspectMethod = class_getInstanceMethod(pip, Self.setAspectRatio)
        else {
            Self.logger.error("PIPViewController is not as expected; web video keeps the system picture-in-picture window")
            return
        }
        isInstalled = true
        let systemPresent = unsafeBitCast(method_getImplementation(presentMethod), to: Method.self)
        let systemDismiss = unsafeBitCast(method_getImplementation(dismissMethod), to: Method.self)
        let systemSetAspect = unsafeBitCast(method_getImplementation(aspectMethod), to: SizeMethod.self)

        let presentBlock: @convention(block) (NSViewController, NSViewController?) -> Void = { pip, content in
            MainActor.assumeIsolated {
                if let content, Self.isWebVideo(pip) {
                    Self.shared.begin(pip: pip, content: content)
                } else {
                    systemPresent(pip, Self.present, content)
                }
            }
        }
        let dismissBlock: @convention(block) (NSViewController, NSViewController?) -> Void = { pip, content in
            MainActor.assumeIsolated {
                if let session = Self.shared.session(for: pip) {
                    session.finishReturning()
                } else {
                    systemDismiss(pip, Self.dismiss, content)
                }
            }
        }
        let aspectBlock: @convention(block) (NSViewController, NSSize) -> Void = { pip, size in
            MainActor.assumeIsolated {
                systemSetAspect(pip, Self.setAspectRatio, size)
                Self.shared.session(for: pip)?.panel.setVideoSize(size)
            }
        }
        class_replaceMethod(pip, Self.present, imp_implementationWithBlock(presentBlock), method_getTypeEncoding(presentMethod))
        class_replaceMethod(pip, Self.dismiss, imp_implementationWithBlock(dismissBlock), method_getTypeEncoding(dismissMethod))
        class_replaceMethod(pip, Self.setAspectRatio, imp_implementationWithBlock(aspectBlock), method_getTypeEncoding(aspectMethod))
    }

    private static func isWebVideo(_ pip: NSObject) -> Bool {
        guard let delegate = pip.value(forKey: "delegate") as? NSObject else { return false }
        return delegate.responds(to: NSSelectorFromString("pipShouldClose:"))
            && delegate.responds(to: NSSelectorFromString("pipDidClose:"))
            && delegate.responds(to: NSSelectorFromString("pipActionStop:"))
            && NSStringFromClass(type(of: delegate)).contains("VideoPresentationInterfaceMac")
    }

    private func session(for pip: NSViewController) -> PictureInPictureSession? {
        sessions.first { $0.pip === pip }
    }

    func session(for contents: WebKitWebContents) -> PictureInPictureSession? {
        sessions.first { $0.contents === contents }
    }

    private func begin(pip: NSViewController, content: NSViewController) {
        session(for: pip)?.end()
        let session = PictureInPictureSession(pip: pip, content: content, stackIndex: sessions.count)
        session.onEnd = { [weak self] ended in self?.sessions.removeAll { $0 === ended } }
        sessions.append(session)
        session.show()
    }

    /// WebKit names the page that floats right after it presents, so the oldest window without a page is this one's.
    func claim(for contents: WebKitWebContents) {
        guard session(for: contents) == nil else { return }
        sessions.first { $0.contents == nil }?.attach(contents)
    }

    func pageClosed(_ contents: WebKitWebContents) {
        session(for: contents)?.end()
    }
}

/// One floating video: WebKit's view, the panel around it and the page it came from.
@MainActor
final class PictureInPictureSession: NSObject, WKScriptMessageHandler {
    private(set) weak var pip: NSViewController?
    private(set) weak var contents: WebKitWebContents?
    let panel: PictureInPicturePanel
    fileprivate var onEnd: ((PictureInPictureSession) -> Void)?

    private let content: NSViewController
    private var frame: WKFrameInfo?
    private var hasEnded = false
    private static let world = WKContentWorld.world(name: PictureInPicturePlayerScript.worldName)
    private static var lifetimeKey: UInt8 = 0

    /// Ends the session if WebKit lets go of the controller without dismissing it, as when a page's process dies.
    private final class Lifetime {
        let onRelease: @Sendable () -> Void
        init(onRelease: @escaping @Sendable () -> Void) { self.onRelease = onRelease }
        deinit { onRelease() }
    }

    init(pip: NSViewController, content: NSViewController, stackIndex: Int) {
        self.pip = pip
        self.content = content
        let size = (pip.value(forKey: "aspectRatio") as? NSValue)?.sizeValue ?? NSSize(width: 16, height: 9)
        panel = PictureInPicturePanel(videoSize: size, stackIndex: stackIndex)
        super.init()
        pip.view = panel.videoHost
        objc_setAssociatedObject(pip, &Self.lifetimeKey, Lifetime { [weak self] in
            Task { @MainActor in self?.end() }
        }, .OBJC_ASSOCIATION_RETAIN)
        panel.controls.onCommand = { [weak self] in self?.perform($0) }
    }

    func show() {
        panel.present()
        // webkit counts the window as open only once its view joins a superview and is laid out on a later turn
        DispatchQueue.main.async { [self] in
            guard !hasEnded else { return }
            let host = panel.videoHost
            content.view.frame = host.bounds
            content.view.autoresizingMask = [.width, .height]
            host.addSubview(content.view)
            DispatchQueue.main.async { [self] in
                guard !hasEnded else { return }
                let size = host.frame.size
                host.setFrameSize(NSSize(width: size.width, height: size.height - 1))
                host.setFrameSize(size)
            }
        }
    }

    // MARK: Page

    func attach(_ contents: WebKitWebContents) {
        self.contents = contents
        panel.controls.isTabMuted = contents.mediaState.isMuted
        let controller = contents.webView.configuration.userContentController
        controller.removeScriptMessageHandler(forName: PictureInPicturePlayerScript.messageName, contentWorld: Self.world)
        controller.add(WeakMessageHandler(self), contentWorld: Self.world, name: PictureInPicturePlayerScript.messageName)
        pageStateDidChange()
        Task { await observeVideo() }
    }

    func pageStateDidChange() {
        guard let contents else { return }
        let playing = contents.mediaState.nowPlayingTitle ?? ""
        panel.controls.title = playing.isEmpty ? contents.navigationState.title : playing
        Task { [weak self] in
            let raw = try? await contents.webView.evaluateJavaScript(PictureInPicturePlayerScript.trackActions) as? String
            let actions = Set((raw ?? "").split(separator: " ").map(String.init))
            self?.panel.controls.setTracks(previous: actions.contains("previoustrack"), next: actions.contains("nexttrack"))
        }
    }

    private func observeVideo() async {
        guard let webView = contents?.webView else { return }
        for candidate in await Self.frames(in: webView) {
            guard !hasEnded else { return }
            let found = try? await webView.evaluateJavaScript(PictureInPicturePlayerScript.observe, in: candidate, contentWorld: Self.world)
            if (found as? NSNumber)?.boolValue == true {
                frame = candidate
                return
            }
        }
    }

    /// The main frame first, then every frame below it.
    private static func frames(in webView: WKWebView) async -> [WKFrameInfo?] {
        let selector = NSSelectorFromString("_frames:")
        guard webView.responds(to: selector) else { return [nil] }
        return await withCheckedContinuation { continuation in
            let completion: @convention(block) (NSObject?) -> Void = { root in
                var found: [WKFrameInfo?] = []
                func visit(_ node: NSObject) {
                    if let info = node.value(forKey: "info") as? WKFrameInfo { found.append(info.isMainFrame ? nil : info) }
                    (node.value(forKey: "childFrames") as? [NSObject] ?? []).forEach(visit)
                }
                if let root { visit(root) }
                continuation.resume(returning: found.isEmpty ? [nil] : found)
            }
            typealias Function = @convention(c) (AnyObject, Selector, @convention(block) (NSObject?) -> Void) -> Void
            unsafeBitCast(webView.method(for: selector), to: Function.self)(webView, selector, completion)
        }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let playback = PictureInPicturePlayback(message: message.body, at: Date()) else { return }
        panel.controls.playback = playback
    }

    // MARK: Commands

    private func perform(_ command: PictureInPictureControls.Command) {
        switch command {
        case .play: send("play")
        case .pause: send("pause")
        case .skip(let seconds): send("seekBy", seconds)
        case .seek(let time): send("seekTo", time)
        case .rate(let rate): send("rate", rate)
        case .mute(let muted):
            contents?.setTabMuted(muted)
            if !muted { send("unmute") }
        case .previousTrack: runTrack(.previousTrack)
        case .nextTrack: runTrack(.nextTrack)
        case .returnToTab: returnToTab()
        case .close: close()
        }
    }

    private func send(_ name: String, _ value: Double = 0) {
        guard let webView = contents?.webView else { return }
        let frame = frame
        Task {
            _ = try? await webView.callAsyncJavaScript(
                PictureInPicturePlayerScript.command, arguments: ["name": name, "value": value], in: frame, contentWorld: .page
            )
        }
    }

    private func runTrack(_ action: MediaTransportScript.Action) {
        guard let contents else { return }
        Task {
            _ = try? await contents.evaluateJavaScript(MediaTransportScript.invocation(for: action))
            pageStateDidChange()
        }
    }

    /// WebKit asks Orbit to show the tab, waits for the page to be on screen, then dismisses the controller.
    func returnToTab() {
        guard let pip, let delegate = pip.value(forKey: "delegate") as? NSObject else { return end() }
        let selector = NSSelectorFromString("pipShouldClose:")
        typealias Function = @convention(c) (AnyObject, Selector, AnyObject) -> Bool
        _ = unsafeBitCast(delegate.method(for: selector), to: Function.self)(delegate, selector, pip)
    }

    /// Stops playback and closes without bringing the tab forward.
    func close() {
        contents?.pictureInPictureWillCloseFromItsWindow()
        if let pip, let delegate = pip.value(forKey: "delegate") as? NSObject {
            _ = delegate.perform(NSSelectorFromString("pipActionStop:"), with: pip)
        }
        panel.fadeOut { [self] in end() }
    }

    fileprivate func finishReturning() {
        guard let pip, let window = pip.value(forKey: "replacementWindow") as? NSWindow, window.isVisible, window.isOnActiveSpace,
              let rect = (pip.value(forKey: "replacementRect") as? NSValue)?.rectValue, rect.width > 1, rect.height > 1
        else {
            panel.fadeOut { [self] in end() }
            return
        }
        panel.fly(to: window.convertToScreen(rect)) { [self] in end() }
    }

    func end() {
        guard !hasEnded else { return }
        hasEnded = true
        if let webView = contents?.webView {
            webView.evaluateJavaScript(PictureInPicturePlayerScript.stopObserving, in: frame, in: Self.world)
            webView.configuration.userContentController.removeScriptMessageHandler(
                forName: PictureInPicturePlayerScript.messageName, contentWorld: Self.world
            )
        }
        content.view.removeFromSuperview()
        panel.dismantle()
        if let pip, let delegate = pip.value(forKey: "delegate") as? NSObject {
            _ = delegate.perform(NSSelectorFromString("pipDidClose:"), with: pip)
        }
        onEnd?(self)
        onEnd = nil
    }
}

private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
