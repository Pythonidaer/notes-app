import AVFoundation
import Combine
import OSLog
import SwiftUI
import WebKit

struct EditorFormatState: Decodable, Equatable {
    var bold = false
    var italic = false
    var underline = false
    var strike = false
    var block = "body"
    var highlight = ""
}

struct FindMatchSummary: Decodable, Equatable {
    var count = 0
    var index = 0
}

@MainActor
final class EditorBridge: ObservableObject {
    weak var webView: WKWebView?
    private var ready = false
    private var findQuery = ""

    func attach(_ webView: WKWebView) {
        self.webView = webView
        ready = false
    }

    func detach(_ webView: WKWebView) {
        guard self.webView === webView else { return }
        self.webView = nil
        ready = false
    }

    func practiceContent(forNoteID noteID: String, in window: NSWindow) async throws -> AudioMoveContent {
        guard let coordinator = webView?.navigationDelegate as? NoteEditorWebView.Coordinator else {
            throw LibraryError.message("The editor is loading. Try Start again.")
        }
        return try await coordinator.capturePracticeContent(forNoteID: noteID, in: window)
    }

    func html() async throws -> String {
        guard let webView else {
            throw LibraryError.message("The editor is not open.")
        }
        try await waitUntilReady(webView)
        let value = try await webView.evaluateJavaScript("window.notesEditor.getHTML()")
        guard let html = value as? String else {
            throw LibraryError.message("The editor did not return the note.")
        }
        return html
    }

    func format(_ command: String) async {
        guard let webView, let literal = jsonLiteral(command) else { return }
        _ = try? await webView.evaluateJavaScript("window.notesEditor.format(\(literal))")
    }

    /// Remembers the editor caret before Aa steals focus, so format commands keep the intended block.
    func rememberSelection() async {
        guard let webView else { return }
        _ = try? await webView.evaluateJavaScript("window.notesEditor.rememberSelection()")
    }

    /// Puts the insertion point at the start of the note so typing begins in the title.
    func focusAtStart() async {
        guard let webView else { return }
        webView.window?.makeFirstResponder(webView)
        _ = try? await webView.evaluateJavaScript("window.notesEditor.focusStart()")
    }

    func insertHTML(_ html: String) async {
        guard let webView, let literal = jsonLiteral(html) else { return }
        _ = try? await webView.evaluateJavaScript("window.notesEditor.insertHTML(\(literal))")
    }

    /// Embeds `audio` at the insertion point as one undoable edit. Returns false when the editor did not take it.
    func insertAudioAttachment(_ audio: RecordedAudio) async -> Bool {
        guard let webView,
              let data = try? JSONEncoder().encode(audio),
              let payload = String(data: data, encoding: .utf8),
              let literal = jsonLiteral(payload)
        else { return false }
        return await boolResult("window.notesEditor.insertAudio(\(literal))", in: webView)
    }

    /// Changes the name shown on every figure for `storagePath` in the open note.
    func renameAudioAttachment(storagePath: String, to name: String) async {
        guard let webView, let path = jsonLiteral(storagePath), let label = jsonLiteral(name) else { return }
        _ = await boolResult("window.notesEditor.renameAudio(\(path), \(label))", in: webView)
    }

    /// Removes the figure for `storagePath` from the open note. The audio file is not deleted.
    func removeAudioAttachment(storagePath: String) async {
        guard let webView, let path = jsonLiteral(storagePath) else { return }
        _ = await boolResult("window.notesEditor.removeAudio(\(path))", in: webView)
    }

    /// Adds one paragraph per entry of `paragraphs` right after the figure for `storagePath`.
    ///
    /// Returns false when that figure is not in the open note.
    func insertTranscript(_ paragraphs: [String], afterAudioWithStoragePath storagePath: String) async -> Bool {
        guard let webView,
              let path = jsonLiteral(storagePath),
              let data = try? JSONEncoder().encode(paragraphs),
              let list = String(data: data, encoding: .utf8)
        else { return false }
        return await boolResult("window.notesEditor.insertTranscript(\(path), \(list))", in: webView)
    }

    private func boolResult(_ script: String, in webView: WKWebView) async -> Bool {
        guard (try? await waitUntilReady(webView)) != nil,
              let value = try? await webView.evaluateJavaScript(script)
        else { return false }
        return (value as? Bool) == true || (value as? NSNumber)?.boolValue == true
    }

