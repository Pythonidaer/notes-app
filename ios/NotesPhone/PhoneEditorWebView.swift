import AVFoundation
import SwiftUI
import WebKit

/// The note card's player, moved to or from the recording sheet without restarting.
struct NotePlaybackHandoff {
    let player: AVPlayer
    let storagePath: String
    let elapsed: TimeInterval
    let isPlaying: Bool
    let duration: TimeInterval
}

@MainActor
final class PhoneEditor: ObservableObject {
    @Published var isEditing = false
    @Published var loadState = LoadState.loading
    @Published private(set) var showsFormatPanel = false
    @Published private(set) var formatState = PhoneFormatState()
    /// Distance the note is pulled below its resting top, in points. Zero hides the date.
    @Published private(set) var pullDistance: CGFloat = 0
    /// The note’s modified date, shown only while `pullDistance` is positive.
    @Published private(set) var dateHeading = ""
    weak var webView: WKWebView?
    /// Set while a take is in this note, so the card can reopen the recorder instead of playing a half-written file.
    var recordingStoragePath: String?
    var liveRecordingDuration: TimeInterval?
    /// `recording` while the microphone is open, `paused` after Pause and before the checkmark.
    var liveRecordingActivity: String?
    /// Pause, resume, or stop from the in-progress card. Arguments are the storage path and the command.
    var onLiveRecording: ((String, String) -> Void)?
    /// Opens the recording view for the card that was tapped. Arguments are the storage path, display name, and timestamp.
    var onOpenRecording: ((String, String, String) -> Void)?
    private var notePlayer: AVPlayer?
    private var notePlayerEnd: NSObjectProtocol?
    private var notePlayerTick: Any?
    private var notePlayerKey: String?
    private var notePlayerDuration: TimeInterval = 0
    /// True after Play until the user pauses, playback ends, or the card player stops.
    private var noteIsPlaying = false
    /// Skip controls stay visible after Play. Waiting to start does not clear this.
    private var noteShowsTransport = false
    private var knownDurations: [String: TimeInterval] = [:]

    enum LoadState {
        case loading, ready, failed
    }

    func format(_ command: String) {
        guard loadState == .ready else { return }
        webView?.callAsyncJavaScript("window.notesEditor.format(command)", arguments: ["command": command],
                                     in: nil, in: .page, completionHandler: nil)
    }

    func showFormatPanel() {
        guard loadState == .ready, let webView else { return }
        showsFormatPanel = true
        webView.evaluateJavaScript("window.phoneFormatting.open()") { [weak self] result, _ in
            self?.updateFormatState(result)
        }
    }

    func applyPanelFormat(_ command: String) {
        guard showsFormatPanel else { return }
        webView?.callAsyncJavaScript("return window.phoneFormatting.apply(command)",
                                     arguments: ["command": command], in: nil, in: .page) { [weak self] result in
            self?.updateFormatState(try? result.get())
        }
    }

    func closeFormatPanel(resumeEditing: Bool = true) {
        guard showsFormatPanel else { return }
        showsFormatPanel = false
        if resumeEditing { isEditing = true }
        webView?.evaluateJavaScript(resumeEditing ? "window.phoneFormatting.close(true)"
                                                 : "window.phoneFormatting.close(false)")
    }

    private func updateFormatState(_ value: Any?) {
        guard showsFormatPanel, let json = value as? String,
              let state = try? JSONDecoder().decode(PhoneFormatState.self, from: Data(json.utf8)) else { return }
        formatState = state
    }

    func insertAudio(_ audio: RecordedAudio) async -> Bool {
        guard loadState == .ready, let webView,
              let data = try? JSONEncoder().encode(audio),
              let payload = String(data: data, encoding: .utf8) else { return false }
        return await boolResult("return window.notesEditor.insertAudio(payload, false)",
                                arguments: ["payload": payload], in: webView)
    }

    func renameAudio(storagePath: String, to fileName: String) {
        guard loadState == .ready, let webView else { return }
        webView.callAsyncJavaScript("return window.notesEditor.renameAudio(storagePath, fileName)",
                                    arguments: ["storagePath": storagePath, "fileName": fileName],
                                    in: nil, in: .page, completionHandler: nil)
    }

    func removeAudio(storagePath: String) {
        guard loadState == .ready, let webView else { return }
        webView.callAsyncJavaScript("return window.notesEditor.removeAudio(storagePath)",
                                    arguments: ["storagePath": storagePath],
                                    in: nil, in: .page, completionHandler: nil)
    }

    func describeAudio(storagePath: String, sizeBytes: Int) async -> Bool {
        guard loadState == .ready, let webView else { return false }
        return await boolResult("return window.notesEditor.describeAudio(storagePath, sizeBytes)",
                                arguments: ["storagePath": storagePath, "sizeBytes": sizeBytes], in: webView)
    }

    /// Tells the open note's audio card its duration. `missing` disables play until the file is saved.
    /// `activity` is `recording` or `paused` for a take that is not checked off yet.
    func insertTranscript(_ paragraphs: [String], afterAudio storagePath: String) async -> Bool {
        guard loadState == .ready, let webView, !paragraphs.isEmpty else { return false }
        return await boolResult("return window.notesEditor.insertTranscript(storagePath, paragraphs)",
                                arguments: ["storagePath": storagePath, "paragraphs": paragraphs], in: webView)
    }

