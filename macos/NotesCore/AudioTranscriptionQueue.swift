import Combine
import Foundation

/// Serializes saved-file work across app windows and explicit batches.
@MainActor
final class AudioTranscriptionQueue: ObservableObject {
    struct Source: Sendable {
        let url: URL
        let storagePath: String
        let name: String

        func key(in root: URL) -> SourceKey {
            SourceKey(url: url, sidecar: TranscriptStorage.url(forStoragePath: storagePath, in: root))
        }
    }

    struct SourceKey: Hashable {
        let url: URL
        let sidecar: URL?
    }

    struct Progress {
        var total = 0
        var saved = 0
        var cached = 0
        var failures: [Failure] = []
        var finished: Int { saved + cached + failures.count }
    }

    struct Failure: Identifiable, Sendable {
        let id = UUID()
        let name: String
        let message: String
    }

    struct Outcome {
        let transcript: AudioTranscript
        let saveError: String?
        let wasCached: Bool
    }

    private typealias RecognitionResult = (hash: String, result: Result<AudioTranscript, Error>)

    private struct RecognitionFailure: Error {
        let hash: String
        let underlying: Error
    }

    private struct Prepared {
        let transcript: AudioTranscript
        let wasCached: Bool
    }

    enum State: Equatable {
        case idle, discovering, running, stopping, finished, stopped
    }

    private typealias Completion = (Result<Outcome, Error>) -> Void

    struct Replacement {
        let previousBytes: Data
        let sourceHash: String
        let attachmentExists: () -> Bool
    }

    enum ReplacementOutcome {
        case saved(AudioTranscript)
        case unsaved(candidate: AudioTranscript, error: String)
    }

    private final class Job {
        let source: Source
        let root: URL
        let key: SourceKey
        var observers: [UUID: Completion] = [:]
        var belongsToBatch = false
        var cancelled = false
        var replacement: Replacement?
        var replacementOwner: UUID?
        var retry: AudioTranscript?

        init(source: Source, root: URL) {
            self.source = source
            self.root = root
            key = source.key(in: root)
        }
    }

    #if !NOTES_DEV_TESTS
    static let shared = AudioTranscriptionQueue(
        recognize: { source, root in
            try await TranscriptionService.transcribe(
                fileAt: source.url, storagePath: source.storagePath, cacheRoot: root
            )
        },
        recognizeFresh: { source in
            try await TranscriptionService.transcribe(
                fileAt: source.url, storagePath: source.storagePath, cacheRoot: nil
            )
        },
        validate: { source, root in
            let storage = try LibraryStorage.current()
            guard storage.managedAudio == root,
                  try AudioLocator.fileURL(storagePath: source.storagePath, roots: storage.audioRoots) == source.url else {
                throw SavedFileTranscription.Failure.sourceChanged
            }
        }
    )
    #endif

    @Published private(set) var state = State.idle
    @Published private(set) var progress = Progress()
    @Published private(set) var discoveryError: String?

    var hasReplacementWork: Bool {
        active?.replacement != nil || jobs.values.contains { $0.replacement != nil }
    }

    var isBatchActive: Bool { state == .discovering || state == .running || state == .stopping }

    private let recognize: @Sendable (Source, URL) async throws -> AudioTranscript
    private let recognizeFresh: (@Sendable (Source) async throws -> AudioTranscript)?
    private let replace: @Sendable (AudioTranscript, URL, Data) throws -> Void
    private let save: @Sendable (AudioTranscript, URL) throws -> AudioTranscript
    private let validate: @Sendable (Source, URL) throws -> Void
    private var discovery: Task<Void, Never>?
    private var worker: Task<Void, Never>?
    private var active: Job?
    private var pending: ArraySlice<Job> = []
    private var jobs: [SourceKey: Job] = [:]
    private var unsaved: [SourceKey: AudioTranscript] = [:]
    // Only keep recognition results with distinct sidecars for the same resolved source.
    private var batchAliasURLs: Set<URL> = []
    private var aliasResults: [URL: RecognitionResult] = [:]

