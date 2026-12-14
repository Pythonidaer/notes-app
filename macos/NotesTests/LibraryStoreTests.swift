import XCTest

@MainActor
final class LibraryStoreTests: XCTestCase {
    private var url: URL!
    private var store: LibraryStore!
    private var first: NoteDetail!
    private var unreadable: NoteDetail!
    private var other: NoteDetail!

    override func setUp() async throws {
        let (url, database) = try Fixture.importedLibrary()
        self.url = url
        first = try database.createNote(folderID: nil)
        unreadable = try database.createNote(folderID: nil)
        other = try database.createNote(folderID: nil)
        store = LibraryStore()
        store.load(file: url)
        XCTAssertNil(store.loadError)
    }

    override func tearDown() async throws {
        store = nil
        try? FileManager.default.removeItem(at: url)
    }

    func testFailedSelectionKeepsPreviousNote() throws {
        XCTAssertTrue(store.selectNote(first.id))
        // The list still shows the note, but its row is gone, so reading it fails.
        try Fixture.write(url, "DELETE FROM notes WHERE id = '\(unreadable.id)';")
        XCTAssertTrue(store.notes.contains { $0.id == unreadable.id })

        XCTAssertFalse(store.selectNote(unreadable.id))

        XCTAssertEqual(store.selectedNoteID, first.id)
        XCTAssertEqual(store.openNote?.id, first.id)
        XCTAssertFalse(store.status.isEmpty)
        XCTAssertFalse(store.isLoadingNote)
    }

    func testSelectingAnotherNoteOpensIt() {
        XCTAssertTrue(store.selectNote(first.id))

        XCTAssertTrue(store.selectNote(other.id))

        XCTAssertEqual(store.selectedNoteID, other.id)
        XCTAssertEqual(store.openNote?.id, other.id)
        XCTAssertEqual(store.status, "")
        XCTAssertFalse(store.isLoadingNote)
    }

    func testTrimClipPreservesPendingSourceDraftAcrossCommitAndRefresh() async throws {
        let audioRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("notes-trim-draft-\(UUID())", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: audioRoot, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: audioRoot) }
        let sourcePath = "source.wav"
        let sourceURL = audioRoot.appendingPathComponent(sourcePath)
        try Data([0x01]).write(to: sourceURL)
        let sourceAudio = RecordedAudio(storagePath: sourcePath, fileName: "Source", mimeType: "audio/wav",
                                        sizeBytes: 1, uploadedAt: Date())
        store.saveNote(id: first.id, title: "Source", bodyHTML: "<p>Before edit</p>" + sourceAudio.figureHTML,
                       createdAtSource: first.createdAtSource)
        XCTAssertTrue(store.selectNote(first.id))
        let source = try XCTUnwrap(store.note(id: first.id))
        let draft = AudioMoveContent(title: source.title, html: "<p>Pending trim edit</p>" + sourceAudio.figureHTML)
        let acknowledged = expectation(description: "Normal autosave acknowledges the original editor draft")
        store.recordEditorDraft(editorID: UUID(), noteID: source.id, generation: 1, documentRevision: 1,
                                expected: AudioMoveContent(source), content: draft) { saved in
            XCTAssertEqual(saved, draft)
            acknowledged.fulfill()
        }

        // Commit and refresh in the same actor turn as draft registration, before the debounce can fire.
        XCTAssertEqual(store.note(id: source.id), source)
        let storage = LibraryStorage(database: url, managedAudio: audioRoot, audioRoots: [audioRoot])
        let clip = RecordedAudio(storagePath: "clip.m4a", fileName: "Trimmed", mimeType: "audio/mp4",
                                 sizeBytes: 1, uploadedAt: Date())
        let created = try store.createClipNote(audio: clip, from: source.id, storagePath: sourcePath,
                                               sourceURL: sourceURL, in: nil, using: storage)
        try store.refreshAfterClipSave(created.id)
        XCTAssertEqual(store.selectedNoteID, source.id)
        XCTAssertEqual(store.note(id: source.id), source)
        XCTAssertEqual(store.note(id: created.id)?.bodyHTML, clip.figureHTML + "<p></p>")

