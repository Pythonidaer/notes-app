import AVFoundation
import SwiftUI
import UIKit

/// Clock text for the Apple Notes recorder: `00:05.09` and the `00:05` ruler.
enum PhoneRecordingTime {
    static func clock(_ time: TimeInterval) -> String {
        let hundredths = Int((max(0, time) * 100).rounded(.towardZero))
        let minutes = hundredths / 6000
        let seconds = (hundredths / 100) % 60
        let fraction = hundredths % 100
        if minutes >= 60 {
            return String(format: "%d:%02d:%02d.%02d", minutes / 60, minutes % 60, seconds, fraction)
        }
        return String(format: "%02d:%02d.%02d", minutes, seconds, fraction)
    }

    static func wholeSeconds(_ time: TimeInterval) -> String {
        let seconds = Int(max(0, time).rounded(.towardZero))
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60)
        }
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    static func subtitle(startedAt: Date, position: TimeInterval) -> String {
        let time = startedAt.formatted(date: .omitted, time: .shortened)
        let day: String
        if Calendar.current.isDateInToday(startedAt) {
            day = "Today, \(time)"
        } else if Calendar.current.isDateInYesterday(startedAt) {
            day = "Yesterday, \(time)"
        } else {
            day = startedAt.formatted(.dateTime.month(.abbreviated).day().year().hour().minute())
        }
        return "\(day)  \(wholeSeconds(position))"
    }
}

enum PhoneRecordingPhase: Equatable {
    case idle
    case requestingPermission
    case recording
    case paused
    case playing
    case saving
}

/// One recording. A note sheet can close while capture continues; the note keeps the audio card.
/// A library take is not inserted into a note. Leaving the app saves that take.
@MainActor
final class PhoneNoteRecording: ObservableObject, Identifiable {
    nonisolated var id: String { storagePath }
    let noteID: String
    let storagePath: String
    let startedAt: Date
    /// True when this sheet is reviewing a file that is already in the note.
    let reviewsSavedFile: Bool
    /// True when the file belongs to the development audio library and is not part of a note.
    let savesOnlyToLibrary: Bool

    @Published private(set) var title = RecordedAudio.defaultName
    @Published private(set) var phase = PhoneRecordingPhase.idle
    @Published private(set) var levels: [LevelSample] = []
    @Published private(set) var recordedTime: TimeInterval = 0
    @Published private(set) var playbackTime: TimeInterval = 0
    @Published var showsRename = false
    @Published private(set) var showsTrim = false
    @Published var errorMessage: String?
    @Published var shareURL: URL?
    @Published var exportURL: URL?

    var onFinished: (() -> Void)?
    fileprivate let library: PhoneLibrary
    private let editor: PhoneEditor?
    private let capture = AudioRecordingService()
    private let directory: URL
    private let savedFileURL: URL?
    private var didInsert = false
    private var didSave = false
    private var clock: Timer?
    /// Wall-clock start of the segment being captured. Nil while the take is paused.
    private var segmentAnchor: Date?
    /// Audio already captured when `segmentAnchor` was set, including earlier segments.
    private var timeAtSegmentStart: TimeInterval = 0
    /// Whole second last written on the in-progress note card.
    private var cardSecond = -1
    private var player: AVPlayer?
    private var playbackEnd: NSObjectProtocol?
    private var previewRequest = 0
    private var interruption: NSObjectProtocol?

    init(noteID: String, library: PhoneLibrary, editor: PhoneEditor) {
        self.noteID = noteID
        self.library = library
        self.editor = editor
        storagePath = "\(UUID().uuidString.lowercased()).\(RecordingStorage.fileExtension)"
        directory = PhoneAudioSamples.managedRoot
        startedAt = .now
        reviewsSavedFile = false
        savesOnlyToLibrary = false
        savedFileURL = nil
        capture.onInputLost = { [weak self] in
            self?.pauseCapture(reason: VoiceRecorderFailure.interrupted.message)
        }
        editor.onLiveRecording = { [weak self] path, command in
            guard let self, path == self.storagePath else { return }
            self.handleCardCommand(command)
        }
    }

    /// Records into the development audio library. The file is not inserted into a note.
    init(library: PhoneLibrary) {
        noteID = ""
        self.library = library
        editor = nil
        storagePath = "\(UUID().uuidString.lowercased()).\(RecordingStorage.fileExtension)"
        directory = PhoneAudioSamples.managedRoot
        startedAt = .now
        reviewsSavedFile = false
        savesOnlyToLibrary = true
        savedFileURL = nil
        capture.onInputLost = { [weak self] in
            self?.pauseCapture(reason: VoiceRecorderFailure.interrupted.message)
        }
    }

    /// Opens a saved recording. Removing it from this note keeps the recording in Audio.
    /// `continuing` is the card's player, so a take that is already playing keeps its place.
    init(savedFileAt url: URL, storagePath: String, fileName: String, recordedAt: Date,
         noteID: String, library: PhoneLibrary, editor: PhoneEditor,
         continuing playback: NotePlaybackHandoff? = nil) {
        self.noteID = noteID
        self.library = library
        self.editor = editor
        self.storagePath = storagePath
        self.startedAt = recordedAt
        self.directory = url.deletingLastPathComponent()
        self.reviewsSavedFile = true
        self.savesOnlyToLibrary = false
        self.savedFileURL = url
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        title = trimmed.isEmpty ? RecordedAudio.defaultName : trimmed
        didInsert = true
        if let playback, playback.storagePath == storagePath {
            player = playback.player
            playbackTime = playback.elapsed
            recordedTime = playback.duration
            phase = playback.isPlaying ? .playing : .paused
        } else {
            phase = .paused
            player = AVPlayer(url: url)
        }
        loadSavedPlayback()
    }

