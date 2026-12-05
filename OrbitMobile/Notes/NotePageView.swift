import SwiftUI
import UIKit

// a note open in a tab: its title and rich text, saved to the same note the mac edits and synced with it.
struct NotePageView: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.scenePhase) private var scenePhase
    var noteID: UUID
    var tabID: TabID
    var insets: EdgeInsets

    @State private var controller = NoteEditorController()
    @State private var title = ""
    @State private var body_ = NSAttributedString()
    @State private var generation = 0
    @State private var loaded = false
    // the body as last read or written here, so a change that came from another device can be told from our own.
    @State private var lastKnownBody = Data()
    @State private var saveTask: Task<Void, Never>?
    @State private var isSaving = false
    @State private var linkPrompt = false
    @State private var linkText = ""

    private var store: NoteStore { browser.services.noteStore }
    private var note: Note? { store.note(noteID) }
    private var indexEntry: NoteIndexEntry? { store.index.first { $0.id == noteID } }

    var body: some View {
        Group {
            if indexEntry == nil {
                MissingDocumentView(kind: "Note", insets: insets)
            } else {
                editor
            }
        }
        .onAppear(perform: loadIfNeeded)
        .onChange(of: indexEntry?.updatedAt) { _, _ in adoptRemoteChange() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { flush() }
        }
        .onDisappear(perform: flush)
    }

    private var editor: some View {
        VStack(spacing: 0) {
            TextField("Untitled Note", text: $title)
                .font(.system(size: 28, weight: .bold))
                .submitLabel(.next)
                .onSubmit { controller.textView?.becomeFirstResponder() }
                .onChange(of: title) { _, newValue in
                    guard loaded, newValue != note?.title else { return }
                    store.renameNote(noteID, to: newValue)
                }
                .padding(.horizontal, 20)
                .padding(.top, insets.top + 12)
                .padding(.bottom, 8)
            formattingBar
                .padding(.horizontal, 16)
                .padding(.bottom, 4)
            RichNoteTextView(
                controller: controller,
                generation: generation,
                body: body_,
                insets: UIEdgeInsets(top: 8, left: 16, bottom: insets.bottom + 24, right: 16),
                onEdit: scheduleSave
            )
        }
        .background(Color(.systemBackground))
        .alert("Add Link", isPresented: $linkPrompt) {
            TextField("https://example.com", text: $linkText)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Add") {
                if let url = Self.linkURL(from: linkText) { controller.applyLink(url) }
            }
        } message: {
            Text("The selected text links to this address.")
        }
    }

    private var formattingBar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Menu {
                    Button("Heading 1") { controller.applyHeading(0) }
                    Button("Heading 2") { controller.applyHeading(1) }
                    Button("Heading 3") { controller.applyHeading(2) }
                    Button("Body") { controller.applyHeading(nil) }
                } label: {
                    barIcon("textformat.size")
                }
                .accessibilityLabel("Text Style")
                HStack(spacing: 0) {
                    barButton("bold", "Bold") { controller.toggleBold() }
                    barButton("italic", "Italic") { controller.toggleItalic() }
                    barButton("underline", "Underline") { controller.toggleUnderline() }
                }
                .glassEffect(.regular.interactive(), in: .capsule)
                HStack(spacing: 0) {
                    barButton("list.bullet", "Bulleted Line") { controller.toggleBulletList() }
                    barButton("link", "Add Link") {
                        guard controller.hasSelection else {
                            browser.toasts.show("Select Text to Link", symbol: "link")
                            return
                        }
                        linkText = ""
                        linkPrompt = true
                    }
                }
                .glassEffect(.regular.interactive(), in: .capsule)
                Spacer(minLength: 0)
                Text(isSaving ? "Saving…" : "Saved")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
            }
        }
    }

    private func barIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .medium))
            .frame(width: 44, height: 40)
            .glassEffect(.regular.interactive(), in: .capsule)
    }

    private func barButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 40, height: 40)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    static func linkURL(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), url.scheme != nil { return url }
        return URL(string: "https://" + trimmed)
    }

    // MARK: loading and saving

    private func loadIfNeeded() {
        guard !loaded else { return }
        controller.onChange = { scheduleSave() }
        reload()
        loaded = true
    }

    private func reload() {
        guard let note else { return }
        title = note.title
        lastKnownBody = note.bodyData
        body_ = NoteBodyCodec.decode(note.bodyData)
            ?? NSAttributedString(string: "", attributes: NoteEditorController.typingAttributes)
        generation &+= 1
    }

    // a change from another device replaces the text only while nothing typed here is waiting to be saved.
    private func adoptRemoteChange() {
        guard loaded, saveTask == nil, let note else { return }
        if note.title != title { title = note.title }
        guard note.bodyData != lastKnownBody else { return }
        reload()
    }

    private func scheduleSave() {
        guard loaded else { return }
        isSaving = true
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            flush()
        }
    }

    private func flush() {
        guard let task = saveTask else { return }
        task.cancel()
        saveTask = nil
        guard let text = controller.textView?.attributedText, let data = NoteBodyCodec.encode(text) else {
            isSaving = false
            return
        }
        lastKnownBody = data
        store.setBody(data, forNote: noteID)
        isSaving = false
    }
}
