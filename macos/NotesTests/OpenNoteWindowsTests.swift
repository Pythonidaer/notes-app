import XCTest

final class OpenNoteWindowsTests: XCTestCase {
    func testExplicitSidebarShowOverridesWidthCollapseAndKeepsManualHide() {
        var sidebar = FolderSidebarVisibility.shown
        sidebar.update(for: 560, minimumOpenWidth: 800)
        XCTAssertFalse(sidebar.isOpen)

        sidebar.show(at: 780)
        sidebar.update(for: 780, minimumOpenWidth: 800)
        XCTAssertTrue(sidebar.isOpen)

        sidebar.update(for: 770, minimumOpenWidth: 800)
        XCTAssertFalse(sidebar.isOpen)
        sidebar.update(for: 840, minimumOpenWidth: 800)
        XCTAssertFalse(sidebar.isOpen)
        sidebar.update(for: 860, minimumOpenWidth: 800)
        XCTAssertTrue(sidebar.isOpen)

        sidebar.hide()
        sidebar.update(for: 550, minimumOpenWidth: 800)
        sidebar.update(for: 950, minimumOpenWidth: 800)
        XCTAssertFalse(sidebar.isOpen)
        sidebar.show(at: 950)
        XCTAssertTrue(sidebar.isOpen)
    }

    func testReopenedSidebarSurvivesLateListLayoutAtTheSameWindowWidth() {
        var sidebar = FolderSidebarVisibility.shown
        sidebar.update(for: 621, minimumOpenWidth: 790)
        XCTAssertFalse(sidebar.isOpen)

        sidebar.show(at: 829)
        sidebar.update(for: 829, minimumOpenWidth: 790)
        sidebar.update(for: 829, minimumOpenWidth: 850)
        sidebar.update(for: 828.5, minimumOpenWidth: 850)
        XCTAssertTrue(sidebar.isOpen)

        sidebar.update(for: 820, minimumOpenWidth: 850)
        XCTAssertFalse(sidebar.isOpen)
    }

    func testWideSidebarShrinksBeforeCollapseAndReopensAtThePreferredWidth() {
        let preferredFolderWidth = 300.0
        let preferredWidth = FolderSplitLayout.minimumOpenWidth(folderWidth: preferredFolderWidth)
        let minimumWidth = FolderSplitLayout.minimumOpenWidth(folderWidth: 200)
        XCTAssertEqual(preferredWidth, 809)
        XCTAssertEqual(minimumWidth, 709)
        XCTAssertEqual(FolderSplitLayout.folderWidth(for: 812, preferredWidth: preferredFolderWidth), 295)
        XCTAssertEqual(FolderSplitLayout.folderWidth(for: 773, preferredWidth: preferredFolderWidth), 264)
        XCTAssertEqual(FolderSplitLayout.folderWidth(for: 723, preferredWidth: preferredFolderWidth), 214)
        XCTAssertEqual(FolderSplitLayout.folderWidth(for: 709, preferredWidth: preferredFolderWidth), 200)

        var sidebar = FolderSidebarVisibility.shown
        for width in [812.0, 773, 723, 709] {
            sidebar.update(for: width, minimumOpenWidth: minimumWidth, automaticReopenWidth: preferredWidth + 60)
            XCTAssertTrue(sidebar.isOpen)
        }
        sidebar.update(for: 708, minimumOpenWidth: minimumWidth, automaticReopenWidth: preferredWidth + 60)
        XCTAssertFalse(sidebar.isOpen)
        sidebar.update(for: 812, minimumOpenWidth: minimumWidth, automaticReopenWidth: preferredWidth + 60)
        XCTAssertFalse(sidebar.isOpen)
        sidebar.update(for: 869, minimumOpenWidth: minimumWidth, automaticReopenWidth: preferredWidth + 60)
        XCTAssertTrue(sidebar.isOpen)
    }

    func testRestoringFoldersUsesTheChosenWidthAndReservesSpaceForTheEditor() {
        let wide = FolderSplitLayout.restoredWidths(in: 812, preferredFolderWidth: 300, preferredFilesWidth: 371)
        XCTAssertEqual(wide.folders, 300)
        XCTAssertEqual(wide.files, 203)

        let narrow = FolderSplitLayout.restoredWidths(in: 812, preferredFolderWidth: 245, preferredFilesWidth: 371)
        XCTAssertEqual(narrow.folders, 245)
        XCTAssertEqual(narrow.files, 258)

        let constrained = FolderSplitLayout.restoredWidths(in: 773, preferredFolderWidth: 300, preferredFilesWidth: 371)
        XCTAssertEqual(constrained.folders, 264)
        XCTAssertEqual(constrained.files, 200)

        let roomy = FolderSplitLayout.restoredWidths(in: 1050, preferredFolderWidth: 300, preferredFilesWidth: 371)
        XCTAssertEqual(roomy.folders, 300)
        XCTAssertEqual(roomy.files, 371)
    }

