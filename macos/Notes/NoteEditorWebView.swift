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

    func setNote(title: String, html: String, dateHeading: String, generation: Int = 0, in webView: WKWebView) async throws {
        try await waitUntilReady(webView)
        guard let titleLiteral = jsonLiteral(title),
              let htmlLiteral = jsonLiteral(html),
              let dateLiteral = jsonLiteral(dateHeading)
        else { return }
        _ = try await webView.evaluateJavaScript(
            "window.notesEditor.setNote(\(titleLiteral), \(htmlLiteral), \(dateLiteral), \(generation))"
        )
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
        if ready { return }
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, self.webView === webView {
            if let value = try? await webView.evaluateJavaScript("window.notesEditorReady === true"),
               (value as? Bool) == true || (value as? NSNumber)?.boolValue == true {
                ready = true
                return
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw LibraryError.message("The editor did not load.")
    }
}

private struct EditorChange: Decodable {
    var title: String
    var html: String
}

struct NoteEditorWebView: NSViewRepresentable {
    @ObservedObject var bridge: EditorBridge
    var noteID: String
    var title: String
    var html: String
    var dateHeading: String
    var colorScheme: String
    var onReady: () -> Void
    var onFailure: () -> Void
    var onNoteChange: (String, String) -> Void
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
            onNoteChange: onNoteChange
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.suppressesIncrementalRendering = true
        configuration.userContentController.add(context.coordinator, name: "noteChanged")
        configuration.userContentController.add(context.coordinator, name: "audioSelected")
        configuration.userContentController.add(context.coordinator, name: "audioToggle")
        configuration.userContentController.add(context.coordinator, name: "audioMetadata")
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
        context.coordinator.onNoteChange = onNoteChange
        context.coordinator.onAudioSelected = onAudioSelected
        context.coordinator.dateHeading = dateHeading
        if context.coordinator.noteID != noteID {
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
        guard let incoming = context.coordinator.sync.noteToApply(storedTitle: title, storedHTML: html) else {
            return
        }
        context.coordinator.title = incoming.title
        context.coordinator.html = incoming.html
        guard context.coordinator.pageReady else { return }
        context.coordinator.loadNoteIntoEditor(in: webView, announceReady: false)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        for name in ["noteChanged", "audioSelected", "audioToggle", "audioMetadata"] {
            webView.configuration.userContentController.removeScriptMessageHandler(forName: name)
        }
        coordinator.playbackObservation = nil
        coordinator.bridge.detach(webView)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var bridge: EditorBridge
        var noteID: String
        var title: String
        var html: String
        var dateHeading: String
        var onReady: () -> Void
        var onFailure: () -> Void
        var onNoteChange: (String, String) -> Void
        var onAudioSelected: (EmbeddedAudioClip) -> Void = { _ in }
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
            onNoteChange: @escaping (String, String) -> Void
        ) {
            self.bridge = bridge
            self.noteID = noteID
            self.title = title
            self.html = html
            self.dateHeading = dateHeading
            self.onReady = onReady
            self.onFailure = onFailure
            self.onNoteChange = onNoteChange
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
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
            #if NOTES_DEV
            let isEditorPage = navigationAction.request.url == EditorFileServer.pageURL
            decisionHandler(isEditorPage && navigationAction.targetFrame?.isMainFrame == true ? .allow : .cancel)
            #else
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
            #endif
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.frameInfo.isMainFrame, message.webView === bridge.webView else { return }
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
            guard appliedHTML != nil,
                  message.name == "noteChanged",
                  let body = message.body as? String,
                  let data = body.data(using: .utf8),
                  let change = try? JSONDecoder().decode(EditorChange.self, from: data)
            else { return }
            sync.didEdit(title: change.title, html: change.html)
            onNoteChange(change.title, change.html)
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
            loadGeneration += 1
            let generation = loadGeneration
            let noteID = noteID
            let title = title
            let html = html
            let dateHeading = dateHeading
            Task { @MainActor in
                do {
                    try await bridge.setNote(title: title, html: html, dateHeading: dateHeading, generation: generation, in: webView)
                    guard self.noteID == noteID, self.loadGeneration == generation else { return }
                    let first = appliedHTML == nil
                    appliedHTML = html
                    sync.didLoad(title: title, html: html)
                    sendPlayback(playback.state, to: webView, force: true)
                    if announceReady || first {
                        onReady()
                    }
                } catch {
                    guard self.noteID == noteID, self.loadGeneration == generation else { return }
                    sync.didFailToLoad()
                    failEditor(in: webView, reason: "Bundled editor did not initialize")
                }
            }
        }
    }
}

/// The page's own find stays out. Command-F opens the note find bar.
final class NotePageWebView: WKWebView {
    let fileDrop = AudioImportDropSession()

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
