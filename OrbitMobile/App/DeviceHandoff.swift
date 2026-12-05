import SwiftUI

extension MobileBrowser {
    // other devices' current pages from the last day, newest first; the basis of "continue from".
    var handoffCandidates: [DevicePresence] {
        let localID = DevicePresenceReporter.localID
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        return store.state.devices
            .filter { $0.id != localID && $0.activeURL != nil && $0.lastActiveAt > cutoff }
            .sorted { $0.lastActiveAt > $1.lastActiveAt }
    }

    func publishPresence() {
        guard !launch.isDemo else { return }
        let tab = activeTab
        let live = pageState(for: tab?.id)
        let title = live?.title.isEmpty == false ? live?.title : tab?.displayTitle
        store.publishLocalPresence(activeURL: live?.url ?? tab?.url, activeTitle: title)
    }

    func continueFrom(_ device: DevicePresence) {
        guard let url = device.activeURL else { return }
        if let tabID = device.activeTabID, store.tab(tabID) != nil {
            if let spaceID = store.tab(tabID)?.spaceID { switchSpace(spaceID) }
            select(tabID)
            return
        }
        handleOpenURL(url)
    }
}

// "continue from" cards for pages open on the user's other devices.
struct HandoffStrip: View {
    @Environment(MobileBrowser.self) private var browser
    var chrome: SpaceChrome

    var body: some View {
        let devices = browser.handoffCandidates
        if !devices.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(title: "Continue From", chrome: chrome)
                ForEach(devices.prefix(3)) { device in
                    Button {
                        browser.continueFrom(device)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: device.platform.symbol)
                                .font(.system(size: 17, weight: .medium))
                                .frame(width: 26)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(device.activeTitle ?? AddressText.host(for: device.activeURL))
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text("\(device.name) · \(device.lastActiveAt.formatted(.relative(presentation: .named)))")
                                    .font(.caption)
                                    .foregroundStyle(chrome.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            SiteIcon(url: device.activeURL, size: 22)
                        }
                        .foregroundStyle(chrome.foreground)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 54)
                        .background(chrome.rowFill, in: .rect(cornerRadius: 16, style: .continuous))
                        .contentShape(.rect)
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel("Continue \(device.activeTitle ?? "page") from \(device.name)")
                }
            }
        }
    }
}

extension DevicePresence.Platform {
    var symbol: String {
        switch self {
        case .mac: return "laptopcomputer"
        case .iPhone: return "iphone"
        case .iPad: return "ipad"
        }
    }
}