    /// Attaches the card's player again after the sheet was closed and reopened.
    func adoptReviewPlayback(_ playback: NotePlaybackHandoff?) {
        guard reviewsSavedFile, !isFinished, let playback, playback.storagePath == storagePath else { return }
        if player !== playback.player {
            if let playbackEnd { NotificationCenter.default.removeObserver(playbackEnd) }
            playbackEnd = nil
            player = playback.player
        }
        playbackTime = playback.elapsed
        if playback.duration > 0 { recordedTime = max(recordedTime, playback.duration) }
        phase = playback.isPlaying ? .playing : .paused
        if let item = player?.currentItem { observePlaybackEnd(of: item) }
        startClock()
    }

    /// Returns the sheet's player to the note card. The player is not paused.
    func relinquishReviewPlayback() -> NotePlaybackHandoff? {
        guard reviewsSavedFile, let player else { return nil }
        clock?.invalidate()
        clock = nil
        if let playbackEnd { NotificationCenter.default.removeObserver(playbackEnd) }
        playbackEnd = nil
        let seconds = player.currentTime().seconds
        let elapsed = seconds.isFinite ? max(0, seconds) : playbackTime
        playbackTime = recordedTime > 0 ? min(elapsed, recordedTime) : elapsed
        let handoff = NotePlaybackHandoff(
            player: player,
            storagePath: storagePath,
            elapsed: playbackTime,
            isPlaying: phase == .playing,
            duration: recordedTime
        )
        self.player = nil
        return handoff
    }

    static func recordedDate(from timestamp: String) -> Date {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = parser.date(from: timestamp) { return date }
        parser.formatOptions = [.withInternetDateTime]
        return parser.date(from: timestamp) ?? .now
    }

    var isFinished: Bool { didSave || phase == .saving }

    var position: TimeInterval {
        phase == .paused || phase == .playing ? playbackTime : recordedTime
    }

    /// Time for the sheet clock and waveform.
    ///
    /// While recording, this follows the wall clock from the start of the current segment.
    /// `capture.recordedTime` changes only when an audio buffer arrives, about every 40 milliseconds,
    /// so copying it into the view steps the timer and the bars. The bar geometry is unchanged;
    /// it already places each bar from this time.
    func displayPosition(at date: Date) -> TimeInterval {
        if phase == .recording, let segmentAnchor {
            return max(0, timeAtSegmentStart + date.timeIntervalSince(segmentAnchor))
        }
        if phase == .playing, let seconds = player?.currentTime().seconds, seconds.isFinite {
            let clamped = max(0, seconds)
            return recordedTime > 0 ? min(clamped, recordedTime) : clamped
        }
        return position
    }

    var subtitle: String {
        PhoneRecordingTime.subtitle(startedAt: startedAt, position: position)
    }

    var canSave: Bool {
        if reviewsSavedFile { return phase != .saving }
        return phase == .recording || recordedTime > 0.05 || !capture.segments.isEmpty
    }

    var canReview: Bool {
        (phase == .paused || phase == .playing) && recordedTime > 0.05
    }

    var canExport: Bool {
        if reviewsSavedFile { return savedFileURL != nil && phase != .saving }
        return recordedTime > 0.05 && phase != .saving && phase != .requestingPermission
    }

    var canTrim: Bool {
        reviewsSavedFile && savedFileURL != nil && recordedTime > 0.05 && phase != .saving
    }

    var trimSourceURL: URL? { canTrim ? savedFileURL : nil }

    var reviewFileURL: URL? { reviewsSavedFile ? savedFileURL : nil }

    var hasTranscript: Bool {
        PhoneTranscription.shared.hasTranscript(for: storagePath)
    }

    func addTranscriptToNote() async {
        let paragraphs = PhoneTranscription.shared.segments(for: storagePath).map(\.text)
        guard reviewsSavedFile, !paragraphs.isEmpty else { return }
        let added = await editor?.insertTranscript(paragraphs, afterAudio: storagePath) ?? false
        if !added {
            errorMessage = "The transcript couldn't be added because the audio is no longer in this note."
        }
    }

    func beginTrim() {
        guard canTrim else { return }
        if phase == .playing {
            player?.pause()
            phase = .paused
        }
        showsTrim = true
    }

    func endTrim() {
        showsTrim = false
    }

    func makeTrimClip() -> PhoneTrimClip? {
        guard let url = trimSourceURL else { return nil }
        beginTrim()
        return PhoneTrimClip(
            sourceURL: url,
            storagePath: storagePath,
            noteID: noteID,
            sourceName: title,
            levels: levels,
            duration: recordedTime,
            folderID: library.note(id: noteID)?.folderID,
            library: library
        )
    }

    func toggleCapture() {
        if reviewsSavedFile { return }
        switch phase {
        case .idle:
            Task { await startCapture() }
        case .recording:
            pauseCapture(reason: nil)
        case .paused, .playing:
            resumeCapture()
        case .requestingPermission, .saving:
            break
        }
    }

    func togglePlayback() {
        guard canReview else { return }
        if phase == .playing {
            if let seconds = player?.currentTime().seconds, seconds.isFinite {
                let clamped = max(0, seconds)
                playbackTime = recordedTime > 0 ? min(clamped, recordedTime) : clamped
            }
            player?.pause()
            phase = .paused
            return
        }
        Task { await playFromPlayhead() }
    }