        await fulfillment(of: [acknowledged], timeout: 3)
        let reopened = try LibraryDatabase.open(file: url)
        XCTAssertEqual(AudioMoveContent(try reopened.note(id: source.id)), draft)
        XCTAssertEqual(try reopened.note(id: created.id), created)
    }

    func testSavingRefreshesOnlyThatNotesSummaryAndSearch() throws {
        store.saveNote(id: other.id, title: "Groceries", bodyHTML: "<p>Pineapple and rye</p>", createdAtSource: "")
        let unrelated = try XCTUnwrap(store.notes.first { $0.id == other.id })
        try Fixture.write(url, """
        INSERT INTO audio_display_names (storage_path, display_name, updated_at)
        VALUES ('user/clip.mp3', 'Closer bit', '2020-01-01T00:00:00Z');
        """)
        let body = """
        <p>Banana opener</p><ul data-type="taskList"><li data-type="taskItem"><p>tag</p></li></ul>\
        <figure data-nn-storage-path="user/clip.mp3" data-nn-file-name="clip.mp3" class="nn-audio-embed"></figure>
        """

        store.saveNote(id: first.id, title: " Set list ", bodyHTML: body, createdAtSource: "2024-05-01T09:00:00Z")

        XCTAssertEqual(store.status, "")
        XCTAssertEqual(store.notes.first?.id, first.id)
        let edited = try XCTUnwrap(store.notes.first { $0.id == first.id })
        XCTAssertEqual(edited.title, "Set list")
        XCTAssertEqual(edited.createdAtSource, "2024-05-01T09:00:00Z")
        XCTAssertEqual(edited.modifiedAtSource, first.modifiedAtSource)
        XCTAssertTrue(edited.opening.hasPrefix("Banana opener"))
        XCTAssertTrue(edited.hasChecklist)
        XCTAssertTrue(edited.hasAttachment)
        XCTAssertEqual(store.notes.first { $0.id == other.id }, unrelated)
        let fullReload = try LibraryDatabase.open(file: url).loadLibrarySnapshot()
        XCTAssertEqual(Set(store.notes), Set(fullReload.notes))

        store.searchText = "banana"
        XCTAssertEqual(store.notesMatchingSearch().map(\.id), [first.id])
        store.searchText = "closer bit"
        XCTAssertEqual(store.notesMatchingSearch().map(\.id), [first.id])
        store.searchText = "pineapple"
        XCTAssertEqual(store.notesMatchingSearch().map(\.id), [other.id])
        store.searchText = ""
        store.searchScope = .checklists
        XCTAssertEqual(store.notesMatchingSearch().map(\.id), [first.id])
        store.searchScope = .attachments
        XCTAssertEqual(store.notesMatchingSearch().map(\.id), [first.id])
    }

    func testAudioLibrarySelectionPreservesTheOpenNoteAndUsesSeparateSearch() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("notes-store-audio-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data([1]).write(to: root.appendingPathComponent("attached.wav"))
        try Data([2]).write(to: root.appendingPathComponent("unattached.wav"))
        let attachment = RecordedAudio(
            storagePath: "attached.wav", fileName: "Attached recording",
            mimeType: "audio/wav", sizeBytes: 1, uploadedAt: Date()
        )
        store.saveNote(
            id: first.id,
            title: "Audio source",
            bodyHTML: attachment.figureHTML,
            createdAtSource: first.createdAtSource
        )
        XCTAssertTrue(store.selectNote(first.id))
        store.searchText = "note search"
        let storage = LibraryStorage(database: url, managedAudio: root, audioRoots: [root])

        store.refreshAudioLibrary(using: storage)
        let loadedPaths = store.audioLibraryItems.map(\.storagePath).sorted()
        store.selectAudioLibrary()
        XCTAssertEqual(store.audioLibraryItems.map(\.storagePath).sorted(), loadedPaths)
        // The runtime storage is deliberately unavailable in isolated tests; use the supplied fixture again.
        store.refreshAudioLibrary(using: storage)
        store.audioSearchText = "unattached"

        XCTAssertTrue(store.isShowingAudioLibrary)
        XCTAssertEqual(store.audioLibraryItems.count, 2)
        XCTAssertEqual(store.audioLibraryItemsMatchingSearch().map(\.storagePath), ["unattached.wav"])
        XCTAssertEqual(store.openNote?.id, first.id)
        XCTAssertEqual(store.searchText, "note search")
        store.sortAudioLibrary(by: .name)
        XCTAssertEqual(store.audioLibrarySort, AudioLibrarySort(column: .name, ascending: true))
        store.sortAudioLibrary(by: .name)
        XCTAssertEqual(store.audioLibrarySort, AudioLibrarySort(column: .name, ascending: false))

        store.selectFolder(nil)
        XCTAssertFalse(store.isShowingAudioLibrary)
        XCTAssertEqual(store.openNote?.id, first.id)
    }

    func testAudioLibraryDeleteConfirmationDescribesMissingNotes() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("notes-store-audio-confirm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let orphanURL = root.appendingPathComponent("orphan.wav")
        let sharedURL = root.appendingPathComponent("shared.wav")
        try Data([1]).write(to: orphanURL)
        try Data([2]).write(to: sharedURL)
        let shared = RecordedAudio(
            storagePath: "shared.wav", fileName: "Shared clip",
            mimeType: "audio/wav", sizeBytes: 1, uploadedAt: Date()
        )
        store.saveNote(id: first.id, title: "First host", bodyHTML: shared.figureHTML, createdAtSource: first.createdAtSource)
        store.saveNote(id: other.id, title: "Second host", bodyHTML: shared.figureHTML, createdAtSource: other.createdAtSource)
        let storage = LibraryStorage(database: url, managedAudio: root, audioRoots: [root])
        store.refreshAudioLibrary(using: storage)

        let orphan = try XCTUnwrap(store.audioLibraryItems.first { $0.storagePath == "orphan.wav" })
        store.askToDeleteAudioLibraryItem(orphan, using: storage)
        XCTAssertEqual(store.confirmation?.message, "Delete this recording? It isn’t in any note.")
        XCTAssertEqual(store.confirmation?.confirmTitle, "Delete")
        XCTAssertTrue(store.confirmation?.isDestructive ?? false)
        store.confirmation = nil

        let sharedItem = try XCTUnwrap(store.audioLibraryItems.first { $0.storagePath == "shared.wav" })
        store.askToDeleteAudioLibraryItem(sharedItem, using: storage)
        XCTAssertEqual(
            store.confirmation?.message,
            "Delete this recording? It will be removed from 2 notes. The notes stay."
        )
        store.confirmation = nil
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphanURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedURL.path))
    }

    func testAudioLibraryDeleteRemovesUnusedLegacyFileAndKeepsOneStillInANote() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("notes-store-legacy-delete-\(UUID().uuidString)", isDirectory: true)
        let managed = directory.appendingPathComponent("managed", isDirectory: true)
        let legacy = directory.appendingPathComponent("legacy", isDirectory: true)
        try FileManager.default.createDirectory(at: managed, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let unusedURL = legacy.appendingPathComponent("unused.mp3")
        let usedURL = legacy.appendingPathComponent("used.wav")
        try Data([1]).write(to: unusedURL)
        try Data([2]).write(to: usedURL)
        let used = RecordedAudio(
            storagePath: "used.wav", fileName: "Used clip",
            mimeType: "audio/wav", sizeBytes: 1, uploadedAt: Date()
        )
        store.saveNote(id: first.id, title: "Host", bodyHTML: used.figureHTML, createdAtSource: first.createdAtSource)
        let storage = LibraryStorage(database: url, managedAudio: managed, audioRoots: [managed, legacy])
        store.refreshAudioLibrary(using: storage)

        let unused = try XCTUnwrap(store.audioLibraryItems.first { $0.storagePath == "unused.mp3" })
        XCTAssertFalse(unused.isManaged)
        XCTAssertTrue(unused.referencedNotes.isEmpty)
        store.askToDeleteAudioLibraryItem(unused, using: storage)
        XCTAssertEqual(store.confirmation?.message, "Delete this recording? It isn’t in any note.")
        XCTAssertEqual(store.confirmation?.confirmTitle, "Delete")
        store.confirmation?.action()
        XCTAssertFalse(FileManager.default.fileExists(atPath: unusedURL.path))
        XCTAssertNil(store.audioLibraryItems.first { $0.storagePath == "unused.mp3" })

        let usedItem = try XCTUnwrap(store.audioLibraryItems.first { $0.storagePath == "used.wav" })
        store.deleteAudioLibraryItem(usedItem, using: storage)
        XCTAssertTrue(FileManager.default.fileExists(atPath: usedURL.path))
        let detached = try XCTUnwrap(store.audioLibraryItems.first { $0.storagePath == "used.wav" })
        XCTAssertFalse(detached.isInNote)
        XCTAssertTrue(detached.referencedNotes.isEmpty)
        XCTAssertFalse(try XCTUnwrap(store.note(id: first.id)?.bodyHTML).contains("used.wav"))
    }

    func testAudioLibraryRenameAndDeleteUpdateSharedNotesWithoutRemovingThem() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("notes-store-audio-actions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sharedURL = root.appendingPathComponent("shared.wav")
        let orphanURL = root.appendingPathComponent("orphan.wav")
        try Data([1, 2, 3]).write(to: sharedURL)
        try Data([4, 5, 6]).write(to: orphanURL)
        let shared = RecordedAudio(
            storagePath: "shared.wav", fileName: "Shared clip",
            mimeType: "audio/wav", sizeBytes: 3, uploadedAt: Date()
        )
        store.saveNote(id: first.id, title: "First host", bodyHTML: shared.figureHTML, createdAtSource: first.createdAtSource)
        store.saveNote(id: other.id, title: "Second host", bodyHTML: shared.figureHTML, createdAtSource: other.createdAtSource)
        let storage = LibraryStorage(database: url, managedAudio: root, audioRoots: [root])
        store.selectAudioLibrary()
        store.refreshAudioLibrary(using: storage)

        let sharedItem = try XCTUnwrap(store.audioLibraryItems.first { $0.storagePath == "shared.wav" })
        XCTAssertEqual(Set(sharedItem.referencedNotes.map(\.id)), [first.id, other.id])
        store.renameAudioLibraryItem(sharedItem, to: "Renamed clip", using: storage)
        XCTAssertEqual(store.audioLibraryItems.first { $0.storagePath == "shared.wav" }?.displayName, "Renamed clip")
        XCTAssertTrue(try XCTUnwrap(store.note(id: first.id)?.bodyHTML).contains("Renamed clip"))
        XCTAssertTrue(try XCTUnwrap(store.note(id: other.id)?.bodyHTML).contains("Renamed clip"))

        let orphanItem = try XCTUnwrap(store.audioLibraryItems.first { $0.storagePath == "orphan.wav" })
        store.deleteAudioLibraryItem(orphanItem, using: storage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
        XCTAssertFalse(store.audioLibraryItems.contains { $0.storagePath == "orphan.wav" })

        let renamed = try XCTUnwrap(store.audioLibraryItems.first { $0.storagePath == "shared.wav" })
        store.deleteAudioLibraryItem(renamed, using: storage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sharedURL.path))
        XCTAssertFalse(store.audioLibraryItems.contains { $0.storagePath == "shared.wav" })
        XCTAssertEqual(store.note(id: first.id)?.title, "First host")
        XCTAssertEqual(store.note(id: other.id)?.title, "Second host")
        XCTAssertFalse(try XCTUnwrap(store.note(id: first.id)?.bodyHTML).contains("shared.wav"))
        XCTAssertFalse(try XCTUnwrap(store.note(id: other.id)?.bodyHTML).contains("shared.wav"))
    }

    func testOpenAudioLibraryNoteSelectsItsFolder() throws {
        let folderID = try LibraryDatabase.open(file: url).folders().first?.id
        store.saveNote(id: first.id, title: "Folder note", bodyHTML: "<p>Hi</p>", createdAtSource: first.createdAtSource)
        if let folderID {
            store.moveNote(first.id, to: folderID)
        }
        store.selectAudioLibrary()
        store.openAudioLibraryNote(id: first.id)
        XCTAssertFalse(store.isShowingAudioLibrary)
        XCTAssertEqual(store.openNote?.id, first.id)
        XCTAssertEqual(store.folderID, folderID)
    }
}

