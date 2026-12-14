import AppKit
#if NOTES_DEV
import os
#endif
import AVFoundation
import Combine
import SwiftUI

/// An audio figure the user opened from a note.
struct EmbeddedAudioClip: Decodable, Equatable {
    var storagePath: String
    var fileName: String
    var uploadedAt: String
}

/// How the recorder reaches notes: the editor beside it, and stored notes it is not showing.
struct VoiceRecorderDestination {
    var editor: EditorBridge
    /// Adds figure HTML to the end of a stored note that is not in this editor.
    var appendToStoredNote: (_ html: String, _ noteID: String) -> Void
    var containsAudio: (_ storagePath: String, _ noteID: String) -> Bool = { _, _ in false }
    var editStoredAudio: (_ edit: ReadingHTML.AudioEdit, _ storagePath: String, _ noteID: String) -> Bool
}

extension Notification.Name {
    /// Edit › Record Audio… The object is the window whose note should get the recording.
    static let recordAudio = Notification.Name("notes.recordAudio")
}

enum TranscriptionStatus: Equatable {
    case idle
    case running
    case failed(String)
}

/// The recorder panel's workflow: capture, finishing into the note it started from, playback, and transcripts.
///
/// A recording always lands in the note that was open when it started, even if another note is open when it finishes.
/// While recording, speech is transcribed on this Mac and saved with the audio when it finishes.
@MainActor
final class VoiceRecorderCoordinator: ObservableObject {
    @Published private(set) var isPresented = false
    @Published private(set) var phase: VoiceRecorderPhase = .idle
    @Published private(set) var displayName = RecordedAudio.defaultName
    @Published private(set) var recordedAt = Date()
    /// Audio captured so far in a new recording. Paused time is not counted.
    @Published private(set) var recordedDuration: TimeInterval = 0
    @Published private var clipDuration: TimeInterval = 0
    @Published private(set) var levels: [LevelSample] = []
    /// The completed transcript of an embedded clip.
    @Published private(set) var transcript: AudioTranscript?
    @Published private(set) var transcriptSaveError: String?
    /// The transcript forming while a new recording is captured.
    @Published private(set) var liveSegments: [TranscriptSegment] = []
    /// Why there is no live transcript, such as a language without an on-device model.
    @Published private(set) var liveTranscriptMessage: String?
    @Published private(set) var transcription: TranscriptionStatus = .idle
    @Published private(set) var showsTranscript = false
    @Published var errorMessage: String?

    /// The clip being viewed, or nil while making a new recording.
    @Published private(set) var clip: EmbeddedAudioClip?
    private(set) var originNoteID: String?
    /// The note in the editor beside the panel.
    private var currentNoteID: String?
    var destination: VoiceRecorderDestination?

    weak var clipLibrary: LibraryStore?
    private var clipEditor: AudioClipEditorController?
    #if NOTES_DEV
    private var laughEditor: LaughDetectionEditorController?
    #endif

    var canTrimClip: Bool { clip != nil && clipURL != nil && clipDuration > 0 }

    func trimClip() {
        #if NOTES_DEV
        laughEditor?.window?.close()
        #endif
        if let clipEditor {
            clipEditor.showWindow(nil)
            clipEditor.window?.makeKeyAndOrderFront(nil)
            return
        }
        guard let clip, let clipURL, let originNoteID, let clipLibrary, canTrimClip,
              let source = clipLibrary.note(id: originNoteID) else { return }
        let editor = AudioClipEditorController(
            sourceURL: clipURL, storagePath: clip.storagePath, source: source,
            sourceName: displayName, levels: levels, store: clipLibrary
        ) { [weak self] in
            self?.clipEditor = nil
        }
        clipEditor = editor
        editor.showWindow(nil)
        editor.window?.makeKeyAndOrderFront(nil)
    }

