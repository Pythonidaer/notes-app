import AppKit
import AVFoundation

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
@MainActor
final class VoiceRecorderCoordinator: ObservableObject {
    @Published private(set) var isPresented = false
    @Published private(set) var phase: VoiceRecorderPhase = .idle
    @Published private(set) var displayName = RecordedAudio.defaultName
    @Published private(set) var recordedAt = Date()
    /// Recorded length while capturing; the playhead while playing a clip.
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var levels: [Float] = []
    @Published private(set) var isPlaying = false
    @Published private(set) var transcript: AudioTranscript?
    @Published private(set) var transcription: TranscriptionStatus = .idle
    @Published var showsTranscript = false
    @Published var errorMessage: String?

    /// The clip being viewed, or nil while making a new recording.
    @Published private(set) var clip: EmbeddedAudioClip?
    private(set) var originNoteID: String?
    /// The note in the editor beside the panel.
    private var currentNoteID: String?
    var destination: VoiceRecorderDestination?

    private let recording = AudioRecordingService()
    private var stagingURL: URL?
    private var clipURL: URL?
    private var player: AVAudioPlayer?
    private var ticker: Timer?
    private var transcriptionTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private let liveLevelLimit = 600
    private let clipLevelCount = 160

    init() {
        recording.onUnexpectedStop = { [weak self] failure in
            self?.captureStopped(failure)
        }
    }

    var isNewRecording: Bool {
        clip == nil
    }

    /// Record can start, pause, or resume. A finished or interrupted capture cannot be extended.
    var canToggleRecording: Bool {
        guard isNewRecording else { return false }
        switch phase {
        case .idle, .recording, .paused:
            return true
        case .failed:
            return stagingURL == nil
        case .requestingPermission, .finalizing:
            return false
        }
    }

    var canPlay: Bool {
        clipURL != nil && duration > 0
    }

    // MARK: Opening

    /// Opens an empty recorder for `noteID`. A recording already in progress stays as it is.
    func presentNewRecording(forNoteID noteID: String) {
        if isPresented, isNewRecording, phase.hasCapture || phase == .requestingPermission {
            return
        }
        reset()
        originNoteID = noteID
        recordedAt = Date()
        isPresented = true
    }

