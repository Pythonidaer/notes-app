import AVFoundation
import Speech

/// Transcribes microphone audio as it is recorded, on this Mac only.
///
/// The recognizer ends a request after a long pause, so a new request starts and its word times are
/// shifted by the audio already transcribed. Paused time is never fed, so times match the recording.
@MainActor
final class LiveTranscriber {
    /// Every word so far, including the unfinished current phrase.
    var onUpdate: (([TranscriptWord]) -> Void)?

    let locale: Locale
    private let recognizer: SFSpeechRecognizer
    private let feed = TranscriberFeed()
    private var committed: [TranscriptWord] = []
    private var current: [TranscriptWord] = []
    private var task: SFSpeechRecognitionTask?
    private var ended = false
    private var finalWaiters: [CheckedContinuation<Void, Never>] = []

    init(recognizer: SFSpeechRecognizer) {
        self.recognizer = recognizer
        locale = recognizer.locale
        feed.onNeedsRequest = { [weak self] in
            Task { @MainActor in self?.startRequest() }
        }
        startRequest()
    }

    /// Takes a recorded buffer. Called on the audio thread.
    nonisolated func append(_ buffer: AVAudioPCMBuffer) {
        feed.append(buffer)
    }

    var words: [TranscriptWord] {
        committed + current
    }

    /// Ends the audio and waits up to `timeout` for the last phrase. Returns every word.
    func finish(timeout: TimeInterval = 2) async -> [TranscriptWord] {
        ended = true
        feed.end()
        if task != nil {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                finalWaiters.append(continuation)
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(timeout))
                    self.resumeWaiters()
                }
            }
        }
        commitCurrent()
        return committed
    }

    func cancel() {
        ended = true
        feed.end()
        task?.cancel()
        task = nil
        resumeWaiters()
    }

    private func startRequest() {
        guard !ended, task == nil else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation
        let offset = feed.begin(request)
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            MainActor.assumeIsolated {
                self?.handle(result: result, error: error, offset: offset)
            }
        }
    }

    private func handle(result: SFSpeechRecognitionResult?, error: Error?, offset: TimeInterval) {
        if let result {
            current = result.bestTranscription.segments.map {
                TranscriptWord(text: $0.substring, start: offset + $0.timestamp, duration: $0.duration)
            }
            onUpdate?(words)
        }
        guard error != nil || result?.isFinal == true else { return }
        commitCurrent()
        task = nil
        feed.requestEnded()
        if ended {
            resumeWaiters()
        }
    }

    private func commitCurrent() {
        committed += current
        current = []
    }

    private func resumeWaiters() {
        let waiters = finalWaiters
        finalWaiters = []
        waiters.forEach { $0.resume() }
    }
}

/// Passes audio-thread buffers to the current request, and asks for a new request when audio arrives without one.
private final class TranscriberFeed: @unchecked Sendable {
    var onNeedsRequest: (() -> Void)?
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var fedSeconds: TimeInterval = 0
    private var waitingForRequest = false
    private var ended = false

    /// Makes `request` current and returns the recording time where it starts.
    func begin(_ request: SFSpeechAudioBufferRecognitionRequest) -> TimeInterval {
        lock.withLock {
            self.request = request
            waitingForRequest = false
            return fedSeconds
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        let needsRequest: Bool = lock.withLock {
            guard !ended else { return false }
            fedSeconds += Double(buffer.frameLength) / buffer.format.sampleRate
            if let request {
                request.append(buffer)
                return false
            }
            guard !waitingForRequest else { return false }
            waitingForRequest = true
            return true
        }
        if needsRequest {
            onNeedsRequest?()
        }
    }

    func requestEnded() {
        lock.withLock { request = nil }
    }

    func end() {
        let last: SFSpeechAudioBufferRecognitionRequest? = lock.withLock {
            ended = true
            return request
        }
        last?.endAudio()
    }
}
