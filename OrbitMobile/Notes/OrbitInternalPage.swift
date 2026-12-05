import SwiftUI

// orbit's own documents that open in a tab: orbit://note/<id> and orbit://easel/<id>, as the mac names them.
enum OrbitInternalPage: Equatable {
    case note(UUID)
    case easel(UUID)

    init?(url: URL) {
        guard url.scheme?.lowercased() == "orbit", let id = UUID(uuidString: url.lastPathComponent) else { return nil }
        switch url.host()?.lowercased() {
        case "note": self = .note(id)
        case "easel": self = .easel(id)
        default: return nil
        }
    }

    static func url(forNote id: UUID) -> URL { URL(string: "orbit://note/\(id.uuidString)")! }
    static func url(forEasel id: UUID) -> URL { URL(string: "orbit://easel/\(id.uuidString)")! }
}

// the native page for a note or easel tab.
struct OrbitInternalPageView: View {
    var page: OrbitInternalPage
    var space: Space
    var tab: Tab
    var insets: EdgeInsets

    var body: some View {
        switch page {
        case .note(let id):
            NotePageView(noteID: id, tabID: tab.id, insets: insets)
                .id(id)
        case .easel(let id):
            EaselPageView(easelID: id, tabID: tab.id, insets: insets)
                .id(id)
        }
    }
}

// shown while a document a synced tab points at has not arrived from iCloud yet, or was deleted.
struct MissingDocumentView: View {
    var kind: String
    var insets: EdgeInsets

    var body: some View {
        ContentUnavailableView {
            Label("This \(kind) Isn't Here Yet", systemImage: "icloud.and.arrow.down")
        } description: {
            Text("It may still be on its way from iCloud, or it was deleted on another device.")
        }
        .padding(.top, insets.top)
        .padding(.bottom, insets.bottom)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }
}
