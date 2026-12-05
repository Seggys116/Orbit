import SwiftUI
import AppKit

struct NotesEditorView: View {
    @Environment(AppEnvironment.self) private var env
    let noteID: UUID

    @State private var title: String = ""
    @State private var attributedText = NSAttributedString(string: "")
    @State private var controller = RichTextController()
    @State private var showLinkPrompt = false
    @State private var linkURLString = ""
    @State private var saveStatusLabel = "Saved"

    // nil until load(for:) finishes for the current noteID; scheduleSave refuses to write unless it matches.
    @State private var loadedNoteID: UUID?

    // What load(for:) set title to; onChange(of: title) compares against this, not loadedNoteID alone,
    // so the load's own title assignment doesn't get mistaken for a keystroke and re-saved as a rename.
    @State private var loadedTitle: String = ""

    // the body this editor last loaded or saved; a different one in the store came from sync or another window
    @State private var lastKnownBody = Data()

    // A fresh UUID, not noteID, so registration can't collide with another open note tab's own.
    @State private var flushRegistryToken = UUID()

    #if DEBUG
    nonisolated(unsafe) static var controllerObserverForTests: ((RichTextController) -> Void)?
    #endif

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            TextField("Untitled Note", text: $title)
                .textFieldStyle(.plain)
                .font(.system(size: 24, weight: .bold))
                .padding(.horizontal, 24)
                .padding(.top, 18)
                .padding(.bottom, 4)
                .onChange(of: title) { _, newValue in
                    guard loadedNoteID == noteID, newValue != loadedTitle else { return }
                    loadedTitle = newValue
                    env.noteStore.renameNote(noteID, to: newValue)
                }

