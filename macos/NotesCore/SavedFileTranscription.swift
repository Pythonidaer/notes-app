import CryptoKit
import Foundation

enum FileTranscriptionEngine: Equatable {
    case legacy
    case modern(Locale)

    /// Chooses an engine before recognition or model preparation starts.
    static func selected(
        isModernAvailable: () -> Bool,
        resolveModernLocale: () async -> Locale?
    ) async throws -> Self {
        try Task.checkCancellation()
        guard isModernAvailable() else { return .legacy }
        let locale = await resolveModernLocale()
        try Task.checkCancellation()
        guard let locale else { return .legacy }
        return .modern(locale)
    }
}

enum SavedFileTranscription {
    struct Recognition {
        let engine: String
        let localeIdentifier: String
        let segments: [TranscriptSegment]
    }

    enum Failure: LocalizedError {
        case emptyFinalResult
        case invalidPassageTiming
        case sourceChanged
        case modelUnavailable
        case unsupportedAudioFormat

        var errorDescription: String? {
            switch self {
            case .emptyFinalResult:
                "Speech recognition finished without a usable transcript."
            case .invalidPassageTiming:
                "Speech recognition returned invalid timing for the recording."
            case .sourceChanged:
                "The audio changed while it was being transcribed."
            case .modelUnavailable:
                "The on-device speech model could not be prepared for this language."
            case .unsupportedAudioFormat:
                "This audio format could not be prepared for on-device transcription."
            }
        }
    }

    /// Uses a matching sidecar first. Otherwise returns a completed transcript keyed to the original bytes.
    static func transcript(
        fileAt url: URL,
        storagePath: String,
        cacheRoot: URL?,
        recognize: (URL) async throws -> Recognition
    ) async throws -> AudioTranscript {
        let sourceHash = try await hashSource(fileAt: url)
        if let cacheRoot,
           let saved = TranscriptStorage.transcript(forStoragePath: storagePath, sourceHash: sourceHash, in: cacheRoot) {
            try Task.checkCancellation()
            return saved
        }

        let result = try await recognize(url)
        try Task.checkCancellation()
        guard !result.segments.isEmpty, result.segments.allSatisfy(\.isUsable) else { throw Failure.emptyFinalResult }
        guard try await hashSource(fileAt: url) == sourceHash else { throw Failure.sourceChanged }
        return AudioTranscript(
            storagePath: storagePath,
            sourceHash: sourceHash,
            localeIdentifier: result.localeIdentifier,
            engine: result.engine,
            createdAt: Date(),
            segments: result.segments
        )
    }

    static func hashSource(fileAt url: URL) async throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        try Task.checkCancellation()
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Owns one saved-file request. Only the current request may deliver a result.
@MainActor
final class SavedFileTranscriptRequest {
    private var task: Task<Void, Never>?
    private var currentID: UUID?

    @discardableResult
    func start(
        _ operation: @escaping () async throws -> AudioTranscript,
        completion: @escaping (Result<AudioTranscript, any Error>) -> Void
    ) -> Task<Void, Never> {
        cancel()
        let id = UUID()
        currentID = id
        let task = Task { [weak self] in
            let result: Result<AudioTranscript, any Error>
            do {
                try Task.checkCancellation()
                result = .success(try await operation())
            } catch {
                result = .failure(error)
            }
            guard let self, currentID == id, !Task.isCancelled else { return }
            currentID = nil
            self.task = nil
            completion(result)
        }
        self.task = task
        return task
    }

    func cancel() {
        currentID = nil
        task?.cancel()
        task = nil
    }
}

#if os(macOS)
import AppKit
import SwiftUI

extension View {
    /// Cancels saved-file work when the canvas disappears or its own window closes.
    func cancelSavedFileTranscription(onClosing window: NSWindow?, perform cancel: @escaping () -> Void) -> some View {
        onDisappear(perform: cancel)
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { [weak window] notification in
                guard let window, notification.object as? NSWindow === window else { return }
                cancel()
            }
    }
}
#endif

struct SavedFileTranscriptPersistence {
    let transcript: AudioTranscript
    let saveError: String?

    init(_ transcript: AudioTranscript, save: (AudioTranscript) throws -> AudioTranscript) {
        do {
            self.transcript = try save(transcript)
            saveError = nil
        } catch {
            self.transcript = transcript
            saveError = error.localizedDescription
        }
    }
}

enum ModernSpeechAssets {
    enum Readiness {
        case unavailable
        case needsInstallation
        case installed
    }

