import AppKit
import CryptoKit
import Foundation
import SwiftUI

enum FileTranscriptionEngine: Equatable {
    case legacy
    case modern

    static func selected(allowsModern: Bool, optedIn: Bool, supportsModern: Bool) -> Self {
        allowsModern && optedIn && supportsModern ? .modern : .legacy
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
        case deviceUnavailable
        case unsupportedLanguage(Locale)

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
            case .deviceUnavailable:
                "The modern on-device speech recognizer is unavailable on this Mac."
            case .unsupportedLanguage(let locale):
                "On-device transcription is unavailable for \(locale.localizedString(forIdentifier: locale.identifier) ?? locale.identifier)."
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

#if NOTES_DEV || NOTES_DEV_TESTS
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
                        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { continue }
                        let timing = Timing(start: result.start, duration: result.duration)
                        finalized[timing] = TranscriptSegment(start: timing.start, duration: timing.duration, text: text)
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
#endif
