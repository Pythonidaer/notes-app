import Combine
import Foundation

@MainActor
final class FirstLetterModel: ObservableObject {
    @Published private(set) var title: String
    @Published private(set) var attempt: FirstLetterAttempt?
    @Published private(set) var best: FirstLetterBest?
    private(set) var revision: FirstLetterRevision?
    @Published private(set) var captureError: String?
    @Published private(set) var bestError: String?
    @Published private(set) var isCapturing = false
    @Published private(set) var isEmpty = false
    @Published private(set) var saveState = SaveState.idle

    enum SaveState: Equatable { case idle, checking, writing, failed(String) }

    private enum SaveEvent: Sendable {
        case writing
        case confirmed(FirstLetterBest)
        case failed(String)
    }

    private let noteID: String
    private let results: FirstLetterResults
    private let capture: @MainActor () async throws -> FirstLetterDocument

    init(note: NoteDetail, results: FirstLetterResults,
         capture: @escaping @MainActor () async throws -> FirstLetterDocument) {
        noteID = note.id
        title = note.title
        self.results = results
        self.capture = capture
    }

    func loadSetup() async {
        do {
            let savedBest = try await results.best(forNoteID: noteID)
            if attempt == nil { best = savedBest }
        } catch {
            if attempt == nil { bestError = error.localizedDescription }
        }
        guard attempt == nil, !isCapturing, let content = try? await capture(),
              attempt == nil, !isCapturing else { return }
        title = content.title
    }

    func start(difficulty: FirstLetterDifficulty = .easy) async {
        guard !isCapturing, attempt == nil else { return }
        isCapturing = true
        captureError = nil
        isEmpty = false
        defer { isCapturing = false }
        do {
            open(try await capture(), difficulty: difficulty)
        } catch is CancellationError {
            return
        } catch {
            captureError = error.localizedDescription
        }
    }

    /// Opens an attempt from a note already captured for this screen.
    func start(using document: FirstLetterDocument, difficulty: FirstLetterDifficulty) {
        guard !isCapturing, attempt == nil else { return }
        captureError = nil
        isEmpty = false
        open(document, difficulty: difficulty)
    }

    private func open(_ document: FirstLetterDocument, difficulty: FirstLetterDifficulty) {
        do {
            let source = FirstLetterSource(
                title: document.title,
                body: try ReadingHTML.practiceBody(in: document.html))
            title = source.title
            revision = FirstLetterRevision(body: source.body)
            guard !source.initials.isEmpty else {
                isEmpty = true
                return
            }
            attempt = FirstLetterAttempt(source: source, difficulty: difficulty)
        } catch {
            captureError = error.localizedDescription
        }
    }

    func submit(_ text: String) {
        guard var attempt, !attempt.isComplete else { return }
        let previousCount = attempt.answers.count
        attempt.submit(text)
        guard attempt.answers.count != previousCount else { return }
        self.attempt = attempt
        if attempt.isComplete { saveResult() }
    }

    func playAgain() {
        guard let attempt, attempt.isComplete, saveState == .idle else { return }
        self.attempt = FirstLetterAttempt(source: attempt.source, difficulty: attempt.difficulty)
    }

    func playHarderLevel() {
        guard let attempt, let difficulty = attempt.nextDifficulty, saveState == .idle else { return }
        self.attempt = FirstLetterAttempt(source: attempt.source, difficulty: difficulty)
    }

    func saveResult() {
        guard let attempt, attempt.isComplete, let revision,
              saveState != .checking, saveState != .writing else { return }
        saveState = .checking
        let result = FirstLetterBest(score: attempt.score, revision: revision)
        let (events, continuation) = AsyncStream<SaveEvent>.makeStream()
        // A completed attempt owns the write independently of the window's lifetime.
        Task { [results, noteID] in
            defer { continuation.finish() }
            do {
                let confirmed = try await results.save(result, forNoteID: noteID) {
                    continuation.yield(.writing)
                }
                continuation.yield(.confirmed(confirmed))
            } catch {
                continuation.yield(.failed(error.localizedDescription))
            }
        }
        Task {
            for await event in events {
                switch event {
                case .writing:
                    saveState = .writing
                case .confirmed(let confirmed):
                    best = confirmed
                    bestError = nil
                    saveState = .idle
                case .failed(let message):
                    saveState = .failed(message)
                }
            }
        }
    }

}