    /// Highlights `query` in the open note and returns how many matches there are.
    func updateFind(query: String) async -> FindMatchSummary {
        findQuery = query
        return await findCommand("find", query)
    }

    func findNext() async -> FindMatchSummary {
        await findCommand("findNext")
    }

    func findPrevious() async -> FindMatchSummary {
        await findCommand("findPrevious")
    }

    /// Replaces the current match. The note keeps the new text.
    func replaceFind(with replacement: String) async -> FindMatchSummary {
        await findCommand("replaceCurrent", replacement)
    }

    /// Replaces every match in the open note.
    func replaceEveryFind(with replacement: String) async -> FindMatchSummary {
        await findCommand("replaceAll", replacement)
    }

    /// Drops the find highlights. Replacements already made stay in the note.
    func clearFind() async {
        findQuery = ""
        guard let webView else { return }
        _ = try? await webView.evaluateJavaScript("window.notesEditor.clearFind()")
    }

    func formatState() async -> EditorFormatState {
        guard let webView else { return EditorFormatState() }
        guard let value = try? await webView.evaluateJavaScript("window.notesEditor.formatState()"),
              let json = value as? String,
              let data = json.data(using: .utf8),
              let state = try? JSONDecoder().decode(EditorFormatState.self, from: data)
        else {
            return EditorFormatState()
        }
        return state
    }

    private func jsonLiteral(_ value: String) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func setNote(title: String, html: String, dateHeading: String, generation: Int, in webView: WKWebView) async throws -> AudioMoveContent {
        try await waitUntilReady(webView)
        try Task.checkCancellation()
        guard self.webView === webView, let titleLiteral = jsonLiteral(title),
              let htmlLiteral = jsonLiteral(html),
              let dateLiteral = jsonLiteral(dateHeading),
              let figuresLiteral = String(data: try JSONEncoder().encode(ReadingHTML.audioFigures(in: html)), encoding: .utf8)
        else { throw LibraryError.message("The editor could not encode the note.") }
        let result = try await webView.evaluateJavaScript(
            "window.notesEditor.setNote(\(titleLiteral), \(htmlLiteral), \(dateLiteral), \(generation), \(figuresLiteral), true)"
        )
        guard let result = result as? String else { throw LibraryError.message("The editor could not read the note.") }
        return try JSONDecoder().decode(AudioMoveContent.self, from: Data(result.utf8))
    }

    func restoreFind() async {
        if !findQuery.isEmpty {
            _ = await updateFind(query: findQuery)
        }
    }

    private func findCommand(_ name: String, _ argument: String? = nil) async -> FindMatchSummary {
        guard let webView else { return FindMatchSummary() }
        let script: String
        if let argument, let literal = jsonLiteral(argument) {
            script = "window.notesEditor.\(name)(\(literal))"
        } else if argument == nil {
            script = "window.notesEditor.\(name)()"
        } else {
            return FindMatchSummary()
        }
        guard let value = try? await webView.evaluateJavaScript(script),
              let json = value as? String,
              let data = json.data(using: .utf8),
              let summary = try? JSONDecoder().decode(FindMatchSummary.self, from: data)
        else {
            return FindMatchSummary()
        }
        return summary
    }

