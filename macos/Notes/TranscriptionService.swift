import Foundation
import Speech

/// Verbatim transcripts from Apple’s on-device speech engines.
///
/// Recognition is required to stay on this Mac. When the language has no on-device model,
/// transcription fails with an explanation instead of sending audio to a server.
enum TranscriptionService {
    static let engineName = "Apple Speech (on-device)"

    enum Failure: LocalizedError {
        case notAuthorized
        case unsupportedLanguage(Locale)
        case onDeviceUnavailable(Locale)
        case recognitionFailed

        var errorDescription: String? {
            switch self {
            case .notAuthorized:
                #if os(iOS)
                "Swift Notes can't transcribe audio. Turn on Speech Recognition for Swift Notes in Settings."
                #else
                "Notes can't transcribe audio. Turn on Speech Recognition for Notes in System Settings › Privacy & Security."
                #endif
            case .unsupportedLanguage(let locale):
                "Transcription isn't available for \(Self.languageName(locale))."
            case .onDeviceUnavailable(let locale):
                #if os(iOS)
                "On-device transcription isn't available for \(Self.languageName(locale)) on this iPhone. Audio is not sent anywhere."
                #else
                "On-device transcription isn't available for \(Self.languageName(locale)) on this Mac. Turn on Dictation for that language in System Settings › Keyboard to download it."
                #endif
            case .recognitionFailed:
                "Speech recognition could not transcribe this recording."
            }
        }

        private static func languageName(_ locale: Locale) -> String {
            Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
        }
    }

    /// Transcribes the audio at `url`. Cancelling the calling task stops recognition.
    static func transcribe(
        fileAt url: URL,
        storagePath: String,
        locale: Locale = .current,
        cacheRoot: URL? = nil
    ) async throws -> AudioTranscript {
        try await SavedFileTranscription.transcript(fileAt: url, storagePath: storagePath, cacheRoot: cacheRoot) { source in
            if #available(iOS 26, macOS 26, *),
               case .modern(let supportedLocale) = try await FileTranscriptionEngine.selected(
                   isModernAvailable: { SpeechTranscriber.isAvailable },
                   resolveModernLocale: { await SpeechTranscriber.supportedLocale(equivalentTo: locale) }
               ) {
                return try await ModernFileTranscriber.recognize(fileAt: source, supportedLocale: supportedLocale)
            }
            return try await recognizeFile(fileAt: source, locale: locale)
        }
    }

    private static func recognizeFile(fileAt url: URL, locale: Locale) async throws -> SavedFileTranscription.Recognition {
        let recognizer = try await onDeviceRecognizer(locale: locale)
        try Task.checkCancellation()
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.taskHint = .dictation

        let words = try await recognizeWords(with: request, recognizer: recognizer)
        return SavedFileTranscription.Recognition(
            engine: engineName,
            localeIdentifier: recognizer.locale.identifier,
            segments: AudioTranscript.segments(from: words)
        )
    }

    /// A recognizer that runs on this Mac, after asking for Speech Recognition permission if needed.
    static func onDeviceRecognizer(locale: Locale = .current) async throws -> SFSpeechRecognizer {
        guard await requestAuthorization() else { throw Failure.notAuthorized }
        guard let recognizer = SFSpeechRecognizer(locale: locale) else {
            throw Failure.unsupportedLanguage(locale)
        }
        guard recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            throw Failure.onDeviceUnavailable(recognizer.locale)
        }
        return recognizer
    }

    /// Reports the recognizer’s no-match error separately from an empty successful callback.
    static func isNoSpeech(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == "kAFAssistantErrorDomain" && error.code == 1110
    }

    private static func requestAuthorization() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        default:
            return false
        }
    }

    private static func recognizeWords(
        with request: SFSpeechURLRecognitionRequest,
        recognizer: SFSpeechRecognizer
    ) async throws -> [TranscriptWord] {
        let running = RunningRecognition()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                running.wait(continuation)
                let task = recognizer.recognitionTask(with: request) { result, error in
                    if let error {
                        running.finish(.failure(isNoSpeech(error) ? Failure.recognitionFailed : error))
                        return
                    }
                    guard let result, result.isFinal else { return }
                    let words = result.bestTranscription.segments.map {
                        TranscriptWord(text: $0.substring, start: $0.timestamp, duration: $0.duration)
                    }
                    running.finish(.success(words))
                }
                running.start(task)
            }
        } onCancel: {
            running.cancel()
        }
    }
}

/// Resumes the caller exactly once, whether recognition finishes, fails, or is cancelled.
private final class RunningRecognition: @unchecked Sendable {
    private let lock = NSLock()
    private var task: SFSpeechRecognitionTask?
    private var cancelled = false
    private var continuation: CheckedContinuation<[TranscriptWord], Error>?

    func wait(_ continuation: CheckedContinuation<[TranscriptWord], Error>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    func start(_ task: SFSpeechRecognitionTask) {
        lock.lock()
        self.task = task
        let cancelNow = cancelled
        lock.unlock()
        if cancelNow { cancel() }
    }

    func finish(_ result: Result<[TranscriptWord], Error>) {
        lock.lock()
        let continuation = continuation
        self.continuation = nil
        task = nil
        lock.unlock()
        continuation?.resume(with: result)
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let task = task
        lock.unlock()
        task?.cancel()
        finish(.failure(CancellationError()))
    }
}