extension LibraryStoreTests {
    func testMoveAudioCapturesBothOpenEditorsAndAppliesTheCommit() async throws {
        let firstCard = #"<figure class="nn-audio-embed" data-nn-storage-path="tone.wav"><figcaption>First</figcaption></figure>"#
        let secondCard = firstCard.replacingOccurrences(of: "First", with: "Second")
        store.saveNote(id: first.id, title: "Source", bodyHTML: firstCard + secondCard, createdAtSource: "")
        store.saveNote(id: other.id, title: "Destination", bodyHTML: "<p>Stored destination</p>", createdAtSource: "")
        XCTAssertTrue(store.selectNote(first.id))
        let source = try XCTUnwrap(store.openNote)
        let destination = try XCTUnwrap(store.note(id: other.id))
        let sourceEditor = MoveEditorFixture(note: source, draft: firstCard + "<p>Pending source edit</p>" + secondCard)
        let destinationEditor = MoveEditorFixture(note: destination, draft: "<p>Pending destination edit</p>")
        store.moveEditors.add(sourceEditor)
        store.moveEditors.add(destinationEditor)

        let request = AudioMoveRequest(noteID: source.id, editorID: sourceEditor.editorID,
            generation: sourceEditor.loadGeneration,
            selection: AudioMoveSelection(index: 1, paths: ["tone.wav", "tone.wav"], documentRevision: 1,
                                          content: sourceEditor.capture.current))
        try await store.moveAudio(request, to: .existing(destination.id))
        XCTAssertEqual(store.openNote?.bodyHTML, firstCard + "<p>Pending source edit</p>")
        XCTAssertEqual(store.note(id: destination.id)?.bodyHTML, "<p>Pending destination edit</p>" + secondCard)
        XCTAssertEqual(sourceEditor.saved?.html, firstCard + "<p>Pending source edit</p>")
        XCTAssertEqual(destinationEditor.saved?.html, "<p>Pending destination edit</p>" + secondCard)
        XCTAssertFalse(sourceEditor.locked)
        XCTAssertFalse(destinationEditor.locked)
    }