    func showAudioCard(path: String, duration: TimeInterval?, missing: Bool, key: String?, activity: String? = nil,
                       preview: String? = nil) {
        guard let webView else { return }
        let seconds: Double?
        if activity == nil {
            seconds = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        } else if let duration, duration.isFinite, duration >= 0 {
            seconds = duration
        } else {
            seconds = 0
        }
        let metadata = AudioCardMetadata(path: path, key: key, duration: seconds, missing: missing, activity: activity,
                                         preview: preview)
        guard let data = try? JSONEncoder().encode(metadata),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.notesEditor?.setAudioMetadata(\(json), 1)")
    }

    /// Answers every card in the note that was just opened. Each card asks during `setNote`, before the page is ready, and that request is not delivered.
    func publishDurations(in html: String) {
        for path in Self.storagePaths(in: html) {
            if path == recordingStoragePath {
                showAudioCard(path: path, duration: liveRecordingDuration, missing: true, key: nil,
                              activity: liveRecordingActivity)
            } else {
                publishFileMetadata(storagePath: path)
            }
        }
    }

    func publishFileMetadata(storagePath: String) {
        guard let url = try? AudioLocator.fileURL(storagePath: storagePath, roots: PhoneAudioSamples.roots) else {
            showAudioCard(path: storagePath, duration: nil, missing: true, key: nil)
            return
        }
        watchTranscripts()
        if storagePath != recordingStoragePath {
            PhoneTranscription.shared.prepare(storagePath: storagePath, url: url, promoted: true)
        }
        let preview = savedPreview(for: storagePath)
        if let known = knownDurations[storagePath], known > 0 {
            showAudioCard(path: storagePath, duration: known, missing: false, key: storagePath, preview: preview)
            if notePlayerKey == storagePath { notePlayerDuration = known }
            return
        }
        Task { @MainActor [weak self] in
            let duration = try? await AVURLAsset(url: url).load(.duration).seconds
            guard let self, let duration, duration.isFinite, duration > 0 else { return }
            self.rememberDuration(duration, for: storagePath)
        }
    }

    private static func storagePaths(in html: String) -> [String] {
        var paths: [String] = []
        var rest = html[...]
        let marker = "data-nn-storage-path=\""
        while let range = rest.range(of: marker) {
            rest = rest[range.upperBound...]
            guard let end = rest.firstIndex(of: "\"") else { break }
            let path = String(rest[..<end])
            if !path.isEmpty, !paths.contains(path) { paths.append(path) }
            rest = rest[rest.index(after: end)...]
        }
        return paths
    }

    func toggleNoteAudio(storagePath: String) {
        guard recordingStoragePath == nil else { return }
        guard let url = try? AudioLocator.fileURL(storagePath: storagePath, roots: PhoneAudioSamples.roots) else {
            showAudioCard(path: storagePath, duration: nil, missing: true, key: nil)
            return
        }
        noteShowsTransport = true
        if notePlayerKey == storagePath, noteIsPlaying {
            noteIsPlaying = false
            notePlayer?.pause()
            publishNotePlayback(isPlaying: false, isComplete: false)
            return
        }
        if notePlayerKey != storagePath { replaceNotePlayer(url: url, key: storagePath) }
        applyKnownDuration(for: storagePath)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
        noteIsPlaying = true
        notePlayer?.play()
        publishNotePlayback(isPlaying: true, isComplete: false)
    }

