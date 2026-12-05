import Foundation

/// Device-local sync toggle in `UserDefaults`, not `OrbitState`: a synced off-switch would propagate itself to every other Mac the instant it's flipped on one.
public enum SyncPreferences {

    public static let enabledKey = "OrbitICloudSyncEnabled"

    #if DEBUG
    public static var defaults: UserDefaults = OrbitDefaults.standard
    #else
    public static let defaults: UserDefaults = OrbitDefaults.standard
    #endif

    /// Default `true`; reads via `object(forKey:)` so "unset" isn't read as "disabled".
    public static var isEnabled: Bool {
        get { defaults.object(forKey: enabledKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: enabledKey) }
    }

    public static func resetToDefault() {
        defaults.removeObject(forKey: enabledKey)
    }

    public static let pausedEnvironmentName = "ORBIT_SYNC_PAUSED"

    /// Set `ORBIT_SYNC_PAUSED=1` when launching to keep sync from fetching or sending anything on its own for that
    /// launch: nothing comes down from iCloud and nothing goes up until a recovery action in Settings (Replace iCloud
    /// with This Mac, or the reverse) runs it explicitly. For repairing a bad iCloud copy without it reaching the Mac.
    public static var isPausedForThisLaunch: Bool {
        switch ProcessInfo.processInfo.environment[pausedEnvironmentName]?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "1", "yes", "true": true
        default: false
        }
    }
}