    func skip(by delta: TimeInterval) {
        guard canReview else { return }
        movePlayhead(to: position + delta)
    }

    func scrub(to time: TimeInterval) {
        guard canReview else { return }
        movePlayhead(to: time)
    }

    var moveExclusions: Set<String> {
        let folded = AudioLocator.foldedName(storagePath)
        let hosts = library.audioItems.first {
            AudioLocator.foldedName($0.storagePath) == folded
        }?.referencedNotes.map(\.id) ?? []
        var ids = Set(hosts)
        if !noteID.isEmpty { ids.insert(noteID) }
        return ids
    }

    /// Moves this saved recording out of its note. The file and transcript stay where they are.
    func move(to destination: PhoneAudioMoveDestination) {
        guard reviewsSavedFile, !isFinished, let fileURL = savedFileURL else { return }
        let folded = AudioLocator.foldedName(storagePath)
        let item = library.audioItems.first { AudioLocator.foldedName($0.storagePath) == folded }
            ?? AudioLibraryItem(
                id: fileURL.path,
                storagePath: storagePath,
                displayName: title,
                fileURL: fileURL,
                createdAt: startedAt,
                referenceCount: noteID.isEmpty ? 0 : 1,
                referencedNotes: [],
                isManaged: true,
                referenceStoragePaths: [storagePath],
                duration: recordedTime > 0 ? recordedTime : nil
            )
        do {
            try library.moveAudio(item, to: destination)
            editor?.removeAudio(storagePath: storagePath)
            player?.pause()
            phase = .paused
            didSave = true
            onFinished?()
        } catch {
            errorMessage = message(for: error)
        }
    }

    func rename(to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        title = trimmed
        if didInsert {
            editor?.renameAudio(storagePath: storagePath, to: trimmed)
        }
    }

    func save() {
        guard phase != .saving else { return }
        if reviewsSavedFile {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmed.isEmpty ? RecordedAudio.defaultName : trimmed
            do {
                if let item = library.audioItems.first(where: { $0.fileURL == savedFileURL }) {
                    if item.displayName != name { try library.renameAudio(item, to: name) }
                } else {
                    try library.rememberRecording(named: name, storagePath: storagePath)
                }
            } catch {
                errorMessage = message(for: error)
                return
            }
            title = name
            editor?.renameAudio(storagePath: storagePath, to: name)
            player?.pause()
            phase = .paused
            if let playback = relinquishReviewPlayback() {
                editor?.adoptNotePlayback(playback)
            }
            didSave = true
            onFinished?()
            return
        }
        Task { await finishAndKeep() }
    }

    /// Pause, resume, or stop pressed on the in-progress note card.
    private func handleCardCommand(_ command: String) {
        guard !reviewsSavedFile, !isFinished else { return }
        switch command {
        case "pause":
            if phase == .recording { pauseCapture(reason: nil) }
        case "resume":
            if phase == .paused || phase == .playing { resumeCapture() }
        case "stop":
            save()
        default:
            break
        }
    }

    func discard() {
        if reviewsSavedFile {
            do {
                try library.removeRecording(at: storagePath, from: noteID)
            } catch {
                errorMessage = message(for: error)
                return
            }
            clock?.invalidate()
            clock = nil
            player?.pause()
            editor?.removeAudio(storagePath: storagePath)
            didSave = true
            onFinished?()
            return
        }
        clock?.invalidate()
        clock = nil
        stopPreview()
        capture.discard()
        releaseMicrophone()
        removeInterruptionObserver()
        if didInsert {
            editor?.removeAudio(storagePath: storagePath)
        }
        releaseLiveCard()
        didSave = true
        onFinished?()
    }

    /// Saves a library take when Swift Notes leaves the foreground. An unused sheet releases the microphone.
    func completeBecauseAppLeft() async {
        guard savesOnlyToLibrary else { return }
        guard !didSave, phase != .saving else { return }
        let application = UIApplication.shared
        let taskID = application.beginBackgroundTask(withName: "Save library recording")
        defer {
            if taskID != .invalid { application.endBackgroundTask(taskID) }
        }
        if canSave {
            await finishAndKeep()
        } else {
            clock?.invalidate()
            clock = nil
            stopPreview()
            capture.discard()
            releaseMicrophone()
            removeInterruptionObserver()
            didSave = true
            onFinished?()
        }
    }

    /// Saves a take that already has audio when the note closes. An unused sheet releases the microphone.
    func closeBecauseNoteClosed() async {
        if reviewsSavedFile {
            player?.pause()
            didSave = true
            return
        }
        guard !didSave, phase != .saving else { return }
        if canSave {
            await finishAndKeep()
        } else {
            capture.discard()
            releaseMicrophone()
            removeInterruptionObserver()
            releaseLiveCard()
            didSave = true
        }
    }

    func prepareExport(sharing: Bool) {
        guard canExport else { return }
        if phase == .recording { pauseCapture(reason: nil) }
        Task {
            do {
                let url = try await exportedCopy()
                if sharing { shareURL = url } else { exportURL = url }
            } catch {
                errorMessage = message(for: error)
            }
        }
    }