    init(
        recognize: @escaping @Sendable (Source, URL) async throws -> AudioTranscript,
        recognizeFresh: (@Sendable (Source) async throws -> AudioTranscript)? = nil,
        replace: @escaping @Sendable (AudioTranscript, URL, Data) throws -> Void = TranscriptStorage.replace,
        validate: @escaping @Sendable (Source, URL) throws -> Void = { _, _ in },
        save: @escaping @Sendable (AudioTranscript, URL) throws -> AudioTranscript = { transcript, root in
            try TranscriptStorage.saveIfNeeded(transcript, in: root)
        }
    ) {
        self.recognize = recognize
        self.recognizeFresh = recognizeFresh
        self.replace = replace
        self.validate = validate
        self.save = save
    }

    /// Takes a snapshot of saved note bodies. Discovery runs independently of the library's SQLite owner.
    func start(
        readNoteBodies: () throws -> [String],
        storage: @escaping @Sendable () throws -> LibraryStorage
    ) {
        guard !isBatchActive, !hasReplacementWork else { return }
        progress = Progress()
        discoveryError = nil
        let noteBodies: [String]
        do {
            noteBodies = try readNoteBodies()
        } catch {
            discoveryError = error.localizedDescription
            state = .finished
            return
        }
        state = .discovering
        discovery = Task {
            defer {
                discovery = nil
                advance()
            }
            do {
                let (sources, failures, root) = try await Self.discover(noteBodies: noteBodies, storage: storage)
                try Task.checkCancellation()
                progress = Progress(total: sources.count + failures.count, failures: failures)
                for (url, aliases) in Dictionary(grouping: sources, by: \.url) where aliases.count > 1 {
                    batchAliasURLs.insert(url)
                }
                for source in sources {
                    job(for: source, root: root).belongsToBatch = true
                }
                state = .running
            } catch is CancellationError {
                state = .stopped
            } catch {
                if Task.isCancelled {
                    state = .stopped
                } else {
                    discoveryError = error.localizedDescription
                    state = .finished
                }
            }
        }
    }

    /// Observes a queued or running job, or starts window-owned work for this source.
    func observe(
        _ source: Source, in root: URL, completion: @escaping (Result<Outcome, Error>) -> Void
    ) -> UUID {
        let token = UUID()
        job(for: source, root: root).observers[token] = completion
        advance()
        return token
    }

    func canReplace(_ source: Source, in root: URL) -> Bool {
        let key = source.key(in: root)
        let conflicts: (Job) -> Bool = { $0.source.url == source.url || $0.key.sidecar == key.sidecar }
        return !isBatchActive && !jobs.values.contains(where: conflicts) && active.map(conflicts) != true
    }

    /// Queues an explicit replacement with a single window owner. A retry only saves its retained result.
    func replaceTranscript(
        for source: Source, in root: URL, replacement: Replacement, retry: AudioTranscript? = nil,
        completion: @escaping (Result<ReplacementOutcome, Error>) -> Void
    ) throws -> UUID {
        guard canReplace(source, in: root) else {
            throw LibraryError.message("Transcription is already in progress. Try again when it finishes.")
        }
        guard replacement.attachmentExists() else { throw SavedFileTranscription.Failure.sourceChanged }
        try TranscriptStorage.checkReplacement(at: source.key(in: root).sidecar, previousBytes: replacement.previousBytes)
        let job = job(for: source, root: root)
        let token = UUID()
        job.replacement = replacement
        job.replacementOwner = token
        job.retry = retry
        job.observers[token] = { result in
            completion(result.map { outcome in
                if let error = outcome.saveError {
                    return .unsaved(candidate: outcome.transcript, error: error)
                }
                return .saved(outcome.transcript)
            })
        }
        advance()
        return token
    }

    func removeObserver(_ token: UUID, for source: SourceKey) {
        guard let job = jobs[source], job.observers.removeValue(forKey: token) != nil else { return }
        if job.replacementOwner == token || (job.observers.isEmpty && !job.belongsToBatch) {
            cancel(job)
        }
    }