    func testMoveAudioRejectsAnEditedOccurrenceAndUnlocksTheEditor() async throws {
        let card = #"<figure class="nn-audio-embed" data-nn-storage-path="tone.wav"></figure>"#
        store.saveNote(id: first.id, title: "Source", bodyHTML: card, createdAtSource: "")
        let source = try XCTUnwrap(store.note(id: first.id))
        let editor = MoveEditorFixture(note: source, draft: card)
        store.moveEditors.add(editor)
        let request = AudioMoveRequest(noteID: source.id, editorID: editor.editorID, generation: editor.loadGeneration,
            selection: AudioMoveSelection(index: 0, paths: ["tone.wav"], content: AudioMoveContent(source)))
        do {
            try await store.moveAudio(request, to: .existing(other.id))
            XCTFail("An occurrence from before a document change must be reselected.")
        } catch {
            XCTAssertFalse(editor.locked)
            XCTAssertEqual(store.note(id: source.id), source)
            XCTAssertEqual(store.note(id: other.id), other)
            XCTAssertNil(editor.saved)
        }
    }
}

@MainActor
private final class MoveEditorFixture: AudioMoveEditor {
    let editorID = UUID()
    let noteID: String
    let loadGeneration = 1
    let isMounted = true
    let moveBaseline: AudioMoveContent?
    let capture: AudioMoveEditorSnapshot
    private(set) var locked = false
    private(set) var saved: AudioMoveContent?
    var onFinish: (() async throws -> Void)?