    private func startCapture() async {
        guard phase == .idle else { return }
        phase = .requestingPermission
        guard await AudioRecordingService.requestPermission() else {
            phase = .idle
            errorMessage = "Swift Notes can't use the microphone. Turn it on in Settings › Swift Notes › Microphone."
            return
        }
        guard capture.hasInput else {
            phase = .idle
            errorMessage = VoiceRecorderFailure.inputUnavailable.message
            return
        }
        do {
            library.pauseAudio()
            editor?.stopNoteAudio()
            try capture.startSegment(in: directory)
            phase = .recording
            beginSegmentClock()
            editor?.recordingStoragePath = storagePath
            editor?.liveRecordingDuration = 0
            editor?.liveRecordingActivity = "recording"
            observeInterruptions()
            startClock()
            if let editor, !didInsert {
                didInsert = await editor.insertAudio(recordedAudio(sizeBytes: 0))
            }
            pushMetadata()
        } catch {
            phase = .idle
            errorMessage = message(for: error)
        }
    }

    private func resumeCapture() {
        do {
            stopPreview()
            editor?.stopNoteAudio()
            try capture.startSegment(in: directory)
            phase = .recording
            beginSegmentClock()
            startClock()
            pushMetadata()
        } catch {
            errorMessage = message(for: error)
        }
    }

    private func pauseCapture(reason: String?) {
        capture.stopSegment()
        if let failure = capture.takeWriteFailure() {
            errorMessage = message(for: failure)
        } else if let reason {
            errorMessage = reason
        }
        recordedTime = capture.recordedTime
        levels.append(contentsOf: capture.takeLevels())
        playbackTime = recordedTime
        segmentAnchor = nil
        phase = recordedTime > 0.05 ? .paused : .idle
        if phase == .paused { preparePreview() }
        pushMetadata()
    }

    private func playFromPlayhead() async {
        if player?.currentItem == nil { await preparePreviewNow() }
        guard player?.currentItem != nil else {
            errorMessage = "The recording can't be played yet."
            return
        }
        if playbackTime >= max(0, recordedTime - 0.08) {
            playbackTime = 0
            await player?.seek(to: .zero)
        }
        // The card sets playback before Play. Opening this sheet and pressing Play skips that,
        // so the clock runs while the ringer switch mutes the audio.
        activatePlaybackSession()
        player?.play()
        phase = .playing
        startClock()
    }