    /// Moves the card's playhead by `delta` seconds and keeps the skip controls visible.
    func skipNoteAudio(storagePath: String, by delta: TimeInterval) {
        guard recordingStoragePath == nil else { return }
        guard let url = try? AudioLocator.fileURL(storagePath: storagePath, roots: PhoneAudioSamples.roots) else { return }
        noteShowsTransport = true
        if notePlayerKey != storagePath { replaceNotePlayer(url: url, key: storagePath) }
        applyKnownDuration(for: storagePath)
        let current = notePlayer?.currentTime().seconds ?? 0
        let start = current.isFinite ? current : 0
        let limit = notePlayerDuration > 0 ? notePlayerDuration : max(start, start + delta)
        let next = min(max(0, start + delta), limit)
        notePlayer?.seek(to: CMTime(seconds: next, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        publishNotePlayback(elapsed: next, isPlaying: noteIsPlaying, isComplete: false)
    }

    /// Moves the card's player to the recording sheet when this file is the one already open.
    /// The player keeps its place and keeps playing.
    func takeNotePlayback(for storagePath: String) -> NotePlaybackHandoff? {
        guard notePlayerKey == storagePath, let player = notePlayer else { return nil }
        detachNotePlayerObservers()
        let seconds = player.currentTime().seconds
        let elapsed = seconds.isFinite ? max(0, seconds) : 0
        let duration = notePlayerDuration > 0 ? notePlayerDuration : (knownDurations[storagePath] ?? 0)
        let handoff = NotePlaybackHandoff(
            player: player,
            storagePath: storagePath,
            elapsed: elapsed,
            isPlaying: noteIsPlaying,
            duration: duration
        )
        notePlayer = nil
        notePlayerKey = nil
        noteIsPlaying = false
        return handoff
    }

    /// Continues the sheet's playback on the note card.
    func adoptNotePlayback(_ handoff: NotePlaybackHandoff) {
        if notePlayer !== handoff.player {
            notePlayer?.pause()
        }
        detachNotePlayerObservers()
        notePlayer = handoff.player
        notePlayerKey = handoff.storagePath
        let known = knownDurations[handoff.storagePath] ?? 0
        notePlayerDuration = max(handoff.duration, known)
        if notePlayerDuration > 0 { knownDurations[handoff.storagePath] = notePlayerDuration }
        noteIsPlaying = handoff.isPlaying
        noteShowsTransport = true
        observeNotePlayer(handoff.player, key: handoff.storagePath)
        publishNotePlayback(elapsed: handoff.elapsed, isPlaying: handoff.isPlaying, isComplete: false)
    }

    /// Pauses the card without hiding its skip controls.
    func pauseNotePlayback() {
        noteIsPlaying = false
        notePlayer?.pause()
        guard notePlayerKey != nil else { return }
        publishNotePlayback(isPlaying: false, isComplete: false)
    }

    func stopNoteAudio() {
        noteShowsTransport = false
        noteIsPlaying = false
        notePlayer?.pause()
        publishNotePlayback(isPlaying: false, isComplete: false)
    }

    private func applyKnownDuration(for storagePath: String) {
        guard notePlayerDuration <= 0, let known = knownDurations[storagePath] else { return }
        notePlayerDuration = known
    }

    /// Keeps the card clock and the idle "Audio · 9s" label on the file's length.
    private func rememberDuration(_ seconds: TimeInterval, for storagePath: String) {
        guard seconds.isFinite, seconds > 0 else { return }
        let isNew = knownDurations[storagePath] == nil
        knownDurations[storagePath] = seconds
        if notePlayerKey == storagePath { notePlayerDuration = max(notePlayerDuration, seconds) }
        if isNew {
            showAudioCard(path: storagePath, duration: seconds, missing: false, key: storagePath,
                          preview: savedPreview(for: storagePath))
        }
    }

    private var watchesTranscripts = false

    private func watchTranscripts() {
        guard !watchesTranscripts else { return }
        watchesTranscripts = true
        NotificationCenter.default.addObserver(
            forName: .phoneTranscriptUpdated, object: nil, queue: .main
        ) { [weak self] note in
            guard let path = note.userInfo?["path"] as? String else { return }
            MainActor.assumeIsolated {
                self?.publishFileMetadata(storagePath: path)
            }
        }
    }

    private func savedPreview(for storagePath: String) -> String? {
        let text = PhoneTranscription.shared.preview(for: storagePath)
        return text.isEmpty ? nil : text
    }

    /// The player item learns its length after playback starts. Until then the published duration is zero.
    private func refreshNoteDuration() {
        guard notePlayerDuration <= 0, let key = notePlayerKey else { return }
        if let known = knownDurations[key], known > 0 {
            notePlayerDuration = known
            return
        }
        let seconds = notePlayer?.currentItem?.duration.seconds ?? 0
        rememberDuration(seconds, for: key)
    }

    private func replaceNotePlayer(url: URL, key: String) {
        detachNotePlayerObservers()
        let player = AVPlayer(url: url)
        notePlayer = player
        notePlayerKey = key
        notePlayerDuration = 0
        observeNotePlayer(player, key: key)
    }

    private func detachNotePlayerObservers() {
        if let notePlayer, let notePlayerTick { notePlayer.removeTimeObserver(notePlayerTick) }
        notePlayerTick = nil
        if let notePlayerEnd { NotificationCenter.default.removeObserver(notePlayerEnd) }
        notePlayerEnd = nil
    }

    private func observeNotePlayer(_ player: AVPlayer, key: String) {
        // timeControlStatus stays .waitingToPlayAtSpecifiedRate until the file starts.
        // The clock uses noteIsPlaying so that wait does not draw the play icon.
        notePlayerTick = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.notePlayerKey == key, self.notePlayer === player else { return }
                self.publishNotePlayback(elapsed: time.seconds, isPlaying: self.noteIsPlaying, isComplete: false)
            }
        }
        notePlayerEnd = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.notePlayerKey == key, self.notePlayer === player else { return }
                self.noteIsPlaying = false
                self.notePlayer?.pause()
                self.notePlayer?.seek(to: .zero)
                self.publishNotePlayback(elapsed: 0, isPlaying: false, isComplete: true)
            }
        }
    }

    private struct AudioCardMetadata: Encodable {
        var path: String
        var key: String?
        var duration: Double?
        var missing: Bool
        var activity: String?
        var preview: String?
    }

    private struct NotePlaybackState: Encodable {
        var key: String
        var elapsed: Double
        var duration: Double
        var isPlaying: Bool
        var isComplete: Bool
        var showsTransport: Bool
    }

    private func publishNotePlayback(elapsed: TimeInterval? = nil, isPlaying: Bool, isComplete: Bool) {
        guard let webView, let key = notePlayerKey else { return }
        refreshNoteDuration()
        let seconds = elapsed ?? notePlayer?.currentTime().seconds ?? 0
        let state = NotePlaybackState(
            key: key,
            elapsed: seconds.isFinite ? seconds : 0,
            duration: notePlayerDuration.isFinite ? notePlayerDuration : 0,
            isPlaying: isPlaying,
            isComplete: isComplete,
            showsTransport: noteShowsTransport
        )
        guard let data = try? JSONEncoder().encode(state),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.notesEditor?.setAudioPlayback(\(json))")
    }

    private func boolResult(_ body: String, arguments: [String: Any], in webView: WKWebView) async -> Bool {
        await withCheckedContinuation { continuation in
            webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
                let value = try? result.get()
                let applied = (value as? Bool) ?? (value as? NSNumber)?.boolValue ?? false
                continuation.resume(returning: applied)
            }
        }
    }

    func insertChecklistAtEnd() {
        guard loadState == .ready else { return }
        webView?.evaluateJavaScript("window.insertPhoneChecklistAtEnd()")
    }

    func findInNote() {
        guard loadState == .ready else { return }
        finishEditing()
        webView?.findInteraction?.presentFindNavigator(showingReplace: false)
    }

    /// Reads the open editor for practice. This does not change the note.
    func practiceDocument() async throws -> FirstLetterDocument {
        guard loadState == .ready, let webView else {
            throw LibraryError.message("The editor is loading. Try Start again.")
        }
        let json: String
        do {
            json = try await withCheckedThrowingContinuation { continuation in
                webView.evaluateJavaScript("window.notesEditor.practiceSnapshot(1)") { result, error in
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    guard let json = result as? String else {
                        continuation.resume(throwing: LibraryError.message(
                            "The editor did not return the practice text. Try Start again."))
                        return
                    }
                    continuation.resume(returning: json)
                }
            }
        } catch let error as LibraryError {
            throw error
        } catch {
            throw LibraryError.message("The editor is loading. Try Start again.")
        }
        let capture = try JSONDecoder().decode(PracticeEditorCapture.self, from: Data(json.utf8))
        switch capture.status {
        case "composing":
            throw LibraryError.message("Finish composing text in the note, then try Start again.")
        case "loading":
            throw LibraryError.message("The editor is loading. Try Start again.")
        case "ready":
            guard capture.generation == 1, let title = capture.title, let html = capture.html else {
                throw LibraryError.message("The editor changed during capture. Try Start again.")
            }
            return FirstLetterDocument(title: title, html: html)
        default:
            throw LibraryError.message("The editor did not return the practice text. Try Start again.")
        }
    }

    func finishEditing() {
        closeFormatPanel(resumeEditing: false)
        webView?.endEditing(true)
        webView?.evaluateJavaScript("document.activeElement?.blur()")
        isEditing = false
    }

    /// Tracks a top overscroll. The HTML date is clipped above the document, so the note screen draws this distance natively.
    func updatePull(distance: CGFloat, heading: String) {
        let next: CGFloat = distance > 1 ? distance : 0
        guard abs(next - pullDistance) > 0.5 else { return }
        if next > 0 { dateHeading = heading }
        pullDistance = next
    }

    func reload() {
        closeFormatPanel(resumeEditing: false)
        loadState = .loading
        webView?.load(URLRequest(url: EditorFileServer.pageURL))
    }
}