    init(note: NoteDetail, draft: String, draftTitle: String? = nil) {
        noteID = note.id
        let baseline = AudioMoveContent(note)
        moveBaseline = baseline
        capture = AudioMoveEditorSnapshot(loaded: baseline, current: AudioMoveContent(title: draftTitle ?? note.title, html: draft),
                                          documentRevision: 1)
    }

    func lockForAudioMove() async throws -> AudioMoveEditorSnapshot {
        locked = true
        return capture
    }

    func prepareAudioMove(removing index: Int?, paths: [String], figure: String) async throws {}
    func finishAudioMove(saved: AudioMoveContent) async throws {
        self.saved = saved
        try await onFinish?()
    }
    func invalidateAfterAudioMove() {}

    func unlockAudioMove() {
        locked = false
    }
}

extension LibraryStoreTests {
    func testMoveAudioIncludesPendingUndoToLoadContentAfterAnAcknowledgedSave() async throws {
        let card = #"<figure class="nn-audio-embed" data-nn-storage-path="tone.wav"></figure>"#
        store.saveNote(id: first.id, title: "Source", bodyHTML: card, createdAtSource: "")
        store.saveNote(id: other.id, title: "Edited title", bodyHTML: "<p>Edited body</p>", createdAtSource: "")
        let source = try XCTUnwrap(store.note(id: first.id))
        let destination = try XCTUnwrap(store.note(id: other.id))
        let editor = MoveEditorFixture(note: destination, draft: "<p>Original body</p>", draftTitle: "Original title")
        store.moveEditors.add(editor)
        let request = AudioMoveRequest(noteID: source.id, editorID: nil, generation: 0,
            selection: AudioMoveSelection(index: 0, paths: ["tone.wav"], content: AudioMoveContent(source)))
        try await store.moveAudio(request, to: .existing(destination.id))
        XCTAssertEqual(store.note(id: destination.id)?.bodyHTML, "<p>Original body</p>" + card)
        XCTAssertEqual(store.note(id: destination.id)?.title, "Original title")
    }

