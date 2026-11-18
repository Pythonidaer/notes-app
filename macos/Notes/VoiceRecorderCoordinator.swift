import AppKit
import AVFoundation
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
    /// The playhead while playing back.
    @Published private(set) var playbackTime: TimeInterval = 0
    /// Length of what can be played: the clip, or the recording so far.
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var levels: [LevelSample] = []
    @Published private(set) var isPlaying = false
    /// The saved transcript of an embedded clip.
    @Published private(set) var transcript: AudioTranscript?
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

    private let recording = AudioRecordingService()
    private var liveTranscriber: LiveTranscriber?
    private var clipURL: URL?
    private var player: AVPlayer?
    private var ticker: Timer?
    private var transcriptionTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var clipDetailsLoaded = false
    private let panelAnimation = Animation.easeInOut(duration: 0.25)

    init() {
        recording.onInputLost = { [weak self] in
            self?.inputLost()
        }
    }

    var isNewRecording: Bool {
        clip == nil
    }

    /// Where the clock and playhead are: recorded length while capturing, otherwise the playback position.
    var displayTime: TimeInterval {
        isNewRecording && player == nil ? recordedDuration : playbackTime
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
                roots: [AudioLocator.copyRoot, AudioLocator.audioRoot]
            )
            clipURL = url
            player = AVPlayer(url: url)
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
            try recording.startSegment(in: AudioLocator.copyRoot)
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
        duration = recordedDuration
        playbackTime = recordedDuration
        phase = .paused
        stopTicker()
    }

    private func resumeRecording() {
        stopPlayback()
        player = nil
        errorMessage = nil
        do {
            try recording.startSegment(in: AudioLocator.copyRoot)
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
        stopPlayback()
        guard isNewRecording, !recording.segments.isEmpty else {
            stopLiveTranscript()
            close()
            return
        }
        guard phase != .finalizing else { return }
        recording.stopSegment()
        stopTicker()
        phase = .finalizing
        player = nil
        let localeIdentifier = liveTranscriber?.locale.identifier ?? Locale.current.identifier
        let words = await liveTranscriber?.finish() ?? []
        liveTranscriber = nil
        let segments = recording.takeSegments()
        do {
            let merged = try await AudioSegments.merge(segments, in: AudioLocator.copyRoot)
            let audio = try RecordingStorage.finalize(
                stagingURL: merged,
                in: AudioLocator.copyRoot,
                named: displayName,
                recordedAt: recordedAt
            )
            saveLiveTranscript(words, localeIdentifier: localeIdentifier, for: audio)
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
        stopPlayback()
        if let clip {
            if let destination, currentNoteID == originNoteID {
                await destination.editor.removeAudioAttachment(storagePath: clip.storagePath)
            }
            close()
            return
        }
        stopLiveTranscript()
        stopTicker()
        player = nil
        recording.discard()
        phase = .idle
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
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: clipURL, to: destination)
        } catch {
            errorMessage = "The audio couldn't be saved. \(error.localizedDescription)"
        }
    }

    // MARK: Playback

    func togglePlayback() {
        Task { await togglePlaybackNow() }
    }

    private func togglePlaybackNow() async {
        if isPlaying {
            player?.pause()
            isPlaying = false
            stopTicker()
            return
        }
        guard canPlay, let player = await preparedPlayer() else { return }
        if playbackTime >= duration - 0.05 {
            await move(player, to: 0)
        }
        player.play()
        isPlaying = true
        startTicker()
    }

    func skip(by seconds: TimeInterval) {
        seek(to: displayTime + seconds)
    }

    func seek(to seconds: TimeInterval) {
        guard canPlay else { return }
        let target = min(max(0, seconds), duration)
        playbackTime = target
        Task {
            guard let player = await preparedPlayer() else { return }
            await move(player, to: target)
        }
    }

    /// The player for the clip, or for a paused recording's segments played back to back.
    private func preparedPlayer() async -> AVPlayer? {
        if let player { return player }
        guard isNewRecording, phase == .paused else { return nil }
        do {
            let composition = try await AudioSegments.composition(of: recording.segments)
            guard phase == .paused, player == nil else { return player }
            let player = AVPlayer(playerItem: AVPlayerItem(asset: composition))
            self.player = player
            return player
        } catch {
            errorMessage = "The recording can't be played yet."
            return nil
        }
    }

    private func move(_ player: AVPlayer, to seconds: TimeInterval) async {
        playbackTime = seconds
        await player.seek(
            to: CMTime(seconds: seconds, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    private func stopPlayback() {
        player?.pause()
        isPlaying = false
    }

    // MARK: Transcript

    /// Shows or hides the transcript. A clip without one starts transcribing when it is shown.
    func toggleTranscript() {
        showsTranscript.toggle()
        if showsTranscript, clipDetailsLoaded, transcript == nil, transcription == .idle {
            transcribe()
        }
    }

    /// Transcribes the open clip on this Mac.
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

    private func saveLiveTranscript(_ words: [TranscriptWord], localeIdentifier: String, for audio: RecordedAudio) {
        let segments = AudioTranscript.segments(from: words)
        guard !segments.isEmpty else { return }
        let root = AudioLocator.copyRoot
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
            try? TranscriptStorage.save(transcript, in: root)
        }
    }

    // MARK: State

    private func loadClipDetails(url: URL, storagePath: String) {
        let root = AudioLocator.copyRoot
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
            duration = seconds.isFinite ? seconds : 0
            self.levels = levels
            transcript = saved
            clipDetailsLoaded = true
            if showsTranscript, saved == nil, transcription == .idle {
                transcribe()
            }
        }
    }

    /// Slides the panel away. What it showed stays until the next recording or clip opens, so it does not change mid-slide.
    private func close() {
        stopPlayback()
        stopTicker()
        transcriptionTask?.cancel()
        loadTask?.cancel()
        withAnimation(panelAnimation) { isPresented = false }
    }

    private func reset() {
        stopPlayback()
        stopTicker()
        transcriptionTask?.cancel()
        transcriptionTask = nil
        loadTask?.cancel()
        loadTask = nil
        stopLiveTranscript()
        player = nil
        clip = nil
        clipURL = nil
        clipDetailsLoaded = false
        originNoteID = nil
        phase = .idle
        displayName = RecordedAudio.defaultName
        recordedDuration = 0
        playbackTime = 0
        duration = 0
        levels = []
        transcript = nil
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
        if phase == .recording {
            if let failure = recording.takeWriteFailure() {
                recording.stopSegment()
                stopTicker()
                phase = .failed(failure)
                return
            }
            recordedDuration = recording.recordedTime
            levels.append(contentsOf: recording.takeLevels())
            return
        }
        guard let player else {
            stopTicker()
            return
        }
        let seconds = player.currentTime().seconds
        if seconds.isFinite {
            playbackTime = min(max(0, seconds), duration)
        }
        if player.rate == 0 {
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
