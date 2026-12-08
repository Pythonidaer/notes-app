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

    func testFolderAndFilesPreferencesSurviveCompressionAndReopening() {
        func columns(_ width: CGFloat, _ reveal: CGFloat) -> FolderSplitLayout.Columns {
            FolderSplitLayout.columns(in: width, folderPreference: 300, filesPreference: 371, reveal: reveal)
        }
        XCTAssertEqual(columns(1050, 1), .init(folders: 308, files: 371, editor: 370))
        XCTAssertEqual(columns(812, 1), .init(folders: 303, files: 208, editor: 300))
        XCTAssertEqual(columns(650, 0), .init(folders: 0, files: 349, editor: 300))
        XCTAssertEqual(columns(812, 1), .init(folders: 303, files: 208, editor: 300))
        XCTAssertEqual(columns(1050, 1), .init(folders: 308, files: 371, editor: 370))
    }

    func testFoldersDividerGivesItsWidthChangeToFilesUntilTheyReachTheirMinimum() {
        XCTAssertEqual(FolderSplitLayout.filesWidth(in: 742, holdingEditorWidth: 370), 371)
        XCTAssertEqual(FolderSplitLayout.filesWidth(in: 842, holdingEditorWidth: 370), 471)
        XCTAssertEqual(FolderSplitLayout.filesWidth(in: 571, holdingEditorWidth: 370), 200)
        XCTAssertEqual(FolderSplitLayout.filesWidth(in: 551, holdingEditorWidth: 370), 200)
        XCTAssertEqual(FolderSplitLayout.filesWidth(in: 515, preferredWidth: 371), 214)
        XCTAssertEqual(FolderSplitLayout.filesWidth(in: 501, preferredWidth: 371), 200)
    }

    func testAdoptingLegacySidebarWidthIgnoresCollapsedAndInvalidFrames() {
        XCTAssertEqual(FolderSplitLayout.savedFolderPreference(
            from: ["0.000000, 0.000000, 308.000000, 650.000000, NO, NO"]
        ), 300)
        XCTAssertNil(FolderSplitLayout.savedFolderPreference(from: ["0, 0, 148, 650, YES, NO"]))
        XCTAssertNil(FolderSplitLayout.savedFolderPreference(from: ["0, 0, 410, 650, NO, NO"]))
        XCTAssertNil(FolderSplitLayout.savedFolderPreference(from: ["invalid"]))
        XCTAssertNil(FolderSplitLayout.savedFolderPreference(from: nil))
    }

    func testFolderHeaderEndsAtTheActualColumnBoundaryInWindowAndFullScreen() throws {
        let cases: [(CGFloat, CGFloat)] = [(1050, 245), (812, 300), (1512, 320)]
        for (width, folder) in cases {
            let columns = FolderSplitLayout.columns(
                in: width, folderPreference: folder, filesPreference: 300, reveal: 1
            )
            for origin in [CGFloat(6), 92] {
                let space = try XCTUnwrap(columns.folderHeaderLeadingSpace(toolbarOrigin: origin, controlsWidth: 88))
                XCTAssertEqual(origin + space + 88, columns.folders)
            }
        }
        let hidden = FolderSplitLayout.columns(
            in: 1050, folderPreference: 300, filesPreference: 300, reveal: 0
        )
        XCTAssertNil(hidden.folderHeaderLeadingSpace(toolbarOrigin: 92, controlsWidth: 88))
    }

    func testRightEdgeReversalAndFolderAnimationHaveOneWidthBudget() {
        for reveal in [CGFloat(0), 0.25, 0.5, 0.75, 1] {
            let widths = Array(stride(from: 501, through: 1100, by: 1))
            func columns(_ width: Int) -> FolderSplitLayout.Columns {
                FolderSplitLayout.columns(
                    in: CGFloat(width), folderPreference: 300, filesPreference: 371, reveal: reveal
                )
            }
            let growing = widths.map(columns)
            XCTAssertEqual(growing, Array(widths.reversed().map(columns).reversed()))
            for (width, columns) in zip(widths, growing) {
                XCTAssertEqual(columns.folders + columns.files + columns.editor + 1, CGFloat(width), accuracy: 0.001)
                XCTAssertGreaterThanOrEqual(columns.files, 200)
                XCTAssertGreaterThanOrEqual(columns.editor, 300)
            }
            for (previous, current) in zip(growing, growing.dropFirst()) {
                XCTAssertGreaterThanOrEqual(current.folders, previous.folders)
                XCTAssertGreaterThanOrEqual(current.files, previous.files)
                XCTAssertGreaterThanOrEqual(current.editor, previous.editor)
            }
        }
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
