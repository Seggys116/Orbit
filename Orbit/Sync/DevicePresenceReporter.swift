import Foundation
#if os(iOS)
import UIKit
#endif

public extension DevicePresence {
    static let localIDDefaultsKey = "Sync.localDeviceID"

    /// Created on first use and kept for the life of the install.
    static var localID: UUID {
        let defaults = OrbitDefaults.standard
        if let stored = defaults.string(forKey: localIDDefaultsKey), let id = UUID(uuidString: stored) {
            return id
        }
        let id = UUID()
        defaults.set(id.uuidString, forKey: localIDDefaultsKey)
        return id
    }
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

    private static var hardwareModel: String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return "" }
        return String(cString: buffer)
    }
    #elseif os(iOS)
    private static var platform: DevicePresence.Platform {
        UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone
    }

    private static var deviceName: String { UIDevice.current.name }

    private static var hardwareModel: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }
    #endif
}

extension BrowserStore {
    // records what this device is showing so other devices can offer to continue it. an unchanged page within
    // fifteen minutes is not written again, so page loads do not churn autosave or sync.
    func publishLocalPresence(activeURL: URL?, activeTitle: String?) {
        let space = activeSpace
        let tab = activeTab
        let shareable = activeURL.map { ["http", "https"].contains($0.scheme?.lowercased() ?? "") } ?? false
        let presence = DevicePresenceReporter.makeLocal(
            activeSpaceID: space?.id,
            activeTabID: tab?.id,
            activeURL: shareable ? activeURL : nil,
            activeTitle: shareable ? activeTitle : nil
        )
        var devices = state.devices
        if let index = devices.firstIndex(where: { $0.id == presence.id }) {
            let existing = devices[index]
            let unchanged = existing.activeURL == presence.activeURL && existing.activeTitle == presence.activeTitle
                && existing.activeTabID == presence.activeTabID && existing.activeSpaceID == presence.activeSpaceID
                && presence.lastActiveAt.timeIntervalSince(existing.lastActiveAt) < 15 * 60
            guard !unchanged else { return }
            devices[index] = presence
        } else {
            devices.append(presence)
        }
        state.devices = devices
    }
}
