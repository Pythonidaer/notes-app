#if NOTES_DEV_TESTS
import Foundation
import XCTest

@MainActor
final class AudioTranscriptionQueueTests: XCTestCase {
    func testAllAttachmentsAreProcessedSeriallyWithoutChangingTheNote() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let paths = (0..<110).map { "synthetic-\($0).wav" }
        for path in paths { try fixture.writeAudio(path) }
        let html = "<p>Original note text</p>" + paths.map(figure).joined() + "<p>Original ending</p>"
        let note = try fixture.insertNote(title: "Synthetic batch", html: html)
        let fake = Recognizer()
        let queue = makeQueue(fake)

        let storage = fixture.storage
        queue.start(readNoteBodies: fixture.database.savedNoteBodies, storage: { storage })
        try await waitUntil { queue.state == .finished }

        let stats = await fake.stats()
        XCTAssertEqual(stats.paths, paths)
        XCTAssertEqual(stats.peak, 1)
        XCTAssertEqual(queue.progress.total, 110)
        XCTAssertEqual(queue.progress.finished, 110)
        XCTAssertEqual(queue.progress.saved, 110)
        XCTAssertEqual(queue.progress.cached, 0)
        for path in paths {
            XCTAssertTrue(FileManager.default.fileExists(atPath: try fixture.sidecar(path).path))
        }
        let after = try fixture.database.note(id: note.id)
        XCTAssertEqual(after, note)
        XCTAssertEqual(after.bodyHTML, html)
        XCTAssertEqual(ReadingHTML.embeddedAudio(in: after.bodyHTML).map(\.storagePath), paths)
    }

    func testDuplicatesCachesAndFailuresThenRestart() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        for path in ["cached.wav", "failing.wav", "good.wav"] { try fixture.writeAudio(path) }
        let cached = try await makeTranscript(fixture.source("cached.wav"))
        let cacheURL = try fixture.sidecar("cached.wav")
        try TranscriptStorage.save(cached, in: fixture.storage.managedAudio)
        let original = try Data(contentsOf: cacheURL)
        let bodies = [
            figure("cached.wav") + figure("failing.wav") + figure("missing.wav"),
            figure("another/reference/good.wav") + figure("good.wav") + figure("cached.wav")
        ]
        let fake = Recognizer(failingPath: "failing.wav")
        let queue = makeQueue(fake)
        let storage = fixture.storage

        queue.start(readNoteBodies: { bodies }, storage: { storage })
        try await waitUntil { queue.state == .finished }
        XCTAssertEqual(queue.progress.total, 4)
        XCTAssertEqual(queue.progress.cached, 1)
        XCTAssertEqual(queue.progress.saved, 1)
        XCTAssertEqual(queue.progress.failures.count, 2)
        XCTAssertEqual(try Data(contentsOf: cacheURL), original)
        let firstRun = await fake.stats()
        XCTAssertEqual(firstRun.paths, ["failing.wav", "another/reference/good.wav"])

        let restarted = makeQueue(fake)
        restarted.start(readNoteBodies: { bodies }, storage: { storage })
        try await waitUntil { restarted.state == .finished }
        XCTAssertEqual(restarted.progress.cached, 2)
        XCTAssertEqual(restarted.progress.saved, 0)
        let secondRun = await fake.stats()
        XCTAssertEqual(secondRun.paths, firstRun.paths + ["failing.wav"])
        XCTAssertEqual(try Data(contentsOf: cacheURL), original)
    }

    func testDistinctSidecarsForSameAudioShareRecognition() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let storage = fixture.storage
        let source = fixture.source("speech.wav")
        let alias = fixture.source("alias.wav")
        try fixture.writeAudio(source.storagePath)
        try FileManager.default.createSymbolicLink(at: alias.url, withDestinationURL: source.url)
        let fake = Recognizer()
        let queue = makeQueue(fake)
        let bodies = [figure(source.storagePath) + figure(alias.storagePath)]

        queue.start(readNoteBodies: { bodies }, storage: { storage })
        try await waitUntil { queue.state == .finished }
        XCTAssertEqual(queue.progress.saved, 2)
        let hash = try await SavedFileTranscription.hashSource(fileAt: source.url)
        for path in [source.storagePath, alias.storagePath] {
            let cached = TranscriptStorage.transcript(forStoragePath: path, sourceHash: hash, in: storage.managedAudio)
            XCTAssertEqual(cached?.storagePath, path)
        }
        let firstRun = await fake.stats()
        XCTAssertEqual(firstRun.paths, [source.storagePath])

        queue.start(readNoteBodies: { bodies }, storage: { storage })
        try await waitUntil { queue.state == .finished }
        XCTAssertEqual(queue.progress.cached, 2)
        let secondRun = await fake.stats()
        XCTAssertEqual(secondRun.paths, firstRun.paths)
    }

    func testStartReportsSnapshotErrorAndDoesNotReadAgainWhileActive() async throws {
        let queue = makeQueue(Recognizer())
        func readFailingSnapshot() throws -> [String] { throw TestError.recognitionFailed }

        queue.start(readNoteBodies: readFailingSnapshot, storage: { throw TestError.timedOut })
        XCTAssertEqual(queue.state, .finished)
        XCTAssertEqual(queue.discoveryError, TestError.recognitionFailed.localizedDescription)

        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let storage = fixture.storage
        queue.start(readNoteBodies: { [] }, storage: { storage })
        queue.start(readNoteBodies: readFailingSnapshot, storage: { throw TestError.timedOut })
        XCTAssertEqual(queue.state, .discovering)
        try await waitUntil { queue.state == .finished }
        XCTAssertNil(queue.discoveryError)
    }

    func testStopDuringDiscoveryIgnoresLateStorageError() async throws {
        let queue = makeQueue(Recognizer())
        queue.start(readNoteBodies: { [figure("speech.wav")] }, storage: { throw TestError.recognitionFailed })
        queue.stop()
        try await waitUntil { queue.state == .stopped }
        XCTAssertNil(queue.discoveryError)
        XCTAssertEqual(queue.progress.finished, 0)
    }

    func testNonRegularSourceDoesNotBlockOtherAttachments() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let storage = fixture.storage
        let fake = Recognizer()
        let queue = makeQueue(fake)
        let pipe = fixture.source("pipe.wav")
        XCTAssertEqual(mkfifo(pipe.url.path, 0o600), 0)
        try fixture.writeAudio("speech.wav")

        queue.start(readNoteBodies: { [figure(pipe.storagePath) + figure("speech.wav")] }, storage: { storage })
        try await waitUntil { queue.state == .finished }
        XCTAssertEqual(queue.progress.failures.map(\.name), [pipe.name])
        XCTAssertEqual(queue.progress.saved, 1)
        let stats = await fake.stats()
        XCTAssertEqual(stats.paths, ["speech.wav"])
    }

    func testWindowObserversJoinRunningAndQueuedBatchWorkAndCanLeave() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        for path in ["first.wav", "second.wav"] { try fixture.writeAudio(path) }
        let fake = Recognizer(holdFirst: true)
        let queue = makeQueue(fake)
        let storage = fixture.storage
        let first = fixture.source("first.wav")
        let second = fixture.source("second.wav")
        var windowResult: Result<AudioTranscriptionQueue.Outcome, Error>?
        var queuedResult: Result<AudioTranscriptionQueue.Outcome, Error>?
        let windowToken = queue.observe(first, in: storage.managedAudio) { windowResult = $0 }
        try await fake.waitForHold()

        queue.start(readNoteBodies: { [figure("first.wav") + figure("second.wav")] }, storage: { storage })
        try await waitUntil { queue.state == .running }
        queue.removeObserver(windowToken, for: first.key(in: storage.managedAudio))
        let runningToken = queue.observe(first, in: storage.managedAudio) { windowResult = $0 }
        queue.removeObserver(runningToken, for: first.key(in: storage.managedAudio))
        _ = queue.observe(second, in: storage.managedAudio) { queuedResult = $0 }
        await fake.release()
        try await waitUntil { queue.state == .finished }

        XCTAssertNil(windowResult)
        XCTAssertNotNil(try queuedResult?.get())
        XCTAssertEqual(queue.progress.saved, 2)
        let stats = await fake.stats()
        XCTAssertEqual(stats.paths, ["first.wav", "second.wav"])
    }

    func testWindowCancellationAndBatchStopSuppressLateSaves() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        for path in ["first.wav", "second.wav"] { try fixture.writeAudio(path) }
        let first = fixture.source("first.wav")
        let storage = fixture.storage

        let windowFake = Recognizer(holdFirst: true)
        let windowQueue = makeQueue(windowFake)
        let token = windowQueue.observe(first, in: storage.managedAudio) { _ in
            XCTFail("A closed window must not receive a result")
        }
        try await windowFake.waitForHold()
        windowQueue.removeObserver(token, for: first.key(in: storage.managedAudio))
        await windowFake.release()
        var nextWindowFinished = false
        _ = windowQueue.observe(fixture.source("second.wav"), in: storage.managedAudio) { _ in
            nextWindowFinished = true
        }
        try await waitUntil { nextWindowFinished }
        XCTAssertFalse(FileManager.default.fileExists(atPath: try fixture.sidecar("first.wav").path))

        let batchFake = Recognizer(holdFirst: true)
        let queue = makeQueue(batchFake)
        let bodies = [figure("first.wav") + figure("second.wav")]
        queue.start(readNoteBodies: { bodies }, storage: { storage })
        try await batchFake.waitForHold()
        var observedCancellation = false
        _ = queue.observe(first, in: storage.managedAudio) {
            if case .failure(let error) = $0 { observedCancellation = error is CancellationError }
        }
        queue.stop()
        XCTAssertEqual(queue.state, .stopping)
        XCTAssertTrue(observedCancellation)
        await batchFake.release()
        try await waitUntil { queue.state == .stopped }
        XCTAssertEqual(queue.progress.finished, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try fixture.sidecar("first.wav").path))
        let stopped = await batchFake.stats()
        XCTAssertEqual(stopped.paths, ["first.wav"])

        queue.start(readNoteBodies: { bodies }, storage: { storage })
        try await waitUntil { queue.state == .finished }
        XCTAssertEqual(queue.progress.saved, 1)
        XCTAssertEqual(queue.progress.cached, 1)
    }

    func testStoppingBatchDoesNotWaitForUnrelatedWindowWork() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        for path in ["window.wav", "batch.wav"] { try fixture.writeAudio(path) }
        let storage = fixture.storage
        let fake = Recognizer(holdFirst: true)
        let queue = makeQueue(fake)
        var windowSaved = false
        _ = queue.observe(fixture.source("window.wav"), in: storage.managedAudio) {
            if case .success(let outcome) = $0 { windowSaved = outcome.saveError == nil }
        }
        try await fake.waitForHold()
        queue.start(readNoteBodies: { [figure("batch.wav")] }, storage: { storage })
        try await waitUntil { queue.state == .running }

        queue.stop()
        XCTAssertEqual(queue.state, .stopped)
        await fake.release()
        try await waitUntil { windowSaved }
        let stats = await fake.stats()
        XCTAssertEqual(stats.paths, ["window.wav"])
    }

    func testSaveFailureRetainsTranscriptAndBatchRetryOnlySaves() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try fixture.writeAudio("speech.wav")
        let storage = fixture.storage
        let source = fixture.source("speech.wav")
        let sidecar = try fixture.sidecar("speech.wav")
        try FileManager.default.createDirectory(at: sidecar, withIntermediateDirectories: false)
        let fake = Recognizer(holdFirst: true)
        let queue = makeQueue(fake)
        var outcome: AudioTranscriptionQueue.Outcome?

        queue.start(readNoteBodies: { [figure("speech.wav")] }, storage: { storage })
        try await fake.waitForHold()
        _ = queue.observe(source, in: storage.managedAudio) { outcome = try? $0.get() }
        await fake.release()
        try await waitUntil { queue.state == .finished }
        XCTAssertEqual(queue.progress.saved, 0)
        XCTAssertEqual(queue.progress.failures.count, 1)
        XCTAssertNotNil(outcome?.saveError)
        XCTAssertEqual(outcome?.transcript.segments.first?.text, "Synthetic passage")

        try FileManager.default.removeItem(at: sidecar)
        queue.start(readNoteBodies: { [figure("speech.wav")] }, storage: { storage })
        try await waitUntil { queue.state == .finished }
        XCTAssertEqual(queue.progress.saved, 1)
        XCTAssertTrue(queue.progress.failures.isEmpty)
        let stats = await fake.stats()
        XCTAssertEqual(stats.paths, ["speech.wav"])
    }

    func testSourceReplacementFailsWithoutSavingStaleTranscript() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try fixture.writeAudio("speech.wav")
        let storage = fixture.storage
        let fake = Recognizer(holdFirst: true)
        let queue = makeQueue(fake)

        queue.start(readNoteBodies: { [figure("speech.wav")] }, storage: { storage })
        try await fake.waitForHold()
        try Data("replacement".utf8).write(to: fixture.source("speech.wav").url, options: .atomic)
        await fake.release()
        try await waitUntil { queue.state == .finished }

        XCTAssertEqual(queue.progress.saved, 0)
        XCTAssertEqual(queue.progress.failures.map(\.message), [SavedFileTranscription.Failure.sourceChanged.localizedDescription])
        XCTAssertFalse(FileManager.default.fileExists(atPath: try fixture.sidecar("speech.wav").path))
    }

    func testExplicitReplacementBypassesCacheAndOrdinaryReopeningUsesReplacement() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let (source, sidecar, cached, replacement) = try await makeReplacement(in: fixture)
        let note = try fixture.insertNote(title: "Synthetic note", html: figure(source.storagePath)
            + "<p data-nn-transcript-for=\"replace.wav\">Manually edited transcript text</p><p>Other edits</p>")
        let root = fixture.storage.managedAudio
        let fake = Recognizer()
        let queue = AudioTranscriptionQueue(recognize: { _, _ in
            throw TestError.recognitionFailed
        }, recognizeFresh: { try await fake.recognize($0) })

        var reopened: AudioTranscriptionQueue.Outcome?
        _ = queue.observe(source, in: root) { reopened = try? $0.get() }
        try await waitUntil { reopened != nil }
        XCTAssertEqual(reopened?.transcript, cached)
        XCTAssertTrue(reopened?.wasCached == true)

        var result: Result<AudioTranscriptionQueue.ReplacementOutcome, Error>?
        _ = try queue.replaceTranscript(for: source, in: root, replacement: replacement) { result = $0 }
        try await waitUntil { result != nil }
        guard case .saved(let saved) = try XCTUnwrap(result).get() else {
            return XCTFail("Expected a persisted replacement")
        }
        XCTAssertNotEqual(try Data(contentsOf: sidecar), replacement.previousBytes)

        reopened = nil
        _ = queue.observe(source, in: root) { reopened = try? $0.get() }
        try await waitUntil { reopened != nil }
        XCTAssertEqual(reopened?.transcript, saved)
        XCTAssertTrue(reopened?.wasCached == true)
        let stats = await fake.stats()
        XCTAssertEqual(stats.paths, [source.storagePath])
        XCTAssertEqual(try fixture.database.note(id: note.id), note)
    }

    func testFailedAndCanceledReplacementPreserveSidecar() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let (source, sidecar, _, replacement) = try await makeReplacement(in: fixture)
        let root = fixture.storage.managedAudio

        for empty in [false, true] {
            let queue = AudioTranscriptionQueue(recognize: { _, _ in throw TestError.recognitionFailed },
                recognizeFresh: { source in
                    guard empty else { throw TestError.recognitionFailed }
                    var result = try await makeTranscript(source)
                    result.segments = []
                    return result
                })
            var failed = false
            _ = try queue.replaceTranscript(for: source, in: root, replacement: replacement) {
                if case .failure = $0 { failed = true }
            }
            try await waitUntil { failed }
            XCTAssertEqual(try Data(contentsOf: sidecar), replacement.previousBytes)
        }

        let fake = Recognizer(holdFirst: true)
        let queue = AudioTranscriptionQueue(recognize: { _, _ in throw TestError.recognitionFailed },
                                           recognizeFresh: { try await fake.recognize($0) })
        let token = try queue.replaceTranscript(for: source, in: root, replacement: replacement) { _ in
            XCTFail("The closed owning window received a result")
        }
        try await fake.waitForHold()
        XCTAssertFalse(queue.canReplace(source, in: root))
        queue.removeObserver(token, for: source.key(in: root))
        await fake.release()
        try await waitUntil { !queue.hasReplacementWork }
        XCTAssertEqual(try Data(contentsOf: sidecar), replacement.previousBytes)
    }

    func testReplacementRetrySavesRetainedResultWithoutRecognition() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let (source, sidecar, _, replacement) = try await makeReplacement(in: fixture)
        let root = fixture.storage.managedAudio
        let fake = Recognizer(holdFirst: true)
        let failingQueue = AudioTranscriptionQueue(recognize: { _, _ in throw TestError.recognitionFailed },
            recognizeFresh: { try await fake.recognize($0) },
            replace: { _, _, _ in throw CocoaError(.fileWriteNoPermission) })
        var completed: AudioTranscriptionQueue.ReplacementOutcome?
        _ = try failingQueue.replaceTranscript(for: source, in: root, replacement: replacement) {
            completed = try? $0.get()
        }
        try await fake.waitForHold()
        var joined: Result<AudioTranscriptionQueue.Outcome, Error>?
        _ = failingQueue.observe(source, in: root) { joined = $0 }
        await fake.release()
        try await waitUntil { completed != nil }
        guard case .unsaved(let candidate, _) = try XCTUnwrap(completed) else {
            return XCTFail("Expected a separately retained candidate")
        }
        guard case .failure = try XCTUnwrap(joined) else {
            return XCTFail("A joining observer must not receive an unsaved replacement")
        }
        XCTAssertEqual(try Data(contentsOf: sidecar), replacement.previousBytes)

        let queue = AudioTranscriptionQueue(recognize: { _, _ in throw TestError.recognitionFailed },
                                           recognizeFresh: { try await fake.recognize($0) })
        completed = nil
        _ = try queue.replaceTranscript(for: source, in: root, replacement: replacement, retry: candidate) {
            completed = try? $0.get()
        }
        try await waitUntil { completed != nil }
        guard case .saved(let saved) = try XCTUnwrap(completed) else {
            return XCTFail("Expected the retry to persist the candidate")
        }
        XCTAssertEqual(saved, candidate)
        XCTAssertNotEqual(try Data(contentsOf: sidecar), replacement.previousBytes)
        let stats = await fake.stats()
        XCTAssertEqual(stats.paths, [source.storagePath])
    }

    func testReplacementRetryRejectsChangedSidecarAndAudio() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let (source, sidecar, prior, replacement) = try await makeReplacement(in: fixture)
        let root = fixture.storage.managedAudio
        let candidate = try await makeTranscript(source)
        XCTAssertEqual(try TranscriptStorage.replacementBytes(matching: prior, storagePath: source.storagePath, in: root),
                       replacement.previousBytes)
        let queue = AudioTranscriptionQueue(
            recognize: { _, _ in throw TestError.recognitionFailed },
            recognizeFresh: { _ in XCTFail("Retry must never recognize"); throw TestError.recognitionFailed }
        )
        let changedBytes = Data("changed synthetic sidecar".utf8)
        try changedBytes.write(to: sidecar, options: .atomic)
        XCTAssertThrowsError(try queue.replaceTranscript(for: source, in: root, replacement: replacement, retry: candidate) { _ in
            XCTFail("A stale sidecar should fail before queueing")
        })
        XCTAssertEqual(try Data(contentsOf: sidecar), changedBytes)

        try replacement.previousBytes.write(to: sidecar, options: .atomic)
        try Data("changed synthetic source".utf8).write(to: source.url, options: .atomic)
        var result: Result<AudioTranscriptionQueue.ReplacementOutcome, Error>?
        _ = try queue.replaceTranscript(for: source, in: root, replacement: replacement, retry: candidate) { result = $0 }
        try await waitUntil { result != nil }
        XCTAssertThrowsError(try XCTUnwrap(result).get())
        XCTAssertEqual(try Data(contentsOf: sidecar), replacement.previousBytes)
    }

    func testReplacementCaptureMatchesJustSavedSubsecondTimestamp() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let (source, sidecar, prior, _) = try await makeReplacement(in: fixture)
        var displayed = prior
        displayed.createdAt = Date(timeIntervalSince1970: 1_700_000_000.375)
        try TranscriptStorage.save(displayed, in: fixture.storage.managedAudio)
        let bytes = try TranscriptStorage.replacementBytes(
            matching: displayed, storagePath: source.storagePath, in: fixture.storage.managedAudio
        )
        XCTAssertEqual(bytes, try Data(contentsOf: sidecar))
    }

    private func makeReplacement(in fixture: Fixture) async throws
        -> (AudioTranscriptionQueue.Source, URL, AudioTranscript, AudioTranscriptionQueue.Replacement) {
        let path = "replace.wav"
        try fixture.writeAudio(path)
        let source = fixture.source(path)
        let sidecar = try fixture.sidecar(path)
        var cached = try await makeTranscript(source)
        cached.engine = "Previous recognizer"
        try TranscriptStorage.save(cached, in: fixture.storage.managedAudio)
        let replacement = AudioTranscriptionQueue.Replacement(
            previousBytes: try Data(contentsOf: sidecar), sourceHash: cached.sourceHash, attachmentExists: { true }
        )
        return (source, sidecar, cached, replacement)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while !condition(), clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        guard condition() else { throw TestError.timedOut }
    }

    private func makeQueue(_ fake: Recognizer) -> AudioTranscriptionQueue {
        AudioTranscriptionQueue { source, _ in try await fake.recognize(source) }
    }

    private func figure(_ path: String) -> String {
        RecordedAudio(storagePath: path, fileName: path, mimeType: "audio/wav", sizeBytes: 4, uploadedAt: .distantPast)
            .figureHTML
    }

    private func makeFixture() throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let audio = root.appendingPathComponent("note-audio")
        try FileManager.default.createDirectory(at: audio.appendingPathComponent("transcripts"), withIntermediateDirectories: true)
        let storage = LibraryStorage(database: root.appendingPathComponent("notes.sqlite"), managedAudio: audio, audioRoots: [audio])
        try LibraryFixtureSchema.write(LibraryFixtureSchema.baseSQL, to: storage.database)
        return Fixture(root: root, storage: storage, database: try LibraryDatabase.open(file: storage.database))
    }

    private struct Fixture {
        let root: URL
        let storage: LibraryStorage
        let database: LibraryDatabase

        func source(_ path: String) -> AudioTranscriptionQueue.Source {
            .init(url: storage.managedAudio.appendingPathComponent(path), storagePath: path, name: path)
        }

        func writeAudio(_ path: String) throws {
            try Data(path.utf8).write(to: source(path).url)
        }

        func sidecar(_ path: String) throws -> URL {
            try XCTUnwrap(TranscriptStorage.url(forStoragePath: path, in: storage.managedAudio))
        }

        func insertNote(title: String, html: String) throws -> NoteDetail {
            let note = try database.createNote(folderID: LibraryDatabase.comedyFolderID)
            return try database.saveNote(id: note.id, title: title, bodyHTML: html, createdAtSource: note.createdAtSource)
        }
    }

    private enum TestError: Error { case recognitionFailed, timedOut }

    private actor Recognizer {
        let failingPath: String?
        let holdFirst: Bool
        var paths: [String] = []
        var running = 0
        var peak = 0
        var releaseGate: CheckedContinuation<Void, Never>?

        init(failingPath: String? = nil, holdFirst: Bool = false) {
            self.failingPath = failingPath
            self.holdFirst = holdFirst
        }

        func recognize(_ source: AudioTranscriptionQueue.Source) async throws -> AudioTranscript {
            paths.append(source.storagePath)
            running += 1
            peak = max(peak, running)
            defer { running -= 1 }
            let result = try await makeTranscript(source)
            if holdFirst, paths.count == 1 {
                await withCheckedContinuation {
                    releaseGate = $0
                }
            }
            await Task.yield()
            if source.storagePath == failingPath { throw TestError.recognitionFailed }
            return result
        }

        func waitForHold() async throws {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(5))
            while releaseGate == nil, clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            guard releaseGate != nil else { throw TestError.timedOut }
        }

        func release() {
            releaseGate?.resume()
            releaseGate = nil
        }

        func stats() -> (paths: [String], peak: Int) { (paths, peak) }
    }
}

private func makeTranscript(_ source: AudioTranscriptionQueue.Source) async throws -> AudioTranscript {
    AudioTranscript(
        storagePath: source.storagePath,
        sourceHash: try await SavedFileTranscription.hashSource(fileAt: source.url),
        localeIdentifier: "en_US",
        engine: "Synthetic recognizer",
        createdAt: .distantPast,
        segments: [.init(start: 0, duration: 1, text: "Synthetic passage")]
    )
}
#endif