struct PhoneEditorWebView: UIViewRepresentable {
    let noteID: String
    let library: PhoneLibrary
    let editor: PhoneEditor
    let startsEditing: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(noteID: noteID, library: library, editor: editor, startsEditing: startsEditing)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        // Keep pinch zoom available while the viewport suppresses automatic focus zoom.
        config.ignoresViewportScaleLimits = true
        let content = config.userContentController
        content.add(context.coordinator, name: "noteChanged")
        content.add(context.coordinator, name: "noteEditing")
        content.add(context.coordinator, name: "audioSelected")
        content.add(context.coordinator, name: "audioToggle")
        content.add(context.coordinator, name: "audioSkip")
        content.add(context.coordinator, name: "audioMetadata")
        content.add(context.coordinator, name: "audioLive")
        content.addUserScript(WKUserScript(source: Self.mobileEditorScript, injectionTime: .atDocumentEnd,
                                          forMainFrameOnly: true))
        content.addUserScript(WKUserScript(source: Self.phoneAudioSymbolScript, injectionTime: .atDocumentEnd,
                                          forMainFrameOnly: true))

        let resources = Bundle.main.bundleURL.appending(path: "Editor", directoryHint: .isDirectory)
        config.setURLSchemeHandler(EditorFileServer(directory: resources, localOnly: true),
                                   forURLScheme: EditorFileServer.pageURL.scheme!)
        let webView = NoteEditingWebView(frame: .zero, configuration: config)
        // SwiftUI already places this view below the navigation bar. UIKit's
        // automatic insets must not add a second navigation-bar offset.
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.isFindInteractionEnabled = true
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.navigationDelegate = context.coordinator
        editor.webView = webView
        context.coordinator.observePull(on: webView.scrollView)
        webView.load(URLRequest(url: EditorFileServer.pageURL))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.stopObservingPull()
        for name in ["noteChanged", "noteEditing", "audioSelected", "audioToggle", "audioSkip", "audioMetadata", "audioLive"] {
            webView.configuration.userContentController.removeScriptMessageHandler(forName: name)
        }
        webView.navigationDelegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        private let noteID: String
        private let library: PhoneLibrary
        private weak var editor: PhoneEditor?
        private var lastRevision = -1
        private var shouldFocusOnLoad: Bool
        private var pullObservation: NSKeyValueObservation?