    func testFoldersDividerGivesItsWidthChangeToFilesUntilTheyReachTheirMinimum() {
        XCTAssertEqual(FolderSplitLayout.filesWidth(in: 742, holdingEditorWidth: 370), 371)
        XCTAssertEqual(FolderSplitLayout.filesWidth(in: 842, holdingEditorWidth: 370), 471)
        XCTAssertEqual(FolderSplitLayout.filesWidth(in: 571, holdingEditorWidth: 370), 200)
        XCTAssertEqual(FolderSplitLayout.filesWidth(in: 551, holdingEditorWidth: 370), 200)
        XCTAssertEqual(FolderSplitLayout.filesWidth(in: 515, preferredWidth: 371), 214)
        XCTAssertEqual(FolderSplitLayout.filesWidth(in: 501, preferredWidth: 371), 200)
    }

    func testEditorPresentationOnlyExposesTheReadyNote() {
        XCTAssertFalse(NoteEditorPresentation.loading.showsEditor(for: "first"))
        let first = NoteEditorPresentation.ready(noteID: "first")
        XCTAssertTrue(first.showsEditor(for: "first"))
        XCTAssertFalse(first.showsEditor(for: "second"))
        let second = NoteEditorPresentation.ready(noteID: "second")
        XCTAssertFalse(second.showsEditor(for: "first"))
        XCTAssertTrue(second.showsEditor(for: "second"))
        XCTAssertFalse(NoteEditorPresentation.failed.showsEditor(for: "second"))
    }

    func testOpenNoteWindowReusesTheSameNoteAndClosesWhenItDisappears() {
        var windows = OpenNoteWindows()
        let library = ["one", "two"]

        XCTAssertEqual(windows.open(noteID: "missing", availableIDs: library), .missing)
        XCTAssertTrue(windows.noteIDs.isEmpty)

        XCTAssertEqual(windows.open(noteID: "one", availableIDs: library), .present("one"))
        XCTAssertEqual(windows.open(noteID: "one", availableIDs: library), .alreadyOpen("one"))
        XCTAssertEqual(windows.noteIDs, ["one"])

        XCTAssertEqual(windows.open(noteID: "two", availableIDs: library), .present("two"))
        XCTAssertEqual(windows.noteIDs, ["one", "two"])

        windows.close(noteID: "one")
        XCTAssertEqual(windows.noteIDs, ["two"])
        XCTAssertEqual(windows.open(noteID: "one", availableIDs: library), .present("one"))

        let closed = windows.closeNotesMissing(from: ["one"])
        XCTAssertEqual(closed, ["two"])
        XCTAssertEqual(windows.noteIDs, ["one"])

        XCTAssertEqual(OpenNoteWindows.title(for: ""), "New Note")
        XCTAssertEqual(OpenNoteWindows.title(for: "   "), "New Note")
        XCTAssertEqual(OpenNoteWindows.title(for: "Off limits material"), "Off limits material")
    }

    func testEditorKeepsLocalTypingAndShowsTheOtherWindowsSave() {
        var sync = NoteEditorSync()
        XCTAssertNil(sync.noteToApply(storedTitle: "A", storedHTML: "<p>A</p>"))

        sync.didLoad(title: "A", html: "<p>A</p>")
        XCTAssertNil(sync.noteToApply(storedTitle: "A", storedHTML: "<p>A</p>"))

        sync.didEdit(title: "AB", html: "<p>AB</p>")
        XCTAssertNil(sync.noteToApply(storedTitle: "A", storedHTML: "<p>A</p>"))
        XCTAssertNil(sync.noteToApply(storedTitle: "Other", storedHTML: "<p>Other</p>"))

        XCTAssertNil(sync.noteToApply(storedTitle: "AB", storedHTML: "<p>AB</p>"))
        let incoming = sync.noteToApply(storedTitle: "Other", storedHTML: "<p>Other</p>")
        XCTAssertEqual(incoming?.title, "Other")
        XCTAssertEqual(incoming?.html, "<p>Other</p>")
        XCTAssertNil(sync.noteToApply(storedTitle: "Other", storedHTML: "<p>Other</p>"))

        sync.didFailToLoad()
        XCTAssertEqual(sync.noteToApply(storedTitle: "Other", storedHTML: "<p>Other</p>")?.title, "Other")
        sync.didLoad(title: "Other", html: "<p>Other</p>")
        XCTAssertNil(sync.noteToApply(storedTitle: "Other", storedHTML: "<p>Other</p>"))

        sync.didEdit(title: "Other ", html: "<p>Other</p>")
        XCTAssertNil(sync.noteToApply(storedTitle: "Other", storedHTML: "<p>Other</p>"))
        XCTAssertEqual(sync.noteToApply(storedTitle: "Next", storedHTML: "<p>Next</p>")?.title, "Next")
    }
}