    private func activatePlaybackSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
    }

    private func movePlayhead(to time: TimeInterval) {
        let next = min(max(0, time), recordedTime)
        playbackTime = next
        let target = CMTime(seconds: next, preferredTimescale: 600)
        player?.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func preparePreview() {
        previewRequest += 1
        let request = previewRequest
        let urls = capture.segments
        Task {
            await preparePreviewNow(request: request, urls: urls)
        }
    }

    private func preparePreviewNow() async {
        previewRequest += 1
        await preparePreviewNow(request: previewRequest, urls: capture.segments)
    }

    private func preparePreviewNow(request: Int, urls: [URL]) async {
        guard !urls.isEmpty else { return }
        do {
            let composition = try await AudioSegments.composition(of: urls)
            guard request == previewRequest else { return }
            let item = AVPlayerItem(asset: composition)
            if player == nil {
                player = AVPlayer(playerItem: item)
            } else {
                player?.replaceCurrentItem(with: item)
            }
            observePlaybackEnd(of: item)
            let target = CMTime(seconds: min(playbackTime, recordedTime), preferredTimescale: 600)
            await player?.seek(to: target)
        } catch {
            guard request == previewRequest else { return }
            errorMessage = "The recording can't be played yet."
        }
    }

    private func observePlaybackEnd(of item: AVPlayerItem) {
        if let playbackEnd { NotificationCenter.default.removeObserver(playbackEnd) }
        playbackEnd = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.phase == .playing else { return }
                self.player?.pause()
                self.playbackTime = self.recordedTime
                self.phase = .paused
            }
        }
    }

    private func stopPreview() {
        previewRequest += 1
        player?.pause()
        if let playbackEnd { NotificationCenter.default.removeObserver(playbackEnd) }
        playbackEnd = nil
        player?.replaceCurrentItem(with: nil)
    }

    private func finishAndKeep() async {
        guard phase != .saving else { return }
        phase = .saving
        capture.stopSegment()
        recordedTime = max(recordedTime, capture.recordedTime)
        levels.append(contentsOf: capture.takeLevels())
        stopPreview()
        let destination = directory.appendingPathComponent(storagePath, isDirectory: false)
        do {
            guard capture.segments.isEmpty == false else { throw VoiceRecorderError.emptyRecording }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try await AudioSegments.export(capture.segments, to: destination)
            let size = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0 else { throw VoiceRecorderError.emptyRecording }
            try sandboxFile(destination)
            try? FileManager.default.setAttributes([.creationDate: startedAt], ofItemAtPath: destination.path)
            let audio = recordedAudio(sizeBytes: size)
            if didInsert {
                _ = await editor?.describeAudio(storagePath: storagePath, sizeBytes: size)
            } else if !savesOnlyToLibrary {
                library.appendRecording(audio, toNote: noteID)
                didInsert = true
            }
            try library.rememberRecording(named: title, storagePath: storagePath)
            PhoneTranscription.shared.prepare(storagePath: storagePath, url: destination, promoted: true)
            releaseLiveCard()
            editor?.showAudioCard(path: storagePath, duration: recordedTime, missing: false, key: storagePath)
            capture.discard()
            releaseMicrophone()
            removeInterruptionObserver()
            clock?.invalidate()
            clock = nil
            didSave = true
            onFinished?()
        } catch {
            try? FileManager.default.removeItem(at: destination)
            segmentAnchor = nil
            phase = recordedTime > 0.05 ? .paused : .idle
            errorMessage = message(for: error)
            if phase == .paused { preparePreview() }
            pushMetadata()
        }
    }

    private func exportedCopy() async throws -> URL {
        let safeName = title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        let base = safeName.isEmpty ? RecordedAudio.defaultName : safeName
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(base).m4a", isDirectory: false)
        if let savedFileURL {
            try await AudioSegments.export([savedFileURL], to: url)
            return url
        }
        try await AudioSegments.export(capture.segments, to: url)
        return url
    }

    private func loadSavedPlayback() {
        guard let savedFileURL else { return }
        if let item = player?.currentItem { observePlaybackEnd(of: item) }
        startClock()
        let url = savedFileURL
        Task { @MainActor [weak self] in
            let duration = try? await AVURLAsset(url: url).load(.duration).seconds
            let samples = await Task.detached(priority: .userInitiated) {
                (try? AudioSegments.levels(fileAt: url, samplesPerSecond: 30)) ?? []
            }.value
            guard let self else { return }
            if let duration, duration.isFinite, duration > 0 {
                self.recordedTime = duration
            } else {
                self.errorMessage = "The recording can't be played yet."
            }
            if !samples.isEmpty { self.levels = samples }
        }
    }

    private func recordedAudio(sizeBytes: Int) -> RecordedAudio {
        RecordedAudio(
            storagePath: storagePath,
            fileName: title,
            mimeType: RecordingStorage.mimeType,
            sizeBytes: sizeBytes,
            uploadedAt: startedAt
        )
    }

    private func sandboxFile(_ url: URL) throws {
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        let file = url.standardizedFileURL.resolvingSymlinksInPath()
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard file.deletingLastPathComponent().path == root.path || file.path.hasPrefix(prefix) else {
            throw LibraryError.message("The recording could not be saved in this app.")
        }
    }

    private func releaseLiveCard() {
        segmentAnchor = nil
        editor?.recordingStoragePath = nil
        editor?.liveRecordingDuration = nil
        editor?.liveRecordingActivity = nil
        editor?.onLiveRecording = nil
    }

    /// Records the audio length at this instant. Later frames add wall-clock time since then.
    private func beginSegmentClock() {
        timeAtSegmentStart = capture.recordedTime
        segmentAnchor = Date()
    }

    private func startClock() {
        guard clock == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.advanceClock() }
        }
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
    }

    private func advanceClock() {
        guard phase == .recording || phase == .playing else { return }
        if capture.isCapturing {
            let fresh = capture.takeLevels()
            if !fresh.isEmpty { levels.append(contentsOf: fresh) }
            if let failure = capture.takeWriteFailure() {
                pauseCapture(reason: message(for: failure))
                return
            }
            // The note card shows whole seconds, so it updates when that second changes.
            // The sheet clock does not read this value while the take is rolling.
            let audioTime = capture.recordedTime
            let whole = Int(max(0, audioTime))
            if whole != cardSecond {
                cardSecond = whole
                recordedTime = audioTime
                pushMetadata()
            }
        } else if phase == .playing, let seconds = player?.currentTime().seconds, seconds.isFinite {
            let next = min(max(0, seconds), recordedTime > 0 ? recordedTime : max(0, seconds))
            if Int(next) != Int(playbackTime) {
                playbackTime = next
            }
        }
    }

    private func pushMetadata() {
        guard !savesOnlyToLibrary, let editor else { return }
        let activity = phase == .recording ? "recording" : "paused"
        cardSecond = Int(max(0, recordedTime))
        editor.liveRecordingDuration = recordedTime
        editor.liveRecordingActivity = activity
        editor.showAudioCard(path: storagePath, duration: recordedTime, missing: true, key: nil, activity: activity)
    }

    private func observeInterruptions() {
        guard interruption == nil else { return }
        interruption = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated { self?.handleInterruption(note) }
        }
    }

    private func handleInterruption(_ note: Notification) {
        let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
        guard AVAudioSession.InterruptionType(rawValue: raw ?? 0) == .began, phase == .recording else { return }
        pauseCapture(reason: nil)
    }

    private func removeInterruptionObserver() {
        if let interruption { NotificationCenter.default.removeObserver(interruption) }
        interruption = nil
    }

    private func releaseMicrophone() {
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    private func message(for error: Error) -> String {
        if let error = error as? AudioRecordingService.RecordingStartError {
            return error.failure.message
        }
        if let error = error as? VoiceRecorderFailure {
            return error.message
        }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private func message(for failure: VoiceRecorderFailure) -> String {
        if case .permissionDenied = failure {
            return "Swift Notes can't use the microphone. Turn it on in Settings › Swift Notes › Microphone."
        }
        return failure.message
    }
}

/// The recorder sheet from Apple Notes. A saved file opens on its transcript.
struct PhoneAudioRecorderScreen: View {
    @ObservedObject var recording: PhoneNoteRecording
    var onCreatedNote: (String) -> Void = { _ in }
    var onFinished: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var trim: PhoneTrimClip?
    @State private var laugh: PhoneLaughDetection?
    @State private var showsTranscript = true
    @State private var controlsAway = false
    @State private var transcriptQuery = ""
    @State private var showsTranscriptSearch = false
    @ObservedObject private var transcription = PhoneTranscription.shared

    var body: some View {
        Group {
            if let laugh {
                PhoneLaughScreen(detection: laugh, onClose: closeLaughDetection)
            } else if recording.showsTrim, let trim {
                PhoneTrimScreen(trim: trim, onCancel: recording.endTrim) { id in
                    recording.endTrim()
                    onCreatedNote(id)
                    onFinished()
                }
            } else {
                recorderControls
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("audio-recorder")
        .presentationDragIndicator(recording.savesOnlyToLibrary ? .hidden : .visible)
        .interactiveDismissDisabled(recording.savesOnlyToLibrary)
        .presentationBackground(Color.black)
        .sheet(isPresented: $recording.showsRename) {
            PhoneFolderNameEditor(
                title: "Rename",
                message: "Choose a name for this recording.",
                saveLabel: "Save",
                name: recording.title,
                fieldLabel: "Recording name",
                saveName: { recording.rename(to: $0) }
            )
        }
        .sheet(item: shareItem) { item in
            AudioActivityView(url: item.url)
        }
        .sheet(item: exportItem) { item in
            AudioExportPicker(url: item.url)
        }
        .alert("Recording", isPresented: errorPresented) {
            Button("OK", role: .cancel) { recording.errorMessage = nil }
        } message: {
            Text(recording.errorMessage ?? "")
        }
        .onAppear { recording.onFinished = onFinished }
        .onChange(of: scenePhase) { _, phase in
            guard recording.savesOnlyToLibrary, phase == .background else { return }
            Task { await recording.completeBecauseAppLeft() }
        }
    }

    private var recorderControls: some View {
        VStack(spacing: 0) {
            HStack {
                optionsMenu
                Spacer()
                saveButton
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)

            VStack(spacing: 5) {
                Text(recording.title)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text(recording.subtitle)
                    .font(.system(size: 15))
                    .foregroundStyle(Color(white: 0.62))
                    .lineLimit(1)
            }
            .padding(.top, 28)
            .padding(.horizontal, 24)

            if recording.reviewsSavedFile {
                savedReview
            } else {
                RecordingPlayhead(recording: recording)

                HStack {
                    transportButton("gobackward.15", label: "Back 15 Seconds") { recording.skip(by: -15) }
                    Spacer()
                    transportButton(recording.phase == .playing ? "pause.fill" : "play.fill",
                                    label: recording.phase == .playing ? "Pause" : "Play",
                                    size: 30) { recording.togglePlayback() }
                    Spacer()
                    transportButton("goforward.15", label: "Forward 15 Seconds") { recording.skip(by: 15) }
                }
                .padding(.horizontal, 52)
                .disabled(!recording.canReview)
                .foregroundStyle(recording.canReview ? Color.white : Color(white: 0.38))

                Spacer(minLength: 24)

                ZStack {
                    HStack {
                        Button {} label: {
                            Image(systemName: "text.bubble")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(.white)
                                .frame(width: 46, height: 46)
                                .phoneGlass(in: Circle(), interactive: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Transcript")
                        Spacer()
                    }
                    captureButton
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 6)
            }
        }
    }

    /// Transcript or waveform above one solid clock and transport. Scrolling the transcript
    /// translates that bar down, and scrolling back translates it up. The title stays put.
    /// The fades sit on this column, not on the scrolling text, so they stay glued to the bar.
    private var savedReview: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                Group {
                    if showsTranscript {
                        PhoneSavedTranscript(
                            recording: recording,
                            controlsAway: $controlsAway,
                            query: $transcriptQuery
                        )
                    } else {
                        savedWaveform
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if showsTranscript && controlsAway {
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.transcriptTopFade)
                        .frame(maxWidth: .infinity)
                        .allowsHitTesting(false)
                }
            }
            savedChrome
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.36), value: controlsAway)
        .onChange(of: controlsAway) { _, away in
            if !away { showsTranscriptSearch = false }
        }
    }

    private var savedWaveform: some View {
        let moving = recording.phase == .playing
        return TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !moving)) { context in
            RecordingWaveform(
                levels: recording.levels,
                position: recording.displayPosition(at: context.date),
                canScrub: recording.canReview,
                barColor: Color(white: 0.92),
                scrub: recording.scrub(to:)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("recording-waveform")
        .accessibilityLabel("Waveform")
    }

    private static let transcriptTopFade: CGFloat = 52
    private static let transcriptBottomFade: CGFloat = 40

    /// The bottom fade is the top of this bar. It moves with the clock instead of scrolling away.
    private var savedChrome: some View {
        Group {
            if showsTranscript && controlsAway {
                transcriptSearch
                    .frame(maxWidth: .infinity)
                    .background(Color.black)
                    .transition(.move(edge: .bottom))
            } else {
                savedTransport
                    .background(Color.black)
                    .background(alignment: .top) {
                        if showsTranscript {
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0),
                                    .init(color: .black.opacity(0.08), location: 0.42),
                                    .init(color: .black, location: 1)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                                .frame(height: Self.transcriptBottomFade)
                                .offset(y: -Self.transcriptBottomFade)
                                .allowsHitTesting(false)
                        }
                    }
                    .transition(.move(edge: .bottom))
            }
        }
    }

    private var savedTransport: some View {
        VStack(spacing: 28) {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: recording.phase != .playing)) { context in
                Text(PhoneRecordingTime.clock(recording.displayPosition(at: context.date)))
                    .font(.system(size: 32, weight: .medium, design: .rounded))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .accessibilityIdentifier("recording-clock")
            }
            HStack(spacing: 26) {
                transportButton("gobackward.15", label: "Back 15 Seconds") { recording.skip(by: -15) }
                transportButton(recording.phase == .playing ? "pause.fill" : "play.fill",
                                label: recording.phase == .playing ? "Pause" : "Play",
                                size: 30) { recording.togglePlayback() }
                transportButton("goforward.15", label: "Forward 15 Seconds") { recording.skip(by: 15) }
            }
            .disabled(!recording.canReview)
            .foregroundStyle(recording.canReview ? Color.white : Color(white: 0.38))
            HStack {
                transcriptButton
                Spacer()
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    private var transcriptButton: some View {
        Button {
            showsTranscript.toggle()
            if !showsTranscript { controlsAway = false }
        } label: {
            Image(systemName: "text.bubble")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 46, height: 46)
                .background(Circle().fill(showsTranscript ? PhonePalette.confirmation : Self.transcriptIdle))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Transcript")
        .accessibilityValue(showsTranscript ? "Shown" : "Hidden")
        .accessibilityIdentifier("transcript-toggle")
    }

    private var transcriptSearch: some View {
        VStack(spacing: 10) {
            if showsTranscriptSearch {
                TextField("Search transcript", text: $transcriptQuery)
                    .textInputAutocapitalization(.never)
                    .padding(.horizontal, 16)
                    .frame(height: 44)
                    .background(Color(white: 0.16), in: Capsule())
                    .foregroundStyle(.white)
                    .accessibilityLabel("Search transcript")
            }
            Button {
                showsTranscriptSearch.toggle()
            } label: {
                Label("Search", systemImage: "magnifyingglass")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(PhonePalette.confirmation, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("transcript-search")
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private func transcribeRecording() {
        guard let url = recording.reviewFileURL else { return }
        showsTranscript = true
        if transcription.hasTranscript(for: recording.storagePath) {
            transcription.transcribeAgain(storagePath: recording.storagePath, url: url)
        } else {
            transcription.prepare(storagePath: recording.storagePath, url: url, promoted: true)
        }
    }

    private func openTrim() {
        trim = recording.makeTrimClip()
    }

    private func openLaughDetection() {
        guard let url = recording.reviewFileURL, recording.canTrim else { return }
        if recording.phase == .playing { recording.togglePlayback() }
        laugh = PhoneLaughDetection(sourceURL: url, sourceName: recording.title, levels: recording.levels)
    }

    private func closeLaughDetection() {
        laugh?.cancel()
        laugh = nil
    }

    private var optionsMenu: some View {
        Menu {
            Button { recording.showsRename = true } label: {
                Label("Rename", systemImage: "pencil")
            }
            if recording.reviewsSavedFile {
                PhoneAudioMoveMenu(library: recording.library, excludingNoteIDs: recording.moveExclusions) { destination in
                    recording.move(to: destination)
                }
            }
            Button { recording.prepareExport(sharing: false) } label: {
                Label("Save Audio to Files", systemImage: "folder")
            }
            .disabled(!recording.canExport)
            Button { recording.prepareExport(sharing: true) } label: {
                Label("Share Audio", systemImage: "square.and.arrow.up")
            }
            .disabled(!recording.canExport)
            if recording.reviewsSavedFile {
                Button(action: transcribeRecording) {
                    Label(
                        transcription.hasTranscript(for: recording.storagePath) ? "Transcribe Again…" : "Transcribe",
                        systemImage: transcription.hasTranscript(for: recording.storagePath)
                            ? "arrow.clockwise" : "quote.bubble"
                    )
                }
                .disabled(transcription.isWorking(on: recording.storagePath))
                .accessibilityIdentifier("transcribe-recording")
                Button {
                    Task { await recording.addTranscriptToNote() }
                } label: {
                    Label("Add Transcript to Note", systemImage: "text.insert")
                }
                .disabled(!transcription.hasTranscript(for: recording.storagePath))
                .accessibilityIdentifier("add-transcript")
                Button(action: openLaughDetection) {
                    Label("Laugh Detection", systemImage: "face.smiling")
                }
                .disabled(!recording.canTrim)
                .accessibilityIdentifier("laugh-detection")
                Button(action: openTrim) {
                    Label("Trim", systemImage: "scissors")
                }
                .disabled(!recording.canTrim)
                .accessibilityIdentifier("trim-recording")
            }
            Divider()
            Button(role: .destructive, action: recording.discard) {
                Label(recording.reviewsSavedFile ? "Remove from Note" : "Delete", systemImage: "trash")
            }
            .tint(.red)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .phoneGlass(in: Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .menuOrder(.fixed)
        .tint(.white)
        .accessibilityLabel("Recording Options")
    }

    private var saveButton: some View {
        Button(action: recording.save) {
            Image(systemName: "checkmark")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(recording.canSave ? Color.white : Color(white: 0.58))
                .frame(width: 44, height: 44)
                .background(Circle().fill(recording.canSave ? PhonePalette.confirmation : Color(white: 0.28)))
        }
        .buttonStyle(.plain)
        .disabled(!recording.canSave || recording.phase == .saving)
        .accessibilityLabel(recording.reviewsSavedFile ? "Done" : "Save Recording")
        .accessibilityIdentifier("save-recording")
    }

    private var captureButton: some View {
        Group {
            if recording.reviewsSavedFile {
                Color.clear
                    .frame(width: 68, height: 68)
                    .accessibilityHidden(true)
            } else if recording.phase == .paused || recording.phase == .playing {
                Button(action: recording.toggleCapture) {
                    Text("RESUME")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Self.resumeRed)
                        .frame(minWidth: 148, minHeight: 54)
                        .padding(.horizontal, 18)
                        .background(Capsule().fill(Color(white: 0.12)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Resume")
            } else {
                Button(action: recording.toggleCapture) {
                    Circle()
                        .fill(Self.recordRed)
                        .frame(width: 68, height: 68)
                        .overlay {
                            if recording.phase == .recording {
                                HStack(spacing: 5) {
                                    Capsule().fill(.white).frame(width: 5, height: 18)
                                    Capsule().fill(.white).frame(width: 5, height: 18)
                                }
                            }
                        }
                }
                .buttonStyle(.plain)
                .disabled(recording.phase == .requestingPermission || recording.phase == .saving)
                .accessibilityLabel(recording.phase == .recording ? "Pause" : "Record")
                .accessibilityIdentifier("recording-capture")
            }
        }
    }

    private func transportButton(_ symbol: String, label: String, size: CGFloat = 26, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .regular))
                .frame(width: 52, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var errorPresented: Binding<Bool> {
        Binding(get: { recording.errorMessage != nil }, set: { if !$0 { recording.errorMessage = nil } })
    }

    private var shareItem: Binding<SharedAudioFile?> {
        Binding(
            get: { recording.shareURL.map(SharedAudioFile.init) },
            set: { recording.shareURL = $0?.url }
        )
    }

    private var exportItem: Binding<SharedAudioFile?> {
        Binding(
            get: { recording.exportURL.map(SharedAudioFile.init) },
            set: { recording.exportURL = $0?.url }
        )
    }

    private static let recordRed = Color(red: 1, green: 0.23, blue: 0.19)
    private static let resumeRed = Color(red: 1, green: 0.38, blue: 0.38)
    private static let transcriptIdle = Color(red: 52 / 255, green: 52 / 255, blue: 54 / 255)
}

private struct SharedAudioFile: Identifiable {
    let url: URL
    var id: String { url.path }
}

/// Sheet waveform and hundredths clock. The playhead time advances with the display refresh.
private struct RecordingPlayhead: View {
    @ObservedObject var recording: PhoneNoteRecording

    var body: some View {
        let moving = recording.phase == .recording || recording.phase == .playing
        TimelineView(.animation(minimumInterval: 1.0 / 120.0, paused: !moving)) { context in
            let playhead = recording.displayPosition(at: context.date)
            VStack(spacing: 0) {
                RecordingWaveform(levels: recording.levels, position: playhead, canScrub: recording.canReview,
                                  scrub: recording.scrub(to:))
                    .padding(.top, 26)
                Spacer(minLength: 20)
                Text(PhoneRecordingTime.clock(playhead))
                    .font(.system(size: 48, weight: .medium, design: .rounded))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .accessibilityIdentifier("recording-clock")
                Spacer(minLength: 16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transaction { $0.disablesAnimations = true }
        }
    }
}

/// Red bars scroll under a fixed pink playhead. One second is 96 points, matching the Notes ruler.
private struct RecordingWaveform: View {
    var levels: [LevelSample]
    var position: TimeInterval
    var canScrub: Bool
    var barColor: Color = waveformRed
    var scrub: (TimeInterval) -> Void

    @State private var scrubOrigin: TimeInterval?
    private let pointsPerSecond: CGFloat = 96

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                Canvas { context, size in
                    let center = size.width / 2
                    let midY = size.height / 2
                    let half = Double(size.width / 2 / pointsPerSecond) + 0.05
                    let range = AudioLevel.visibleRange(of: levels, from: position - half, to: position + half)
                    for sample in levels[range] {
                        let x = center + CGFloat(sample.time - position) * pointsPerSecond
                        let height = max(2, CGFloat(sample.level) * size.height * 0.78)
                        let rect = CGRect(x: x - 1, y: midY - height / 2, width: 2, height: height)
                        context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(barColor))
                    }
                    var line = Path()
                    line.move(to: CGPoint(x: center, y: 10))
                    line.addLine(to: CGPoint(x: center, y: size.height - 6))
                    context.stroke(line, with: .color(Self.playhead), lineWidth: 1.5)
                    context.fill(Path(ellipseIn: CGRect(x: center - 4, y: 3, width: 8, height: 8)), with: .color(Self.playhead))
                    context.fill(Path(ellipseIn: CGRect(x: center - 4, y: size.height - 8, width: 8, height: 8)),
                                 with: .color(Self.playhead))
                }
                .contentShape(Rectangle())
                .gesture(scrubGesture(width: geometry.size.width))
            }
            .frame(height: 156)
            .background(Color(white: 0.16))

            GeometryReader { geometry in
                let center = geometry.size.width / 2
                let first = Int((position - Double(center / pointsPerSecond)).rounded(.down)) - 1
                let last = Int((position + Double(center / pointsPerSecond)).rounded(.up)) + 1
                ForEach(first...max(first, last), id: \.self) { second in
                    if second >= 0 {
                        Text(PhoneRecordingTime.wholeSeconds(TimeInterval(second)))
                            .font(.system(size: 12))
                            .foregroundStyle(Color(white: 0.48))
                            .position(x: center + CGFloat(Double(second) - position) * pointsPerSecond, y: 12)
                    }
                }
            }
            .frame(height: 26)
            .background(Color.black)
        }
    }

    private func scrubGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard canScrub else { return }
                if scrubOrigin == nil { scrubOrigin = position }
                let next = (scrubOrigin ?? position) - TimeInterval(value.translation.width / pointsPerSecond)
                scrub(next)
            }
            .onEnded { _ in
                scrubOrigin = nil
            }
    }

    private static let waveformRed = Color(red: 0.86, green: 0.28, blue: 0.32)
    private static let playhead = PhonePalette.confirmation
}

private struct AudioActivityView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct AudioExportPicker: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: [url], asCopy: true)
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}