    func testMoveAudioPreservesDraftFromEditorOpenedAfterCommit() async throws {
        let card = #"<figure class="nn-audio-embed" data-nn-storage-path="tone.wav"></figure>"#
        store.saveNote(id: first.id, title: "Source", bodyHTML: card, createdAtSource: "")
        let source = try XCTUnwrap(store.note(id: first.id))
        let destination = try XCTUnwrap(store.note(id: other.id))
        let sourceEditor = MoveEditorFixture(note: source, draft: "<p>Source edit</p>" + card)
        store.moveEditors.add(sourceEditor)
        store.recordEditorDraft(editorID: sourceEditor.editorID, noteID: source.id, generation: 1, documentRevision: 1,
                                expected: AudioMoveContent(source), content: sourceEditor.capture.current) { _ in
            XCTFail("The captured source draft belongs to the move.")
        }
        let freshContent = AudioMoveContent(title: "Fresh title", html: "<p>Fresh body</p>" + card)
        let saved = expectation(description: "Fresh draft reached SQLite")
        sourceEditor.onFinish = {
            let committed = try XCTUnwrap(self.store.note(id: destination.id))
            XCTAssertTrue(committed.bodyHTML.hasSuffix(card))
            XCTAssertEqual(self.store.note(id: source.id)?.bodyHTML, "<p>Source edit</p>")
            let freshEditor = MoveEditorFixture(note: committed, draft: freshContent.html, draftTitle: freshContent.title)
            self.store.moveEditors.add(freshEditor)
            self.store.recordEditorDraft(editorID: freshEditor.editorID, noteID: destination.id,
                                         generation: 1, documentRevision: 1, expected: AudioMoveContent(committed),
                                         content: AudioMoveContent(title: "Earlier title", html: committed.bodyHTML)) { _ in
                XCTFail("The newer draft superseded this revision.")
            }
            self.store.recordEditorDraft(editorID: freshEditor.editorID, noteID: destination.id,
                                         generation: 1, documentRevision: 2, expected: AudioMoveContent(committed),
                                         content: freshContent) { content in
                XCTAssertEqual(content, freshContent)
                saved.fulfill()
            }
            // Let the normal debounce fire while post-commit presentation is suspended.
            try await Task.sleep(for: .milliseconds(750))
            XCTAssertEqual(self.store.note(id: destination.id), committed)
            XCTAssertTrue(freshEditor.isMounted)
            throw LibraryError.message("Simulated WebKit presentation failure")
        }
        let request = AudioMoveRequest(noteID: source.id, editorID: nil, generation: 0,
            selection: AudioMoveSelection(index: 0, paths: ["tone.wav"], content: sourceEditor.capture.current))
        try await store.moveAudio(request, to: .existing(destination.id))
        XCTAssertEqual(store.status, "Audio moved. Reopen the note to resume editing.")
        await fulfillment(of: [saved], timeout: 3)
        XCTAssertEqual(store.note(id: destination.id).map(AudioMoveContent.init), freshContent)
        XCTAssertEqual(store.note(id: source.id)?.bodyHTML, "<p>Source edit</p>")
        XCTAssertFalse(sourceEditor.locked)
    }

