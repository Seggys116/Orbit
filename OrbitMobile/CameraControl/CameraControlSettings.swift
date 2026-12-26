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
    private(set) var isSupported: Bool
    // how many controls the system's chooser takes; a device without the button reports none.
    let controlLimit: Int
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
        let session = AVCaptureSession()
        isSupported = session.supportsControls
        controlLimit = session.maxControlsCount > 0 ? session.maxControlsCount : 4
        isEnabled = OrbitDefaults.standard.bool(forKey: Key.isEnabled)
        configuration = OrbitDefaults.standard.data(forKey: Key.configuration)
            .flatMap { try? JSONDecoder().decode(CameraControlConfiguration.self, from: $0) } ?? CameraControlConfiguration()
        lastAction = OrbitDefaults.standard.string(forKey: Key.lastAction).flatMap(CameraControlAction.init(rawValue:))
        refreshPermission()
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
        isPosed = true
        isSupported = true
        isEnabled = true
        configuration = CameraControlConfiguration()
    }
}
