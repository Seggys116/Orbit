import AVFoundation
import Observation
import UIKit

// off until asked for: ios only hands the button to an app whose camera is running.
@MainActor
@Observable
final class CameraControlSettings {
    static let shared = CameraControlSettings()

    private enum Key {
        static let isEnabled = "CameraControl.isEnabled"
        static let configuration = "CameraControl.configuration"
        static let lastAction = "CameraControl.lastAction"
    }

    private(set) var isEnabled: Bool
    private(set) var isDenied = false
    private(set) var isSupported = false
    // how many controls the system's chooser takes; a device without the button reports none.
    private(set) var controlLimit = 4
    @ObservationIgnored private var isPosed = false

    var configuration: CameraControlConfiguration {
        didSet {
            guard !isPosed, configuration != oldValue, let data = try? JSONEncoder().encode(configuration) else { return }
            OrbitDefaults.standard.set(data, forKey: Key.configuration)
        }
    }

    @ObservationIgnored var lastAction: CameraControlAction? {
        didSet { if !isPosed { OrbitDefaults.standard.set(lastAction?.rawValue, forKey: Key.lastAction) } }
    }

    private init() {
        isEnabled = OrbitDefaults.standard.bool(forKey: Key.isEnabled)
        configuration = OrbitDefaults.standard.data(forKey: Key.configuration)
            .flatMap { try? JSONDecoder().decode(CameraControlConfiguration.self, from: $0) } ?? CameraControlConfiguration()
        lastAction = OrbitDefaults.standard.string(forKey: Key.lastAction).flatMap(CameraControlAction.init(rawValue:))
        refreshPermission()
        if isEnabled {
            apply(Self.probe())
        } else {
            let probe = Task.detached(priority: .utility) { Self.probe() }
            Task { [weak self] in
                let result = await probe.value
                self?.apply(result)
            }
        }
    }

    private nonisolated static func probe() -> (supported: Bool, limit: Int) {
        let session = AVCaptureSession()
        return (session.supportsControls, session.maxControlsCount)
    }

    private func apply(_ result: (supported: Bool, limit: Int)) {
        controlLimit = result.limit > 0 ? result.limit : 4
        if !isPosed { isSupported = result.supported }
    }

    func refreshPermission() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        isDenied = status == .denied || status == .restricted
    }

    func setEnabled(_ enabled: Bool) async {
        if enabled, !isPosed {
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            isDenied = !granted
            guard granted else { return }
        }
        isEnabled = enabled
        if !isPosed { OrbitDefaults.standard.set(enabled, forKey: Key.isEnabled) }
    }

    // `-OrbitCameraControl YES` in the demo build: the simulator has neither the button nor a camera. nothing is saved.
    func poseForDemo() {
        apply(Self.probe())
        isPosed = true
        isSupported = true
        isEnabled = true
        configuration = CameraControlConfiguration()
    }
}