    #if NOTES_DEV
    /// Opens laugh detection for the current recording and closes Trim Clip.
    func showLaughDetection() {
        clipEditor?.window?.close()
        if let laughEditor {
            laughEditor.showWindow(nil)
            laughEditor.window?.makeKeyAndOrderFront(nil)
            return
        }
        guard let clipURL, canTrimClip else { return }
        let editor = LaughDetectionEditorController(
            sourceURL: clipURL, sourceName: displayName, levels: levels,
            colorSchemeName: clipLibrary?.colorSchemeName ?? "light"
        ) { [weak self] in
            self?.laughEditor = nil
        }
        laughEditor = editor
        editor.showWindow(nil)
        editor.window?.makeKeyAndOrderFront(nil)
    }
    #endif

    func closeClipEditor() {
        clipEditor?.window?.close()
        #if NOTES_DEV
        laughEditor?.window?.close()
        #endif
    }


    private let recording = AudioRecordingService()
    private var liveTranscriber: LiveTranscriber?
    private var clipURL: URL?
    private let playback = AudioPlaybackCoordinator.shared
    private var playbackObservation: AnyCancellable?
    private var previewID = UUID()
    private var previewRequest = 0
    private var ticker: Timer?
    private var transcriptionObserver: (source: AudioTranscriptionQueue.SourceKey, token: UUID)?
    private let transcriptRequest = SavedFileTranscriptRequest()
    private var loadTask: Task<Void, Never>?
    private var clipDetailsLoaded = false
    private var clipTranscriptRoot: URL?
    private var pendingReplacement: (validation: AudioTranscriptionQueue.Replacement, candidate: AudioTranscript)?
    private let panelAnimation = Animation.easeInOut(duration: 0.25)

    init() {
        playbackObservation = playback.objectWillChange.sink { [weak self] in
            guard let self, self.isPresented else { return }
            self.objectWillChange.send()
        }
        recording.onInputLost = { [weak self] in
            self?.inputLost()
        }
    }

    var isNewRecording: Bool {
        clip == nil
    }

    /// Where the clock and playhead are: recorded length while capturing, otherwise the playback position.
    var displayTime: TimeInterval {
        playbackTime
    }

    var playbackTime: TimeInterval {
        if let playbackState { return playbackState.elapsed }
        return isNewRecording ? recordedDuration : 0
    }

    var duration: TimeInterval {
        if let playbackState, playbackState.duration > 0 { return playbackState.duration }
        return isNewRecording ? recordedDuration : clipDuration
    }

    var isPlaying: Bool { playbackState?.isPlaying == true }

    private var playbackState: AudioPlaybackCoordinator.State? {
        let source: AudioPlaybackCoordinator.Source?
        if isNewRecording {
            source = .recordingPreview(previewID)
        } else {
            source = clipURL.map(AudioPlaybackCoordinator.Source.attachment)
        }
        guard let source, playback.state.source == source else { return nil }
        return playback.state
    }

    /// Record can start, pause, or resume. A capture stopped by an error cannot be extended.
    var canToggleRecording: Bool {
        guard isNewRecording else { return false }
        switch phase {
        case .idle, .recording, .paused:
            return true
        case .failed:
            return recording.segments.isEmpty
        case .requestingPermission, .finalizing:
            return false
        }
    }

    /// A paused recording or a clip can be played. A recording in progress cannot.
    var canPlay: Bool {
        if isNewRecording {
            return phase == .paused && recordedDuration > 0
        }
        return clipURL != nil && duration > 0
    }

    /// Done would add audio to the note, so the checkmark is highlighted.
    var isReadyToAdd: Bool {
        isNewRecording && phase == .paused
    }

    var transcriptSegments: [TranscriptSegment] {
        isNewRecording ? liveSegments : transcript?.segments ?? []
    }

    /// A new recording with audio that has not been added to the note yet.
    private var hasUnfinishedRecording: Bool {
        isPresented && isNewRecording
            && (phase.hasCapture || phase == .requestingPermission || phase == .finalizing || !recording.segments.isEmpty)
    }

    // MARK: Opening

    /// Opens an empty recorder for `noteID`. A recording already in progress stays as it is.
    func presentNewRecording(forNoteID noteID: String) {
        guard !hasUnfinishedRecording else { return }
        reset()
        originNoteID = noteID
        recordedAt = Date()
        withAnimation(panelAnimation) { isPresented = true }
    }