        init(noteID: String, library: PhoneLibrary, editor: PhoneEditor, startsEditing: Bool) {
            self.noteID = noteID
            self.library = library
            self.editor = editor
            shouldFocusOnLoad = startsEditing
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            action.request.url == EditorFileServer.pageURL && action.targetFrame?.isMainFrame == true ? .allow : .cancel
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let note = library.note(id: noteID) else {
                editor?.loadState = .failed
                return
            }
            lastRevision = -1
            let date = NoteCalendar.parse(note.modifiedAtSource)
            let html = note.bodyHTML
            let arguments: [String: Any] = [
                "title": note.title,
                "html": html,
                "date": date?.formatted(date: .abbreviated, time: .shortened) ?? ""
            ]
            webView.callAsyncJavaScript(
                """
                await document.fonts.ready;
                if (window.notesEditor.setNote(title, html, date, 1) === null) return false;
                const timestamp = document.querySelector(".note-date");
                if (timestamp) {
                  const height = Math.ceil(timestamp.getBoundingClientRect().height);
                  document.documentElement.style.setProperty("--note-date-height", height + "px");
                  // The date sits above the document; no synthetic scroll offset is needed.
                  window.scrollTo(0, 0);
                }
                return true;
                """,
                arguments: arguments, in: nil, in: .page
            ) { [weak self] result in
                guard let self else { return }
                guard ((try? result.get()) as? Bool) == true else {
                    editor?.loadState = .failed
                    return
                }
                editor?.loadState = .ready
                editor?.publishDurations(in: html)
                if shouldFocusOnLoad {
                    shouldFocusOnLoad = false
                    // WebKit opens the keyboard when a native evaluation focuses the element directly.
                    webView.evaluateJavaScript("""
                        document.querySelector(".ProseMirror")?.focus({ preventScroll: true });
                        window.notesEditor.focusStart();
                        """)
                }
            }
        }

