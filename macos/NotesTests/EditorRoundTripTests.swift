import AppKit
import ObjectiveC
import WebKit
import XCTest

final class EditorRoundTripTests: XCTestCase {
    private let session = EditorSession()

    @MainActor
    func testTitleThenRightArrowAndReturnSavesBodyAndKeepsTypingHistory() async throws {
        let webView = try await session.load(session.page)
        let (url, database) = try Fixture.importedLibrary()
        defer { try? FileManager.default.removeItem(at: url) }
        let note = try database.createNote(folderID: nil)
        let store = LibraryStore()
        store.load(file: url)
        let editorID = UUID()
        let acknowledged = expectation(description: "The editor draft is saved after debounce")
        let receiver = EditorChangeReceiver { data in
            guard let change = try? JSONDecoder().decode(EditorChangePayload.self, from: data),
                  change.html.contains("Synthetic body") else { return }
            store.recordEditorDraft(editorID: editorID, noteID: note.id, generation: change.generation,
                                    documentRevision: change.documentRevision, expected: AudioMoveContent(note),
                                    content: AudioMoveContent(title: change.title, html: change.html)) { _ in
                acknowledged.fulfill()
            }
        }
        let messages = webView.configuration.userContentController
        messages.add(receiver, name: "noteChanged")
        defer { messages.removeScriptMessageHandler(forName: "noteChanged") }
        try await session.evaluate("""
            notesEditor.setNote('', '<p></p>');
            notesEditor.insertText('Synthetic title');
            notesEditor.format('title');
            """, in: webView)
        let trailingBlock = try await session.string(
            "document.querySelector('.ProseMirror').lastElementChild.outerHTML", in: webView
        )
        XCTAssertFalse(trailingBlock.contains("data-note-title"), trailingBlock)
        try await session.evaluate("""
            const title = document.querySelector('.ProseMirror [data-note-title]');
            const following = title.nextElementSibling;
            // WKWebView does not perform native caret navigation for synthetic key events.
            // Place the caret where Right Arrow lands at the end of the title.
            getSelection().collapse(following, 0);
            following.dispatchEvent(new KeyboardEvent('keydown', {
              key: 'Enter', code: 'Enter', keyCode: 13, bubbles: true, cancelable: true
            }));
            notesEditor.insertHTML('Synthetic body');
            """, in: webView)
        let edited = try await session.string("notesEditor.getHTML()", in: webView)
        XCTAssertTrue(edited.contains("<p>Synthetic body</p>"), edited)
        await fulfillment(of: [acknowledged], timeout: 4)
        let saved = try database.note(id: note.id)
        XCTAssertEqual(saved.title, "Synthetic title")
        XCTAssertEqual(saved.bodyHTML, edited)
        messages.removeScriptMessageHandler(forName: "noteChanged")

        try await session.evaluate("notesEditor.undo()", in: webView)
        let undone = try await session.string("notesEditor.getHTML()", in: webView)
        XCTAssertFalse(undone.contains("Synthetic body"), undone)
        try await session.evaluate("notesEditor.redo()", in: webView)
        let redone = try await session.string("notesEditor.getHTML()", in: webView)
        XCTAssertEqual(redone, edited)

        try await session.evaluate(
            "notesEditor.setNote(\(session.json(saved.title)), \(session.json(saved.bodyHTML)))", in: webView
        )
        let reopenedTitle = try await session.string("notesEditor.getTitle()", in: webView)
        let reopenedBody = try await session.string("notesEditor.getHTML()", in: webView)
        XCTAssertEqual(reopenedTitle, saved.title)
        XCTAssertEqual(reopenedBody, edited)
    }

    @MainActor
    func testTitleStyledBodyBlocksSurviveLoadingPastingAndReopening() async throws {
        let webView = try await session.load(session.page)
        let body = #"<p data-note-title="true"><em>First title</em></p><p>Between</p><p class="note-title"><strong>Last title</strong></p><p>End</p>"#
        try await session.evaluate("""
            notesEditor.setNote('List title', \(session.json(body)));
            notesEditor.selectText('End');
            const data = new DataTransfer();
            data.setData('text/html', '<p data-note-title="true"><u>Pasted title</u></p><p>After paste</p>');
            document.querySelector('.ProseMirror').dispatchEvent(new ClipboardEvent('paste', {
              clipboardData: data, bubbles: true, cancelable: true
            }));
            """, in: webView)
        let saved = try await session.string("notesEditor.getHTML()", in: webView)
        let expected = [
            #"<p class="note-title" data-note-title="true"><em>First title</em></p>"#,
            "<p>Between</p>",
            #"<p class="note-title" data-note-title="true"><strong>Last title</strong></p>"#,
            #"<p class="note-title" data-note-title="true"><u>Pasted title</u></p>"#,
            "<p>After pasteEnd</p>",
        ]
        var cursor = saved.startIndex
        for block in expected {
            cursor = try XCTUnwrap(saved.range(of: block, range: cursor..<saved.endIndex), saved).upperBound
        }
        XCTAssertFalse(saved.contains("List title"), saved)
        for title in ["List title", ""] {
            try await session.evaluate(
                "notesEditor.setNote(\(session.json(title)), \(session.json(saved)))", in: webView
            )
            let reopenedTitle = try await session.string("notesEditor.getTitle()", in: webView)
            let reopenedBody = try await session.string("notesEditor.getHTML()", in: webView)
            XCTAssertEqual(reopenedTitle, title)
            XCTAssertEqual(reopenedBody, saved)
        }
    }

