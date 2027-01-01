import CoreTelephony
import Network
import Observation
import SwiftUI
import UIKit

// what the system status bar would show, drawn by the app where it hides that bar (the iphone duo). only what ios
// lets an app read: the clock, the battery and the kind of connection. signal strength is not available to apps.
@MainActor
@Observable
final class DeviceStatus {
    static let shared = DeviceStatus()

    enum Connection: Equatable {
        case wifi, cellular, wired, offline, unknown

        var symbol: String? {
            switch self {
            case .wifi: "wifi"
            case .cellular: "antenna.radiowaves.left.and.right"
            case .wired: "cable.connector"
            case .offline: "wifi.slash"
            case .unknown: nil
            }
        }

        var label: String {
            switch self {
            case .wifi: "Wi-Fi"
            case .cellular: "Cellular"
            case .wired: "Wired network"
            case .offline: "No connection"
            case .unknown: ""
            }
        }
    }

    private(set) var connection: Connection = .unknown
    // "5G", "LTE" and so on while on cellular data, as far as ios reports it; never the signal strength, which apps cannot read.
    private(set) var radioTechnology: String?
    private(set) var batteryLevel: Float = -1
    private(set) var isCharging = false
    private(set) var isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private let network = CTTelephonyNetworkInfo()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        refreshBattery()
        monitor.pathUpdateHandler = { [weak self] path in
            let connection: Connection
            if path.status != .satisfied {
                connection = .offline
            } else if path.usesInterfaceType(.wifi) {
                connection = .wifi
            } else if path.usesInterfaceType(.cellular) {
                connection = .cellular
            } else if path.usesInterfaceType(.wiredEthernet) {
                connection = .wired
            } else {
                connection = .unknown
            }
            Task { @MainActor in
                self?.connection = connection
                self?.refreshRadio()
            }
        }
        monitor.start(queue: DispatchQueue(label: "orbit.device-status"))
        let center = NotificationCenter.default
        let refresh: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor in self?.refreshBattery() }
        }
        observers.append(center.addObserver(forName: .CTServiceRadioAccessTechnologyDidChange, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor in self?.refreshRadio() }
        })
        refreshRadio()
        for name in [UIDevice.batteryLevelDidChangeNotification, UIDevice.batteryStateDidChangeNotification, .NSProcessInfoPowerStateDidChange] {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil, using: refresh))
        }
    }

    private func refreshRadio() {
        let technologies = network.serviceCurrentRadioAccessTechnology?.values ?? [:].values
        let names = technologies.compactMap { technology -> String? in
            switch technology {
            case CTRadioAccessTechnologyNR, CTRadioAccessTechnologyNRNSA: "5G"
            case CTRadioAccessTechnologyLTE: "LTE"
            case CTRadioAccessTechnologyWCDMA, CTRadioAccessTechnologyHSDPA, CTRadioAccessTechnologyHSUPA,
                 CTRadioAccessTechnologyCDMA1x, CTRadioAccessTechnologyCDMAEVDORev0, CTRadioAccessTechnologyCDMAEVDORevA,
                 CTRadioAccessTechnologyCDMAEVDORevB, CTRadioAccessTechnologyeHRPD: "3G"
            case CTRadioAccessTechnologyGPRS, CTRadioAccessTechnologyEdge: "2G"
            default: nil
            }
        }
        radioTechnology = ["5G", "LTE", "3G", "2G"].first { names.contains($0) }
    }

    private func refreshBattery() {
        batteryLevel = UIDevice.current.batteryLevel
        let state = UIDevice.current.batteryState
        isCharging = state == .charging || state == .full
        isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    var batterySymbol: String? {
        guard batteryLevel >= 0 else { return nil }
        let steps = [0, 25, 50, 75, 100]
        let percent = steps.min { abs(Float($0) - batteryLevel * 100) < abs(Float($1) - batteryLevel * 100) } ?? 100
        return "battery.\(percent)percent" + (isCharging ? ".bolt" : "")
    }

    var batteryPercent: Int? { batteryLevel >= 0 ? Int((batteryLevel * 100).rounded()) : nil }

    var batteryDescription: String {
        batteryLevel >= 0 ? "Battery \(Int((batteryLevel * 100).rounded())) percent" + (isCharging ? ", charging" : "") : ""
    }
}

// the clock, connection and battery in one small cluster. tapping it opens the details; the system's own control
// centre stays a pull down from the top corner.
struct StatusIndicators: View {
    var foreground: Color = .primary
    private let status = DeviceStatus.shared
    @State private var showsDetails = false

    var body: some View {
        Button { showsDetails = true } label: {
            HStack(spacing: 8) {
                TimelineView(.everyMinute) { context in
                    Text(context.date, format: .dateTime.hour().minute())
                        .font(.footnote.weight(.semibold))
                        .monospacedDigit()
                }
                if status.connection == .cellular, let technology = status.radioTechnology {
                    Text(technology)
                        .font(.footnote.weight(.bold))
                        .accessibilityLabel("Cellular, \(technology)")
                } else if let symbol = status.connection.symbol {
                    Image(systemName: symbol)
                        .font(.footnote.weight(.semibold))
                        .accessibilityLabel(status.connection.label)
                }
                if let battery = status.batterySymbol, let percent = status.batteryPercent {
                    HStack(spacing: 3) {
                        Text("\(percent)%")
                            .font(.footnote.weight(.semibold))
                            .monospacedDigit()
                        Image(systemName: battery)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(status.isLowPower ? Color.yellow : foreground)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(status.batteryDescription)
                }
            }
            .foregroundStyle(foreground)
            .lineLimit(1)
            .fixedSize()
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Status")
        .popover(isPresented: $showsDetails) { StatusDetails() }
    }
}

private struct StatusDetails: View {
    private let status = DeviceStatus.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TimelineView(.everyMinute) { context in
                Text(context.date, format: .dateTime.weekday(.wide).day().month(.wide).hour().minute())
                    .font(.headline)
            }
            Divider()
            row(symbol: status.connection.symbol ?? "questionmark", text: connectionText)
            if let symbol = status.batterySymbol, let percent = status.batteryPercent {
                row(symbol: symbol, text: "Battery \(percent)%" + (status.isCharging ? ", charging" : "") + (status.isLowPower ? ", Low Power Mode" : ""))
            }
            Divider()
            Text("Swipe down from the top right corner for Control Centre.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(minWidth: 260, alignment: .leading)
        .presentationCompactAdaptation(.popover)
    }

    private var connectionText: String {
        if status.connection == .cellular, let technology = status.radioTechnology { return "Cellular data, \(technology)" }
        return status.connection.label.isEmpty ? "Connection unknown" : status.connection.label
    }

    private func row(symbol: String, text: String) -> some View {
        Label(text, systemImage: symbol).font(.subheadline)
    }
}
