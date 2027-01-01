import SwiftUI

struct SpaceSettingsDetailView: View {
    let spaceID: SpaceID

    @Environment(MobileBrowser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var draftName = ""
    @State private var confirmingDeletion = false
    @State private var duplicatedSpaceID: SpaceID?
    @FocusState private var nameFieldFocused: Bool

    @ScaledMetric(relativeTo: .body) private var accessorySize: CGFloat = 28

    private var space: Space? { browser.store.space(spaceID) }

    var body: some View {
        Group {
            if let space {
                form(for: space)
            } else {
                ContentUnavailableView(
                    "Space Deleted",
                    systemImage: "square.dashed",
                    description: Text("This Space was deleted, possibly on another device.")
                )
            }
        }
        .navigationTitle(space?.name ?? "Space")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { draftName = space?.name ?? "" }
        .onDisappear(perform: commitName)
        .navigationDestination(item: $duplicatedSpaceID) { id in
            SpaceSettingsDetailView(spaceID: id)
        }
    }

    private func form(for space: Space) -> some View {
        let spaces = browser.store.spaces
        let unavailableReason = SpaceDeletionRule.reasonDeletionIsUnavailable(space, among: spaces)
        return Form {
            Section {
                SpaceThemePreview(space: space)
                    .listRowInsets(EdgeInsets())
            }

            Section("Name") {
                TextField("Name", text: $draftName)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
                    .focused($nameFieldFocused)
                    .onSubmit(commitName)
            }

            Section {
                NavigationLink {
                    SpaceIconPickerView(spaceID: spaceID)
                } label: {
                    LabeledContent {
                        SpaceGlyph(space: space, size: accessorySize * 0.8, chrome: SpaceChrome(isDark: colorScheme == .dark, surface: .clear))
                    } label: {
                        Label("Icon", systemImage: "face.smiling")
                    }
                }
                NavigationLink {
                    SpaceThemeEditorView(spaceID: spaceID)
                } label: {
                    LabeledContent {
                        SpaceSwatch(space: space, size: accessorySize)
                    } label: {
                        Label("Theme", systemImage: "paintpalette")
                    }
                }
                Picker(selection: profileBinding) {
                    ForEach(selectableProfiles(for: space)) { profile in
                        Label(profile.name, systemImage: profile.symbolName).tag(profile.id)
                    }
                } label: {
                    Label("Profile", systemImage: "person.crop.circle")
                }
            } footer: {
                Text("Spaces on the same profile share Favorites, logins and website data. Moving a Space to another profile takes on that profile's Favorites.")
            }

            if !space.isTemporary {
                Section {
                    Button("Duplicate Space", systemImage: "plus.square.on.square", action: duplicate)
                } footer: {
                    Text("The copy keeps this Space's pinned tabs and folders, but not its Today tabs.")
                }
            }

            Section {
                Button("Delete Space", systemImage: "trash", role: .destructive) {
                    confirmingDeletion = true
                }
                .disabled(unavailableReason != nil)
            } footer: {
                if let unavailableReason {
                    Text(unavailableReason)
                }
            }
        }
        .onChange(of: nameFieldFocused) { _, focused in
            if !focused { commitName() }
        }
        .onChange(of: space.name) { _, newName in
            if !nameFieldFocused { draftName = newName }
        }
        .confirmationDialog(
            "Delete \u{201C}\(space.name)\u{201D}?",
            isPresented: $confirmingDeletion,
            titleVisibility: .visible
        ) {
            Button("Delete Space", role: .destructive, action: delete)
        } message: {
            Text(SpaceDeletionRule.consequence)
        }
    }

    // profiles without persistent data are private ones the space picker on the mac hides too; keep the current one so the picker always has a selection
    private func selectableProfiles(for space: Space) -> [Profile] {
        browser.store.profiles.filter { $0.isPersistent || $0.id == space.profileID }
    }

    private var profileBinding: Binding<ProfileID> {
        Binding(
            get: { browser.store.space(spaceID)?.profileID ?? UUID() },
            set: { browser.store.setProfile($0, forSpace: spaceID) }
        )
    }

    private func commitName() {
        guard let current = browser.store.space(spaceID) else { return }
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            draftName = current.name
            return
        }
        guard trimmed != current.name else { return }
        browser.store.renameSpace(spaceID, to: trimmed)
    }

    private func duplicate() {
        commitName()
        duplicatedSpaceID = browser.store.duplicateSpace(spaceID)
    }

    private func delete() {
        browser.services.deleteSpace(spaceID)
        if browser.store.space(spaceID) == nil {
            dismiss()
        }
    }
}