        func observePull(on scrollView: UIScrollView) {
            pullObservation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] scrollView, _ in
                guard let self, Thread.isMainThread else { return }
                let pulled = max(0, -(scrollView.contentOffset.y + scrollView.adjustedContentInset.top))
                MainActor.assumeIsolated {
                    let heading = NoteCalendar.parse(self.library.note(id: self.noteID)?.modifiedAtSource)?
                        .formatted(date: .abbreviated, time: .shortened) ?? ""
                    self.editor?.updatePull(distance: pulled, heading: heading)
                }
            }
        }

        func stopObservingPull() {
            pullObservation?.invalidate()
            pullObservation = nil
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            editor?.loadState = .failed
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            editor?.loadState = .failed
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            editor?.closeFormatPanel(resumeEditing: false)
            editor?.isEditing = false
            editor?.loadState = .failed
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, message.frameInfo.request.url == EditorFileServer.pageURL else { return }
            // Cards request their length inside setNote, before the page is marked ready.
            let isAudioMessage = ["audioSelected", "audioToggle", "audioSkip", "audioMetadata", "audioLive"].contains(message.name)
            guard isAudioMessage || editor?.loadState == .ready else { return }
            if message.name == "noteEditing", let isEditing = message.body as? Bool {
                editor?.isEditing = isEditing
                return
            }
            if isAudioMessage,
               let json = message.body as? String,
               let data = json.data(using: .utf8),
               let audio = try? JSONDecoder().decode(AudioMessage.self, from: data),
               audio.generation == 1, !audio.storagePath.isEmpty {
                if message.name == "audioMetadata" {
                    if editor?.recordingStoragePath == audio.storagePath {
                        editor?.showAudioCard(path: audio.storagePath, duration: editor?.liveRecordingDuration,
                                              missing: true, key: nil, activity: editor?.liveRecordingActivity)
                    } else {
                        editor?.publishFileMetadata(storagePath: audio.storagePath)
                    }
                } else if message.name == "audioLive" {
                    editor?.finishEditing()
                    editor?.onLiveRecording?(audio.storagePath, audio.command ?? "")
                } else if message.name == "audioSelected" {
                    editor?.finishEditing()
                    editor?.onOpenRecording?(audio.storagePath, audio.fileName, audio.uploadedAt)
                } else if message.name == "audioSkip" {
                    editor?.finishEditing()
                    library.pauseAudio()
                    editor?.skipNoteAudio(storagePath: audio.storagePath, by: audio.delta ?? 0)
                } else {
                    editor?.finishEditing()
                    library.pauseAudio()
                    editor?.toggleNoteAudio(storagePath: audio.storagePath)
                }
                return
            }
            guard message.name == "noteChanged", let json = message.body as? String,
                  let change = try? JSONDecoder().decode(Change.self, from: Data(json.utf8)),
                  change.generation == 1, change.documentRevision > lastRevision else { return }
            lastRevision = change.documentRevision
            library.saveNote(id: noteID, title: change.title, html: change.html)
        }

        private struct Change: Decodable {
            let generation: Int
            let documentRevision: Int
            let title: String
            let html: String
        }

        private struct AudioMessage: Decodable {
            var generation: Int
            var storagePath: String
            var fileName: String
            var uploadedAt: String
            var delta: Double?
            var command: String?
        }
    }

    /// White SF Symbols for the expanded card: gobackward.15, play.fill, pause.fill, goforward.15.
    private static var phoneAudioSymbolScript: String {
        let back = PhoneSymbolImage.dataURL("gobackward.15", pointSize: 28)
        let forward = PhoneSymbolImage.dataURL("goforward.15", pointSize: 28)
        let play = PhoneSymbolImage.dataURL("play.fill", pointSize: 22)
        let pause = PhoneSymbolImage.dataURL("pause.fill", pointSize: 20)
        // Apple Notes draws this return arrow on the Preview line. A drawn substitute stays a plain left arrow.
        let preview = PhoneSymbolImage.dataURL("arrow.uturn.backward", pointSize: 15)
        return """
        const symbols = document.createElement("style");
        symbols.textContent = `
          html[data-phone-notes="1"] .noteText .nn-audio-preview-mark {
            background-color: currentColor;
            -webkit-mask-image: url("\(preview)");
            mask-image: url("\(preview)");
            -webkit-mask-repeat: no-repeat;
            mask-repeat: no-repeat;
            -webkit-mask-position: center;
            mask-position: center;
            -webkit-mask-size: contain;
            mask-size: contain;
          }
          html[data-phone-notes="1"] .noteText .nn-audio-transport.nn-audio-expanded .nn-audio-skip[aria-label="Back 15 Seconds"] {
            background-image: url(\(back));
          }
          html[data-phone-notes="1"] .noteText .nn-audio-transport.nn-audio-expanded .nn-audio-skip[aria-label="Forward 15 Seconds"] {
            background-image: url(\(forward));
          }
          html[data-phone-notes="1"] .noteText .nn-audio-transport.nn-audio-expanded .nn-audio-play[aria-label="Play"] {
            background-image: url(\(play));
          }
          html[data-phone-notes="1"] .noteText .nn-audio-transport.nn-audio-expanded .nn-audio-play[aria-label="Pause"] {
            background-image: url(\(pause));
          }
        `;
        document.head.append(symbols);
        """
    }

    private static let mobileEditorScript = """
        document.documentElement.dataset.phoneNotes = "1";
        const viewport = document.querySelector('meta[name="viewport"]');
        if (viewport) viewport.content += ", user-scalable=no";
        const surface = document.createElement("style");
        surface.textContent = `
          :root {
            --editor-accent: light-dark(\(PhonePalette.lightAccent), \(PhonePalette.darkAccent));
            color: light-dark(#221f22, #f8f7f8);
          }
          html, body { color: inherit; }
          .noteText {
            color: inherit;
            font: -apple-system-callout;
            line-height: calc(21em / 16);
            min-height: 100%;
            padding: 0 24px 80px;
          }
          .noteText p.note-date {
            position: absolute;
            top: calc(-1 * var(--note-date-height, 30px));
            left: 24px;
            right: 24px;
            text-align: center;
            font: -apple-system-footnote;
            line-height: calc(18em / 13);
            margin: 0;
            padding: 6px 0;
            color: light-dark(#666167, #adabb1);
            pointer-events: none;
            visibility: hidden;
          }
          .show-note-date .noteText p.note-date {
            visibility: visible;
          }
          .noteText p.note-title, .noteText p[data-note-title] {
            font: -apple-system-title2;
            line-height: calc(28em / 22);
            font-weight: 700;
            margin-top: 10px;
          }
          .noteText p[data-note-title]:has(> br.ProseMirror-trailingBreak:only-child)::before {
            content: "Title";
            color: light-dark(#666167, #adabb1);
            float: left;
            height: 0;
            pointer-events: none;
          }
          .noteText > .note-date + p.note-title:has(+ p:not(.note-title)) { margin-bottom: 9px; }
          .noteText > p:not(.note-title):not([data-note-title]):has(br.ProseMirror-trailingBreak:only-child),
          .noteText > p:not(.note-title):not([data-note-title]):empty { min-height: calc(22em / 17); }
          .noteText h1, .noteText h2 {
            font: -apple-system-headline;
            line-height: calc(22em / 17);
          }
          .noteText h3 {
            font: -apple-system-subheadline;
            font-weight: 600;
            line-height: calc(20em / 15);
          }
          .noteText ul[data-type="taskList"] > li { gap: 10px; }
          .noteText ul[data-type="taskList"] > li > label {
            flex: none;
            font: inherit;
          }
          .noteText ul[data-type="taskList"] > li > label > input[type="checkbox"] {
            font: inherit;
            width: calc(22em / 17);
            height: calc(22em / 17);
            border-width: 1.5px;
          }
          .noteText pre, .noteText .nn-code-block {
            font-size: 1em;
            line-height: inherit;
          }
          .noteText p.note-title::selection, .noteText *::selection {
            background: color-mix(in srgb, var(--editor-accent) 30%, transparent);
          }
          html[data-phone-notes="1"] .noteText figure.nn-audio-card {
            display: flex;
            align-items: center;
            gap: 12px;
            width: 100%;
            margin: 14px 0;
            padding: 14px 16px;
            border-radius: 18px;
            background: #2c2c2e;
          }
          html[data-phone-notes="1"] .noteText figure.nn-audio-card.ProseMirror-selectednode {
            outline: none;
          }
          html[data-phone-notes="1"] .noteText .nn-audio-name {
            font-size: 17px;
            font-weight: 600;
            color: #fff;
          }
          html[data-phone-notes="1"] .noteText .nn-audio-date,
          html[data-phone-notes="1"] .noteText .nn-audio-meta {
            margin-top: 2px;
            font-size: 13px;
            color: rgba(235, 235, 245, 0.6);
          }
          html[data-phone-notes="1"] .noteText .nn-audio-transport {
            display: flex;
            flex: none;
            align-items: center;
            gap: 0;
          }
          html[data-phone-notes="1"] .noteText .nn-audio-transport.nn-audio-expanded {
            gap: 14px;
          }
          html[data-phone-notes="1"] .noteText .nn-audio-skip {
            display: none;
            -webkit-appearance: none;
            appearance: none;
          }
          html[data-phone-notes="1"] .noteText .nn-audio-transport.nn-audio-expanded .nn-audio-skip {
            display: inline-flex;
            align-items: center;
            justify-content: center;
            width: 36px;
            height: 36px;
            padding: 0;
            border: 0;
            background: transparent center / 28px 28px no-repeat;
            color: transparent;
          }
          html[data-phone-notes="1"] .noteText .nn-audio-transport.nn-audio-expanded .nn-audio-skip > span {
            display: none;
          }
          html[data-phone-notes="1"] .noteText .nn-audio-play {
            -webkit-appearance: none;
            appearance: none;
            padding: 7px 14px;
            border-radius: 999px;
            font-size: 15px;
            font-weight: 600;
            color: #fff;
            background: #000;
          }
          html[data-phone-notes="1"] .noteText .nn-audio-transport.nn-audio-expanded .nn-audio-play {
            display: inline-flex;
            align-items: center;
            justify-content: center;
            width: 36px;
            height: 36px;
            padding: 0;
            border-radius: 0;
            background: transparent center / 22px 22px no-repeat;
          }
          html[data-phone-notes="1"] .noteText .nn-audio-transport.nn-audio-expanded .nn-audio-play > span {
            display: none;
          }
          html[data-phone-notes="1"] .noteText figure.nn-audio-recording .nn-audio-play,
          html[data-phone-notes="1"] .noteText figure.nn-audio-paused .nn-audio-play {
            display: inline-flex;
            align-items: center;
            justify-content: center;
            color: #ff3b30;
          }
          html[data-phone-notes="1"] .noteText figure.nn-audio-recording .nn-audio-play > span,
          html[data-phone-notes="1"] .noteText figure.nn-audio-paused .nn-audio-play > span {
            display: none;
          }
          html[data-phone-notes="1"] .noteText figure.nn-audio-recording .nn-audio-play > .nn-audio-live-pause-label,
          html[data-phone-notes="1"] .noteText figure.nn-audio-paused .nn-audio-play > .nn-audio-live-resume-label {
            display: inline;
            position: static;
            width: auto;
            height: auto;
            overflow: visible;
            visibility: visible;
            color: #ff3b30;
          }
          html[data-phone-notes="1"] .noteText figure.nn-audio-paused .nn-audio-transport {
            gap: 10px;
          }
          html[data-phone-notes="1"] .noteText figure.nn-audio-paused .nn-audio-stop {
            display: inline-flex;
            align-items: center;
            justify-content: center;
            width: 28px;
            height: 32px;
            padding: 0;
            border: 0;
            background: transparent;
          }
          html[data-phone-notes="1"] .noteText figure.nn-audio-paused .nn-audio-stop > span {
            width: 16px;
            height: 16px;
            border-radius: 4px;
            background: #ff3b30;
          }
          html[data-phone-notes="1"] .noteText figure.nn-audio-recording .nn-audio-meta,
          html[data-phone-notes="1"] .noteText figure.nn-audio-paused .nn-audio-meta {
            font-variant-numeric: tabular-nums;
          }
          html[data-phone-notes="1"] .noteText figure.nn-audio-recording .nn-audio-meta {
            color: #ff3b30;
          }
        `;
        document.head.append(surface);
        const root = document.documentElement;
        const dateHeight = () => parseFloat(root.style.getPropertyValue("--note-date-height")) || 0;
        const revealDateNearTop = () => {
          if (window.scrollY <= dateHeight() + 12) root.classList.add("show-note-date");
        };
        let touchStartY;
        document.addEventListener("touchstart", event => {
          touchStartY = event.touches[0]?.clientY;
        }, { passive: true });
        document.addEventListener("touchmove", event => {
          if (event.touches.length === 1 && event.touches[0].clientY - touchStartY >= 12) {
            revealDateNearTop();
          }
        }, { passive: true });
        document.addEventListener("wheel", event => {
          if (event.deltaY < 0) revealDateNearTop();
        }, { passive: true });
        const editable = document.querySelector("#editor");
        editable.addEventListener("focusin", () => {
          if (document.documentElement.dataset.audioCardTouch === "1") {
            editable.blur();
            return;
          }
          if (root.classList.contains("show-note-date")) {
            root.classList.remove("show-note-date");
          }
          window.webkit.messageHandlers.noteEditing.postMessage(true);
        });
        editable.addEventListener("focusout", () => {
          window.webkit.messageHandlers.noteEditing.postMessage(false);
        });
        const phoneFormatState = editor => {
          const listItem = editor.isActive("taskItem") ? "taskItem" : "listItem";
          return JSON.stringify({
            ...JSON.parse(window.notesEditor.formatState()),
            bullet: editor.isActive("bulletList"),
            dash: editor.isActive("dashList"),
            ordered: editor.isActive("orderedList"),
            quote: editor.isActive("blockquote"),
            canIndent: editor.can().sinkListItem(listItem),
            canOutdent: editor.can().liftListItem(listItem)
          });
        };
        window.phoneFormatting = {
          open() {
            const field = document.querySelector(".ProseMirror");
            const editor = field.editor;
            editor.setEditable(false, false);
            field.blur();
            return phoneFormatState(editor);
          },
          close(resumeEditing) {
            const field = document.querySelector(".ProseMirror");
            const editor = field.editor;
            editor.setEditable(true, false);
            if (resumeEditing) {
              field.focus({ preventScroll: true });
              editor.view.focus();
              editor.commands.scrollIntoView();
            }
          },
          apply(command) {
            const editor = document.querySelector(".ProseMirror").editor;
            const listItem = editor.isActive("taskItem") ? "taskItem" : "listItem";
            if (command === "bold") editor.commands.toggleBold();
            else if (command === "italic") editor.commands.toggleItalic();
            else if (command === "underline") editor.commands.toggleUnderline();
            else if (command === "strike") editor.commands.toggleStrike();
            else if (command === "indent") editor.commands.sinkListItem(listItem);
            else if (command === "outdent") editor.commands.liftListItem(listItem);
            else if (command.startsWith("toggle-highlight:")) {
              const color = command.slice("toggle-highlight:".length);
              if (editor.getAttributes("highlight").color) {
                editor.commands.unsetMark("highlight", { extendEmptyMarkRange: true });
              } else {
                editor.commands.setMark("highlight", { color });
              }
            } else if (command.startsWith("set-highlight:")) {
              editor.commands.setMark("highlight", { color: command.slice("set-highlight:".length) });
            } else {
              window.notesEditor.format(command);
            }
            return phoneFormatState(editor);
          }
        };
        window.insertPhoneChecklistAtEnd = () => {
          const editable = document.querySelector(".ProseMirror");
          const editor = editable?.editor;
          if (!editor?.isEditable) return false;

          const { doc } = editor.state;
          const end = doc.content.size;
          const lastBlock = doc.lastChild;
          const start = lastBlock?.type.name === "paragraph" && lastBlock.content.size === 0
            ? end - lastBlock.nodeSize
            : end;
          const checklist = {
            type: "taskList",
            content: [{ type: "taskItem", content: [{ type: "paragraph" }] }]
          };
          const inserted = editor.chain()
            .insertContentAt({ from: start, to: end }, checklist, { updateSelection: false })
            .setTextSelection(start + 3)
            .run();
          if (!inserted) return false;

          // Keep the insertion and focus in one native evaluation so the keyboard opens at the item.
          editable.focus({ preventScroll: true });
          return editor.commands.focus(start + 3);
        };
        """
}

/// A white bitmap of an SF Symbol, as a CSS data URL for the note card.
private enum PhoneSymbolImage {
    static func dataURL(_ systemName: String, pointSize: CGFloat) -> String {
        let configuration = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
        guard let symbol = UIImage(systemName: systemName, withConfiguration: configuration)?
            .withTintColor(.white, renderingMode: .alwaysOriginal) else { return "" }
        let canvas = symbol.size == .zero ? CGSize(width: pointSize, height: pointSize) : symbol.size
        let renderer = UIGraphicsImageRenderer(size: canvas)
        let image = renderer.image { _ in symbol.draw(in: CGRect(origin: .zero, size: canvas)) }
        guard let data = image.pngData() else { return "" }
        return "data:image/png;base64,\(data.base64EncodedString())"
    }
}

/// The note screen supplies the editing toolbar above the system keyboard.
private final class NoteEditingWebView: WKWebView {
    override var inputAccessoryView: UIView? { nil }
}