    @MainActor
    func testStylingBodyAsTitlePreservesTheNoteTitleAndRoundTripsThroughHistory() async throws {
        let webView = try await session.load(session.page)
        let body = "<p><em>First style</em></p><p>Between</p><p>Second style</p><p>Ordinary body</p>"
        let firstStyled = #"<p class="note-title" data-note-title="true"><em>First style</em></p><p>Between</p><p>Second style</p><p>Ordinary body</p>"#
        let bothStyled = #"<p class="note-title" data-note-title="true"><em>First style</em></p><p>Between</p><p class="note-title" data-note-title="true">Second style</p><p>Ordinary body</p>"#

        func assertContent(title: String, body: String, line: UInt = #line) async throws {
            let actualTitle = try await session.string("notesEditor.getTitle()", in: webView)
            let actualBody = try await session.string("notesEditor.getHTML()", in: webView)
            XCTAssertEqual(actualTitle, title, line: line)
            XCTAssertEqual(actualBody, body, line: line)
        }

        try await session.evaluate("""
            notesEditor.setNote('Original title', \(session.json(body)));
            notesEditor.selectText('First style');
            notesEditor.format('title');
            """, in: webView)
        try await assertContent(title: "Original title", body: firstStyled)

        try await session.evaluate("""
            notesEditor.selectText('nd style');
            notesEditor.format('title');
            notesEditor.format('title');
            """, in: webView)
        try await assertContent(title: "Original title", body: bothStyled)

        try await session.evaluate("notesEditor.undo()", in: webView)
        try await assertContent(title: "Original title", body: firstStyled)
        try await session.evaluate("notesEditor.redo()", in: webView)
        try await assertContent(title: "Original title", body: bothStyled)

        let (url, database) = try Fixture.importedLibrary()
        defer { try? FileManager.default.removeItem(at: url) }
        let note = try database.createNote(folderID: nil)
        _ = try database.saveNote(
            id: note.id,
            title: try await session.string("notesEditor.getTitle()", in: webView),
            bodyHTML: try await session.string("notesEditor.getHTML()", in: webView),
            createdAtSource: note.createdAtSource
        )
        let saved = try database.note(id: note.id)
        try await session.evaluate(
            "notesEditor.setNote(\(session.json(saved.title)), \(session.json(saved.bodyHTML)))", in: webView
        )
        try await assertContent(title: "Original title", body: bothStyled)

        try await session.evaluate("""
            notesEditor.selectText('nd style');
            document.querySelector('.ProseMirror').dispatchEvent(new KeyboardEvent('keydown', {
              key: 'Enter', code: 'Enter', keyCode: 13, bubbles: true, cancelable: true
            }));
            notesEditor.insertHTML('Typed on the new line');
            """, in: webView)
        try await assertContent(
            title: "Original title",
            body: bothStyled.replacingOccurrences(of: "Second style</p>", with: "Seco</p><p>Typed on the new linend style</p>")
        )
        try await session.evaluate("notesEditor.insertText('Updated ')", in: webView)
        let updatedTitle = try await session.string("notesEditor.getTitle()", in: webView)
        XCTAssertEqual(updatedTitle, "Updated Original title")
    }

