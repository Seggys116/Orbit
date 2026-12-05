import Foundation

// what an open note editor takes from the store when the store changes under it, from sync or another window
nonisolated enum NoteEditorAdoption {
    struct Outcome: Equatable {
        var title: String?
        var body: Data?
    }

    // a rename is written as it is typed, so the title is taken whenever it differs. the body is taken only while
    // nothing typed here waits to be saved, and only when it is not the body this editor last loaded or saved.
    static func outcome(stored: Note?, shownTitle: String, lastKnownBody: Data, hasUnsavedEdit: Bool) -> Outcome {
        guard let stored else { return Outcome() }
        return Outcome(
            title: stored.title != shownTitle ? stored.title : nil,
            body: !hasUnsavedEdit && stored.bodyData != lastKnownBody ? stored.bodyData : nil
        )
    }
}