    func stop() {
        guard state == .discovering || state == .running else { return }
        state = .stopping
        batchAliasURLs.removeAll()
        aliasResults.removeAll()
        discovery?.cancel()
        for job in Array(jobs.values) where job.belongsToBatch {
            cancel(job)
        }
        advance()
    }

    private func job(for source: Source, root: URL) -> Job {
        if let job = jobs[source.key(in: root)] { return job }
        objectWillChange.send()
        let job = Job(source: source, root: root)
        jobs[job.key] = job
        pending.append(job)
        return job
    }

    private func cancel(_ job: Job) {
        objectWillChange.send()
        job.cancelled = true
        jobs.removeValue(forKey: job.key)
        if active === job {
            worker?.cancel()
        }
        let observers = job.observers
        job.observers.removeAll()
        for completion in observers.values { completion(.failure(CancellationError())) }
    }

    private func advance() {
        guard discovery == nil else { return }
        if state == .stopping, active?.belongsToBatch != true { state = .stopped }
        if state == .running, progress.finished == progress.total {
            batchAliasURLs.removeAll()
            aliasResults.removeAll()
            state = .finished
        }
        guard active == nil else { return }
        while pending.first?.cancelled == true { pending.removeFirst() }
        guard let job = pending.popFirst() else {
            pending = []
            return
        }
        active = job
        let source = job.source
        let root = job.root
        let retained = unsaved[job.key]
        let alias = aliasResults[source.url]
        let replacementHash = job.replacement?.sourceHash
        let retry = job.retry
        worker = Task {
            let result: Result<Prepared, Error>
            do {
                result = .success(try await Self.process(
                    source, root: root, retained: retained, alias: alias,
                    recognize: recognize, validate: validate,
                    replacementHash: replacementHash, retry: retry, recognizeFresh: recognizeFresh
                ))
            } catch {
                result = .failure(error)
            }
            finish(job, result: result)
        }
    }

    private func finish(_ job: Job, result: Result<Prepared, Error>) {
        objectWillChange.send()
        active = nil
        worker = nil
        defer { advance() }
        guard !job.cancelled else { return }
        jobs.removeValue(forKey: job.key)
        // Commit on the queue owner so a removed observer or stopped batch cannot save a late result.
        let outcome = result.flatMap { prepared -> Result<Outcome, Error> in
            if let replacement = job.replacement {
                do {
                    try validate(job.source, job.root)
                    guard replacement.attachmentExists() else { throw SavedFileTranscription.Failure.sourceChanged }
                    try TranscriptStorage.checkReplacement(
                        at: job.key.sidecar, previousBytes: replacement.previousBytes
                    )
                } catch {
                    return .failure(error)
                }
                let persistence = SavedFileTranscriptPersistence(prepared.transcript) {
                    try replace($0, job.root, replacement.previousBytes)
                    return $0
                }
                if persistence.saveError == nil { unsaved[job.key] = nil }
                return .success(Outcome(transcript: persistence.transcript,
                                        saveError: persistence.saveError, wasCached: false))
            }
            if batchAliasURLs.contains(job.source.url) {
                aliasResults[job.source.url] = (prepared.transcript.sourceHash, .success(prepared.transcript))
            }
            guard !prepared.wasCached else {
                return .success(Outcome(transcript: prepared.transcript, saveError: nil, wasCached: true))
            }
            let persistence = SavedFileTranscriptPersistence(prepared.transcript) {
                try validate(job.source, job.root)
                return try save($0, job.root)
            }
            return .success(Outcome(transcript: persistence.transcript, saveError: persistence.saveError, wasCached: false))
        }
        switch outcome {
        case .success(let outcome):
            if job.replacement == nil { unsaved[job.key] = outcome.saveError == nil ? nil : outcome.transcript }
            if job.belongsToBatch {
                if let error = outcome.saveError {
                    progress.failures.append(Failure(name: job.source.name, message: "Transcript could not be saved. \(error)"))
                } else if outcome.wasCached {
                    progress.cached += 1
                } else {
                    progress.saved += 1
                }
            }
        case .failure(let error):
            let recognitionFailure = error as? RecognitionFailure
            let underlying = recognitionFailure?.underlying ?? error
            if let recognitionFailure, batchAliasURLs.contains(job.source.url) {
                aliasResults[job.source.url] = (recognitionFailure.hash, .failure(underlying))
            }
            if job.belongsToBatch {
                progress.failures.append(Failure(name: job.source.name, message: underlying.localizedDescription))
            }
            for completion in job.observers.values { completion(.failure(underlying)) }
            return
        }
        for (token, completion) in job.observers {
            // A window that joined during replacement must never receive an unsaved candidate.
            if let owner = job.replacementOwner, owner != token,
               case .success(let result) = outcome, let error = result.saveError {
                completion(.failure(LibraryError.message(error)))
            } else {
                completion(outcome)
            }
        }
    }