    /// Shows an embedded clip for playback and transcription. Ignored while a recording is unfinished.
    func presentClip(_ clip: EmbeddedAudioClip, inNoteID noteID: String) {
        guard !hasUnfinishedRecording else { return }
        reset()
        self.clip = clip
        originNoteID = noteID
        displayName = clip.fileName.isEmpty ? RecordedAudio.defaultName : clip.fileName
        recordedAt = dateFromTimestamp(clip.uploadedAt) ?? Date()
        withAnimation(panelAnimation) { isPresented = true }
        do {
            let url = try AudioLocator.fileURL(
                storagePath: clip.storagePath,
                roots: LibraryStorage.current().audioRoots
            )
            clipURL = url
            loadClipDetails(url: url, storagePath: clip.storagePath)
        } catch {
            errorMessage = "This audio file can't be found."
        }
    }

    /// The editor now shows `noteID`. A clip from the previous note closes; a new recording keeps going.
    func noteDidChange(to noteID: String?) {
        currentNoteID = noteID
        guard isPresented, !isNewRecording, noteID != originNoteID else { return }
        close()
    }

    // MARK: Recording

    /// Record when idle, Pause while recording, Resume while paused.
    func toggleRecording() {
        guard canToggleRecording else { return }
        switch phase {
        case .idle, .failed:
            Task { await startRecording() }
        case .recording:
            pauseRecording()
        case .paused:
            resumeRecording()
        case .requestingPermission, .finalizing:
            break
        }
    }

    private func startRecording() async {
        errorMessage = nil
        phase = .requestingPermission
        guard await AudioRecordingService.requestPermission() else {
            phase = .failed(.permissionDenied)
            return
        }
        guard isPresented, phase == .requestingPermission else { return }
        guard recording.hasInput else {
            phase = .failed(.inputUnavailable)
            return
        }
        await startLiveTranscript()
        guard isPresented, phase == .requestingPermission else {
            stopLiveTranscript()
            return
        }
        do {
            try recording.startSegment(in: LibraryStorage.current().managedAudio)
            recordedAt = Date()
            levels = []
            phase = .recording
            startTicker()
        } catch let error as AudioRecordingService.RecordingStartError {
            stopLiveTranscript()
            phase = .failed(error.failure)
        } catch {
            stopLiveTranscript()
            phase = .failed(.unreadable(error.localizedDescription))
        }
    }

    private func pauseRecording() {
        recording.stopSegment()
        recordedDuration = recording.recordedTime
        phase = .paused
        stopTicker()
    }

    private func resumeRecording() {
        releasePreview()
        errorMessage = nil
        do {
            try recording.startSegment(in: LibraryStorage.current().managedAudio)
            phase = .recording
            startTicker()
        } catch let error as AudioRecordingService.RecordingStartError {
            phase = .failed(error.failure)
        } catch {
            phase = .failed(.unreadable(error.localizedDescription))
        }
    }

    private func inputLost() {
        guard phase == .recording else { return }
        pauseRecording()
        errorMessage = "The microphone changed. Choose Resume to keep recording."
    }

    /// Done and Close. A new recording is finished and added to the note it started in; a clip just closes.
    func finish() async {
        guard isNewRecording, !recording.segments.isEmpty else {
            stopLiveTranscript()
            close()
            return
        }
        guard phase != .finalizing else { return }
        recording.stopSegment()
        stopTicker()
        phase = .finalizing
        releasePreview()
        let localeIdentifier = liveTranscriber?.locale.identifier ?? Locale.current.identifier
        let words = await liveTranscriber?.finish() ?? []
        liveTranscriber = nil
        let segments = recording.takeSegments()
        do {
            let root = try LibraryStorage.current().managedAudio
            let merged = try await AudioSegments.merge(segments, in: root)
            let audio = try RecordingStorage.finalize(
                stagingURL: merged,
                in: root,
                named: displayName,
                recordedAt: recordedAt
            )
            saveLiveTranscript(words, localeIdentifier: localeIdentifier, for: audio, in: root)
            await insert(audio)
            close()
        } catch VoiceRecorderError.emptyRecording {
            segments.forEach { try? FileManager.default.removeItem(at: $0) }
            close()
        } catch {
            phase = .failed(.unreadable("The recording couldn't be finished. Its audio is kept in the note-audio folder. \(error.localizedDescription)"))
        }
    }