    private func waitUntilReady(_ webView: WKWebView) async throws {
        try Task.checkCancellation()
        if ready, self.webView === webView { return }
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, self.webView === webView {
            if let value = try? await webView.evaluateJavaScript("window.notesEditorReady === true"),
               (value as? Bool) == true || (value as? NSNumber)?.boolValue == true {
                try Task.checkCancellation()
                guard self.webView === webView else { break }
                ready = true
                return
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw LibraryError.message("The editor did not load.")
    }
}

private struct EditorChange: Decodable {
    var generation: Int
    var documentRevision: Int
    var title: String
    var html: String
}

struct NoteEditorWebView: NSViewRepresentable {
    @ObservedObject var bridge: EditorBridge
    var noteID: String
    var store: LibraryStore
    var title: String
    var html: String
    var dateHeading: String
    var colorScheme: String
    var onReady: () -> Void
    var onFailure: () -> Void
    /// The user clicked an audio card in the note.
    var onAudioSelected: (EmbeddedAudioClip) -> Void = { _ in }


    var dropTarget: AudioImportDropTarget? = nil

    func audioImportDropTarget(_ target: AudioImportDropTarget) -> Self {
        var editor = self
        editor.dropTarget = target
        return editor
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            bridge: bridge,
            noteID: noteID,
            title: title,
            html: html,
            dateHeading: dateHeading,
            onReady: onReady,
            onFailure: onFailure,
            store: store
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.suppressesIncrementalRendering = true
        store.moveEditors.add(context.coordinator)
        configuration.userContentController.add(context.coordinator, name: "moveAudioMenu")
        configuration.userContentController.add(context.coordinator, name: "noteChanged")
        configuration.userContentController.add(context.coordinator, name: "audioSelected")
        configuration.userContentController.add(context.coordinator, name: "audioToggle")
        configuration.userContentController.add(context.coordinator, name: "audioMetadata")
        configuration.userContentController.add(context.coordinator, name: "openLink")
        let editorDirectory = Bundle.main.resourceURL?.appendingPathComponent("Editor", isDirectory: true)
        if let editorDirectory {
            #if NOTES_DEV
            let server = EditorFileServer(directory: editorDirectory, localOnly: true)
            #else
            let server = EditorFileServer(directory: editorDirectory)
            #endif
            context.coordinator.server = server
            configuration.setURLSchemeHandler(server, forURLScheme: "notes-editor")
        }
        let webView = NotePageWebView(frame: .zero, configuration: configuration)
        webView.isHidden = true
        webView.fileDrop.target = dropTarget
        if !webView.registeredDraggedTypes.contains(.fileURL) {
            webView.registerForDraggedTypes(webView.registeredDraggedTypes + [.fileURL])
        }
        webView.setValue(false, forKey: "drawsBackground")
        webView.underPageBackgroundColor = .clear
        webView.appearance = NSAppearance(named: colorScheme == "dark" ? .darkAqua : .aqua)
        webView.navigationDelegate = context.coordinator
        confineScrollingToVertical(webView)
        bridge.attach(webView)
        if editorDirectory != nil {
            webView.load(URLRequest(url: EditorFileServer.pageURL))
        } else {
            webView.loadHTMLString("<p>The editor page is missing.</p>", baseURL: nil)
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        bridge.webView = webView
        (webView as? NotePageWebView)?.fileDrop.target = dropTarget
        webView.appearance = NSAppearance(named: colorScheme == "dark" ? .darkAqua : .aqua)
        confineScrollingToVertical(webView)
        context.coordinator.onReady = onReady
        context.coordinator.onFailure = onFailure
        context.coordinator.onAudioSelected = onAudioSelected
        context.coordinator.dateHeading = dateHeading
        if context.coordinator.noteID != noteID {
            // Hide the previous document before asking WebKit to load the new note.
            webView.isHidden = true
            context.coordinator.flushDraft()
            context.coordinator.noteID = noteID
            context.coordinator.sync = NoteEditorSync()
            context.coordinator.appliedHTML = nil
            context.coordinator.title = title
            context.coordinator.html = html
            guard context.coordinator.pageReady else { return }
            context.coordinator.loadNoteIntoEditor(in: webView, announceReady: true)
            return
        }
        guard context.coordinator.appliedHTML != nil else {
            context.coordinator.title = title
            context.coordinator.html = html
            guard context.coordinator.pageReady else { return }
            context.coordinator.loadNoteIntoEditor(in: webView, announceReady: true)
            return
        }
        guard !store.isMovingAudio(in: noteID), !context.coordinator.hasEditorLock else { return }
        if context.coordinator.isLoadingNote {
            context.coordinator.title = title
            context.coordinator.html = html
            context.coordinator.loadNoteIntoEditor(in: webView, announceReady: false)
            return
        }
        guard let incoming = context.coordinator.sync.noteToApply(storedTitle: title, storedHTML: html) else {
            return
        }
        context.coordinator.title = incoming.title
        context.coordinator.html = incoming.html
        guard context.coordinator.pageReady else { return }
        context.coordinator.loadNoteIntoEditor(in: webView, announceReady: false)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        for name in ["noteChanged", "audioSelected", "audioToggle", "audioMetadata", "moveAudioMenu", "openLink"] {
            webView.configuration.userContentController.removeScriptMessageHandler(forName: name)
        }
        coordinator.cancelLoad()
        coordinator.flushDraft()
        coordinator.playbackObservation = nil
        coordinator.bridge.detach(webView)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler, AudioMoveEditor {
        var bridge: EditorBridge
        var noteID: String
        var title: String
        var html: String
        var dateHeading: String
        var onReady: () -> Void
        var onFailure: () -> Void
        var onAudioSelected: (EmbeddedAudioClip) -> Void = { _ in }
        let editorID = UUID()
        private weak var store: LibraryStore?
        private var acknowledgedEditorContent: AudioMoveContent?
        private var rejectEditorChanges = false
        private var capturedClosingDraft = false
        private var editorLock: UUID?
        var hasEditorLock: Bool { editorLock != nil }
        private var lastDocumentRevision = -1
        private var loadTask: Task<Void, Never>?
        private var announceReadyAfterLoad = false
        private var requestedLoad: (noteID: String, content: AudioMoveContent, dateHeading: String)?
        var isLoadingNote: Bool { loadTask != nil }

        func cancelLoad() {
            loadTask?.cancel()
            loadTask = nil
            requestedLoad = nil
        }

        func flushDraft() {
            guard let store, !store.isMovingAudio(in: noteID) else { return }
            do { try store.flushEditorDrafts(for: noteID, editorID: editorID) }
            catch { store.status = error.localizedDescription }
        }
        private var loadedContent: AudioMoveContent?
        private var loadedGeneration: Int?
        var hostWindow: NSWindow? { bridge.webView?.window }

        var isMounted: Bool {
            guard let page = bridge.webView as? NotePageWebView else { return false }
            return page.navigationDelegate === self && page.window != nil && !page.hostWindowClosed
        }

        var moveBaseline: AudioMoveContent? {
            loadedGeneration == loadGeneration ? loadedContent : nil
        }

        func capturePracticeContent(forNoteID id: String, in window: NSWindow) async throws -> AudioMoveContent {
            guard isMounted, let webView = bridge.webView, webView.window === window, noteID == id,
                  moveBaseline != nil, !isLoadingNote else {
                throw LibraryError.message("The editor is loading. Try Start again.")
            }
            let generation = loadGeneration
            let value = try await webView.evaluateJavaScript("window.notesEditor.practiceSnapshot(\(generation))")
            guard isMounted, bridge.webView === webView, webView.window === window, noteID == id,
                  loadGeneration == generation, !isLoadingNote else {
                throw LibraryError.message("The note changed during capture. Try Start again.")
            }
            guard let json = value as? String else {
                throw LibraryError.message("The editor did not return the practice text. Try Start again.")
            }
            let capture = try JSONDecoder().decode(PracticeEditorCapture.self, from: Data(json.utf8))
            if capture.status == "composing" {
                throw LibraryError.message("Finish composing text in the note, then try Start again.")
            }
            guard capture.status == "ready", capture.generation == generation,
                  let revision = capture.documentRevision, revision >= lastDocumentRevision,
                  let title = capture.title, let html = capture.html,
                  let saved = moveBaseline, let baseline = acknowledgedEditorContent else {
                throw LibraryError.message("The editor changed during capture. Try Start again.")
            }
            return AudioMoveContent(title: title == baseline.title ? saved.title : title,
                                    html: html == baseline.html ? saved.html : html)
        }

        func lockForAudioMove() async throws -> AudioMoveEditorSnapshot {
            guard isMounted, let webView = bridge.webView, moveBaseline != nil, !isLoadingNote else {
                throw LibraryError.message("An open editor is still loading. Try the move again.")
            }
            guard editorLock == nil else {
                throw LibraryError.message("An open editor is busy. Try again.")
            }
            let owner = UUID()
            let generation = loadGeneration
            let id = noteID
            editorLock = owner
            do {
                let value = try await webView.evaluateJavaScript(
                    "window.notesEditor.lockForAudioMove(\(generation), '\(owner.uuidString)')"
                )
                guard isMounted, noteID == id, loadGeneration == generation, editorLock == owner,
                      let json = value as? String else {
                    throw LibraryError.message("An open editor is busy. Try again.")
                }
                let snapshot = try JSONDecoder().decode(AudioMoveEditorSnapshot.self, from: Data(json.utf8))
                let capture = AudioMoveEditorSnapshot(loaded: acknowledgedEditorContent ?? snapshot.loaded,
                    current: snapshot.current, documentRevision: snapshot.documentRevision)
                recordDraft(capture.current, revision: capture.documentRevision)
                return capture
            } catch {
                if editorLock == owner { unlockAudioMove() }
                throw error
            }
        }

        func prepareAudioMove(removing index: Int?, paths: [String], figure: String) async throws {
            guard let webView = bridge.webView, let owner = editorLock,
                  let paths = json(paths), let figure = json(figure),
                  let index = json(index),
                  try await webView.evaluateJavaScript("window.notesEditor.prepareAudioMove(\(loadGeneration), '\(owner.uuidString)', \(index), \(paths), \(figure))") as? Bool == true
            else { throw LibraryError.message("The editor could not map the audio move. Reopen the note and try again.") }
        }

        func finishAudioMove(saved: AudioMoveContent) async throws {
            guard let webView = bridge.webView, let owner = editorLock else {
                throw LibraryError.message("The editor closed.")
            }
            let previous = loadGeneration
            let id = noteID
            let next = previous + 1
            guard let value = try await webView.evaluateJavaScript("window.notesEditor.finishAudioMove(\(previous), \(next), '\(owner.uuidString)')") as? String,
                  let content = try? JSONDecoder().decode(AudioMoveContent.self, from: Data(value.utf8))
            else { throw LibraryError.message("The editor could not display the audio move.") }
            guard isMounted, noteID == id, loadGeneration == previous, editorLock == owner else { return }
            loadGeneration = next
            loadedGeneration = next
            loadedContent = saved
            acknowledgedEditorContent = content
            appliedHTML = saved.html
            sync.didLoad(title: saved.title, html: saved.html)
        }

        func invalidateAfterAudioMove() {
            rejectEditorChanges = true
        }

        func unlockAudioMove() {
            guard let owner = editorLock else { return }
            editorLock = nil
            guard !rejectEditorChanges else { return }
            bridge.webView?.evaluateJavaScript(
                "window.notesEditor?.unlockAudioMove('\(owner.uuidString)')", completionHandler: nil
            )
        }

        private struct MoveMenuMessage: Decodable {
            let generation: Int
            let selection: AudioMoveSelection
        }

        private func showMoveAudioMenu(_ message: WKScriptMessage) {
            guard let body = message.body as? String,
                  let menuMessage = try? JSONDecoder().decode(MoveMenuMessage.self, from: Data(body.utf8)),
                  menuMessage.generation == loadGeneration, moveBaseline != nil,
                  let webView = message.webView, let window = webView.window else { return }
            let request = AudioMoveRequest(noteID: noteID, editorID: editorID,
                                           generation: loadGeneration, selection: menuMessage.selection)
            guard let store else { return }
            let menu = NSMenu()
            let move = NSMenuItem(title: "Move to", action: nil, keyEquivalent: "")
            move.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            let destinations = NSMenu()
            destinations.autoenablesItems = false
            let newNoteFolders = NSMenu()
            newNoteFolders.autoenablesItems = false
            for (folderID, name, depth) in audioMoveFolderEntries(store.folders) {
                let folder = NSMenuItem(title: name, action: nil, keyEquivalent: "")
                folder.indentationLevel = depth
                let notes = NSMenu()
                notes.autoenablesItems = false
                let candidates = audioMoveNoteEntries(store.notes, folderID: folderID, excluding: request.noteID)
                for note in candidates {
                    notes.addItem(destinationItem(note.label, request: request, destination: .existing(note.id)))
                }
                if candidates.isEmpty {
                    let empty = NSMenuItem(title: "No other notes", action: nil, keyEquivalent: "")
                    empty.isEnabled = false
                    notes.addItem(empty)
                }
                folder.submenu = notes
                destinations.addItem(folder)
                let newDestination = destinationItem(name, request: request, destination: .newNote(title: "", folderID: folderID))
                newDestination.indentationLevel = depth
                newNoteFolders.addItem(newDestination)
            }
            destinations.addItem(.separator())
            let newNote = NSMenuItem(title: "New Note", action: nil, keyEquivalent: "")
            newNote.submenu = newNoteFolders
            destinations.addItem(newNote)
            move.submenu = destinations
            menu.addItem(move)
            let point = webView.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
            menu.popUp(positioning: nil, at: point, in: webView)
        }

        private func destinationItem(_ title: String, request: AudioMoveRequest, destination: AudioMoveDestination) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(moveAudio(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = (request, destination)
            return item
        }

        @objc private func moveAudio(_ sender: NSMenuItem) {
            guard let (request, destination) = sender.representedObject as? (AudioMoveRequest, AudioMoveDestination),
                  request.noteID == noteID, request.generation == loadGeneration, let store else { return }
            Task {
                do {
                    try await store.moveAudio(request, to: destination)
                } catch {
                    guard let window = bridge.webView?.window else { return }
                    let alert = NSAlert()
                    alert.messageText = "Couldn’t Move Audio"
                    alert.informativeText = error.localizedDescription
                    alert.beginSheetModal(for: window, completionHandler: nil)
                }
            }
        }

        var pageReady = false
        var appliedHTML: String?
        var sync = NoteEditorSync()
        var loadGeneration = 0
        var server: EditorFileServer?
        private let playback = AudioPlaybackCoordinator.shared
        var playbackObservation: AnyCancellable?
        private var lastPlaybackSnapshot: PlaybackSnapshot?

        private struct AudioMessage: Decodable {
            var generation: Int
            var storagePath: String
            var fileName: String
            var uploadedAt: String
        }

        private struct AudioMetadata: Encodable {
            var path: String
            var key: String?
            var duration: TimeInterval?
            var missing: Bool
        }

        private struct PlaybackSnapshot: Encodable, Equatable {
            var key: String?
            var elapsed: TimeInterval
            var duration: TimeInterval
            var isPlaying: Bool
            var isComplete: Bool
        }

        init(
            bridge: EditorBridge,
            noteID: String,
            title: String,
            html: String,
            dateHeading: String,
            onReady: @escaping () -> Void,
            onFailure: @escaping () -> Void,
            store: LibraryStore
        ) {
            self.bridge = bridge
            self.noteID = noteID
            self.title = title
            self.html = html
            self.dateHeading = dateHeading
            self.onReady = onReady
            self.onFailure = onFailure
            self.store = store
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard bridge.webView === webView else { return }
            webView.isHidden = true
            cancelLoad()
            bridge.attach(webView)
            pageReady = true
            lastPlaybackSnapshot = nil
            playbackObservation = playback.$state
                .removeDuplicates()
                .sink { [weak self, weak webView] state in
                    guard let self, let webView else { return }
                    sendPlayback(state, to: webView)
                }
            confineScrollingToVertical(webView)
            loadNoteIntoEditor(in: webView, announceReady: true)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            failEditor(in: webView, reason: "WebKit content process terminated")
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            failNavigation(in: webView, error: error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            failNavigation(in: webView, error: error)
        }

        private func failNavigation(in webView: WKWebView, error: Error) {
            let failure = error as NSError
            guard failure.domain != NSURLErrorDomain || failure.code != NSURLErrorCancelled else { return }
            failEditor(in: webView, reason: "\(failure.domain) (\(failure.code))")
        }

        private func failEditor(in webView: WKWebView, reason: String) {
            guard bridge.webView === webView else { return }
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "Notes", category: "Editor")
                .error("Switching to the native reader. \(reason, privacy: .public)")
            pageReady = false
            cancelLoad()
            loadGeneration += 1
            playbackObservation = nil
            bridge.detach(webView)
            onFailure()
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url,
               Self.openExternalLink(url) {
                decisionHandler(.cancel)
                return
            }
            #if NOTES_DEV
            let isEditorPage = navigationAction.request.url == EditorFileServer.pageURL
            decisionHandler(isEditorPage && navigationAction.targetFrame?.isMainFrame == true ? .allow : .cancel)
            #else
            decisionHandler(.allow)
            #endif
        }

        fileprivate static func openExternalLink(_ url: URL) -> Bool {
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                return false
            }
            NSWorkspace.shared.open(url)
            return true
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.frameInfo.isMainFrame, message.webView === bridge.webView else { return }
            if message.name == "moveAudioMenu" {
                showMoveAudioMenu(message)
                return
            }
            if message.name == "openLink" {
                if let href = message.body as? String, let url = URL(string: href) {
                    _ = Self.openExternalLink(url)
                }
                return
            }
            if ["audioSelected", "audioToggle", "audioMetadata"].contains(message.name) {
                guard let body = message.body as? String,
                      let data = body.data(using: .utf8),
                      let audio = try? JSONDecoder().decode(AudioMessage.self, from: data),
                      audio.generation == loadGeneration, !audio.storagePath.isEmpty,
                      let webView = message.webView
                else { return }
                if message.name == "audioMetadata" {
                    sendMetadata(for: audio, to: webView)
                    return
                }
                guard appliedHTML != nil else { return }
                if message.name == "audioSelected" {
                    onAudioSelected(EmbeddedAudioClip(
                        storagePath: audio.storagePath, fileName: audio.fileName, uploadedAt: audio.uploadedAt
                    ))
                } else if let url = audioURL(for: audio.storagePath) {
                    playback.toggleAttachment(at: url)
                }
                return
            }
            guard appliedHTML != nil, !rejectEditorChanges, !capturedClosingDraft,
                  message.name == "noteChanged",
                  let body = message.body as? String,
                  let data = body.data(using: .utf8),
                  let change = try? JSONDecoder().decode(EditorChange.self, from: data),
                  change.generation == loadGeneration
            else { return }
            recordDraft(AudioMoveContent(title: change.title, html: change.html), revision: change.documentRevision)
        }

        func captureDraftBeforeClosing() async throws {
            if rejectEditorChanges { return } // This editor's captured content was already committed.
            let id = noteID
            await loadTask?.value
            guard let store, noteID == id, !store.isMovingAudio(in: id) else {
                throw LibraryError.message("The editor is busy. Try closing the note again.")
            }
            let generation = loadGeneration
            _ = try await lockForAudioMove()
            do {
                guard noteID == id, loadGeneration == generation else {
                    throw LibraryError.message("The note changed while its window was closing.")
                }
                try store.flushEditorDrafts(for: id, editorID: editorID)
                capturedClosingDraft = true
            } catch {
                unlockAudioMove()
                throw error
            }
        }

        private func recordDraft(_ editorContent: AudioMoveContent, revision: Int) {
            guard let expected = moveBaseline, let baseline = acknowledgedEditorContent,
                  revision > lastDocumentRevision else { return }
            lastDocumentRevision = revision
            let content = AudioMoveContent(
                title: editorContent.title == baseline.title ? expected.title :
                    editorContent.title.trimmingCharacters(in: .whitespacesAndNewlines),
                html: editorContent.html == baseline.html ? expected.html : editorContent.html
            )
            let generation = loadGeneration
            sync.didEdit(title: content.title, html: content.html)
            store?.recordEditorDraft(editorID: editorID, noteID: noteID, generation: generation,
                                     documentRevision: revision, expected: expected, content: content) { [weak self] saved in
                guard let self, loadGeneration == generation, lastDocumentRevision == revision else { return }
                loadedContent = saved
                acknowledgedEditorContent = editorContent
                sync.didLoad(title: saved.title, html: saved.html)
            }
        }

        private func audioURL(for storagePath: String) -> URL? {
            try? AudioLocator.fileURL(storagePath: storagePath, roots: LibraryStorage.current().audioRoots)
        }

        private func sendMetadata(for audio: AudioMessage, to webView: WKWebView) {
            let url = audioURL(for: audio.storagePath)
            // Playback can identify this card before AVFoundation finishes loading its duration.
            publishMetadata(for: audio, url: url, duration: nil, to: webView)
            guard let url else { return }
            Task { @MainActor [weak self, weak webView] in
                guard let seconds = try? await AVURLAsset(url: url).load(.duration).seconds,
                      seconds.isFinite, seconds > 0, let self, let webView,
                      audio.generation == loadGeneration, webView === bridge.webView else { return }
                publishMetadata(for: audio, url: url, duration: seconds, to: webView)
            }
        }

        private func publishMetadata(for audio: AudioMessage, url: URL?, duration: TimeInterval?, to webView: WKWebView) {
            let metadata = AudioMetadata(path: audio.storagePath, key: url?.absoluteString,
                                         duration: duration, missing: url == nil)
            guard let literal = json(metadata) else { return }
            webView.evaluateJavaScript(
                "window.notesEditor?.setAudioMetadata(\(literal), \(audio.generation))", completionHandler: nil
            )
        }

        private func sendPlayback(_ state: AudioPlaybackCoordinator.State, to webView: WKWebView, force: Bool = false) {
            let key: String?
            if case .attachment(let url) = state.source {
                key = url.absoluteString
            } else {
                key = nil
            }
            // The inline label shows whole seconds. Keep finer updates in the native player.
            let snapshot = PlaybackSnapshot(key: key, elapsed: state.elapsed.rounded(), duration: state.duration,
                                            isPlaying: state.isPlaying, isComplete: state.isComplete)
            guard force || snapshot != lastPlaybackSnapshot, let literal = json(snapshot) else { return }
            lastPlaybackSnapshot = snapshot
            webView.evaluateJavaScript("window.notesEditor?.setAudioPlayback(\(literal))", completionHandler: nil)
        }

        private func json(_ value: some Encodable) -> String? {
            guard let data = try? JSONEncoder().encode(value) else { return nil }
            return String(data: data, encoding: .utf8)
        }

        func loadNoteIntoEditor(in webView: WKWebView, announceReady: Bool) {
            announceReadyAfterLoad = announceReadyAfterLoad || announceReady
            let noteID = noteID
            let content = AudioMoveContent(title: title, html: html)
            let dateHeading = dateHeading
            if let requestedLoad, requestedLoad.noteID == noteID,
               requestedLoad.content == content, requestedLoad.dateHeading == dateHeading { return }
            cancelLoad()
            requestedLoad = (noteID, content, dateHeading)
            loadGeneration += 1
            let generation = loadGeneration
            editorLock = nil
            loadTask = Task { @MainActor [weak self, weak webView] in
                guard let self, let webView else { return }
                @MainActor func isCurrent() -> Bool {
                    !Task.isCancelled && self.noteID == noteID &&
                        self.loadGeneration == generation && self.bridge.webView === webView
                }
                do {
                    let editorContent = try await bridge.setNote(title: content.title, html: content.html,
                        dateHeading: dateHeading, generation: generation, in: webView)
                    guard isCurrent() else { return }
                    let first = appliedHTML == nil
                    appliedHTML = content.html
                    loadedContent = content
                    acknowledgedEditorContent = editorContent
                    lastDocumentRevision = -1
                    rejectEditorChanges = false
                    capturedClosingDraft = false
                    loadedGeneration = generation
                    sync.didLoad(title: content.title, html: content.html)
                    guard try await webView.evaluateJavaScript(
                        "window.notesEditor.acknowledgeLoad(\(generation))"
                    ) as? Bool == true else {
                        throw LibraryError.message("The editor could not activate the note.")
                    }
                    guard isCurrent() else { return }
                    webView.isHidden = false
                    loadTask = nil
                    requestedLoad = nil
                    sendPlayback(playback.state, to: webView, force: true)
                    if announceReadyAfterLoad || first {
                        announceReadyAfterLoad = false
                        onReady()
                    }
                    guard isCurrent() else { return }
                    await bridge.restoreFind()
                } catch {
                    guard isCurrent() else { return }
                    sync.didFailToLoad()
                    failEditor(in: webView, reason: "Bundled editor did not initialize")
                }
            }
        }
    }
}

/// The page's own find stays out. Command-F opens the note find bar.
final class NotePageWebView: WKWebView {
    private var closeObservation: AnyCancellable?
    private(set) var hostWindowClosed = false
    let fileDrop = AudioImportDropSession()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        closeObservation = nil
        guard let window else { return }
        hostWindowClosed = false
        closeObservation = NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: window)
            .sink { [weak self] _ in self?.hostWindowClosed = true }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard AudioImportDropTarget.containsFiles(sender) else { return super.draggingEntered(sender) }
        return fileDrop.enter(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard AudioImportDropTarget.containsFiles(sender) else { return super.draggingUpdated(sender) }
        return fileDrop.update(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        if let sender, !AudioImportDropTarget.containsFiles(sender) {
            super.draggingExited(sender)
            return
        }
        fileDrop.leave()
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard AudioImportDropTarget.containsFiles(sender) else { return super.prepareForDragOperation(sender) }
        return !fileDrop.operation(for: sender).isEmpty
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard AudioImportDropTarget.containsFiles(sender) else { return super.performDragOperation(sender) }
        return fileDrop.accept(sender)
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        guard let sender, AudioImportDropTarget.containsFiles(sender) else {
            super.concludeDragOperation(sender)
            return
        }
        fileDrop.leave()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if noteFindKeyEquivalent(event) { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// Keeps a note's web view on a vertical scroll. A sideways trackpad swipe does not move it.
func confineScrollingToVertical(_ view: NSView) {
    if let scrollView = view as? NSScrollView {
        scrollView.hasHorizontalScroller = false
        scrollView.horizontalScrollElasticity = .none
    }
    view.subviews.forEach(confineScrollingToVertical)
}