    func testMoveAudioRetainsClosedEditorDraftAndAbortsIfItCannotBeSaved() async throws {
        let card = #"<figure class="nn-audio-embed" data-nn-storage-path="tone.wav"></figure>"#
        store.saveNote(id: first.id, title: "Source", bodyHTML: card, createdAtSource: "")
        let source = try XCTUnwrap(store.note(id: first.id))
        let destination = try XCTUnwrap(store.note(id: other.id))
        let request = AudioMoveRequest(noteID: source.id, editorID: nil, generation: 0,
            selection: AudioMoveSelection(index: 0, paths: ["tone.wav"], content: AudioMoveContent(source)))
        store.recordEditorDraft(editorID: UUID(), noteID: destination.id, generation: 1, documentRevision: 1, expected: AudioMoveContent(destination),
                                content: AudioMoveContent(title: "Pending", html: "<p>Closed draft</p>")) { _ in }
        try Fixture.write(url, """
            CREATE TRIGGER reject_closed_draft BEFORE UPDATE ON notes WHEN NEW.title = 'Pending'
            BEGIN SELECT RAISE(ABORT, 'closed draft failure'); END;
            """)
        do {
            try await store.moveAudio(request, to: .existing(destination.id))
            XCTFail("Expected the unsaved draft to prevent the move.")
        } catch {
            XCTAssertEqual(store.note(id: source.id), source)
            XCTAssertEqual(store.note(id: destination.id), destination)
        }
        try Fixture.write(url, "DROP TRIGGER reject_closed_draft;")
        try await store.moveAudio(request, to: .existing(destination.id))
        XCTAssertEqual(store.note(id: destination.id)?.bodyHTML, "<p>Closed draft</p>" + card)
        XCTAssertEqual(store.note(id: destination.id)?.title, "Pending")
    }
}
