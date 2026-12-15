import AppKit
import XCTest

final class FirstLetterTests: XCTestCase {
    func testExtractsReadableBodyWithoutAttachmentOrHiddenText() throws {
        let html = """
        <h1 data-note-title>Body heading</h1>
        <p>Re<strong>mem</strong>ber &amp; rehearse<br>the next line.</p>
        <figure class="nn-audio-embed" data-nn-storage-path="voice"><figcaption>Voice.m4a</figcaption></figure>
        <p hidden>Hidden</p><div style="display: none !important">Hidden</div>
        <p>Ordinary <span data-nn-transcript="true">inserted transcript</span>.</p>
        <p>Keep<span aria-hidden="true">Invisible</span>going<img alt="filename.png"></p>
        <p><br></p><p>Last</p>
        """
        XCTAssertEqual(try ReadingHTML.practiceBody(in: html),
                       "Body heading\nRemember & rehearse\nthe next line.\nOrdinary inserted transcript.\nKeepgoing\n\nLast")
    }

    func testExtractionPreservesEmptyParagraphAndPreformattedSpacing() throws {
        let html = "<p>One </p><p></p><p>Two</p><pre>Third  \n  fourth  </pre><p>Last   </p>"
        XCTAssertEqual(try ReadingHTML.practiceBody(in: html),
                       "One\n\nTwo\nThird  \n  fourth  \nLast")
    }

    func testTokenizationAndOneAdvanceForEachCommittedAnswer() {
        let source = FirstLetterSource(title: "Context", body: "“Élan” don’t re-enter 2026 👋 çà!")
        XCTAssertEqual(source.initials, ["É", "d", "r", "2", "ç"])
        XCTAssertEqual(FirstLetterSource(title: "", body: "3.14 ٢٬٠٢٦").initials, ["3", "٢"])
        XCTAssertEqual(source.paragraphs.flatMap { $0 }.map(\.text).joined(), source.body)
        XCTAssertEqual(source.paragraphs.first?.first?.text, "“Élan”")
        XCTAssertEqual(source.paragraphs.first?.first?.wordRange, 1..<5)
        var attempt = FirstLetterAttempt(source: source)
        for ignored in ["ed", " ", "", "\n", "👋"] { attempt.submit(ignored) }
        XCTAssertTrue(attempt.answers.isEmpty)
        for answer in ["e", "D", "R", "2", "C\u{327}", "x"] { attempt.submit(answer) }
        XCTAssertEqual(attempt.answers, [false, true, true, true, true])
        XCTAssertEqual(attempt.score.percentage, 80)
        XCTAssertEqual(attempt.progress, 1)
    }

    func testMediumAlternatesAnswerableWordsAndRestartsAtEachParagraph() {
        let source = FirstLetterSource(title: "", body: "… Blue, (birds) — fly home.\n! Quick 🐦 fox jumps.")
        var attempt = FirstLetterAttempt(source: source, difficulty: .medium)
        func states(in paragraph: Int) -> [FirstLetterAttempt.WordState] {
            source.paragraphs[paragraph].filter { $0.answerIndex != nil }.map { attempt.wordState(for: $0) }
        }
        XCTAssertEqual(states(in: 0), [.visible, .masked, .visible, .masked])
        XCTAssertEqual(states(in: 1), [.visible, .masked, .visible])
        XCTAssertTrue(source.paragraphs.flatMap { $0 }.filter { $0.answerIndex == nil }
            .allSatisfy { attempt.wordState(for: $0) == .visible })
        attempt.submit("b")
        XCTAssertEqual(states(in: 0), [.answered(correct: true), .masked, .visible, .masked])
        attempt.submit("x")
        XCTAssertEqual(states(in: 0), [.answered(correct: true), .answered(correct: false), .visible, .masked])
    }

