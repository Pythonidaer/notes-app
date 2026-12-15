import Accelerate
import AVFoundation

/// Microphone capture with `AVAudioEngine`, written as AAC in M4A.
///
/// Each stretch between Record and Pause is its own closed segment file, so a paused recording can be played.
/// Done merges the segments into one file. Buffers are also handed to `onBuffer` for live transcription.
@MainActor
final class AudioRecordingService {
    /// Called on the audio thread with each mono buffer that was written.
    var onBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?
    /// The input device changed or stopped. Capture has already been paused.
    var onInputLost: (() -> Void)?

    private(set) var segments: [URL] = []
    private let engine = AVAudioEngine()
    private let meter = CaptureMeter()
    private var sink: CaptureSink?
    private var configurationObserver: NSObjectProtocol?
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

    var isCapturing: Bool {
        sink != nil
    }

    /// Recorded time across every segment. Paused time is not counted.
    var recordedTime: TimeInterval {
        meter.seconds
    }

    /// Waveform bars measured since the last call, 30 per second of recorded audio.
    func takeLevels() -> [LevelSample] {
        meter.takeLevels()
    }

    /// A write failure since the last call, such as a full disk.
    func takeWriteFailure() -> VoiceRecorderFailure? {
        meter.takeFailure()
    }

    /// Starts a new segment in `directory`. Recorded time continues from earlier segments.
    func startSegment(in directory: URL) throws {
        guard sink == nil else { return }
        #if os(iOS)
        // The input format stays at zero hertz until the phone session is active.
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
        #endif
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let free = try? directory
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage,
            free < minimumFreeBytes {
            throw RecordingStartError.diskFull
        }
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let mono = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32,
                  sampleRate: inputFormat.sampleRate,
                  channels: 1,
                  interleaved: false
              )
        else {
            throw RecordingStartError.inputUnavailable
        }
        let url = try RecordingStorage.makeStagingURL(in: directory)
        let file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: inputFormat.sampleRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            ],
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        let converter = inputFormat == mono ? nil : AVAudioConverter(from: inputFormat, to: mono)
        converter?.downmix = true
        let sink = CaptureSink(file: file, converter: converter, format: mono, meter: meter, onBuffer: onBuffer)
        input.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { buffer, _ in
            sink.receive(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            sink.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        self.sink = sink
        segments.append(url)
        observeConfigurationChanges()
    }

    /// Stops capture and closes the current segment so it can be played. Safe to call more than once.
    func stopSegment() {
        guard let sink else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        sink.close()
        self.sink = nil
    }

    /// Stops capture and deletes every segment.
    func discard() {
        stopSegment()
        for url in segments {
            try? FileManager.default.removeItem(at: url)
        }
        segments = []
        meter.reset()
    }

    /// Hands the segments to the caller, which now owns the files. Recorded time starts over.
    func takeSegments() -> [URL] {
        stopSegment()
        let taken = segments
        segments = []
        meter.reset()
        return taken
    }

    private func observeConfigurationChanges() {
        guard configurationObserver == nil else { return }
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isCapturing else { return }
                self.stopSegment()
                self.onInputLost?()
            }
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

/// Recorded time, waveform bars, and write failures, shared between the audio thread and the main actor.
private final class CaptureMeter: @unchecked Sendable {
    /// Waveform bars per second of audio.
    static let levelsPerSecond = 30.0

    private let lock = NSLock()
    private var recordedSeconds: TimeInterval = 0
    private var levels: [LevelSample] = []
    /// Squares and frame count of the bar being measured, carried across buffers.
    private var windowSquares: Float = 0
    private var windowFrames = 0
    private var failure: VoiceRecorderFailure?

    var seconds: TimeInterval {
        lock.withLock { recordedSeconds }
    }

    /// Adds recorded mono samples, closing a waveform bar every 1/30 second of audio.
    func record(_ samples: UnsafePointer<Float>, count: Int, sampleRate: Double) {
        guard count > 0, sampleRate > 0 else { return }
        let framesPerLevel = max(1, Int(sampleRate / Self.levelsPerSecond))
        lock.withLock {
            var offset = 0
            while offset < count {
                let take = min(framesPerLevel - windowFrames, count - offset)
                var squares: Float = 0
                vDSP_svesq(samples + offset, 1, &squares, vDSP_Length(take))
                windowSquares += squares
                windowFrames += take
                offset += take
                recordedSeconds += Double(take) / sampleRate
                if windowFrames == framesPerLevel {
                    let rms = (windowSquares / Float(windowFrames)).squareRoot()
                    levels.append(LevelSample(time: recordedSeconds, level: AudioLevel.normalized(rms: rms)))
                    windowSquares = 0
                    windowFrames = 0
                }
            }
        }
    }

    func takeLevels() -> [LevelSample] {
        lock.withLock {
            defer { levels = [] }
            return levels
        }
    }

    func fail(_ failure: VoiceRecorderFailure) {
        lock.withLock {
            if self.failure == nil { self.failure = failure }
        }
    }

    func takeFailure() -> VoiceRecorderFailure? {
        lock.withLock {
            defer { failure = nil }
            return failure
        }
    }

    func reset() {
        lock.withLock {
            recordedSeconds = 0
            levels = []
            windowSquares = 0
            windowFrames = 0
            failure = nil
        }
    }
}

/// Receives tap buffers on the audio thread: downmixes, writes the segment, and measures loudness.
private final class CaptureSink: @unchecked Sendable {
    private let lock = NSLock()
    private var file: AVAudioFile?
    private let converter: AVAudioConverter?
    private let format: AVAudioFormat
    private let meter: CaptureMeter
    private let onBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?

    init(
        file: AVAudioFile,
        converter: AVAudioConverter?,
        format: AVAudioFormat,
        meter: CaptureMeter,
        onBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?
    ) {
        self.file = file
        self.converter = converter
        self.format = format
        self.meter = meter
        self.onBuffer = onBuffer
    }

    func receive(_ buffer: AVAudioPCMBuffer) {
        guard let mono = monoBuffer(from: buffer), mono.frameLength > 0 else { return }
        lock.lock()
        guard let file else {
            lock.unlock()
            return
        }
        do {
            try file.write(from: mono)
        } catch {
            let code = (error as NSError).code
            meter.fail(code == NSFileWriteOutOfSpaceError || code == Int(ENOSPC) ? .diskFull : .interrupted)
        }
        lock.unlock()
        if let samples = mono.floatChannelData?[0] {
            meter.record(samples, count: Int(mono.frameLength), sampleRate: format.sampleRate)
        }
        onBuffer?(mono)
    }

    /// Releases the file, which finishes the M4A so it can be read.
    func close() {
        lock.withLock { file = nil }
    }

    private func monoBuffer(from buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let converter else { return buffer }
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength) else { return nil }
        do {
            try converter.convert(to: output, from: buffer)
            return output
        } catch {
            return nil
        }
    }
}