    private nonisolated static func discover(
        noteBodies: [String], storage: @Sendable () throws -> LibraryStorage
    ) async throws -> ([Source], [Failure], URL) {
        let storage = try storage()
        var sources: [Source] = []
        var failures: [Failure] = []
        var seen: Set<SourceKey> = []
        var unresolved: Set<String> = []
        for body in noteBodies {
            try Task.checkCancellation()
            for clip in ReadingHTML.embeddedAudio(in: body) {
                try Task.checkCancellation()
                let name = clip.fileName.isEmpty ? clip.storagePath : clip.fileName
                do {
                    let url = try AudioLocator.fileURL(storagePath: clip.storagePath, roots: storage.audioRoots)
                    let source = Source(url: url, storagePath: clip.storagePath, name: name)
                    if seen.insert(source.key(in: storage.managedAudio)).inserted {
                        sources.append(source)
                    }
                } catch {
                    if unresolved.insert(clip.storagePath).inserted {
                        failures.append(Failure(name: name, message: error.localizedDescription))
                    }
                }
            }
        }
        return (sources, failures, storage.managedAudio)
    }

    private nonisolated static func process(
        _ source: Source,
        root: URL,
        retained: AudioTranscript?,
        alias: RecognitionResult?,
        recognize: @Sendable (Source, URL) async throws -> AudioTranscript,
        validate: @Sendable (Source, URL) throws -> Void,
        replacementHash: String?,
        retry: AudioTranscript?,
        recognizeFresh: (@Sendable (Source) async throws -> AudioTranscript)?
    ) async throws -> Prepared {
        try Task.checkCancellation()
        try validate(source, root)
        guard try source.url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw AudioPathError.invalid
        }
        let hash = try await SavedFileTranscription.hashSource(fileAt: source.url)
        if let replacementHash, replacementHash != hash {
            throw SavedFileTranscription.Failure.sourceChanged
        }
        if replacementHash == nil, let cached = TranscriptStorage.transcript(forStoragePath: source.storagePath, sourceHash: hash, in: root) {
            return Prepared(transcript: cached, wasCached: true)
        }

        var completed: AudioTranscript
        if replacementHash != nil {
            if let retry {
                completed = retry
            } else {
                guard let recognizeFresh else { throw SavedFileTranscription.Failure.modelUnavailable }
                completed = try await recognizeFresh(source)
            }
            guard completed.isUsable else { throw SavedFileTranscription.Failure.emptyFinalResult }
            guard completed.sourceHash == hash else { throw SavedFileTranscription.Failure.sourceChanged }
        } else if let retained, retained.sourceHash == hash {
            completed = retained
        } else {
            do {
                if let alias, alias.hash == hash {
                    completed = try alias.result.get()
                } else {
                    completed = try await recognize(source, root)
                }
                guard completed.isUsable else { throw SavedFileTranscription.Failure.emptyFinalResult }
            } catch {
                try Task.checkCancellation()
                throw RecognitionFailure(hash: hash, underlying: error)
            }
        }
        completed.storagePath = source.storagePath
        try Task.checkCancellation()
        try validate(source, root)
        guard try await SavedFileTranscription.hashSource(fileAt: source.url) == completed.sourceHash else {
            throw SavedFileTranscription.Failure.sourceChanged
        }
        try Task.checkCancellation()
        return Prepared(transcript: completed, wasCached: false)
    }
}
