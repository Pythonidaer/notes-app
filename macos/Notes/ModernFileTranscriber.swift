import AVFoundation
import Foundation
import Speech
import os

@available(iOS 26, macOS 26, *)
enum ModernFileTranscriber {
    static let engineName = "Apple SpeechTranscriber (on-device)"

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.pythonidaer.notes.swift", category: "FileTranscription")

    /// Recognizes a saved file on-device using a locale resolved by the engine selection policy.
    static func recognize(fileAt url: URL, supportedLocale: Locale) async throws -> SavedFileTranscription.Recognition {
        let transcriber = SpeechTranscriber(locale: supportedLocale, transcriptionOptions: [],
                                            reportingOptions: [], attributeOptions: [.audioTimeRange])
        let modules: [any SpeechModule] = [transcriber]
        try await ModernSpeechAssets.prepare {
            switch await AssetInventory.status(forModules: modules) {
            case .installed: .installed
            case .supported, .downloading: .needsInstallation
            default: .unavailable
            }
        } install: {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
                try await request.downloadAndInstall()
            }
        }

        let file = try AVAudioFile(forReading: url)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: modules, considering: file.processingFormat
        ) else {
            throw SavedFileTranscription.Failure.unsupportedAudioFormat
        }
        let input = try AnalysisAudioInput(file: file, format: format)
        let analyzer = SpeechAnalyzer(modules: modules)
        let sequence = AsyncThrowingStream<AnalyzerInput, any Error>(unfolding: {
            do {
                return try await input.next()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let failure = error as NSError
                logger.error("Saved-file audio input failed with \(failure.domain, privacy: .public) code \(failure.code, privacy: .public)")
                throw error
            }
        })
        logger.notice("Modern saved-file recognition started")
        let segments = try await FinalizedSpeechPassages.collect(
            from: transcriber.results,
            passage: { result in
                var passage = FinalizedSpeechPassages.Passage(
                    start: result.range.start.seconds, duration: result.range.duration.seconds,
                    text: String(result.text.characters), isFinal: result.isFinal
                )
                if result.isFinal {
                    var offset = 0
                    passage.timedSpans = result.text.runs.compactMap { run in
                        let length = String(result.text[run.range].characters).utf16.count
                        defer { offset += length }
                        guard let time = run.audioTimeRange, time.start.seconds.isFinite,
                              time.duration.seconds.isFinite, time.duration.seconds > 0 else { return nil }
                        return TranscriptTimedSpan(textOffset: offset, textLength: length,
                                                   start: time.start.seconds, duration: time.duration.seconds)
                    }
                }
                return passage
            },
            analyzeAndFinish: {
                guard let end = try await analyzer.analyzeSequence(sequence) else {
                    throw SavedFileTranscription.Failure.emptyFinalResult
                }
                try await analyzer.finalizeAndFinish(through: end)
            },
            cancel: {
                await analyzer.cancelAndFinishNow()
                logger.notice("Stopped modern saved-file analyzer")
            }
        )
        try FinalizedSpeechPassages.validate(
            segments, analyzedDuration: await input.emittedDuration, sampleRate: format.sampleRate
        )
        logger.notice("Modern saved-file analysis completed with \(segments.count, privacy: .public) finalized passages")
        return .init(engine: engineName, localeIdentifier: supportedLocale.identifier,
                     segments: segments)
    }

    static func logCachedTranscript() {
        logger.notice("Loaded matching modern saved-file transcript from cache")
    }
}