/// Joining, playing, and measuring recorded audio.
enum AudioSegments {
    /// A timeline of `urls` played back to back.
    static func composition(of urls: [URL]) async throws -> AVMutableComposition {
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw VoiceRecorderError.emptyRecording
        }
        var cursor = CMTime.zero
        for url in urls {
            let asset = AVURLAsset(url: url)
            guard let source = try await asset.loadTracks(withMediaType: .audio).first else { continue }
            let duration = try await asset.load(.duration)
            guard duration > .zero else { continue }
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: source, at: cursor)
            cursor = cursor + duration
        }
        guard cursor > .zero else { throw VoiceRecorderError.emptyRecording }
        return composition
    }

    /// Writes `urls` to `output` and leaves the sources in place.
    static func export(_ urls: [URL], to output: URL) async throws {
        guard !urls.isEmpty else { throw VoiceRecorderError.emptyRecording }
        if FileManager.default.fileExists(atPath: output.path) {
            try FileManager.default.removeItem(at: output)
        }
        if urls.count == 1, let only = urls.first {
            try FileManager.default.copyItem(at: only, to: output)
            return
        }
        let composition = try await composition(of: urls)
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw VoiceRecorderError.emptyRecording
        }
        session.outputURL = output
        session.outputFileType = .m4a
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { continuation.resume() }
        }
        guard session.status == .completed else {
            try? FileManager.default.removeItem(at: output)
            throw session.error ?? VoiceRecorderError.emptyRecording
        }
    }

    /// One M4A holding every segment in order. A single segment is returned as is; merged segments are deleted.
    static func merge(_ urls: [URL], in directory: URL) async throws -> URL {
        guard urls.count > 1 else {
            guard let only = urls.first else { throw VoiceRecorderError.emptyRecording }
            return only
        }
        let composition = try await composition(of: urls)
        let output = try RecordingStorage.makeStagingURL(in: directory)
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw VoiceRecorderError.emptyRecording
        }
        export.outputURL = output
        export.outputFileType = .m4a
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            export.exportAsynchronously { continuation.resume() }
        }
        guard export.status == .completed else {
            try? FileManager.default.removeItem(at: output)
            throw export.error ?? VoiceRecorderError.emptyRecording
        }
        for url in urls {
            try? FileManager.default.removeItem(at: url)
        }
        return output
    }

    /// Waveform bars for a whole file, `samplesPerSecond` per second of audio.
    ///
    /// Decodes the whole file, so the cost grows with its length. Call it off the main actor.
    static func levels(fileAt url: URL, samplesPerSecond: Double, maximumCount: Int = 20_000) throws -> [LevelSample] {
        let file = try AVAudioFile(forReading: url)
        let sampleRate = file.processingFormat.sampleRate
        guard file.length > 0, sampleRate > 0 else { return [] }
        let seconds = Double(file.length) / sampleRate
        let count = max(1, min(maximumCount, Int(seconds * samplesPerSecond)))
        let framesPerBin = AVAudioFrameCount(max(1, file.length / AVAudioFramePosition(count)))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: framesPerBin) else {
            return []
        }
        var levels: [LevelSample] = []
        levels.reserveCapacity(count)
        while file.framePosition < file.length {
            let start = Double(file.framePosition) / sampleRate
            try file.read(into: buffer, frameCount: framesPerBin)
            guard buffer.frameLength > 0, let samples = buffer.floatChannelData?[0] else { break }
            var meanSquare: Float = 0
            vDSP_measqv(samples, 1, &meanSquare, vDSP_Length(buffer.frameLength))
            let end = start + Double(buffer.frameLength) / sampleRate
            levels.append(LevelSample(time: end, level: AudioLevel.normalized(rms: meanSquare.squareRoot())))
        }
        return levels
    }
}