    func testHardMasksEveryUnansweredWordAndCompletedAttemptsAdvance() {
        let source = FirstLetterSource(title: "", body: "Blue birds fly home.")
        let words = source.paragraphs[0].filter { $0.answerIndex != nil }
        var attempt = FirstLetterAttempt(source: source, difficulty: .hard)
        XCTAssertEqual(words.map { attempt.wordState(for: $0) }, Array(repeating: .masked, count: 4))
        XCTAssertNil(attempt.nextDifficulty)
        attempt.submit("x")
        XCTAssertEqual(words.map { attempt.wordState(for: $0) },
                       [.answered(correct: false), .masked, .masked, .masked])
        XCTAssertNil(attempt.nextDifficulty)

        let progression: [(FirstLetterDifficulty, FirstLetterDifficulty?)] = [
            (.easy, .medium), (.medium, .hard), (.hard, nil)
        ]
        for (difficulty, next) in progression {
            var perfect = FirstLetterAttempt(source: source, difficulty: difficulty)
            for answer in ["b", "b", "f", "h"] { perfect.submit(answer) }
            XCTAssertEqual(perfect.nextDifficulty, next)
            var imperfect = FirstLetterAttempt(source: source, difficulty: difficulty)
            for answer in ["x", "b", "f", "h"] { imperfect.submit(answer) }
            XCTAssertEqual(imperfect.nextDifficulty, next)
        }
    }

    func testWholeWordMasksKeepSentencePunctuationOutsideTheWord() {
        let source = FirstLetterSource(title: "", body: "Arby's, Arby’s; (don't) you're! mother-in-law.")
        let parts = source.paragraphs[0].filter { $0.answerIndex != nil }
        XCTAssertEqual(parts.compactMap { $0.wordSegments?.word }, ["Arby's", "Arby’s", "don't", "you're", "mother-in-law"])
        XCTAssertEqual(parts.compactMap { $0.wordSegments?.prefix }, ["", "", "(", "", ""])
        XCTAssertEqual(parts.compactMap { $0.wordSegments?.suffix }, [",", ";", ")", "!", "."])
        XCTAssertEqual(source.initials, ["A", "A", "d", "y", "m"])
        var attempt = FirstLetterAttempt(source: source, difficulty: .hard)
        for (part, answer) in zip(parts, ["a", "a", "d", "y", "m"]) {
            XCTAssertEqual(attempt.wordState(for: part), .masked)
            attempt.submit(answer)
            XCTAssertEqual(attempt.wordState(for: part), .answered(correct: true))
        }
        XCTAssertTrue(attempt.score.isPerfect)
    }