    private func insert(_ audio: RecordedAudio) async {
        guard let destination, let originNoteID else { return }
        if currentNoteID == originNoteID,
           await destination.editor.insertAudioAttachment(audio) {
            return
        }
        destination.appendToStoredNote(audio.figureHTML, originNoteID)
    }

    /// Delete for a new recording discards its audio. For a clip it removes the figure from the note and keeps the file.
    func delete() async {
        if let clip {
            if let destination, let originNoteID, currentNoteID == originNoteID {
                if let clipURL { playback.stopPlayback(for: .attachment(clipURL)) }
                if destination.editor.webView == nil {
                    guard destination.editStoredAudio(.remove, clip.storagePath, originNoteID) else {
                        errorMessage = "The attachment couldn't be removed."
                        return
                    }
                } else {
                    await destination.editor.removeAudioAttachment(storagePath: clip.storagePath)
                }
            }
            close()
            return
        }
        stopLiveTranscript()
        stopTicker()
        releasePreview()
        recording.discard()
        phase = .idle
        close()
    }

    func rename(to name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        displayName = trimmed
        guard let clip, let destination, let originNoteID, currentNoteID == originNoteID else { return }
        if destination.editor.webView == nil {
            guard destination.editStoredAudio(.rename(trimmed), clip.storagePath, originNoteID) else {
                errorMessage = "The attachment couldn't be renamed."
                return
            }
        } else {
            await destination.editor.renameAudioAttachment(storagePath: clip.storagePath, to: trimmed)
        }
        self.clip?.fileName = trimmed
    }

    /// Copies the clip to a place the user picks. The managed file stays where it is.
    func saveCopy() {
        guard let clipURL else { return }
        let panel = NSSavePanel()
        let ext = clipURL.pathExtension
        panel.nameFieldStringValue = ext.isEmpty ? displayName : "\(displayName).\(ext)"
        do {
            #if NOTES_DEV
            let storage = try LibraryStorage.current()
            let exports = storage.managedAudio.deletingLastPathComponent()
                .appendingPathComponent("exports", isDirectory: true)
            try DevelopmentLibrary.checkDirectory(exports, create: true)
            panel.directoryURL = exports
            #endif
            guard panel.runModal() == .OK, let destination = panel.url else { return }
            #if NOTES_DEV
            _ = try LibraryStorage.current()
            guard destination.deletingLastPathComponent().path == exports.path,
                  !FileManager.default.fileExists(atPath: destination.path),
                  clipURL == (try? AudioLocator.fileURL(storagePath: clip?.storagePath ?? "", roots: storage.audioRoots))
            else { throw DevelopmentLibrary.error("Save to a new file in the Notes Dev exports folder.") }
            #endif
            #if !NOTES_DEV
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            #endif
            try FileManager.default.copyItem(at: clipURL, to: destination)
        } catch {
            errorMessage = "The audio couldn't be saved. \(error.localizedDescription)"
        }
    }

    // MARK: Playback

    func togglePlayback() {
        guard canPlay else { return }
        if !isNewRecording {
            guard let url = playbackAttachmentURL() else { return }
            playback.toggleAttachment(at: url)
        } else {
            Task {
                guard let source = await preparePreview() else { return }
                playback.togglePlayback(for: source)
            }
        }
    }

    func skip(by seconds: TimeInterval) {
        seek(to: displayTime + seconds)
    }

    func seek(to seconds: TimeInterval) {
        guard canPlay else { return }
        let target = min(max(0, seconds), duration)
        if !isNewRecording {
            guard let url = playbackAttachmentURL() else { return }
            playback.seekAttachment(at: url, to: target)
        } else {
            Task {
                guard let source = await preparePreview() else { return }
                playback.seek(to: target, in: source)
            }
        }
    }

