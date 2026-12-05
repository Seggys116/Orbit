import SwiftUI

struct SettingsManagementLinks: View {
    @Environment(MobileBrowser.self) private var browser

    var body: some View {
        let archivedCount = browser.store.archivedTabs().count
        Section {
            NavigationLink {
                GeneralSettingsView()
            } label: {
                Label("General", systemImage: "gearshape")
            }
            NavigationLink {
                SpacesSettingsView()
            } label: {
                Label("Spaces", systemImage: "square.stack")
            }
            .badge(browser.store.spaces.count)
            NavigationLink {
                ProfilesSettingsView()
            } label: {
                Label("Profiles", systemImage: "person.crop.circle")
            }
            NavigationLink {
                ArchiveSettingsView()
            } label: {
                Label("Archive", systemImage: "archivebox")
            }
            .badge(archivedCount)
            NavigationLink {
                BoostsSettingsView()
            } label: {
                Label("Boosts", systemImage: "paintbrush.pointed")
            }
            .badge(browser.services.boostStore.boosts.count)
        }
    }
}