    static func prepare(
        readiness: () async -> Readiness,
        install: () async throws -> Void
    ) async throws {
        try Task.checkCancellation()
        switch await readiness() {
        case .installed:
            break
        case .unavailable:
            throw SavedFileTranscription.Failure.modelUnavailable
        case .needsInstallation:
            try Task.checkCancellation()
            try await install()
            try Task.checkCancellation()
            guard await readiness() == .installed else {
                throw SavedFileTranscription.Failure.modelUnavailable
            }
        }
        try Task.checkCancellation()
    }
}

enum FinalizedSpeechPassages {
    struct Passage: Sendable {
        let start: TimeInterval
        let duration: TimeInterval
        let text: String
        let isFinal: Bool
        var timedSpans: [TranscriptTimedSpan]? = nil

        /// Rebases ranges from the recognized text to its whitespace-trimmed storage form.
        func segment() -> TranscriptSegment? {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let spans = timedSpans.flatMap { spans -> [TranscriptTimedSpan]? in
                let storedRange = (text as NSString).range(of: trimmed, options: .literal)
                let mapped = spans.compactMap { span -> TranscriptTimedSpan? in
                    guard span.textRange(in: text) != nil else { return nil }
                    let lower = max(span.textOffset, storedRange.location)
                    let upper = min(span.textOffset + span.textLength, NSMaxRange(storedRange))
                    guard lower < upper else { return nil }
                    var rebased = span
                    rebased.textOffset = lower - storedRange.location
                    rebased.textLength = upper - lower
                    return rebased.textRange(in: trimmed) == nil ? nil : rebased
                }
                return mapped.isEmpty ? nil : mapped
            }
            return TranscriptSegment(start: start, duration: duration, text: trimmed, timedSpans: spans)
        }
    }

    private struct Timing: Hashable {
        let start: TimeInterval
        let duration: TimeInterval
    }

    private enum Completion: Sendable {
        case analysis
        case results([TranscriptSegment])
    }

    /// Allows one analysis sample for time-code rounding at the exclusive audio boundary.
    static func validate(_ segments: [TranscriptSegment], analyzedDuration: TimeInterval, sampleRate: Double) throws {
        guard analyzedDuration.isFinite, analyzedDuration >= 0, sampleRate.isFinite, sampleRate > 0 else {
            throw SavedFileTranscription.Failure.invalidPassageTiming
        }
        let latestEnd = analyzedDuration + 1 / sampleRate
        guard segments.allSatisfy({ $0.start + $0.duration <= latestEnd }) else {
            throw SavedFileTranscription.Failure.invalidPassageTiming
        }
    }

    /// Finalizes analysis while draining its results. Errors and cancellation stop the analyzer.
    static func collect<Results: AsyncSequence & Sendable>(
        from results: Results,
        passage: @escaping @Sendable (Results.Element) -> Passage,
        analyzeAndFinish: @escaping @Sendable () async throws -> Void,
        cancel: @escaping @Sendable () async -> Void
    ) async throws -> [TranscriptSegment] {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withThrowingTaskGroup(of: Completion.self) { group in
                group.addTask {
                    var finalized: [Timing: TranscriptSegment] = [:]
                    for try await event in results {
                        try Task.checkCancellation()
                        let result = passage(event)
                        guard result.isFinal else { continue }
                        guard result.start.isFinite, result.duration.isFinite,
                              result.start >= 0, result.duration >= 0,
                              (result.start + result.duration).isFinite else {
                            throw SavedFileTranscription.Failure.invalidPassageTiming
                        }
                        guard let segment = result.segment() else { continue }
                        let timing = Timing(start: result.start, duration: result.duration)
                        finalized[timing] = segment
                    }
                    return .results(finalized.values.sorted {
                        ($0.start, $0.duration) < ($1.start, $1.duration)
                    })
                }
                group.addTask {
                    try await analyzeAndFinish()
                    return .analysis
                }
                do {
                    var segments: [TranscriptSegment] = []
                    for try await completion in group {
                        if case .results(let finalized) = completion { segments = finalized }
                    }
                    try Task.checkCancellation()
                    return segments
                } catch {
                    group.cancelAll()
                    await cancel()
                    if Task.isCancelled { throw CancellationError() }
                    throw error
                }
            }
        } onCancel: {
            Task { await cancel() }
        }
    }
}