            RichTextEditorView(
                attributedText: $attributedText,
                controller: controller,
                onEdit: { scheduleSave(for: noteID) }
            )
        }
        .background(Color(nsColor: OrbitInternalPageChrome.surfaceNSColor))
        .orbitDocumentAppearance()
        .task(id: noteID) { load(for: noteID) }
        .onChange(of: storedUpdatedAt) { _, _ in adoptStoreChange() }
        .onAppear {
            DocumentEditorFlushRegistry.shared.register(flushRegistryToken) {
                flushPendingSaveIfNeeded()
            }
        }
        .onDisappear(perform: tearDown)
        .sheet(isPresented: $showLinkPrompt) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Add Link").font(.system(size: 14, weight: .semibold))
                TextField("https://example.com", text: $linkURLString)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 280)
                HStack {
                    Spacer()
                    Button("Cancel") { showLinkPrompt = false }
                    Button("Add") {
                        if let url = URL(string: linkURLString) {
                            controller.applyLink(url: url)
                        }
                        showLinkPrompt = false
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(18)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            OrbitMenuButton(entries: { NotesHeadingOption.menuEntries(for: controller) }) {
                Image(systemName: "textformat.size")
                    .frame(width: 34)
            }

            Divider().frame(height: 16)

            toolbarButton("bold") { controller.toggleBold() }
            toolbarButton("italic") { controller.toggleItalic() }
            toolbarButton("underline") { controller.toggleUnderline() }

            Divider().frame(height: 16)

            toolbarButton("list.bullet") { controller.toggleBulletList() }
            toolbarButton("link") { linkURLString = ""; showLinkPrompt = true }

            Spacer()
            Text(saveStatusLabel).font(.system(size: 10.5)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func toolbarButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
        }
        .buttonStyle(.plain)
        .frame(width: 22, height: 22)
    }

    // moves whenever the store takes a change, this editor's own or one from elsewhere
    private var storedUpdatedAt: Date? {
        env.noteStore.index.first { $0.id == noteID }?.updatedAt
    }

    private func adoptStoreChange() {
        guard loadedNoteID == noteID else { return }
        let outcome = NoteEditorAdoption.outcome(
            stored: env.noteStore.note(noteID),
            shownTitle: title,
            lastKnownBody: lastKnownBody,
            hasUnsavedEdit: controller.pendingNoteID == noteID
        )
        if let newTitle = outcome.title {
            loadedTitle = newTitle
            title = newTitle
        }
        if let newBody = outcome.body {
            lastKnownBody = newBody
            attributedText = NotesEditorView.decode(newBody) ?? NSAttributedString(string: "")
            controller.documentGeneration &+= 1
        }
    }

    private func load(for id: UUID) {
        // Any edit still debounced for the previous note must land before this overwrites the state it lives in.
        flushPendingSaveIfNeeded()

        // controller.onChange -> this closure -> captured self -> _controller's storage -> controller is a
        // real reference cycle (RichTextController is a class, can't weak-capture value-type self); tearDown() breaks it.
        controller.onChange = {
            scheduleSave(for: id)
        }
        #if DEBUG
        NotesEditorView.controllerObserverForTests?(controller)
        #endif

        loadedNoteID = nil
        guard let note = env.noteStore.note(id) else {
            title = ""
            loadedTitle = ""
            lastKnownBody = Data()
            attributedText = NSAttributedString(string: "")
            controller.documentGeneration &+= 1
            return
        }
        title = note.title
        loadedTitle = note.title
        lastKnownBody = note.bodyData
        attributedText = NotesEditorView.decode(note.bodyData) ?? NSAttributedString(string: "")
        controller.documentGeneration &+= 1
        loadedNoteID = id
    }

    private func scheduleSave(for id: UUID) {
        // Between noteID changing and .task(id:) running load(for:) a turn later, loadedNoteID still names the
        // previous note, so a keystroke in that single-cycle window is dropped rather than saved to the wrong note.
        guard loadedNoteID == id else { return }

        // The body stays in the text view until flush. Copying it into @State here retained a second
        // document on every keystroke and forced a SwiftUI update that re-laid-out the whole note.
        controller.pendingNoteID = id
        controller.detachedBody = nil
        if saveStatusLabel != "Saving…" {
            saveStatusLabel = "Saving…"
        }
        controller.saveTask?.cancel()
        controller.saveTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { flushPendingSaveIfNeeded() }
        }
    }

    // Called from the debounce timer, load(for:) (before switching notes), tearDown(), and
    // DocumentEditorFlushRegistry's app-termination flush — the one case .onDisappear can't guarantee.
    // load(for:) calls this before replacing the text view, so the live storage is still the note
    // pendingNoteID names. detachedBody covers a flush that lands after the view has been dismantled.
    private func flushPendingSaveIfNeeded() {
        controller.saveTask?.cancel()
        controller.saveTask = nil
        guard let noteID = controller.pendingNoteID else { return }
        let body = controller.textView?.attributedString() ?? controller.detachedBody
        guard let body else { return }
        controller.pendingNoteID = nil
        controller.detachedBody = nil
        guard let data = NotesEditorView.encode(body) else {
            saveStatusLabel = "Not Saved"
            return
        }
        if noteID == loadedNoteID { lastKnownBody = data }
        saveStatusLabel = env.noteStore.setBody(data, forNote: noteID) ? "Saved" : "Not Saved"
    }

    // Order matters: flush the pending edit, then deregister (its closure captures this state), then break the onChange cycle.
    private func tearDown() {
        flushPendingSaveIfNeeded()
        DocumentEditorFlushRegistry.shared.deregister(flushRegistryToken)
        controller.onChange = nil
    }

    // MARK: - Archiving

    static func encode(_ attributedString: NSAttributedString) -> Data? {
        try? NSKeyedArchiver.archivedData(withRootObject: attributedString, requiringSecureCoding: true)
    }

    static func decode(_ data: Data) -> NSAttributedString? {
        guard !data.isEmpty else { return nil }
        let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data)
        unarchiver?.requiresSecureCoding = true
        let decoded = unarchiver?.decodeObject(of: NSAttributedString.self, forKey: NSKeyedArchiveRootObjectKey)
        // Repairs notes already saved with a baked colour, and keeps the binding equal to what the editor produces.
        return decoded.map(NotesTextColor.normalized)
    }
}

enum NotesHeadingOption: CaseIterable {
    case heading1, heading2, heading3, body

    var title: String {
        switch self {
        case .heading1: return "Heading 1"
        case .heading2: return "Heading 2"
        case .heading3: return "Heading 3"
        case .body: return "Body"
        }
    }

    // nil is body text, matching RichTextController.applyHeading(_:)'s contract.
    var level: Int? {
        switch self {
        case .heading1: return 0
        case .heading2: return 1
        case .heading3: return 2
        case .body: return nil
        }
    }

    static func menuEntries(for controller: RichTextController) -> [OrbitContextMenuEntry] {
        NotesHeadingOption.allCases.map { option in
            .item(OrbitContextMenuItem(title: option.title) {
                controller.applyHeading(option.level)
            })
        }
    }
}
