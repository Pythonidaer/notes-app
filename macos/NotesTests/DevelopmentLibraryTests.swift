#if NOTES_DEV_TESTS
import AVFoundation
import XCTest

final class DevelopmentLibraryTests: XCTestCase {
    private var workspace: URL!
    private var fixture: DevelopmentLibrary!
    private let files = FileManager.default

    override func setUpWithError() throws {
        workspace = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("notes-dev-tests-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: workspace, withIntermediateDirectories: false)
        fixture = DevelopmentLibrary(directory: workspace.appendingPathComponent("test-container"))
    }

    override func tearDownWithError() throws {
        try files.removeItem(at: workspace)
    }

    func testColdLaunchReusesTheValidatedFixtureSelectedByTheGUI() throws {
        let standard = workspace.appendingPathComponent("Notes Dev", isDirectory: true)
        XCTAssertEqual(try DevelopmentLibrary.selectedLibrary(in: workspace).directory, standard)
        let review = try DevelopmentLibrary.selectedLibrary(in: workspace, explicitName: "Review fixture")
        try withExtendedLifetime(try review.lock(exclusive: true)) {
            try review.seed(speechSource: speechSource)
            try review.rememberSelection()
        }

        let reopened = try DevelopmentLibrary.selectedLibrary(in: workspace)
        XCTAssertEqual(try reopened.validatedStorage().database, review.storage.database)
        XCTAssertEqual(try DevelopmentLibrary.selectedLibrary(in: workspace, reuseSelection: false).directory, standard)
        XCTAssertThrowsError(try DevelopmentLibrary.selectedLibrary(in: workspace, explicitName: "../elsewhere"))
        try files.moveItem(at: review.directory, to: workspace.appendingPathComponent("Moved fixture"))
        XCTAssertEqual(try DevelopmentLibrary.selectedLibrary(in: workspace).directory, review.directory)
        XCTAssertThrowsError(try DevelopmentLibrary.selectedLibrary(in: workspace).validatedStorage())
    }

    func testSeedCreatesPlayableNotesAndKeepsEveryOperationInTheFixture() throws {
        let lock = try fixture.lock(exclusive: true)
        try withExtendedLifetime(lock) {
            try fixture.seed(speechSource: speechSource)
            let storage = try fixture.validatedStorage()
            let database = try LibraryDatabase.open(file: storage.database)
            let snapshot = try database.loadLibrarySnapshot()
            XCTAssertEqual(snapshot.notes.count, 21)
            let sections = NoteCalendar.group(snapshot.notes)
            XCTAssertEqual(sections.first { $0.key == "previous30" }?.notes.count, 15)
            let archive = try XCTUnwrap(sections.first { $0.key.hasPrefix("year-") })
            XCTAssertEqual(archive.notes.map(\.title), ["Archive singleton"])
            XCTAssertEqual(snapshot.notes.filter { $0.title == "Train station callback" }.count, 1)
            try fixture.prepareReviewNotes()
            XCTAssertEqual(try database.loadLibrarySnapshot(), snapshot)
            XCTAssertTrue(snapshot.folders.contains { $0.name == "Rehearsal" && $0.parentID != nil })
            XCTAssertTrue(snapshot.notes.contains { $0.title.isEmpty })

            let rich = try XCTUnwrap(snapshot.notes.first { $0.title == "Formatting and search" })
            let richDetail = try database.note(id: rich.id)
            XCTAssertTrue(ReadingHTML.containsChecklist(in: richDetail.bodyHTML))
            XCTAssertTrue(richDetail.bodyHTML.contains("<table>"))
            XCTAssertTrue(rich.searchText.contains("lighthouse"))

            let speech = try AudioLocator.fileURL(storagePath: "synthetic-speech.wav", roots: storage.audioRoots)
            XCTAssertEqual(speech.deletingLastPathComponent().path, storage.managedAudio.resolvingSymlinksInPath().path)
            let audio = try AVAudioFile(forReading: speech)
            XCTAssertGreaterThan(Double(audio.length) / audio.processingFormat.sampleRate, 30)
            let hash = AudioTranscript.sourceHash(of: try Data(contentsOf: speech))
            let transcript = try XCTUnwrap(TranscriptStorage.transcript(
                forStoragePath: speech.lastPathComponent, sourceHash: hash, in: storage.managedAudio
            ))
            XCTAssertEqual(transcript.segments.count, 11)
            XCTAssertTrue(transcript.text.hasSuffix("lighthouse."))
            let end = try XCTUnwrap(transcript.segments.last)
            XCTAssertEqual(end.start + end.duration, Double(audio.length) / audio.processingFormat.sampleRate,
                           accuracy: 0.05)
            let uncached = try AudioLocator.fileURL(storagePath: "synthetic-speech-uncached.wav", roots: storage.audioRoots)
            XCTAssertEqual(try Data(contentsOf: uncached), try Data(contentsOf: speech))
            XCTAssertNil(TranscriptStorage.transcript(forStoragePath: uncached.lastPathComponent, sourceHash: hash,
                                                       in: storage.managedAudio))

            let legacyPath = "fixture/export/synthetic-tone.wav"
            let tone = try AudioLocator.fileURL(storagePath: legacyPath, roots: storage.audioRoots)
            XCTAssertEqual(tone.deletingLastPathComponent().path, storage.audioRoots[1].resolvingSymlinksInPath().path)
            XCTAssertThrowsError(try AudioLocator.fileURL(storagePath: "missing.wav", roots: storage.audioRoots))

            let note = try XCTUnwrap(snapshot.notes.first { $0.title == "Legacy tone and missing clip" })
            let copy = try database.duplicateNote(id: note.id, audioRoots: storage.audioRoots, copyRoot: storage.managedAudio)
            let copyClip = try XCTUnwrap(ReadingHTML.embeddedAudio(in: copy.bodyHTML).first)
            let copiedFile = try AudioLocator.fileURL(storagePath: copyClip.storagePath, roots: storage.audioRoots)
            XCTAssertEqual(copiedFile.deletingLastPathComponent().path, storage.managedAudio.resolvingSymlinksInPath().path)
            XCTAssertEqual(try Data(contentsOf: copiedFile), try Data(contentsOf: tone))

            let staging = try RecordingStorage.makeStagingURL(in: storage.managedAudio)
            try files.copyItem(at: tone, to: staging)
            let recording = try RecordingStorage.finalize(stagingURL: staging, in: storage.managedAudio,
                                                          named: "Test recording", recordedAt: Date())
            XCTAssertTrue(files.fileExists(atPath: storage.managedAudio.appendingPathComponent(recording.storagePath).path))
            XCTAssertThrowsError(try fixture.seed(speechSource: speechSource))
            XCTAssertTrue(files.fileExists(atPath: copiedFile.path))
        }
    }

    func testSpeechUpdatePreservesExistingLibraryAndIsIdempotent() throws {
        try withExtendedLifetime(try fixture.lock(exclusive: true)) {
            try fixture.seed(speechSource: speechSource)
            let storage = try fixture.validatedStorage()
            let database = try LibraryDatabase.open(file: storage.database)
            let original = try database.loadLibrarySnapshot().notes
            let uncached = try XCTUnwrap(original.first { $0.title == "Synthetic speech without transcript" })
            try database.deleteNote(id: uncached.id)
            _ = try database.execute("DELETE FROM app_meta WHERE key = 'synthetic_speech_reference_v2'")
            try files.removeItem(at: storage.managedAudio.appendingPathComponent("synthetic-speech-uncached.wav"))
            let extra = try database.createNote(folderID: nil)
            let reference = storage.managedAudio.appendingPathComponent("synthetic-speech.wav")
            let bytes = try Data(contentsOf: reference)
            let hash = AudioTranscript.sourceHash(of: bytes)
            let sample = AudioTranscript(storagePath: reference.lastPathComponent, sourceHash: hash,
                                         localeIdentifier: "en-US", engine: "Synthetic fixture", createdAt: Date(),
                                         segments: [
                                            TranscriptSegment(start: 0, duration: 3, text: "This is a synthetic recording for Notes Dev."),
                                            TranscriptSegment(start: 3, duration: 4, text: "The contents are invented and contain no personal information."),
                                         ])
            try TranscriptStorage.save(sample, in: storage.managedAudio)
            try fixture.updateSpeechFixtures(speechSource: speechSource)
            try fixture.updateSpeechFixtures(speechSource: speechSource)

            XCTAssertEqual(try Data(contentsOf: reference), bytes)
            XCTAssertEqual(try database.note(id: extra.id), extra)
            let now = try database.loadLibrarySnapshot().notes
            XCTAssertEqual(now.filter { $0.title == "Synthetic speech without transcript" }.count, 1)
            XCTAssertTrue(Set(original.map(\.id).filter { $0 != uncached.id }).isSubset(of: Set(now.map(\.id))))
            let updated = TranscriptStorage.transcript(forStoragePath: reference.lastPathComponent, sourceHash: hash,
                                                       in: storage.managedAudio)
            XCTAssertEqual(updated?.segments, DevelopmentLibrary.referenceSpeech)

            var custom = try XCTUnwrap(updated)
            custom.engine = "Fixture test custom transcript"
            custom.segments = [TranscriptSegment(start: 0, duration: 1, text: "Keep this existing transcript.")]
            try TranscriptStorage.save(custom, in: storage.managedAudio)
            try fixture.updateSpeechFixtures(speechSource: speechSource)
            let kept = TranscriptStorage.transcript(forStoragePath: reference.lastPathComponent, sourceHash: hash,
                                                    in: storage.managedAudio)
            XCTAssertEqual(kept?.segments, custom.segments)
            XCTAssertEqual(kept?.engine, custom.engine)
        }
    }

    @MainActor
    func testSelectingSeededNotesSuppliesContentToTheNativeReader() throws {
        try withExtendedLifetime(try fixture.lock(exclusive: true)) {
            try fixture.seed(speechSource: speechSource)
            let store = LibraryStore()
            store.load(file: try fixture.validatedStorage().database)
            let rich = try XCTUnwrap(store.notes.first { $0.title == "Formatting and search" })
            XCTAssertTrue(store.selectNote(rich.id))
            XCTAssertTrue(ReadingHTML.readingBlocks(in: try XCTUnwrap(store.openNote).bodyHTML)
                .contains { if case .text(let text) = $0 { return text.contains("lighthouse") }; return false })

            let speech = try XCTUnwrap(store.notes.first { $0.title == "Synthetic speech and transcript" })
            XCTAssertTrue(store.selectNote(speech.id))
            let selected = try XCTUnwrap(store.openNote)
            XCTAssertEqual(selected.id, speech.id)
            let clip = try XCTUnwrap(ReadingHTML.embeddedAudio(in: selected.bodyHTML).first)
            XCTAssertTrue(store.editAudio(.remove, at: clip.storagePath, inNoteID: selected.id))
            XCTAssertTrue(ReadingHTML.embeddedAudio(in: try XCTUnwrap(store.openNote).bodyHTML).isEmpty)
            _ = try AudioLocator.fileURL(storagePath: clip.storagePath, roots: fixture.validatedStorage().audioRoots)
        }
    }

    func testRejectsEscapesAndDoesNotModifyTheirTargets() throws {
        XCTAssertThrowsError(try fixture.validatedStorage())
        let lock = try fixture.lock(exclusive: true)
        try withExtendedLifetime(lock) {
            try fixture.seed(speechSource: speechSource)
            let storage = try fixture.validatedStorage()
            let outsideFile = workspace.appendingPathComponent("outside")
            let sentinel = Data("outside fixture".utf8)
            try sentinel.write(to: outsideFile)
            let outsideDirectory = workspace.appendingPathComponent("outside-directory")
            try files.createDirectory(at: outsideDirectory, withIntermediateDirectories: false)

            for (path, target) in [
                (storage.database, outsideFile),
                (fixture.root.appendingPathComponent("notes.sqlite-wal"), outsideFile),
                (storage.managedAudio, outsideDirectory),
                (storage.audioRoots[1], outsideDirectory),
                (storage.managedAudio.appendingPathComponent("transcripts"), outsideDirectory),
                (storage.managedAudio.appendingPathComponent("outside.wav"), outsideFile),
                (fixture.root, outsideDirectory),
            ] {
                let parked = workspace.appendingPathComponent("parked")
                let existed = files.fileExists(atPath: path.path)
                if existed { try files.moveItem(at: path, to: parked) }
                try files.createSymbolicLink(at: path, withDestinationURL: target)
                XCTAssertThrowsError(try fixture.validatedStorage(), path.lastPathComponent)
                XCTAssertThrowsError(try fixture.seed(speechSource: speechSource, replacingExisting: true))
                try files.removeItem(at: path)
                if existed { try files.moveItem(at: parked, to: path) }
            }

            let hardLink = storage.managedAudio.appendingPathComponent("hard-link.wav")
            try files.linkItem(at: outsideFile, to: hardLink)
            XCTAssertThrowsError(try fixture.validatedStorage())
            XCTAssertEqual(try Data(contentsOf: outsideFile), sentinel)
            XCTAssertTrue(try files.contentsOfDirectory(atPath: outsideDirectory.path).isEmpty)
        }
    }

    func testResetRequiresTheMarkerAndCannotAcquireAnInUseFixture() throws {
        try withExtendedLifetime(try fixture.lock(exclusive: true)) {
            try fixture.seed(speechSource: speechSource)
        }
        try withExtendedLifetime(try fixture.lock(exclusive: false)) {
            XCTAssertThrowsError(try fixture.lock(exclusive: true))
        }
        try withExtendedLifetime(try fixture.lock(exclusive: true)) {
            let marker = fixture.root.appendingPathComponent(DevelopmentLibrary.markerName)
            try files.removeItem(at: marker)
            XCTAssertThrowsError(try fixture.seed(speechSource: speechSource, replacingExisting: true))
            try DevelopmentLibrary.marker.write(to: marker)
            let extra = fixture.root.appendingPathComponent("synthetic-test-file")
            try Data().write(to: extra)
            try fixture.seed(speechSource: speechSource, replacingExisting: true)
            XCTAssertFalse(files.fileExists(atPath: extra.path))
            XCTAssertNoThrow(try fixture.validatedStorage())
        }
    }

    func testIsolatedTestsHaveNoImplicitProductionStorage() {
        XCTAssertThrowsError(try LibraryStorage.current())
    }

    private var speechSource: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DevFixtures/synthetic-speech.m4a")
    }
}
#endif
