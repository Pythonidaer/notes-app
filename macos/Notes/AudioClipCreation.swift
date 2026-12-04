#if NOTES_DEV || NOTES_DEV_TESTS
import AVFoundation
import Foundation

struct AudioClipRange: Equatable {
    let timeRange: CMTimeRange

    var start: Double { timeRange.start.seconds }
    var end: Double { timeRange.end.seconds }
    var duration: Double { timeRange.duration.seconds }

    init(start: Double, end: Double, sourceDuration: CMTime) throws {
        guard start.isFinite, end.isFinite, sourceDuration.seconds.isFinite,
              start >= 0, start < end, end <= sourceDuration.seconds else {
            throw LibraryError.message("Choose a start and end within the recording.")
        }
        let scale: CMTimeScale = 1_000_000
        let lower = CMTime(seconds: start, preferredTimescale: scale)
        let upper = end == sourceDuration.seconds
            ? sourceDuration
            : min(CMTime(seconds: end, preferredTimescale: scale), sourceDuration)
        guard lower < upper else { throw LibraryError.message("The selection is too short.") }
        timeRange = CMTimeRange(start: lower, end: upper)
    }
}

enum AudioClipExport {
    /// A bounded, zero-based timeline shared by preview and export.
    static func composition(from url: URL, range: AudioClipRange) async throws -> AVMutableComposition {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = try await asset.load(.duration)
        guard range.timeRange.end <= duration,
              let source = try await asset.loadTracks(withMediaType: .audio).first else {
            throw LibraryError.message("The selected audio range is unavailable.")
        }
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .audio,
                                                      preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw VoiceRecorderError.emptyRecording
        }
        try track.insertTimeRange(range.timeRange, of: source, at: .zero)
        try Task.checkCancellation()
        return composition
    }

    static func export(from source: URL, range: AudioClipRange, to output: URL) async throws {
        let composition = try await composition(from: source, range: range)
        let preset = AVAssetExportPresetAppleM4A
        guard await AVAssetExportSession.compatibility(ofExportPreset: preset, with: composition, outputFileType: .m4a),
              let session = AVAssetExportSession(asset: composition, presetName: preset),
              session.supportedFileTypes.contains(.m4a) else {
            throw LibraryError.message("This selection cannot be exported as M4A.")
        }
        session.outputURL = output
        session.outputFileType = .m4a
        try Task.checkCancellation()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously { continuation.resume() }
            }
        } onCancel: {
            session.cancelExport()
        }
        try Task.checkCancellation()
        guard session.status == .completed else {
            throw session.error ?? LibraryError.message("The clip export did not finish.")
        }

        let exported = AVURLAsset(url: output, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = try await exported.load(.duration).seconds
        let file = try AVAudioFile(forReading: output)
        // AAC packets contain 1024 frames. Allow up to two packets for duration rounding.
        let tolerance = 2048 / file.processingFormat.sampleRate
        guard duration.isFinite, duration > 0, abs(duration - range.duration) <= tolerance,
              file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) else {
            throw LibraryError.message("The exported clip has an unexpected duration.")
        }
        try file.read(into: buffer)
        guard buffer.frameLength > 0 else { throw VoiceRecorderError.emptyRecording }
        try Task.checkCancellation()
    }
}

/// Owns the output until the synchronous database commit returns successfully.
@MainActor
final class AudioClipCreation {
    enum Outcome {
        case presented
        case saved(presentationError: String)
    }

    private var isSaving = false
    private var hasSaved = false

    struct Request {
        let sourceURL: URL
        let sourceHash: String
        let range: AudioClipRange
        let name: String
        let folderID: String?
    }

    func save(
        _ request: Request, in managedAudio: URL,
        export: (URL, AudioClipRange, URL) async throws -> Void = AudioClipExport.export,
        commit: (RecordedAudio, String?) throws -> NoteDetail,
        present: (NoteDetail) throws -> Void
    ) async throws -> Outcome {
        guard !isSaving, !hasSaved else {
            throw LibraryError.message("This clip is already saving or saved.")
        }
        isSaving = true
        defer { isSaving = false }
        try Task.checkCancellation()
        let files = FileManager.default
        let staging = managedAudio.appendingPathComponent(".audio-clip-\(UUID())", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }
        let output = staging.appendingPathComponent("clip.m4a")
        try await export(request.sourceURL, request.range, output)
        guard try await SavedFileTranscription.hashSource(fileAt: request.sourceURL) == request.sourceHash else {
            throw LibraryError.message("The source audio changed. Open Trim Clip again.")
        }
        try Task.checkCancellation()
        let audio = try RecordingStorage.finalize(stagingURL: output, in: managedAudio,
                                                  named: request.name, recordedAt: Date())
        let note: NoteDetail
        do {
            note = try commit(audio, request.folderID)
        } catch {
            try? files.removeItem(at: managedAudio.appendingPathComponent(audio.storagePath))
            throw error
        }
        hasSaved = true
        do {
            try present(note)
            return .presented
        } catch {
            return .saved(presentationError: error.localizedDescription)
        }
    }
}
#endif
