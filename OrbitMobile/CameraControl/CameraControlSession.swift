@preconcurrency import AVFoundation
import OSLog

// the capture session the camera control's sliders hang off. its frames are dropped as they arrive.
nonisolated final class CameraControlSession: NSObject, AVCaptureSessionControlsDelegate, @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.orbit.browser", category: "CameraControl")

    // called on the main queue as the overlay comes up and goes away.
    private let onActiveChange: @MainActor (Bool) -> Void
    // everything below belongs to this queue; starting and stopping a camera blocks.
    private let queue = DispatchQueue(label: "com.orbit.browser.camera-control")
    private let session = AVCaptureSession()
    private var isConfigured = false

    init(onActiveChange: @escaping @MainActor (Bool) -> Void) {
        self.onActiveChange = onActiveChange
        super.init()
        session.automaticallyConfiguresApplicationAudioSession = false
        session.setControlsDelegate(self, queue: .main)
    }

    func install(_ controls: [AVCaptureControl]) {
        queue.async { [self] in
            guard session.supportsControls else { return }
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            for control in session.controls { session.removeControl(control) }
            for control in controls {
                guard session.canAddControl(control) else {
                    Self.logger.error("control refused, \(self.session.controls.count) of \(self.session.maxControlsCount) in use")
                    continue
                }
                session.addControl(control)
            }
            Self.logger.notice("\(self.session.controls.count) of \(self.session.maxControlsCount) controls installed")
        }
    }

    // false when there is no camera to run.
    func start() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard configure() else {
                    continuation.resume(returning: false)
                    return
                }
                if !session.isRunning { session.startRunning() }
                continuation.resume(returning: session.isRunning)
            }
        }
    }

    func stop() {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }

    func isRunning() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: session.isRunning) }
        }
    }

    private func configure() -> Bool {
        if isConfigured { return true }
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else { return false }
        do {
            let input = try AVCaptureDeviceInput(device: camera)
            let output = AVCaptureVideoDataOutput()
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            if session.canSetSessionPreset(.low) { session.sessionPreset = .low }
            guard session.canAddInput(input), session.canAddOutput(output) else { return false }
            session.addInput(input)
            // no sample delegate: the output keeps the camera in use without the app ever receiving a frame.
            session.addOutput(output)
            isConfigured = true
        } catch {
            Self.logger.error("camera input: \(error.localizedDescription, privacy: .public)")
            return false
        }
        slow(camera)
        return true
    }

    // the fewest frames the camera offers, since none of them are used.
    private func slow(_ camera: AVCaptureDevice) {
        guard let longest = camera.activeFormat.videoSupportedFrameRateRanges.map(\.maxFrameDuration).max() else { return }
        do {
            try camera.lockForConfiguration()
            camera.activeVideoMaxFrameDuration = longest
            camera.activeVideoMinFrameDuration = longest
            camera.unlockForConfiguration()
        } catch {
            Self.logger.error("camera frame rate: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: overlay

    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {
        MainActor.assumeIsolated { onActiveChange(true) }
    }

    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {
        MainActor.assumeIsolated { onActiveChange(false) }
    }

    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {}
}
