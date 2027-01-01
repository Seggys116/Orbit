import SwiftUI

struct SpacesSettingsView: View {
    @Environment(MobileBrowser.self) private var browser
    @State private var spacePendingDeletion: Space?
    @State private var isNamingNewSpace = false
    @State private var newSpaceName = ""
    @State private var createdSpaceID: SpaceID?

    var body: some View {
        let spaces = browser.store.spaces
        List {
            Section {
                ForEach(spaces) { space in
                    NavigationLink {
                        SpaceSettingsDetailView(spaceID: space.id)
                    } label: {
                        SpaceSettingsRow(space: space, profile: browser.store.profile(space.profileID), showsProfile: showsProfiles)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if SpaceDeletionRule.canDelete(space, among: spaces) {
                            Button("Delete", systemImage: "trash") {
                                spacePendingDeletion = space
                            }
                            .tint(.red)
                        }
                    }
                }
                .onMove(perform: moveSpaces)
            } footer: {
                Text("Drag a Space to change its order in the sidebar and space switcher. Changes sync to your other devices.")
            }
        }
        .navigationTitle("Spaces")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New Space", systemImage: "plus") {
                    newSpaceName = ""
                    isNamingNewSpace = true
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                EditButton()
            }
        }
        .alert("New Space", isPresented: $isNamingNewSpace) {
            TextField("Name", text: $newSpaceName)
                .textInputAutocapitalization(.words)
            Button("Create", action: createSpace)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Give the Space a name. You can change its icon, theme and profile next.")
        }
        .confirmationDialog(
            "Delete \u{201C}\(spacePendingDeletion?.name ?? "")\u{201D}?",
            isPresented: Binding(get: { spacePendingDeletion != nil }, set: { if !$0 { spacePendingDeletion = nil } }),
            titleVisibility: .visible,
            presenting: spacePendingDeletion
        ) { space in
            Button("Delete Space", role: .destructive) {
                browser.services.deleteSpace(space.id)
            }
        } message: { _ in
            Text(SpaceDeletionRule.consequence)
        }
        .navigationDestination(item: $createdSpaceID) { id in
            SpaceSettingsDetailView(spaceID: id)
        }
    }

    // the profile line only tells spaces apart when there is more than one profile to choose from
    private var showsProfiles: Bool {
        browser.store.profiles.filter(\.isPersistent).count > 1
    }

    private func moveSpaces(from source: IndexSet, to destination: Int) {
        var ids = browser.store.spaces.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        browser.store.reorderSpaces(ids)
    }

    private func createSpace() {
        let trimmed = newSpaceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = browser.store.createSpace(name: trimmed.isEmpty ? "New Space" : trimmed, activate: false)
        createdSpaceID = id
    }
}

enum SpaceDeletionRule {
    static let consequence = "Its pinned, Today and archived tabs are deleted with it. Favorites stay in other Spaces on the same profile."

    static func canDelete(_ space: Space, among spaces: [Space]) -> Bool {
        !space.isTemporary && spaces.filter { !$0.isTemporary }.count > 1
    }

    static func reasonDeletionIsUnavailable(_ space: Space, among spaces: [Space]) -> String? {
        if space.isTemporary { return "The Temporary Space can't be deleted here." }
        if spaces.filter({ !$0.isTemporary }).count <= 1 { return "Orbit needs at least one Space, so the last one can't be deleted." }
        return nil
    }
}

struct SpaceSettingsRow: View {
    var space: Space
    var profile: Profile?
    var showsProfile: Bool

    @ScaledMetric(relativeTo: .body) private var swatchSize: CGFloat = 34

    var body: some View {
        HStack(spacing: 12) {
            SpaceSwatch(space: space, size: swatchSize)
            VStack(alignment: .leading, spacing: 2) {
                Text(space.name)
                    .lineLimit(2)
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String? {
        if space.isTemporary { return "Temporary" }
        guard showsProfile, let profile else { return nil }
        return profile.name
    }
}

// a space's theme painted in a rounded tile with its icon on top.
struct SpaceSwatch: View {
    var space: Space
    var size: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            SpacePaint(theme: space.theme, colorScheme: colorScheme)
            SpaceGlyph(space: space, size: size * 0.52, chrome: space.theme.chrome(for: colorScheme))
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: size * 0.28, style: .continuous))
        .accessibilityHidden(true)
    }
}

// the space as the browser paints it, for the top of the detail and theme screens.
struct SpaceThemePreview: View {
    var space: Space

    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .title2) private var height: CGFloat = 150

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            SpaceBackdrop(theme: space.theme)
            SpaceHeader(space: space, chrome: space.theme.chrome(for: colorScheme), size: .large)
                .padding(18)
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview of \(space.name)")
    }
}