@available(iOS 26, macOS 26, *)
actor AnalysisAudioInput {
    private let file: AVAudioFile
    private let format: AVAudioFormat
    private let converter: AVAudioConverter?
    private let readFrames: (AVAudioFile, AVAudioPCMBuffer, AVAudioFrameCount) throws -> Void
    private let expectedEnd: AVAudioFramePosition
    private var emittedFrames: AVAudioFramePosition = 0
    private var finished = false
    private let frameCapacity: AVAudioFrameCount = 4_096

    var emittedDuration: TimeInterval { Double(emittedFrames) / format.sampleRate }

    init(
        file: AVAudioFile,
        format: AVAudioFormat,
        readFrames: @escaping (AVAudioFile, AVAudioPCMBuffer, AVAudioFrameCount) throws -> Void = { file, buffer, count in
            try file.read(into: buffer, frameCount: count)
        }
    ) throws {
        try Self.validateWaveContainer(at: file.url)
        let naturalFormat = file.processingFormat
        self.file = file
        self.format = format
        self.readFrames = readFrames
        expectedEnd = file.length
        if naturalFormat == format {
            converter = nil
        } else if let converter = AVAudioConverter(from: naturalFormat, to: format) {
            self.converter = converter
        } else {
            throw SavedFileTranscription.Failure.unsupportedAudioFormat
        }
    }

    func next() throws -> AnalyzerInput? {
        try Task.checkCancellation()
        guard !finished else { return nil }
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCapacity) else {
            throw CocoaError(.fileReadUnknown)
        }
        if let converter {
            var readError: (any Error)?
            var conversionError: NSError?
            let status = converter.convert(to: output, error: &conversionError) { requested, inputStatus in
                guard readError == nil else {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                do {
                    try Task.checkCancellation()
                    let remaining = self.expectedEnd - self.file.framePosition
                    guard remaining > 0 else {
                        inputStatus.pointee = .endOfStream
                        return nil
                    }
                    let frames = AVAudioFrameCount(min(remaining, AVAudioFramePosition(requested)))
                    guard let buffer = AVAudioPCMBuffer(pcmFormat: self.file.processingFormat,
                                                       frameCapacity: frames) else {
                        throw CocoaError(.fileReadUnknown)
                    }
                    try self.readExpectedFrames(into: buffer, count: frames)
                    inputStatus.pointee = .haveData
                    return buffer
                } catch {
                    readError = error
                    inputStatus.pointee = .endOfStream
                    return nil
                }
            }
            if let readError { throw readError }
            if let conversionError { throw conversionError }
            if status == .error { throw CocoaError(.fileReadCorruptFile) }
            finished = status == .endOfStream
            if finished ? file.framePosition < expectedEnd : output.frameLength == 0 {
                throw CocoaError(.fileReadCorruptFile)
            }
        } else {
            let remaining = expectedEnd - file.framePosition
            guard remaining > 0 else {
                finished = true
                return nil
            }
            try readExpectedFrames(into: output, count: AVAudioFrameCount(min(remaining, AVAudioFramePosition(frameCapacity))))
            finished = file.framePosition >= expectedEnd
        }
        emittedFrames += AVAudioFramePosition(output.frameLength)
        return output.frameLength > 0 ? AnalyzerInput(buffer: output) : nil
    }

    /// AVAudioFile can shorten its reported frame count to fit a truncated RIFF/WAVE file.
    private static func validateWaveContainer(at url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: 12), header.count == 12,
              header.prefix(4).elementsEqual("RIFF".utf8), header.suffix(4).elementsEqual("WAVE".utf8) else { return }

        func size(_ bytes: Data.SubSequence) -> UInt64 {
            bytes.enumerated().reduce(0) { $0 | (UInt64($1.element) << (8 * $1.offset)) }
        }

        let containerEnd = 8 + size(header.dropFirst(4).prefix(4))
        let fileEnd = try handle.seekToEnd()
        guard containerEnd >= 12, containerEnd <= fileEnd else { throw CocoaError(.fileReadCorruptFile) }
        var offset: UInt64 = 12
        while offset < containerEnd {
            try Task.checkCancellation()
            guard containerEnd - offset >= 8 else { throw CocoaError(.fileReadCorruptFile) }
            try handle.seek(toOffset: offset)
            guard let chunk = try handle.read(upToCount: 8), chunk.count == 8 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let length = size(chunk.suffix(4))
            let end = offset + 8 + length
            guard end <= containerEnd else { throw CocoaError(.fileReadCorruptFile) }
            offset = end + (end < containerEnd ? length % 2 : 0)
        }
    }

    private func readExpectedFrames(into buffer: AVAudioPCMBuffer, count: AVAudioFrameCount) throws {
        try readFrames(file, buffer, count)
        guard buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
    }
}