    private func playbackAttachmentURL() -> URL? {
        #if NOTES_DEV
        do {
            guard let clip, let clipURL else { return nil }
            let url = try AudioLocator.fileURL(storagePath: clip.storagePath, roots: LibraryStorage.current().audioRoots)
            guard url == clipURL else { throw AudioPathError.invalid }
        } catch {
            errorMessage = "The audio file is no longer available in the Notes Dev fixture."
            return nil
        }
        #endif
        return clipURL
    }

    private func preparePreview() async -> AudioPlaybackCoordinator.Source? {
        previewRequest += 1
        let request = previewRequest
        let playbackVersion = playback.commandVersion
        let id = previewID
        let source = AudioPlaybackCoordinator.Source.recordingPreview(id)
        if playback.state.source == source { return source }
        do {
            #if NOTES_DEV
            _ = try LibraryStorage.current()
            #endif
            let composition = try await AudioSegments.composition(of: recording.segments)
            guard phase == .paused, previewID == id, previewRequest == request,
                  playback.commandVersion == playbackVersion else { return nil }
            playback.preparePreview(composition, id: id, duration: recordedDuration)
            return source
        } catch {
            if previewID == id { errorMessage = "The recording can't be played yet." }
            return nil
        }
    }

    func releasePreview() {
        playback.stopPlayback(for: .recordingPreview(previewID))
        previewID = UUID()
    }

    // MARK: Transcript

    /// Shows or hides the transcript pane. Recognition requires an explicit action.
    func toggleTranscript() {
        showsTranscript.toggle()
    }

    var canTranscribe: Bool {
        clipDetailsLoaded && clipURL != nil && transcript == nil && transcription != .running
    }

    var hasSavedTranscript: Bool {
        transcript != nil && (transcriptSaveError == nil || pendingReplacement != nil)
    }

    /// Transcribes the open clip on this Mac.
    func transcribe() {
        guard canTranscribe, let clip, let clipURL, let root = clipTranscriptRoot else { return }
        showsTranscript = true
        let storagePath = clip.storagePath
        transcription = .running
        let source = AudioTranscriptionQueue.Source(url: clipURL, storagePath: storagePath, name: clip.fileName)
        let token = AudioTranscriptionQueue.shared.observe(source, in: root) { [weak self] result in
            guard let self else { return }
            transcriptionObserver = nil
            switch result {
            case .success(let outcome):
                transcript = outcome.transcript
                transcriptSaveError = outcome.saveError
                transcription = .idle
            case .failure(let error):
                transcription = error is CancellationError ? .idle : .failed(error.localizedDescription)
            }
        }
        transcriptionObserver = (source.key(in: root), token)
    }

    var canTranscribeAgain: Bool {
        guard clipDetailsLoaded, let clip, let clipURL, transcript != nil,
              transcriptSaveError == nil, transcription != .running,
              let root = clipTranscriptRoot else { return false }
        return AudioTranscriptionQueue.shared.canReplace(
            .init(url: clipURL, storagePath: clip.storagePath, name: clip.fileName), in: root
        )
    }

    func transcribeAgain() {
        guard canTranscribeAgain,
              let clip, let clipURL, let transcript, let originNoteID,
              let destination, let root = clipTranscriptRoot else { return }
        showsTranscript = true
        do {
            let replacement = AudioTranscriptionQueue.Replacement(
                previousBytes: try TranscriptStorage.replacementBytes(
                    matching: transcript, storagePath: clip.storagePath, in: root
                ),
                sourceHash: transcript.sourceHash,
                attachmentExists: { [weak self] in
                    self?.isPresented == true && self?.originNoteID == originNoteID &&
                        self?.clip?.storagePath == clip.storagePath &&
                        destination.containsAudio(clip.storagePath, originNoteID)
                }
            )
            try replaceTranscript(clip, at: clipURL, in: root, replacement: replacement)
        } catch {
            transcription = .failed(error.localizedDescription)
        }
    }