    @MainActor
    func testDifficultyReplayAndProgressionKeepSnapshotAndSingleBest() async throws {
        let storage = try makeStorage()
        defer { try? FileManager.default.removeItem(at: storage.database.deletingLastPathComponent()) }
        let results = FirstLetterResults(practiceDirectory: { storage.practiceResultsDirectory })
        let note = try LibraryDatabase.open(file: storage.database).createNote(folderID: nil)
        var body = "<p>Blue birds fly home.</p>"
        let model = FirstLetterModel(note: note, results: results) { FirstLetterDocument(title: "", html: body) }

        @MainActor func finish(_ answers: [String]) async throws {
            answers.forEach { model.submit($0) }
            for _ in 0..<100 where model.saveState != .idle { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(model.saveState, .idle)
        }

        await model.start()
        try await finish(["b", "b", "f", "h"])
        let easyBest = try XCTUnwrap(model.best)
        XCTAssertEqual(easyBest.score.percentage, 100)
        body = "<p>Edited note.</p>"

        model.playHarderLevel()
        XCTAssertEqual(model.attempt?.difficulty, .medium)
        XCTAssertEqual(model.attempt?.source.body, "Blue birds fly home.")
        try await finish(["b", "x", "f", "x"])
        XCTAssertEqual(model.attempt?.score.percentage, 50)
        XCTAssertEqual(model.best, easyBest)
        model.playAgain()
        XCTAssertEqual(model.attempt?.difficulty, .medium)
        XCTAssertEqual(model.attempt?.answers.count, 0)
        try await finish(["x", "x", "f", "h"])
        model.playHarderLevel()
        XCTAssertEqual(model.attempt?.difficulty, .hard)
        XCTAssertEqual(model.attempt?.source.body, "Blue birds fly home.")
        try await finish(["x", "x", "x", "h"])
        XCTAssertEqual(model.attempt?.score.percentage, 25)
        XCTAssertEqual(model.best, easyBest)
        model.playAgain()
        XCTAssertEqual(model.attempt?.difficulty, .hard)

        let reopened = FirstLetterModel(note: note, results: results) { FirstLetterDocument(title: "", html: body) }
        await reopened.loadSetup()
        XCTAssertEqual(reopened.best, easyBest)
        await reopened.start(difficulty: .hard)
        XCTAssertEqual(reopened.attempt?.source.body, "Edited note.")
        XCTAssertEqual(reopened.attempt?.difficulty, .hard)
    }

    func testScoringBoundariesAndNonperfectCap() {
        for (correct, total, percentage, label) in [
            (200, 200, 100, "Perfect recall"), (199, 200, 99, "Nearly mastered"),
            (179, 200, 90, "Nearly mastered"), (89, 100, 89, "Almost there"),
            (119, 200, 60, "Almost there"), (59, 100, 59, "Needs more practice"),
            (2, 3, 67, "Almost there"), (1, 10, 10, "Needs more practice")
        ] {
            let score = FirstLetterScore(correct: correct, total: total)
            XCTAssertEqual(score.percentage, percentage)
            XCTAssertEqual(score.recallLabel, label)
        }
    }

    @MainActor
    func testReplayFreezesSnapshotAndNewSetupReadsLatestBody() async throws {
        let storage = try makeStorage()
        defer { try? FileManager.default.removeItem(at: storage.database.deletingLastPathComponent()) }
        let results = FirstLetterResults(practiceDirectory: { storage.practiceResultsDirectory })
        let note = try LibraryDatabase.open(file: storage.database).createNote(folderID: nil)
        var current = FirstLetterDocument(title: "Original", html: "<p>One two</p>")
        let model = FirstLetterModel(note: note, results: results) { current }
        await model.start()
        current = FirstLetterDocument(title: "Changed", html: "<p>New body</p>")
        model.submit("o")
        model.submit("t")
        for _ in 0..<100 where model.saveState != .idle { try await Task.sleep(for: .milliseconds(10)) }
        model.playAgain()
        XCTAssertEqual(model.attempt?.source.body, "One two")
        XCTAssertEqual(model.attempt?.answers, [])
        let reopened = FirstLetterModel(note: note, results: results) { current }
        await reopened.loadSetup()
        XCTAssertEqual(reopened.best?.score.percentage, 100)
        await reopened.start()
        XCTAssertEqual(reopened.revision, FirstLetterRevision(body: "New body"))
        XCTAssertNotEqual(reopened.best?.revision, reopened.revision)
        XCTAssertEqual(reopened.attempt?.source.body, "New body")
    }

    func testConcurrentCompletionsAndReopeningPreserveExactHighestRatio() async throws {
        let storage = try makeStorage()
        defer { try? FileManager.default.removeItem(at: storage.database.deletingLastPathComponent()) }
        let results = FirstLetterResults(practiceDirectory: { storage.practiceResultsDirectory })
        let best = result(100, 100, body: "first version")
        let lower = result(199, 200)
        async let first = results.save(best, forNoteID: "note")
        async let second = results.save(lower, forNoteID: "note")
        _ = try await (first, second)
        let reopened = FirstLetterResults(practiceDirectory: { storage.practiceResultsDirectory })
        let saved = try await reopened.best(forNoteID: "note")
        XCTAssertEqual(saved, best)
        let retained = try await reopened.save(lower, forNoteID: "note") { XCTFail("Unexpected write") }
        XCTAssertEqual(retained, best)

        let smallerRatio = result(Int.max - 2, Int.max - 1)
        let largerRatio = result(Int.max - 1, Int.max)
        XCTAssertTrue(largerRatio.score.exceeds(smallerRatio.score))
    }

    func testFailedWritePreservesPriorBestAndRetryPersistsHigherResult() async throws {
        let storage = try makeStorage()
        let root = storage.database.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let normal = FirstLetterResults(practiceDirectory: { storage.practiceResultsDirectory })
        let prior = result(1, 2)
        let best = result(2, 2)
        _ = try await normal.save(prior, forNoteID: "note")
        let failing = FirstLetterResults(practiceDirectory: { storage.practiceResultsDirectory }, write: { _, _ in
            throw CocoaError(.fileWriteNoPermission)
        })
        do {
            _ = try await failing.save(best, forNoteID: "note")
            XCTFail("Expected write failure")
        } catch {}
        let retained = try await normal.best(forNoteID: "note")
        XCTAssertEqual(retained, prior)
        _ = try await normal.save(best, forNoteID: "note")
        let saved = try await normal.best(forNoteID: "note")
        XCTAssertEqual(saved, best)
    }

    @MainActor
    func testRetryKeepsCompletedResultAndPersistsAfterOwnerReleasesModel() async throws {
        let storage = try makeStorage()
        let root = storage.database.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let permit = root.appendingPathComponent("permit-write")
        let results = FirstLetterResults(practiceDirectory: { storage.practiceResultsDirectory }, write: { data, file in
            guard FileManager.default.fileExists(atPath: permit.path) else {
                throw CocoaError(.fileWriteNoPermission)
            }
            try data.write(to: file, options: .atomic)
        })
        let note = try LibraryDatabase.open(file: storage.database).createNote(folderID: nil)
        var model: FirstLetterModel? = FirstLetterModel(note: note, results: results) {
            FirstLetterDocument(title: "Sample", html: "<p>One</p>")
        }
        await model?.start()
        model?.submit("o")
        for _ in 0..<100 {
            if case .failed? = model?.saveState { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard case .failed? = model?.saveState else { return XCTFail("Expected visible save failure") }
        XCTAssertEqual(model?.attempt?.score.percentage, 100)
        XCTAssertNil(model?.best)
        try Data().write(to: permit)
        model?.saveResult()
        model = nil

        var saved: FirstLetterBest?
        for _ in 0..<100 {
            saved = try await results.best(forNoteID: note.id)
            if saved != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(saved?.score.percentage, 100)
    }

    func testUnreadableBestIsPreservedAndDelayedRetryKeepsNewerBest() async throws {
        let storage = try makeStorage()
        let root = storage.database.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let results = FirstLetterResults(practiceDirectory: { storage.practiceResultsDirectory })
        let noteID = "note"
        let file = root.appendingPathComponent("practice")
            .appendingPathComponent(FirstLetterRevision.digest(noteID) + ".json")
        let earlierAttempt = result(2, 3)
        _ = try await results.save(result(1, 3), forNoteID: noteID)
        let unreadable = Data("unreadable result".utf8)
        try unreadable.write(to: file)
        do {
            _ = try await results.save(earlierAttempt, forNoteID: noteID) { XCTFail("Unexpected write") }
            XCTFail("Expected decode failure")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: file), unreadable)

        try FileManager.default.removeItem(at: file)
        let best = result(3, 3)
        _ = try await results.save(best, forNoteID: noteID)
        let afterDelayedRetry = try await results.save(earlierAttempt, forNoteID: noteID) {
            XCTFail("Delayed retry should leave the newer best on disk")
        }
        XCTAssertEqual(afterDelayedRetry, best)
        let persisted = try await results.best(forNoteID: noteID)
        XCTAssertEqual(persisted, best)
    }

    func testStorageRejectsLinksAndContainsUntrustedNoteIDs() async throws {
        let storage = try makeStorage()
        let outside = try makeStorage().database.deletingLastPathComponent()
        let root = storage.database.deletingLastPathComponent()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let directory = root.appendingPathComponent("practice")
        try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: outside)
        let results = FirstLetterResults(practiceDirectory: { storage.practiceResultsDirectory })
        do {
            _ = try await results.save(result(1, 1), forNoteID: "note")
            XCTFail("Expected linked directory to be rejected")
        } catch {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), ["notes.sqlite"])
        try FileManager.default.removeItem(at: directory)
        _ = try await results.save(result(1, 1), forNoteID: "../../note")
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(files.first?.pathExtension, "json")
    }

    func testPhoneContainerAllowsLinkedAncestorAndRejectsLinkedResult() async throws {
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("notes-phone-practice-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let real = root.appendingPathComponent("real", isDirectory: true)
        let support = real.appendingPathComponent("Application Support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let linked = root.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: real)
        let practice = linked
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("practice", isDirectory: true)

        let library = FirstLetterResults(practiceDirectory: { practice })
        do {
            _ = try await library.save(result(1, 1), forNoteID: "note")
            XCTFail("Expected a linked ancestor to be rejected")
        } catch let error as LibraryError {
            XCTAssertEqual(error, .message("The practice library path is missing or linked."))
        }

        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let practiceLink = support.appendingPathComponent("practice")
        try FileManager.default.createSymbolicLink(at: practiceLink, withDestinationURL: outside)
        let linkedDirectory = FirstLetterResults(practiceDirectory: { practiceLink }, root: .phoneContainer)
        do {
            _ = try await linkedDirectory.save(result(1, 1), forNoteID: "note")
            XCTFail("Expected a linked practice directory to be rejected")
        } catch let error as LibraryError {
            XCTAssertEqual(error, .message("The practice results directory is linked or invalid."))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [])
        try FileManager.default.removeItem(at: practiceLink)

        let results = FirstLetterResults(practiceDirectory: { practice }, root: .phoneContainer)
        let absent = try await results.best(forNoteID: "note")
        XCTAssertNil(absent)
        let best = result(1, 1)
        _ = try await results.save(best, forNoteID: "note")
        let file = support.appendingPathComponent("practice")
            .appendingPathComponent(FirstLetterRevision.digest("note") + ".json")
        let saved = try await results.best(forNoteID: "note")
        XCTAssertEqual(saved, best)
        XCTAssertEqual(try Data(contentsOf: file), try JSONEncoder().encode(best))

        let sibling = support.appendingPathComponent("sibling.txt")
        let payload = Data("keep".utf8)
        try payload.write(to: sibling)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.linkItem(at: sibling, to: file)
        do {
            _ = try await results.save(result(2, 2), forNoteID: "note")
            XCTFail("A linked result must be rejected")
        } catch let error as LibraryError {
            XCTAssertEqual(error, .message("The practice result is not a regular library file."))
        }
        XCTAssertEqual(try Data(contentsOf: sibling), payload)
        XCTAssertEqual(try Data(contentsOf: file), payload)
    }

    func testPracticeStoragePolicyUsesInjectedLibraryRootsOnly() async throws {
        let production = try makeStorage()
        let development = try makeStorage()
        defer {
            for storage in [production, development] {
                try? FileManager.default.removeItem(at: storage.database.deletingLastPathComponent())
            }
        }
        let audioDirectory = production.database.deletingLastPathComponent().appendingPathComponent("note-audio")
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: false)
        let audio = audioDirectory.appendingPathComponent("example.txt")
        let originalAudio = Data("Disposable sibling file".utf8)
        try originalAudio.write(to: audio)
        let originalDatabase = try Data(contentsOf: production.database)
        let results = FirstLetterResults(practiceDirectory: { production.practiceResultsDirectory })
        let developmentResults = FirstLetterResults(practiceDirectory: { development.practiceResultsDirectory })
        let noteID = "the same note ID"
        let absentResult = try await results.best(forNoteID: noteID)
        XCTAssertNil(absentResult)
        XCTAssertFalse(FileManager.default.fileExists(atPath: production.practiceResultsDirectory.path))

        let best = result(4, 4)
        _ = try await results.save(best, forNoteID: noteID)
        let record = production.practiceResultsDirectory
            .appendingPathComponent(FirstLetterRevision.digest(noteID) + ".json")
        let originalRecord = try Data(contentsOf: record)
        let developmentBest = try await developmentResults.best(forNoteID: noteID)
        XCTAssertNil(developmentBest)
        let retained = try await results.save(result(3, 4), forNoteID: noteID) {
            XCTFail("A lower score must not write")
        }
        XCTAssertEqual(retained, best)
        XCTAssertEqual(try Data(contentsOf: record), originalRecord)
        XCTAssertEqual(try Data(contentsOf: production.database), originalDatabase)
        XCTAssertEqual(try Data(contentsOf: audio), originalAudio)

        try FileManager.default.removeItem(at: record)
        try FileManager.default.linkItem(at: audio, to: record)
        do {
            _ = try await results.save(best, forNoteID: noteID)
            XCTFail("A linked result must be rejected")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: audio), originalAudio)
        XCTAssertEqual(try Data(contentsOf: record), originalAudio)
    }

    @MainActor
    func testInputClientSubmitsOnlyCommittedText() {
        let input = FirstLetterInputView()
        var answers: [String] = []
        input.submit = { answers.append($0) }
        input.setMarkedText("e", selectedRange: NSRange(location: 0, length: 1),
                            replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(input.hasMarkedText())
        input.paste(nil)
        input.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        XCTAssertTrue(answers.isEmpty)
        input.insertText("é", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(input.hasMarkedText())
        XCTAssertEqual(answers, ["é"])
    }

    private func result(_ correct: Int, _ total: Int, body: String = "current version") -> FirstLetterBest {
        FirstLetterBest(score: FirstLetterScore(correct: correct, total: total),
                        revision: FirstLetterRevision(body: body))
    }

    private func makeStorage() throws -> LibraryStorage {
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("notes-practice-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let database = root.appendingPathComponent("notes.sqlite")
        try Fixture.write(database, Fixture.baseSQL)
        return LibraryStorage(database: database, managedAudio: root, audioRoots: [])
    }
}