    @MainActor
    func testTitleDoubleClickSelectsTheClickedBlockAndFormattingKeepsItsCaret() async throws {
        let webView = try await session.load(session.page)
        let body = #"<p>First candidate</p><p class="note-title"><em>Later Title</em></p><p>Ordinary body</p>"#
        try await session.evaluate("""
            notesEditor.setNote('Original title', \(session.json(body)));
            notesEditor.selectText('candidate');
            notesEditor.format('title');
            notesEditor.insertHTML('new ');
            """, in: webView)
        let afterTyping = try await session.string("notesEditor.getHTML()", in: webView)
        XCTAssertTrue(afterTyping.contains(#"data-note-title="true">First new candidate</p>"#), afterTyping)

        let selections = try await session.string("""
            (() => {
              const root = document.querySelector('.ProseMirror');
              const titles = [...root.querySelectorAll('[data-note-title]')];
              const selections = titles.map(title => {
                (title.firstElementChild ?? title).dispatchEvent(
                  new MouseEvent('dblclick', { bubbles: true, cancelable: true })
                );
                return notesEditor.selectionText();
              });
              const ordinary = titles.at(-1).nextElementSibling;
              const handled = !ordinary.dispatchEvent(
                new MouseEvent('dblclick', { bubbles: true, cancelable: true })
              );
              return JSON.stringify({ selections, handled });
            })()
            """, in: webView)
        XCTAssertEqual(selections, #"{"selections":["Original title","First new candidate","Later Title"],"handled":false}"#)

        try await session.evaluate("""
            notesEditor.format('title');
            """, in: webView)
        let stillSelected = try await session.string("notesEditor.selectionText()", in: webView)
        XCTAssertEqual(stillSelected, "Later Title")
        try await session.evaluate("notesEditor.insertHTML('Edited later title')", in: webView)
        let editedBody = try await session.string("notesEditor.getHTML()", in: webView)
        XCTAssertTrue(editedBody.contains("Edited later title"), editedBody)
        XCTAssertFalse(editedBody.contains("Later Title"), editedBody)
        XCTAssertTrue(editedBody.contains("First new candidate"), editedBody)
        XCTAssertTrue(editedBody.contains("Ordinary body"), editedBody)
        let title = try await session.string("notesEditor.getTitle()", in: webView)
        XCTAssertEqual(title, "Original title")
    }

    @MainActor
    func testDesignatedHeadingPreservesSelectionHistoryAndTheSavedTitle() async throws {
        let webView = try await session.load(session.page)
        let title = "Original title"
        let body = #"<p class="note-title" data-note-title="true">Body Title</p><p>Ordinary body</p>"#
        let styledBody = "<!--notes-designated-title:heading-->" + body

        func assertState(_ tag: String, title: String, body: String, selection: String, line: UInt = #line) async throws {
            let firstTag = try await session.string("document.querySelector('.ProseMirror').firstElementChild.localName", in: webView)
            let actualTitle = try await session.string("notesEditor.getTitle()", in: webView)
            let actualBody = try await session.string("notesEditor.getHTML()", in: webView)
            let actualSelection = try await session.string("notesEditor.selectionText()", in: webView)
            XCTAssertEqual(firstTag, tag, line: line)
            XCTAssertEqual(actualTitle, title, line: line)
            XCTAssertEqual(actualBody, body, line: line)
            XCTAssertEqual(actualSelection, selection, line: line)
        }

        try await session.evaluate("""
            notesEditor.setNote(\(session.json(title)), \(session.json(body)));
            const original = document.querySelector('.ProseMirror').firstElementChild;
            original.dispatchEvent(new MouseEvent('dblclick', { bubbles: true, cancelable: true }));
            notesEditor.format('heading');
            """, in: webView)
        try await assertState("h2", title: title, body: styledBody, selection: title)
        try await session.evaluate("notesEditor.undo()", in: webView)
        try await assertState("p", title: title, body: body, selection: title)
        try await session.evaluate("notesEditor.redo()", in: webView)
        try await assertState("h2", title: title, body: styledBody, selection: title)

        let (url, database) = try Fixture.importedLibrary()
        defer { try? FileManager.default.removeItem(at: url) }
        let note = try database.createNote(folderID: nil)
        let saved = try await database.saveNote(
            id: note.id,
            title: session.string("notesEditor.getTitle()", in: webView),
            bodyHTML: session.string("notesEditor.getHTML()", in: webView),
            createdAtSource: note.createdAtSource
        )
        try await session.evaluate(
            "notesEditor.setNote(\(session.json(saved.title)), \(session.json(saved.bodyHTML)))", in: webView
        )
        try await assertState("h2", title: title, body: styledBody, selection: "")

        try await session.evaluate("""
            notesEditor.selectText('title');
            notesEditor.format('title');
            notesEditor.format('heading');
            notesEditor.insertHTML('edited ');
            """, in: webView)
        try await assertState("h2", title: "Original edited title", body: styledBody, selection: "")
        try await session.evaluate("notesEditor.undo()", in: webView)
        try await assertState("h2", title: title, body: styledBody, selection: "")
        try await session.evaluate("notesEditor.redo()", in: webView)
        try await assertState("h2", title: "Original edited title", body: styledBody, selection: "")
    }

    @MainActor
    func testBulletedListTargetsTheEmptyLineAfterMonostyledText() async throws {
        let webView = try await session.load(session.page)
        let codeStart = #"<pre class="nn-code-block"><code>"#
        let body = codeStart + "Monostyled sample\n</code></pre><p>Following body</p>"
        let styled = codeStart + "Monostyled sample</code></pre><ul><li><p></p></li></ul><p>Following body</p>"
        try await session.evaluate("""
            notesEditor.setNote('Bullet review', \(session.json(body)));
            const editor = document.querySelector('.ProseMirror').editor;
            const doc = editor.state.doc;
            editor.commands.setTextSelection(doc.child(0).nodeSize + doc.child(1).nodeSize - 1);
            notesEditor.format('bullet');
            """, in: webView)
        let formatted = try await session.string("notesEditor.getHTML()", in: webView)
        XCTAssertEqual(formatted, styled)

        try await session.evaluate("notesEditor.undo()", in: webView)
        let undone = try await session.string("notesEditor.getHTML()", in: webView)
        XCTAssertEqual(undone, body)
        try await session.evaluate("notesEditor.redo()", in: webView)
        let redone = try await session.string("notesEditor.getHTML()", in: webView)
        XCTAssertEqual(redone, styled)

        try await session.evaluate("notesEditor.insertHTML('Bullet marker')", in: webView)
        let saved = try await session.string("notesEditor.getHTML()", in: webView)
        XCTAssertEqual(saved, styled.replacingOccurrences(of: "<li><p></p>", with: "<li><p>Bullet marker</p>"))
        try await session.evaluate("notesEditor.setNote('Bullet review', \(session.json(saved)))", in: webView)
        let reopened = try await session.string("notesEditor.getHTML()", in: webView)
        XCTAssertEqual(reopened, saved)
    }

    @MainActor
    func testBulletedListTargetsAnEmptyBodyParagraph() async throws {
        let webView = try await session.load(session.page)
        try await session.evaluate("""
            notesEditor.setNote('Bullet review', '<p>Preceding body</p><p></p><p>Following body</p>');
            const editor = document.querySelector('.ProseMirror').editor;
            const doc = editor.state.doc;
            editor.commands.setTextSelection(doc.child(0).nodeSize + doc.child(1).nodeSize + 1);
            notesEditor.format('bullet');
            notesEditor.insertHTML('Bullet marker');
            """, in: webView)
        let saved = try await session.string("notesEditor.getHTML()", in: webView)
        XCTAssertEqual(saved, "<p>Preceding body</p><ul><li><p>Bullet marker</p></li></ul><p>Following body</p>")
    }

    @MainActor
    func testBulletedListExitsMonostyledAtEndWithoutTrailingNewline() async throws {
        let webView = try await session.load(session.page)
        let codeStart = #"<pre class="nn-code-block"><code>"#
        let body = codeStart + "Monostyled sample</code></pre><p></p>"
        let styled = codeStart + "Monostyled sample</code></pre><ul><li><p></p></li></ul><p></p>"
        try await session.evaluate("""
            notesEditor.setNote('Bullet review', \(session.json(body)));
            const editor = document.querySelector('.ProseMirror').editor;
            const doc = editor.state.doc;
            editor.commands.setTextSelection(doc.child(0).nodeSize + doc.child(1).nodeSize - 1);
            notesEditor.rememberSelection();
            notesEditor.format('bullet');
            """, in: webView)
        let formatted = try await session.string("notesEditor.getHTML()", in: webView)
        XCTAssertEqual(formatted, styled)
        try await session.evaluate("notesEditor.insertHTML('Bullet marker')", in: webView)
        let saved = try await session.string("notesEditor.getHTML()", in: webView)
        XCTAssertEqual(
            saved,
            styled.replacingOccurrences(of: "<li><p></p>", with: "<li><p>Bullet marker</p>")
        )
    }

    @MainActor
    func testBulletedListOnEmptyParagraphAfterMonostyledPreservesCode() async throws {
        let webView = try await session.load(session.page)
        let codeStart = #"<pre class="nn-code-block"><code>"#
        let body = codeStart + "Monostyled sample</code></pre><p></p>"
        try await session.evaluate("""
            notesEditor.setNote('Bullet review', \(session.json(body)));
            const editor = document.querySelector('.ProseMirror').editor;
            const doc = editor.state.doc;
            // Caret in the empty paragraph after the code block, matching a clicked blank line.
            editor.commands.setTextSelection(doc.child(0).nodeSize + doc.child(1).nodeSize + 1);
            notesEditor.rememberSelection();
            notesEditor.format('bullet');
            """, in: webView)
        let formatted = try await session.string("notesEditor.getHTML()", in: webView)
        XCTAssertEqual(
            formatted,
            codeStart + "Monostyled sample</code></pre><ul><li><p></p></li></ul><p></p>"
        )
    }

    @MainActor
    func testBulletedListUsesRememberedSelectionForEmptyBodyParagraph() async throws {
        let webView = try await session.load(session.page)
        try await session.evaluate("""
            notesEditor.setNote('Bullet review', '<p>Preceding body</p><p></p><p>Following body</p>');
            const editor = document.querySelector('.ProseMirror').editor;
            const doc = editor.state.doc;
            editor.commands.setTextSelection(doc.child(0).nodeSize + doc.child(1).nodeSize + 1);
            notesEditor.rememberSelection();
            editor.commands.setTextSelection(1);
            notesEditor.format('bullet');
            notesEditor.insertHTML('Bullet marker');
            """, in: webView)
        let saved = try await session.string("notesEditor.getHTML()", in: webView)
        XCTAssertEqual(saved, "<p>Preceding body</p><ul><li><p>Bullet marker</p></li></ul><p>Following body</p>")
    }

    @MainActor
    func testUndoStaysInTheOpenNote() async throws {
        let webView = try await session.load(session.page)
        try await session.evaluate(
            "window.notesEditor.setNote(\(try session.json("Alpha")), \(try session.json("<p>One</p>")))",
            in: webView
        )
        try await session.evaluate("window.notesEditor.insertText(\"!\")", in: webView)
        try await session.evaluate(
            "window.notesEditor.setNote(\(try session.json("Beta")), \(try session.json("<p>Two</p>")))",
            in: webView
        )
        try await session.evaluate("window.notesEditor.undo()", in: webView)
        let title = try await session.string("window.notesEditor.getTitle()", in: webView)
        let html = try await session.string("window.notesEditor.getHTML()", in: webView)
        XCTAssertEqual(title, "Beta")
        XCTAssertTrue(html.contains("Two"), html)
        XCTAssertFalse(html.contains("One"), html)

        try await session.evaluate("window.notesEditor.insertText(\"!\")", in: webView)
        try await session.evaluate("window.notesEditor.undo()", in: webView)
        let undoneTitle = try await session.string("window.notesEditor.getTitle()", in: webView)
        let undone = try await session.string("window.notesEditor.getHTML()", in: webView)
        XCTAssertEqual(undoneTitle, "Beta")
        XCTAssertTrue(undone.contains("Two"), undone)
        XCTAssertFalse(undone.contains("!"), undone)
    }

    @MainActor
    func testSavedHtmlReopensWithTasksColorAndAudio() async throws {
        let index = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Notes/Editor/index.html")
        let webView = try await session.load(index)
        try await session.evaluate("window.notesEditor.setHTML(\(session.json(fixtureHTML)))", in: webView)
        try await session.evaluate("window.notesEditor.insertText(' Swift proof.')", in: webView)
        let savedHTML = try await session.string("window.notesEditor.getHTML()", in: webView)
        assertFeatures(savedHTML)

        let (url, database) = try Fixture.importedLibrary()
        defer { try? FileManager.default.removeItem(at: url) }
        let created = try database.createNote(folderID: nil)
        let stored = try database.saveNote(
            id: created.id,
            title: "Swift proof",
            bodyHTML: savedHTML,
            createdAtSource: created.createdAtSource
        )
        XCTAssertEqual(stored.bodyHTML, savedHTML)
        XCTAssertEqual(stored.title, "Swift proof")

        let reopenedView = try await session.load(index)
        try await session.evaluate("window.notesEditor.setHTML(\(session.json(stored.bodyHTML)))", in: reopenedView)
        let reopened = try await session.string("window.notesEditor.getHTML()", in: reopenedView)
        assertFeatures(reopened)
        XCTAssertEqual(try database.note(id: created.id).bodyHTML, savedHTML)
    }

    @MainActor
    func testBlockStylesPreserveTheListTitle() async throws {
        let index = session.page
        let webView = try await session.load(index)
        try await session.evaluate(
            "window.notesEditor.setNote(\(try session.json("Thursday Off Cabot")), "
                + "\(try session.json("<p>Sing the song</p><p>Say no offense</p>")))",
            in: webView
        )
        let title = try await session.string("window.notesEditor.getTitle()", in: webView)
        XCTAssertEqual(title, "Thursday Off Cabot")
        let body = try await session.string("window.notesEditor.getHTML()", in: webView)
        XCTAssertFalse(body.contains("data-note-title"), body)
        XCTAssertFalse(body.contains("Thursday Off Cabot"), body)
        XCTAssertTrue(body.contains("Sing the song"), body)

        try await session.evaluate("window.notesEditor.selectText(\"Say no offense\")", in: webView)
        try await session.evaluate("window.notesEditor.format(\"title\")", in: webView)
        let updatedTitle = try await session.string("window.notesEditor.getTitle()", in: webView)
        XCTAssertEqual(updatedTitle, "Thursday Off Cabot")
        let renamed = try await session.string("window.notesEditor.getHTML()", in: webView)
        XCTAssertFalse(renamed.contains("<h1"), renamed)
        XCTAssertTrue(renamed.contains("data-note-title"), renamed)
        XCTAssertTrue(renamed.contains("Say no offense"), renamed)
        XCTAssertFalse(renamed.contains("Thursday Off Cabot"), renamed)
        XCTAssertTrue(renamed.contains("Sing the song"), renamed)

        try await session.evaluate("window.notesEditor.selectText(\"Sing the song\")", in: webView)
        try await session.evaluate("window.notesEditor.format(\"heading\")", in: webView)
        let headed = try await session.string("window.notesEditor.getHTML()", in: webView)
        XCTAssertTrue(headed.contains("<h2"), headed)
        let keptTitle = try await session.string("window.notesEditor.getTitle()", in: webView)
        XCTAssertEqual(keptTitle, "Thursday Off Cabot")

        try await session.evaluate("window.notesEditor.selectText(\"Sing the song\")", in: webView)
        try await session.evaluate("window.notesEditor.format(\"subheading\")", in: webView)
        let subheaded = try await session.string("window.notesEditor.getHTML()", in: webView)
        XCTAssertTrue(subheaded.contains("<h3"), subheaded)

        try await session.evaluate("window.notesEditor.selectText(\"Sing the song\")", in: webView)
        try await session.evaluate("window.notesEditor.format(\"body\")", in: webView)
        let restored = try await session.string("window.notesEditor.getHTML()", in: webView)
        XCTAssertFalse(restored.contains("<h3"), restored)
        XCTAssertTrue(restored.contains("Sing the song"), restored)

        let selected = try await session.string(
            """
            (() => {
              const title = document.querySelector("[data-note-title], .note-title");
              if (!title) return "missing";
              title.dispatchEvent(new MouseEvent("dblclick", { bubbles: true, cancelable: true }));
              return window.notesEditor.selectionText();
            })()
            """,
            in: webView
        )
        XCTAssertEqual(selected, "Thursday Off Cabot")
    }

    @MainActor
    func testNoteScrollsVerticallyOnly() async throws {
        let webView = try await session.load(session.page)
        let html = "<h2>Previous goals:</h2><p>\(String(repeating: "word ", count: 80))</p><h3>Next</h3>"
        try await session.evaluate(
            "window.notesEditor.setNote(\(try session.json("Goals")), \(try session.json(html)))",
            in: webView
        )
        let script = """
        (() => { const root = document.documentElement; \
        const style = (selector) => getComputedStyle(document.querySelector(selector)); \
        const title = style("[data-note-title]"); const note = style(".noteText"); \
        const heading = style("h2"); const subheading = style("h3"); \
        return [root.scrollWidth <= root.clientWidth, title.fontSize, title.fontWeight, \
        note.fontSize, note.fontWeight, heading.fontSize, heading.fontWeight, \
        subheading.fontSize, subheading.fontWeight].join("|"); })()
        """
        let metrics = try await session.string(script, in: webView)
        XCTAssertEqual(metrics, "true|22px|700|13px|400|13px|700|13px|600")
    }

    @MainActor
    func testHighlightSetsNamedTextAndBackground() async throws {
        let index = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Notes/Editor/index.html")
        let webView = try await session.load(index, appearance: .aqua)
        try await session.evaluate(
            "window.notesEditor.setHTML(\"<p>Hello <span style=\\\"color: #2563eb\\\">blue</span> line</p>\")",
            in: webView
        )
        try await session.evaluate("window.notesEditor.selectAll()", in: webView)
        try await session.evaluate("window.notesEditor.format(\"highlight\")", in: webView)
        try await session.evaluate("window.notesEditor.format(\"color\")", in: webView)
        let untouched = try await session.string("window.notesEditor.getHTML()", in: webView)
        XCTAssertFalse(untouched.contains("<mark"))
        XCTAssertFalse(untouched.contains("#ffe14d"))

        let saved = try await savedHighlightHTML(in: webView)
        let reopened = try await session.load(index, appearance: .aqua)
        try await session.evaluate("window.notesEditor.setHTML(\(try session.json(saved)))", in: reopened)
        let roundTrip = try await session.string("window.notesEditor.getHTML()", in: reopened)
        XCTAssertTrue(roundTrip.contains("data-color=\"blue\""), roundTrip)
        let roundTripPaint = try await highlightPaint(named: "blue", in: reopened)
        XCTAssertEqual(roundTripPaint.text, [0, 136, 255], roundTripPaint.raw)
        XCTAssertEqual(roundTripPaint.alpha, 0.15, accuracy: 0.02, roundTripPaint.raw)

        let dark = try await session.load(index, appearance: .darkAqua)
        try await session.evaluate("window.notesEditor.setHTML(\(try session.json(saved)))", in: dark)
        let mint = try await highlightPaint(named: "blue", in: dark)
        try await session.evaluate("window.notesEditor.selectAll()", in: dark)
        try await session.evaluate("window.notesEditor.format(\"highlight:mint\")", in: dark)
        let darkMint = try await highlightPaint(named: "mint", in: dark)
        XCTAssertEqual(darkMint.text, [0, 218, 195], darkMint.raw)
        XCTAssertEqual(darkMint.background, [0, 218, 195], darkMint.raw)
        XCTAssertEqual(darkMint.alpha, 0.15, accuracy: 0.02, darkMint.raw)
        XCTAssertNotEqual(mint.text, darkMint.text)

        try await session.evaluate("window.notesEditor.selectAll()", in: webView)
        try await session.evaluate("window.notesEditor.format(\"highlight:blue\")", in: webView)
        let cleared = try await session.string("window.notesEditor.getHTML()", in: webView)
        XCTAssertFalse(cleared.contains("<mark"), cleared)
    }

    private struct HighlightPaint {
        var text: [Int]
        var background: [Int]
        var alpha: Double
        var raw: String
    }

    @MainActor
    private func highlightPaint(named name: String, in webView: WKWebView) async throws -> HighlightPaint {
        let raw = try await session.string(
            """
            (() => {
              const mark = document.querySelector('mark[data-color="\(name)"]');
              if (!mark) return "";
              const style = getComputedStyle(mark);
              const read = (value) => {
                const probe = document.createElement("canvas").getContext("2d");
                probe.fillStyle = "#000000";
                probe.fillStyle = value;
                const normalized = String(probe.fillStyle);
                const hex = /^#([0-9a-f]{6})$/i.exec(normalized);
                const rgba = /rgba?\\(([^)]+)\\)/.exec(normalized) || /rgba?\\(([^)]+)\\)/.exec(value);
                let rgb = [];
                let alpha = 1;
                if (hex) {
                  rgb = [0, 2, 4].map((index) => parseInt(hex[1].slice(index, index + 2), 16));
                }
                if (rgba) {
                  const parts = rgba[1].split(",").map((part) => Number(part.trim()));
                  if (!rgb.length) rgb = parts.slice(0, 3).map((part) => Math.round(part));
                  if (parts.length > 3) alpha = parts[3];
                }
                return rgb.concat([alpha]).join(",");
              };
              return read(style.color) + "|" + read(style.backgroundColor)
                + "|" + style.color + "|" + style.backgroundColor;
            })()
            """,
            in: webView
        )
        let pieces = raw.split(separator: "|").map(String.init)
        guard pieces.count >= 2 else {
            throw LibraryError.message("The highlight did not paint. \(raw)")
        }
        func channels(_ value: String) -> (rgb: [Int], alpha: Double) {
            let numbers = value.split(separator: ",").map { Double($0) ?? -1 }
            let rgb = numbers.prefix(3).map { Int($0.rounded()) }
            let alpha = numbers.count > 3 ? numbers[3] : 1
            return (rgb, alpha)
        }
        let text = channels(pieces[0])
        let background = channels(pieces[1])
        return HighlightPaint(text: text.rgb, background: background.rgb, alpha: background.alpha, raw: raw)
    }

    private func assertFeatures(_ html: String) {
        XCTAssertTrue(html.contains("Checklist"))
        XCTAssertTrue(html.contains("Swift proof"))
        XCTAssertTrue(html.contains("f000c610-c2e9-472b-a39b-7651188d396e_ErectileDysfunction.mp3"))
        XCTAssertTrue(
            html.contains("#2563eb")
                || html.contains("37, 99, 235")
                || html.contains("37,99,235")
                || html.lowercased().contains("2563eb")
        )
    }

    private var fixtureHTML: String {
        let blue = #"<p>Hello <span style="color: #2563eb">blue</span> line.</p>"#
        let tasks = """
        <ul data-type="taskList"><li data-checked="false" data-type="taskItem">\
        <label><input type="checkbox"><span></span></label><p>Checklist</p></li></ul>
        """
        let audioPath = "4d57c7e8-8a77-4661-8d1f-2d65ffc05388/composer-2/"
            + "f000c610-c2e9-472b-a39b-7651188d396e_ErectileDysfunction.mp3"
        let audio = #"<figure data-nn-storage-path="\#(audioPath)" data-nn-file-name="ErectileDysfunction.mp3" "#
            + #"data-nn-mime-type="audio/mpeg" class="nn-audio-embed">"#
            + #"<figcaption class="nn-audio-caption">ErectileDysfunction.mp3</figcaption></figure>"#
        return blue + tasks + audio
    }

    @MainActor
    private func savedHighlightHTML(in webView: WKWebView) async throws -> String {
        let colors = [
            ("purple", [203, 48, 224]),
            ("pink", [255, 45, 85]),
            ("orange", [255, 141, 40]),
            ("mint", [0, 200, 179]),
            ("blue", [0, 136, 255])
        ]
        var saved = ""
        for (name, components) in colors {
            try await session.evaluate("window.notesEditor.selectAll()", in: webView)
            try await session.evaluate("window.notesEditor.format(\"highlight:\(name)\")", in: webView)
            let html = try await session.string("window.notesEditor.getHTML()", in: webView)
            XCTAssertTrue(html.contains("data-color=\"\(name)\""), html)
            XCTAssertFalse(html.contains("0.42"), html)
            XCTAssertFalse(html.contains("#ffe14d"), html)
            XCTAssertTrue(
                html.contains("#2563eb") || html.contains("37, 99, 235") || html.contains("37,99,235"),
                html
            )
            let painted = try await highlightPaint(named: name, in: webView)
            XCTAssertEqual(painted.text, components, painted.raw)
            XCTAssertEqual(painted.background, components, painted.raw)
            XCTAssertEqual(painted.alpha, 0.15, accuracy: 0.02, painted.raw)
            saved = html
        }
        return saved
    }
}

final class EditorSession {
    private var retained: [WKWebView] = []
    private var windows: [NSWindow] = []
    private var servers: [EditorFileServer] = []

    var page: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Notes/Editor/index.html")
    }

    @MainActor
    func load(_ index: URL, appearance: NSAppearance.Name = .aqua, localOnly: Bool = false) async throws -> WKWebView {
        XCTAssertTrue(FileManager.default.fileExists(atPath: index.path), "Build the editor page before opening it.")
        let webView = WKWebView(
            frame: NSRect(x: 0, y: 0, width: 800, height: 600),
            configuration: configuration(for: index, localOnly: localOnly)
        )
        let namedAppearance = NSAppearance(named: appearance)
        webView.appearance = namedAppearance
        retained.append(webView)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = namedAppearance
        window.contentView = webView
        windows.append(window)
        let delegate = NavigationWait()
        webView.navigationDelegate = delegate
        objc_setAssociatedObject(webView, &editorDelegateKey, delegate, .OBJC_ASSOCIATION_RETAIN)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            delegate.finished = { continuation.resume() }
            delegate.failed = { error in continuation.resume(throwing: error) }
            webView.load(URLRequest(url: URL(string: "notes-editor://page/index.html")!))
        }
        let deadline = Date().addingTimeInterval(20)
        var lastError = ""
        while Date() < deadline {
            do {
                let ready = try await webView.evaluateJavaScript("window.notesEditorReady === true")
                if (ready as? Bool) == true || (ready as? NSNumber)?.boolValue == true {
                    return webView
                }
            } catch {
                lastError = error.localizedDescription
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw LibraryError.message("The editor did not load. \(lastError)")
    }

    @MainActor
    func evaluate(_ script: String, in webView: WKWebView) async throws {
        _ = try await webView.evaluateJavaScript(script)
    }

    @MainActor
    func string(_ script: String, in webView: WKWebView) async throws -> String {
        let value = try await webView.evaluateJavaScript(script)
        guard let html = value as? String else {
            throw LibraryError.message("The editor did not return the note.")
        }
        return html
    }

    func json(_ value: String) throws -> String {
        let data = try JSONEncoder().encode(value)
        return String(data: data, encoding: .utf8) ?? "\"\""
    }

    private func configuration(for index: URL, localOnly: Bool) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        let server = EditorFileServer(directory: index.deletingLastPathComponent(), localOnly: localOnly)
        servers.append(server)
        configuration.setURLSchemeHandler(server, forURLScheme: "notes-editor")
        return configuration
    }
}

private var editorDelegateKey: UInt8 = 0

private final class NavigationWait: NSObject, WKNavigationDelegate {
    var finished: (() -> Void)?
    var failed: ((Error) -> Void)?

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finished?()
        finished = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed?(error)
        failed = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed?(error)
        failed = nil
    }
}

extension EditorRoundTripTests {
    @MainActor
    func testAudioMoveMapsTypingHistoryAndPreservesOriginalFigure() async throws {
        let card = #"<figure class="nn-audio-embed" data-nn-storage-path="tone.wav" data-opaque="Keep me"><!-- </figure> --><figcaption>Tone</figcaption></figure>"#
        let figures = try XCTUnwrap(ReadingHTML.audioFigures(in: card))
        let encoded = String(decoding: try JSONEncoder().encode(figures), as: UTF8.self)
        let source = try await session.load(session.page)
        try await session.evaluate("notesEditor.setNote('Source', \(session.json("<p>Source words</p>" + card)), '', 1, \(encoded))", in: source)
        try await session.evaluate("notesEditor.selectText('Source words'); notesEditor.insertHTML('Source edit')", in: source)
        let typed = try await session.string("notesEditor.getHTML()", in: source)
        XCTAssertTrue(typed.contains(card))
        try await session.evaluate("""
            notesEditor.lockForAudioMove(1, 'move');
            if (!notesEditor.prepareAudioMove(1, 'move', 0, ['tone.wav'], '')) throw Error('prepare source');
            if (!notesEditor.finishAudioMove(1, 2, 'move')) throw Error('finish source');
            notesEditor.unlockAudioMove('move'); notesEditor.undo();
            """, in: source)
        let undone = try await session.string("notesEditor.getHTML()", in: source)
        XCTAssertTrue(undone.contains("Source words"), undone)
        XCTAssertFalse(undone.contains("tone.wav"), undone)
        try await session.evaluate("notesEditor.redo()", in: source)
        let redone = try await session.string("notesEditor.getHTML()", in: source)
        XCTAssertTrue(redone.contains("Source edit"), redone)
        XCTAssertFalse(redone.contains("tone.wav"), redone)

        let destination = try await session.load(session.page)
        try await session.evaluate("""
            notesEditor.setNote('Destination', '<p>Destination words</p>', '', 1);
            notesEditor.selectText('Destination words'); notesEditor.insertHTML('Destination edit');
            notesEditor.lockForAudioMove(1, 'move');
            if (!notesEditor.prepareAudioMove(1, 'move', null, [], \(session.json(card)))) throw Error('prepare destination');
            if (!notesEditor.finishAudioMove(1, 2, 'move')) throw Error('finish destination');
            notesEditor.unlockAudioMove('move'); notesEditor.undo();
            """, in: destination)
        let destinationUndo = try await session.string("notesEditor.getHTML()", in: destination)
        XCTAssertTrue(destinationUndo.contains("Destination words"), destinationUndo)
        XCTAssertTrue(destinationUndo.contains(card), destinationUndo)
        try await session.evaluate("notesEditor.redo()", in: destination)
        let destinationRedo = try await session.string("notesEditor.getHTML()", in: destination)
        XCTAssertTrue(destinationRedo.contains("Destination edit"), destinationRedo)
        XCTAssertTrue(destinationRedo.contains(card), destinationRedo)
    }
}

extension EditorRoundTripTests {
    @MainActor
    func testSupersededLoadCannotReplaceTheCurrentDocumentOrUnlockIt() async throws {
        let webView = try await session.load(session.page)
        let result = try await session.string("""
            (() => {
                notesEditor.setNote('Current', '<p>Current body</p>', '', 2, null, true);
                if (notesEditor.acknowledgeLoad(1)) throw Error('stale acknowledgement');
                notesEditor.insertText('Blocked before acknowledgement');
                if (!notesEditor.acknowledgeLoad(2)) throw Error('current acknowledgement');
                notesEditor.selectText('Current body');
                notesEditor.insertHTML('Current edit');
                const capture = notesEditor.lockForAudioMove(2, 'owner');
                notesEditor.setNote('Obsolete', '<p>Obsolete body</p>', '', 1);
                notesEditor.unlockAudioMove('stale owner');
                notesEditor.insertText('Blocked');
                const stillLocked = notesEditor.lockForAudioMove(2, 'other') === null;
                notesEditor.unlockAudioMove('owner');
                const afterUnlock = notesEditor.lockForAudioMove(2, 'other');
                return JSON.stringify({ sameCapture: capture === afterUnlock, stillLocked,
                    title: notesEditor.getTitle(), html: notesEditor.getHTML() });
            })()
            """, in: webView)
        XCTAssertEqual(result, #"{"sameCapture":true,"stillLocked":true,"title":"Current","html":"<p>Current editCurrent body</p>"}"#)
    }
}

extension EditorRoundTripTests {
    @MainActor
    func testRenamedAudioPreservesEachFigureThroughSaveMoveAndReopen() async throws {
        let path = "tone.wav"
        let name = #"New & "quoted" <clip>.wav"#
        let first = #"<figure class="nn-audio-embed extra" data-nn-storage-path="tone.wav" data-nn-file-name="First" data-opaque="A &amp; &quot;B&quot;"><!-- </figure> --><figcaption data-caption="first"><strong>First</strong><!-- caption comment --></figcaption><span data-extra="keep">Other content</span></figure>"#
        let second = #"<figure class="nn-audio-embed" data-nn-storage-path="tone.wav" data-nn-file-name="Second" data-opaque="Second &amp; distinct"><figcaption>Second</figcaption><!-- selected </figure> --></figure>"#
        let prefix = "<p><strong>Before</strong></p>"
        let between = "<p>Between</p>"
        let suffix = "<p><em>After</em></p>"
        let body = prefix + first + between + second + suffix

        func open(_ html: String, in webView: WKWebView) async throws {
            let figures = try XCTUnwrap(ReadingHTML.audioFigures(in: html))
            let encoded = String(decoding: try JSONEncoder().encode(figures), as: UTF8.self)
            try await session.evaluate("notesEditor.setNote('Audio', \(session.json(html)), '', undefined, \(encoded))", in: webView)
        }

        for autosaved in [false, true] {
            let (url, database) = try Fixture.importedLibrary()
            defer { try? FileManager.default.removeItem(at: url) }
            let source = try database.createNote(folderID: nil)
            let destination = try database.createNote(folderID: nil)
            var stored = try database.saveNote(id: source.id, title: "Audio", bodyHTML: body,
                                               createdAtSource: source.createdAtSource)
            let webView = try await session.load(session.page)
            try await open(body, in: webView)
            try await session.evaluate("""
                notesEditor.renameAudio(\(session.json(path)), \(session.json(name)));
                notesEditor.selectText('Between'); notesEditor.insertHTML('Edited ');
                """, in: webView)
            let edited = try await session.string("notesEditor.getHTML()", in: webView)
            let figures = try XCTUnwrap(ReadingHTML.audioFigures(in: edited))
            XCTAssertEqual(figures.map(\.path), [path, path])
            XCTAssertEqual(figures.map(\.fileName), [name, name])
            let escapedCaption = #"New &amp; "quoted" &lt;clip&gt;.wav"#
            XCTAssertTrue(figures[0].html.contains("<strong>\(escapedCaption)</strong><!-- caption comment -->"))
            XCTAssertTrue(figures[0].html.contains(#"data-opaque="A &amp; &quot;B&quot;""#))
            XCTAssertTrue(figures[0].html.contains(#"<span data-extra="keep">Other content</span>"#))
            XCTAssertTrue(figures[0].html.contains("<!-- </figure> -->"))
            XCTAssertTrue(figures[1].html.contains("<figcaption>\(escapedCaption)</figcaption><!-- selected </figure> -->"))
            XCTAssertTrue(figures[1].html.contains(#"data-opaque="Second &amp; distinct""#))
            XCTAssertEqual(edited, prefix + figures[0].html + "<p>Edited Between</p>" + figures[1].html + suffix)

            if autosaved {
                stored = try database.saveNote(id: source.id, title: "Audio", bodyHTML: edited,
                                               createdAtSource: source.createdAtSource)
                try await open(stored.bodyHTML, in: webView)
                let reopened = try await session.string("notesEditor.getHTML()", in: webView)
                XCTAssertEqual(reopened, edited)
            }
            try database.moveAudio(at: 1, matchingPaths: [path, path], from: source.id,
                                   to: .existing(destination.id),
                                   expected: [source.id: AudioMoveContent(stored), destination.id: AudioMoveContent(destination)],
                                   drafts: autosaved ? [:] : [source.id: AudioMoveContent(title: "Audio", html: edited)])
            let savedSource = try database.note(id: source.id).bodyHTML
            let savedDestination = try database.note(id: destination.id).bodyHTML
            XCTAssertEqual(savedSource, prefix + figures[0].html + "<p>Edited Between</p>" + suffix)
            XCTAssertEqual(savedDestination, destination.bodyHTML + figures[1].html)
            for html in [savedSource, savedDestination] {
                try await open(html, in: webView)
                let reopened = try await session.string("notesEditor.getHTML()", in: webView)
                XCTAssertEqual(reopened, html)
            }
        }
    }
}

private struct EditorChangePayload: Decodable {
    let generation: Int
    let documentRevision: Int
    let title: String
    let html: String
}

private final class EditorChangeReceiver: NSObject, WKScriptMessageHandler {
    private let receive: (Data) -> Void

    init(receive: @escaping (Data) -> Void) {
        self.receive = receive
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if let body = message.body as? String {
            receive(Data(body.utf8))
        }
    }
}

extension EditorRoundTripTests {
    @MainActor
    func testPracticeSnapshotReadsPendingTypingWithoutChangingSelectionOrUndo() async throws {
        let webView = try await session.load(session.page)
        let (url, database) = try Fixture.importedLibrary()
        defer { try? FileManager.default.removeItem(at: url) }
        let note = try database.createNote(folderID: nil)
        let store = LibraryStore()
        store.load(file: url)
        let editorID = UUID()
        let acknowledged = expectation(description: "Normal autosave persists pending editor text")
        let receiver = EditorChangeReceiver { data in
            guard let change = try? JSONDecoder().decode(EditorChangePayload.self, from: data),
                  change.html.contains("Pending") else { return }
            XCTAssertFalse((try? database.note(id: note.id).bodyHTML.contains("Pending")) ?? true)
            store.recordEditorDraft(editorID: editorID, noteID: note.id, generation: change.generation,
                                    documentRevision: change.documentRevision, expected: AudioMoveContent(note),
                                    content: AudioMoveContent(title: change.title, html: change.html)) { _ in
                acknowledged.fulfill()
            }
        }
        let messages = webView.configuration.userContentController
        messages.add(receiver, name: "noteChanged")
        defer { messages.removeScriptMessageHandler(forName: "noteChanged") }
        let card = #"<figure class="nn-audio-embed" data-nn-storage-path="test.wav" data-nn-file-name="Test.wav" data-opaque="keep"><figcaption>Test.wav</figcaption></figure>"#
        let source = "<p>Original</p>" + card
        let json = try await session.string("""
            (() => {
              const body = \(try session.json(source));
              const figure = {path: 'test.wav', html: \(try session.json(card))};
              notesEditor.setNote('Title', body, '', 7, [figure], true);
              if (JSON.parse(notesEditor.practiceSnapshot(7)).status !== 'loading') throw Error('load gate');
              notesEditor.acknowledgeLoad(7);
              notesEditor.selectText('Original');
              notesEditor.insertHTML('Pending ');
              const selection = getSelection();
              const anchor = selection.anchorNode;
              const offset = selection.anchorOffset;
              const snapshot = notesEditor.practiceSnapshot(7);
              if (anchor !== selection.anchorNode || offset !== selection.anchorOffset) throw Error('caret changed');
              if (snapshot !== notesEditor.practiceSnapshot(7)) throw Error('revision changed');
              if (JSON.parse(notesEditor.practiceSnapshot(6)).status !== 'loading') throw Error('stale load');
              return snapshot;
            })()
            """, in: webView)
        let capture = try JSONDecoder().decode(PracticeEditorCapture.self, from: Data(json.utf8))
        XCTAssertEqual(capture.title, "Title")
        XCTAssertEqual(capture.generation, 7)
        XCTAssertNotNil(capture.documentRevision)
        let html = try XCTUnwrap(capture.html)
        XCTAssertTrue(html.contains("Pending Original"))
        XCTAssertTrue(html.contains(card))
        XCTAssertFalse(try database.note(id: note.id).bodyHTML.contains("Pending"))
        await fulfillment(of: [acknowledged], timeout: 4)
        XCTAssertEqual(try database.note(id: note.id).bodyHTML, html)
        messages.removeScriptMessageHandler(forName: "noteChanged")
        try await session.evaluate("notesEditor.undo()", in: webView)
        let undone = try await session.string("notesEditor.getHTML()", in: webView)
        XCTAssertFalse(undone.contains("Pending"))
        XCTAssertTrue(undone.contains(card))
        try await session.evaluate("notesEditor.redo()", in: webView)
        let redone = try await session.string("notesEditor.getHTML()", in: webView)
        XCTAssertEqual(redone, html)
    }
}