    private func replaceTranscript(
        _ clip: EmbeddedAudioClip, at url: URL, in root: URL,
        replacement: AudioTranscriptionQueue.Replacement, retry: AudioTranscript? = nil
    ) throws {
        let source = AudioTranscriptionQueue.Source(url: url, storagePath: clip.storagePath, name: clip.fileName)
        let token = try AudioTranscriptionQueue.shared.replaceTranscript(
            for: source, in: root, replacement: replacement, retry: retry
        ) { [weak self] result in
            guard let self else { return }
            transcriptionObserver = nil
            switch result {
            case .success(.saved(let completed)):
                transcript = completed
                transcriptSaveError = nil
                pendingReplacement = nil
                transcription = .idle
            case .success(.unsaved(let candidate, let error)):
                pendingReplacement = (replacement, candidate)
                transcriptSaveError = error
                transcription = .idle
            case .failure(let error):
                if retry != nil, !(error is CancellationError) { transcriptSaveError = error.localizedDescription }
                transcription = error is CancellationError || retry != nil ? .idle : .failed(error.localizedDescription)
            }
        }
        transcriptionObserver = (source.key(in: root), token)
        transcription = .running
    }

    func retryTranscriptSave() {
        guard transcription != .running, transcriptSaveError != nil, let clip, let clipURL else { return }
        if let pendingReplacement {
            guard let root = clipTranscriptRoot else { return }
            do {
                try replaceTranscript(clip, at: clipURL, in: root,
                                      replacement: pendingReplacement.validation, retry: pendingReplacement.candidate)
            } catch {
                transcriptSaveError = error.localizedDescription
            }
            return
        }
        guard let completed = transcript, clip.storagePath == completed.storagePath else { return }
        do {
            let storage = try LibraryStorage.current()
            let source = try AudioLocator.fileURL(storagePath: clip.storagePath, roots: storage.audioRoots)
            guard source == clipURL else { throw AudioPathError.invalid }
            transcription = .running
            transcriptRequest.start {
                guard try await SavedFileTranscription.hashSource(fileAt: source) == completed.sourceHash else {
                    throw SavedFileTranscription.Failure.sourceChanged
                }
                return completed
            } completion: { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let completed):
                    persistTranscript(completed, in: storage.managedAudio)
                case .failure(let error):
                    if !(error is CancellationError) { transcriptSaveError = error.localizedDescription }
                }
                transcription = .idle
            }
        } catch {
            transcriptSaveError = error.localizedDescription
        }
    }

    private func persistTranscript(_ completed: AudioTranscript, in root: URL) {
        let persistence = SavedFileTranscriptPersistence(completed) {
            guard try LibraryStorage.current().managedAudio == root else { throw AudioPathError.invalid }
            return try TranscriptStorage.saveIfNeeded($0, in: root)
        }
        transcript = persistence.transcript
        transcriptSaveError = persistence.saveError
    }

    func cancelTranscription() {
        cancelTranscriptRequest()
        transcription = .idle
    }

    private func cancelTranscriptRequest() {
        if let observer = transcriptionObserver {
            AudioTranscriptionQueue.shared.removeObserver(observer.token, for: observer.source)
            transcriptionObserver = nil
        }
        transcriptRequest.cancel()
    }

    /// Ends saved-file work owned by a canvas that is disappearing.
    func cancelSavedFileWork() {
        guard !isNewRecording else { return }
        #if NOTES_DEV
        if transcription == .running {
            Logger(subsystem: "com.pythonidaer.notes.swift.dev", category: "FileTranscription")
                .notice("Owning canvas ended active saved-file work")
        }
        #endif
        cancelTranscription()
        loadTask?.cancel()
        loadTask = nil
    }

    /// Puts the transcript text below the clip in the note.
    func addTranscriptToNote() async {
        guard let clip, let transcript, let destination, let originNoteID, currentNoteID == originNoteID else { return }
        let paragraphs = transcript.segments.map(\.text)
        let added: Bool
        if destination.editor.webView == nil {
            added = destination.editStoredAudio(.insertTranscript(paragraphs), clip.storagePath, originNoteID)
        } else {
            added = await destination.editor.insertTranscript(paragraphs, afterAudioWithStoragePath: clip.storagePath)
        }
        if !added {
            errorMessage = "The transcript couldn't be added because the audio is no longer in this note."
        }
    }

    func copyTranscript() {
        let text = transcriptSegments.map(\.text).joined(separator: " ")
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func startLiveTranscript() async {
        stopLiveTranscript()
        liveSegments = []
        liveTranscriptMessage = nil
        do {
            let recognizer = try await TranscriptionService.onDeviceRecognizer()
            let transcriber = LiveTranscriber(recognizer: recognizer)
            transcriber.onUpdate = { [weak self] words in
                self?.liveSegments = AudioTranscript.segments(from: words)
            }
            liveTranscriber = transcriber
            recording.onBuffer = { buffer in transcriber.append(buffer) }
        } catch {
            liveTranscriptMessage = error.localizedDescription
        }
    }

    private func stopLiveTranscript() {
        liveTranscriber?.cancel()
        liveTranscriber = nil
        recording.onBuffer = nil
    }

    private func saveLiveTranscript(_ words: [TranscriptWord], localeIdentifier: String, for audio: RecordedAudio, in root: URL) {
        let segments = AudioTranscript.segments(from: words)
        guard !segments.isEmpty else { return }
        let url = root.appendingPathComponent(audio.storagePath, isDirectory: false)
        let storagePath = audio.storagePath
        Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: url) else { return }
            let transcript = AudioTranscript(
                storagePath: storagePath,
                sourceHash: AudioTranscript.sourceHash(of: data),
                localeIdentifier: localeIdentifier,
                engine: TranscriptionService.engineName,
                createdAt: Date(),
                segments: segments
            )
            guard let current = try? LibraryStorage.current(), current.managedAudio == root else { return }
            try? TranscriptStorage.save(transcript, in: root)
        }
    }

    // MARK: State

    private func loadClipDetails(url: URL, storagePath: String) {
        guard let root = try? LibraryStorage.current().managedAudio else {
            errorMessage = "The audio library is unavailable."
            return
        }
        clipTranscriptRoot = root
        let details = Task.detached(priority: .userInitiated) {
            let levels = (try? AudioSegments.levels(fileAt: url, samplesPerSecond: 25)) ?? []
            let hash = (try? Data(contentsOf: url)).map(AudioTranscript.sourceHash(of:))
            let saved = hash.flatMap {
                TranscriptStorage.transcript(forStoragePath: storagePath, sourceHash: $0, in: root)
            }
            return (levels, saved)
        }
        loadTask = Task { [weak self] in
            let seconds = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
            let (levels, saved) = await details.value
            guard let self, !Task.isCancelled, clip?.storagePath == storagePath else { return }
            clipDuration = seconds.isFinite ? seconds : 0
            self.levels = levels
            transcript = saved
            #if NOTES_DEV
            if #available(macOS 26, *), saved?.engine == ModernFileTranscriber.engineName {
                ModernFileTranscriber.logCachedTranscript()
            }
            #endif
            clipDetailsLoaded = true
        }
    }

    /// Slides the panel away. What it showed stays until the next recording or clip opens, so it does not change mid-slide.
    private func close() {
        releasePreview()
        stopTicker()
        cancelTranscriptRequest()
        loadTask?.cancel()
        withAnimation(panelAnimation) { isPresented = false }
    }

    private func reset() {
        releasePreview()
        stopTicker()
        cancelTranscriptRequest()
        loadTask?.cancel()
        loadTask = nil
        stopLiveTranscript()
        clip = nil
        clipURL = nil
        clipDetailsLoaded = false
        clipTranscriptRoot = nil
        originNoteID = nil
        phase = .idle
        displayName = RecordedAudio.defaultName
        recordedDuration = 0
        clipDuration = 0
        levels = []
        transcript = nil
        transcriptSaveError = nil
        pendingReplacement = nil
        liveSegments = []
        liveTranscriptMessage = nil
        transcription = .idle
        showsTranscript = false
        errorMessage = nil
    }

    private func startTicker() {
        stopTicker()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func tick() {
        guard phase == .recording else { return }
        if let failure = recording.takeWriteFailure() {
            recording.stopSegment()
            stopTicker()
            phase = .failed(failure)
            return
        }
        recordedDuration = recording.recordedTime
        levels.append(contentsOf: recording.takeLevels())
    }
}

/// Reads an ISO 8601 timestamp with or without fractional seconds.
private func dateFromTimestamp(_ text: String) -> Date? {
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
}
