import XCTest

// an open note or easel takes a change sync wrote to its store, and never writes stale content back over it
@MainActor
final class LibraryEditorAdoptionTests: XCTestCase {

    private var scratch: URL!

    override func setUp() {
        super.setUp()
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryEditorAdoption-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: scratch)
        scratch = nil
        super.tearDown()
    }

    private func makeEaselStore(clock: TestClock) -> EaselStore {
        EaselStore(directory: scratch.appendingPathComponent("Easels"), now: { clock.now })
    }

    private func remoteCopy(of easel: Easel, items: [EaselItem], at date: Date) -> Easel {
        var copy = easel
        copy.items = items
        copy.updatedAt = date
        return copy
    }

    // MARK: easel canvas

    func testAnOpenCanvasTakesItemsAnotherDeviceAdded() throws {
        let clock = TestClock()
        let store = makeEaselStore(clock: clock)
        let easel = store.createEasel()
        let model = EaselCanvasModel(easelID: easel.id, store: store)
        let mine = model.addItem(.text("mine"), frame: CGRect(x: 0, y: 0, width: 10, height: 10))

        clock.advance(5)
        let stored = try XCTUnwrap(store.easel(easel.id))
        let theirs = EaselItem(frame: CGRect(x: 50, y: 50, width: 10, height: 10), content: .text("theirs"))
        store.applySynced(remoteCopy(of: stored, items: stored.items + [theirs], at: clock.now))
        model.adoptStoreChanges()

        XCTAssertEqual(Set(model.items.map(\.id)), [mine, theirs.id])
    }

    // the canvas has not looked yet when the person draws again: the write merges instead of putting back old items
    func testADrawOnAStaleCanvasKeepsTheOtherDevicesEdit() throws {
        let clock = TestClock()
        let store = makeEaselStore(clock: clock)
        let easel = store.createEasel()
        let model = EaselCanvasModel(easelID: easel.id, store: store)
        let shared = model.addItem(.text("draft"), frame: CGRect(x: 0, y: 0, width: 10, height: 10))

        clock.advance(5)
        var stored = try XCTUnwrap(store.easel(easel.id))
        stored.items[0].content = .text("edited on iPhone")
        let added = EaselItem(frame: CGRect(x: 80, y: 0, width: 10, height: 10), content: .text("added on iPhone"))
        store.applySynced(remoteCopy(of: stored, items: stored.items + [added], at: clock.now))

        clock.advance(5)
        let drawn = model.addItem(.text("drawn on Mac"), frame: CGRect(x: 0, y: 80, width: 10, height: 10))

        let saved = try XCTUnwrap(store.easel(easel.id))
        XCTAssertEqual(Set(saved.items.map(\.id)), [shared, added.id, drawn])
        XCTAssertEqual(saved.items.first { $0.id == shared }?.content, .text("edited on iPhone"), "the stale canvas wrote its old copy over the iPhone's edit")
        XCTAssertEqual(Set(model.items.map(\.id)), [shared, added.id, drawn])
    }

    // undo takes back what was done here, never an item that arrived from another device in between
    func testUndoAfterAdoptingARemoteItemKeepsIt() throws {
        let clock = TestClock()
        let store = makeEaselStore(clock: clock)
        let easel = store.createEasel()
        let model = EaselCanvasModel(easelID: easel.id, store: store)
        let mine = model.addItem(.text("mine"), frame: CGRect(x: 0, y: 0, width: 10, height: 10))

        clock.advance(5)
        let stored = try XCTUnwrap(store.easel(easel.id))
        let theirs = EaselItem(frame: CGRect(x: 50, y: 50, width: 10, height: 10), content: .text("theirs"))
        store.applySynced(remoteCopy(of: stored, items: stored.items + [theirs], at: clock.now))
        model.adoptStoreChanges()

        model.undo()
        XCTAssertEqual(model.items.map(\.id), [theirs.id], "undo removed the item that arrived from sync")
        XCTAssertEqual(store.easel(easel.id)?.items.map(\.id), [theirs.id])

        model.redo()
        XCTAssertEqual(Set(model.items.map(\.id)), [mine, theirs.id])
        XCTAssertEqual(Set(store.easel(easel.id)?.items.map(\.id) ?? []), [mine, theirs.id])
    }

    func testItemMergeRules() {
        let a = EaselItem(frame: .zero, content: .text("a"))
        let b = EaselItem(frame: .zero, content: .text("b"))
        let c = EaselItem(frame: .zero, content: .text("c"))
        var aHere = a
        aHere.content = .text("a here")
        var bThere = b
        bThere.content = .text("b there")
        var aThere = a
        aThere.content = .text("a there")

        // each side's own change survives
        XCTAssertEqual(EaselCanvasModel.mergedItems(base: [a, b], local: [aHere, b], remote: [a, bThere]), [aHere, bThere])
        // a delete stands where the other side left the item alone
        XCTAssertEqual(EaselCanvasModel.mergedItems(base: [a, b], local: [a, b], remote: [a]), [a])
        XCTAssertEqual(EaselCanvasModel.mergedItems(base: [a, b], local: [a], remote: [a, b]), [a])
        // an edit outlasts the other side's delete
        XCTAssertEqual(EaselCanvasModel.mergedItems(base: [a, b], local: [aHere, b], remote: [b]), [aHere, b])
        XCTAssertEqual(EaselCanvasModel.mergedItems(base: [a, b], local: [b], remote: [aThere, b]), [b, aThere])
        // both changed the same item: this device's change is kept
        XCTAssertEqual(EaselCanvasModel.mergedItems(base: [a], local: [aHere], remote: [aThere]), [aHere])
        // new items from both sides are all kept
        XCTAssertEqual(EaselCanvasModel.mergedItems(base: [a], local: [a, b], remote: [a, c]), [a, b, c])
    }

    // MARK: note editor

    func testANoteEditorTakesARemoteBodyOnlyWhileNothingWaitsToBeSaved() {
        let remote = Note(title: "Renamed elsewhere", bodyData: Data("remote".utf8))

        let idle = NoteEditorAdoption.outcome(stored: remote, shownTitle: "Old", lastKnownBody: Data("local".utf8), hasUnsavedEdit: false)
        XCTAssertEqual(idle, NoteEditorAdoption.Outcome(title: "Renamed elsewhere", body: Data("remote".utf8)))

        let typing = NoteEditorAdoption.outcome(stored: remote, shownTitle: "Old", lastKnownBody: Data("local".utf8), hasUnsavedEdit: true)
        XCTAssertEqual(typing, NoteEditorAdoption.Outcome(title: "Renamed elsewhere", body: nil), "a remote body replaced text still being typed")

        let ownSave = NoteEditorAdoption.outcome(stored: remote, shownTitle: "Renamed elsewhere", lastKnownBody: Data("remote".utf8), hasUnsavedEdit: false)
        XCTAssertEqual(ownSave, NoteEditorAdoption.Outcome(), "the editor's own save was taken for a remote change")

        XCTAssertEqual(NoteEditorAdoption.outcome(stored: nil, shownTitle: "x", lastKnownBody: Data(), hasUnsavedEdit: false), NoteEditorAdoption.Outcome())
    }

    // the store side of the same flow: a synced body lands in the store and the next local save starts from it
    func testARemoteNoteBodyReachesTheStoreWithItsOwnClock() throws {
        let clock = TestClock()
        let notes = NoteStore(directory: scratch.appendingPathComponent("Notes"), now: { clock.now })
        let note = notes.createNote(title: "Shared", bodyData: Data("v1".utf8))
        var remote = note
        remote.bodyData = Data("v2 from iPhone".utf8)
        remote.updatedAt = clock.now.addingTimeInterval(30)
        notes.applySynced(remote)

        XCTAssertEqual(notes.note(note.id), remote, "the synced copy was restamped or changed")
        XCTAssertEqual(notes.index.first?.updatedAt, remote.updatedAt)
        let outcome = NoteEditorAdoption.outcome(
            stored: notes.note(note.id), shownTitle: "Shared", lastKnownBody: Data("v1".utf8), hasUnsavedEdit: false
        )
        XCTAssertEqual(outcome.body, Data("v2 from iPhone".utf8))
    }
}
