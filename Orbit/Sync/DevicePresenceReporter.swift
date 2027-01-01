import Foundation
#if os(iOS)
import UIKit
#endif

public extension DevicePresence {
    static let localIDDefaultsKey = "Sync.localDeviceID"

    /// Created on first use and kept for the life of the install.
    static let localID: UUID = {
        let defaults = OrbitDefaults.standard
        if let stored = defaults.string(forKey: localIDDefaultsKey), let id = UUID(uuidString: stored) {
            return id
        }
        let id = UUID()
        defaults.set(id.uuidString, forKey: localIDDefaultsKey)
        return id
    }()
}

@MainActor
public enum DevicePresenceReporter {

    public static var localID: UUID { DevicePresence.localID }

    public static func makeLocal(
        activeSpaceID: SpaceID? = nil,
        activeTabID: TabID? = nil,
        activeURL: URL? = nil,
        activeTitle: String? = nil
    ) -> DevicePresence {
        DevicePresence(
            id: localID,
            name: deviceName,
            platform: platform,
            model: hardwareModel,
            activeSpaceID: activeSpaceID,
            activeTabID: activeTabID,
            activeURL: activeURL,
            activeTitle: activeTitle,
            lastActiveAt: Date()
        )
    }

    #if os(macOS)
    private static var platform: DevicePresence.Platform { .mac }

    private static var deviceName: String {
        if let name = Host.current().localizedName, !name.isEmpty { return name }
        return ProcessInfo.processInfo.hostName
    }

    private static let hardwareModel: String = {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return "" }
        return String(cString: buffer)
    }()
    #elseif os(iOS)
    private static var platform: DevicePresence.Platform {
        UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone
    }

    private static var deviceName: String { UIDevice.current.name }

    private static let hardwareModel: String = {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }()
    #endif
}

extension BrowserStore {
    // records what this device is showing so other devices can offer to continue it. an unchanged page within
    // fifteen minutes is not written again, so page loads do not churn autosave or sync.
    func publishLocalPresence(activeURL: URL?, activeTitle: String?) {
        let space = activeSpace
        let tab = activeTab
        let shareable = activeURL.map { ["http", "https"].contains($0.scheme?.lowercased() ?? "") } ?? false
        var devices = state.devices
        let index = devices.firstIndex { $0.id == DevicePresenceReporter.localID }
        if let index {
            let existing = devices[index]
            let unchanged = existing.activeURL == (shareable ? activeURL : nil)
                && existing.activeTitle == (shareable ? activeTitle : nil)
                && existing.activeTabID == tab?.id && existing.activeSpaceID == space?.id
                && Date().timeIntervalSince(existing.lastActiveAt) < 15 * 60
            guard !unchanged else { return }
        }
        let presence = DevicePresenceReporter.makeLocal(
            activeSpaceID: space?.id,
            activeTabID: tab?.id,
            activeURL: shareable ? activeURL : nil,
            activeTitle: shareable ? activeTitle : nil
        )
        if let index {
            devices[index] = presence
        } else {
            devices.append(presence)
        }
        mutateState { $0.devices = devices }
    }
}
