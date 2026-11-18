import Accelerate
import AVFoundation

/// Microphone capture to an AAC file in an M4A container.
///
/// `AVAudioRecorder` writes on its own thread. Levels and time are read by polling on the main actor.
@MainActor
final class AudioRecordingService: NSObject, AVAudioRecorderDelegate {
    /// Called when capture ends without Stop, such as an encoding error.
    var onUnexpectedStop: ((VoiceRecorderFailure) -> Void)?

    private var recorder: AVAudioRecorder?
    /// Below this much free space a recording is refused before it starts.
    private let minimumFreeBytes: Int64 = 50_000_000

    /// Asks for the microphone once. Later calls return the saved answer.
    static func requestPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            true
        case .notDetermined:
            await AVCaptureDevice.requestAccess(for: .audio)
        default:
            false
        }
    }

    var hasInput: Bool {
        AVCaptureDevice.default(for: .audio) != nil
    }

    /// Recorded time so far. Paused time is not counted.
    var currentTime: TimeInterval {
        recorder?.currentTime ?? 0
    }

    /// Starts writing a new file at `url`.
    func start(writingTo url: URL) throws {
        if let free = try? url.deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage,
            free < minimumFreeBytes {
            throw RecordingStartError.diskFull
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        let recorder = try AVAudioRecorder(url: url, settings: settings)
        recorder.delegate = self
        recorder.isMeteringEnabled = true
        guard recorder.record() else {
            throw RecordingStartError.inputUnavailable
        }
        self.recorder = recorder
    }

    func pause() {
        recorder?.pause()
    }

    /// Continues the same file after `pause()`. Returns false when capture could not resume.
    func resume() -> Bool {
        recorder?.record() ?? false
    }

    /// Closes the file so it can be played. Safe to call more than once.
    func stop() {
        recorder?.stop()
        recorder = nil
    }

    /// The input loudness from 0 (silence) to 1, for the live waveform.
    func level() -> Float {
        guard let recorder, recorder.isRecording else { return 0 }
        recorder.updateMeters()
        let decibels = recorder.averagePower(forChannel: 0)
        return max(0, min(1, (decibels + 50) / 50))
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor in
            self.recorder = nil
            self.onUnexpectedStop?(.interrupted)
        }
    }

    enum RecordingStartError: Error {
        case diskFull
        case inputUnavailable

        var failure: VoiceRecorderFailure {
            switch self {
            case .diskFull: .diskFull
            case .inputUnavailable: .inputUnavailable
            }
        }
    }
}

enum AudioWaveform {
    /// Loudness of `binCount` equal slices of the file, scaled so the loudest slice is 1.
    ///
    /// Decodes the whole file, so the cost grows with its length. Call it off the main actor.
    static func levels(fileAt url: URL, binCount: Int) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard file.length > 0, binCount > 0 else { return [] }
        let framesPerBin = AVAudioFrameCount(max(1, file.length / AVAudioFramePosition(binCount)))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: framesPerBin) else {
            return []
        }
        var levels: [Float] = []
        levels.reserveCapacity(binCount)
        while file.framePosition < file.length, levels.count < binCount {
            try file.read(into: buffer, frameCount: framesPerBin)
            guard buffer.frameLength > 0, let samples = buffer.floatChannelData?[0] else { break }
            var meanSquare: Float = 0
            vDSP_measqv(samples, 1, &meanSquare, vDSP_Length(buffer.frameLength))
            levels.append(meanSquare.squareRoot())
        }
        guard let peak = levels.max(), peak > 0 else { return levels }
        return levels.map { $0 / peak }
    }
}