    /// Shows an embedded clip for playback and transcription. Ignored while capturing, so a recording is never dropped.
    func presentClip(_ clip: EmbeddedAudioClip, inNoteID noteID: String) {
        if isPresented, isNewRecording, phase.hasCapture || phase == .requestingPermission || phase == .finalizing {
            return
        }
        reset()
        self.clip = clip
        originNoteID = noteID
        displayName = clip.fileName.isEmpty ? RecordedAudio.defaultName : clip.fileName
        recordedAt = dateFromTimestamp(clip.uploadedAt) ?? Date()
        isPresented = true
        do {
            let url = try AudioLocator.fileURL(
                storagePath: clip.storagePath,
                roots: [AudioLocator.copyRoot, AudioLocator.audioRoot]
            )
            clipURL = url
            let player = try AVAudioPlayer(contentsOf: url)
            player.prepareToPlay()
            self.player = player
            duration = player.duration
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

    func toggleRecording() {
        guard canToggleRecording else { return }
        switch phase {
        case .idle, .failed:
            Task { await startRecording() }
        case .recording:
            recording.pause()
            elapsed = recording.currentTime
            phase = .paused
            stopTicker()
        case .paused:
            if recording.resume() {
                phase = .recording
                startTicker()
            } else {
                captureStopped(.interrupted)
            }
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
        do {
            let url = try RecordingStorage.makeStagingURL(in: AudioLocator.copyRoot)
            try recording.start(writingTo: url)
            stagingURL = url
            recordedAt = Date()
            levels = []
            phase = .recording
            startTicker()
        } catch let error as AudioRecordingService.RecordingStartError {
            phase = .failed(error.failure)
        } catch {
            phase = .failed(.unreadable(error.localizedDescription))
        }
    }

    private func captureStopped(_ failure: VoiceRecorderFailure) {
        recording.stop()
        stopTicker()
        phase = .failed(failure)
    }

    /// Done and Close. A new recording is finalized and added to the note it started in; a clip just closes.
    func finish() async {
        stopPlayback()
        guard isNewRecording, let stagingURL else {
            close()
            return
        }
        guard phase != .finalizing else { return }
        recording.stop()
        stopTicker()
        phase = .finalizing
        do {
            let audio = try RecordingStorage.finalize(
                stagingURL: stagingURL,
                in: AudioLocator.copyRoot,
                named: displayName,
                recordedAt: recordedAt
            )
            self.stagingURL = nil
            await insert(audio)
            close()
        } catch VoiceRecorderError.emptyRecording {
            try? FileManager.default.removeItem(at: stagingURL)
            self.stagingURL = nil
            close()
        } catch {
            phase = .failed(.unreadable("The recording couldn't be saved. \(error.localizedDescription)"))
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

    /// Delete for a new recording discards the file. For a clip it removes the figure from the note and keeps the file.
    func delete() async {
        stopPlayback()
        if let clip {
            if let destination, currentNoteID == originNoteID {
                await destination.editor.removeAudioAttachment(storagePath: clip.storagePath)
            }
            close()
            return
        }
        recording.stop()
        stopTicker()
        if let stagingURL {
            try? FileManager.default.removeItem(at: stagingURL)
        }
        stagingURL = nil
        close()
    }

    func rename(to name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        displayName = trimmed
        guard let clip, let destination, currentNoteID == originNoteID else { return }
        await destination.editor.renameAudioAttachment(storagePath: clip.storagePath, to: trimmed)
        self.clip?.fileName = trimmed
    }

    /// Copies the clip to a place the user picks. The managed file stays where it is.
    func saveCopy() {
        guard let clipURL else { return }
        let panel = NSSavePanel()
        let ext = clipURL.pathExtension
        panel.nameFieldStringValue = ext.isEmpty ? displayName : "\(displayName).\(ext)"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: copyToTemporary(clipURL))
            } else {
                try FileManager.default.copyItem(at: clipURL, to: destination)
            }
        } catch {
            errorMessage = "The audio couldn't be saved. \(error.localizedDescription)"
        }
    }

    private func copyToTemporary(_ url: URL) throws -> URL {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: false)
            .appendingPathExtension(url.pathExtension)
        try FileManager.default.copyItem(at: url, to: temporary)
        return temporary
    }

    // MARK: Playback

    func togglePlayback() {
        guard let player else { return }
        if player.isPlaying {
            player.pause()
            isPlaying = false
            stopTicker()
        } else {
            if player.currentTime >= player.duration - 0.05 {
                player.currentTime = 0
            }
            isPlaying = player.play()
            if isPlaying { startTicker() }
        }
    }

    func skip(by seconds: TimeInterval) {
        seek(to: (player?.currentTime ?? 0) + seconds)
    }

    func seek(to seconds: TimeInterval) {
        guard let player else { return }
        player.currentTime = min(max(0, seconds), player.duration)
        elapsed = player.currentTime
    }

    private func stopPlayback() {
        player?.stop()
        isPlaying = false
    }

    // MARK: Transcript

    /// Transcribes the open clip on this Mac. Only runs when the user asks.
    func transcribe() {
        guard let clip, let clipURL, transcription != .running else { return }
        transcription = .running
        let storagePath = clip.storagePath
        transcriptionTask = Task {
            do {
                let transcript = try await TranscriptionService.transcribe(fileAt: clipURL, storagePath: storagePath)
                try? TranscriptStorage.save(transcript, in: AudioLocator.copyRoot)
                guard self.clip?.storagePath == storagePath else { return }
                self.transcript = transcript
                transcription = .idle
            } catch is CancellationError {
                transcription = .idle
            } catch {
                guard self.clip?.storagePath == storagePath else { return }
                transcription = .failed(error.localizedDescription)
            }
        }
    }

    func cancelTranscription() {
        transcriptionTask?.cancel()
        transcriptionTask = nil
        transcription = .idle
    }

    /// Puts the transcript text below the clip in the note.
    func addTranscriptToNote() async {
        guard let clip, let transcript, let destination, currentNoteID == originNoteID else { return }
        let added = await destination.editor.insertTranscript(
            transcript.segments.map(\.text),
            afterAudioWithStoragePath: clip.storagePath
        )
        if !added {
            errorMessage = "The transcript couldn't be added because the audio is no longer in this note."
        }
    }

    func copyTranscript() {
        guard let transcript else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(transcript.text, forType: .string)
    }

    // MARK: State

    private func loadClipDetails(url: URL, storagePath: String) {
        let binCount = clipLevelCount
        let root = AudioLocator.copyRoot
        let details = Task.detached(priority: .userInitiated) {
            let levels = (try? AudioWaveform.levels(fileAt: url, binCount: binCount)) ?? []
            let hash = (try? Data(contentsOf: url)).map(AudioTranscript.sourceHash(of:))
            let saved = hash.flatMap {
                TranscriptStorage.transcript(forStoragePath: storagePath, sourceHash: $0, in: root)
            }
            return (levels, saved)
        }
        loadTask = Task { [weak self] in
            let (levels, saved) = await details.value
            guard let self, !Task.isCancelled, clip?.storagePath == storagePath else { return }
            self.levels = levels
            transcript = saved
        }
    }

    private func close() {
        reset()
        isPresented = false
    }

    private func reset() {
        stopPlayback()
        stopTicker()
        transcriptionTask?.cancel()
        transcriptionTask = nil
        if phase.hasCapture {
            recording.stop()
        }
        stagingURL = nil
        loadTask?.cancel()
        loadTask = nil
        player = nil
        clip = nil
        clipURL = nil
        originNoteID = nil
        phase = .idle
        displayName = RecordedAudio.defaultName
        elapsed = 0
        duration = 0
        levels = []
        transcript = nil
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
        if phase == .recording {
            elapsed = recording.currentTime
            levels.append(recording.level())
            if levels.count > liveLevelLimit {
                levels.removeFirst(levels.count - liveLevelLimit)
            }
            return
        }
        guard let player else {
            stopTicker()
            return
        }
        elapsed = player.currentTime
        if !player.isPlaying {
            isPlaying = false
            stopTicker()
        }
    }
}

/// Reads an ISO 8601 timestamp with or without fractional seconds.
private func dateFromTimestamp(_ text: String) -> Date? {
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
}
