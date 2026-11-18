import XCTest

final class VoiceRecordingTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("notes-recording-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testFinalizingMovesTheStagingFileToAManagedName() throws {
        let staging = try RecordingStorage.makeStagingURL(in: root)
        try Data(repeating: 1, count: 64).write(to: staging)
        XCTAssertEqual(RecordingStorage.abandonedStagingFiles(in: root), [staging])

        let recordedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let audio = try RecordingStorage.finalize(
            stagingURL: staging,
            in: root,
            named: "  Set at the Cellar  ",
            recordedAt: recordedAt
        )

        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
        XCTAssertTrue(AudioLocator.isFileName(audio.storagePath))
        XCTAssertTrue(audio.storagePath.hasSuffix(".m4a"))
        XCTAssertEqual(audio.fileName, "Set at the Cellar")
        XCTAssertEqual(audio.mimeType, "audio/mp4")
        XCTAssertEqual(audio.sizeBytes, 64)
        XCTAssertEqual(audio.uploadedAt, "2027-01-15T08:00:00.000Z")
        XCTAssertNoThrow(try AudioLocator.fileURL(storagePath: audio.storagePath, root: root))
        XCTAssertEqual(RecordingStorage.abandonedStagingFiles(in: root), [])
    }

    func testAnEmptyRecordingIsNotFinalized() throws {
        let staging = try RecordingStorage.makeStagingURL(in: root)
        try Data().write(to: staging)
        XCTAssertThrowsError(
            try RecordingStorage.finalize(stagingURL: staging, in: root, named: "", recordedAt: Date())
        ) { error in
            XCTAssertEqual(error as? VoiceRecorderError, .emptyRecording)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: staging.path))
    }

    func testABlankNameBecomesNewRecording() throws {
        let staging = try RecordingStorage.makeStagingURL(in: root)
        try Data(repeating: 1, count: 8).write(to: staging)
        let audio = try RecordingStorage.finalize(stagingURL: staging, in: root, named: "   ", recordedAt: Date())
        XCTAssertEqual(audio.fileName, RecordedAudio.defaultName)
    }

    func testFigureHTMLMatchesTheEditorAndEscapesTheName() {
        let audio = RecordedAudio(
            storagePath: "abc.m4a",
            fileName: "Tom & \"Jerry\" <live>",
            mimeType: "audio/mp4",
            sizeBytes: 12,
            uploadedAt: Date(timeIntervalSince1970: 0)
        )
        let html = audio.figureHTML
        XCTAssertTrue(html.hasPrefix("<figure class=\"nn-audio-embed\" data-nn-storage-path=\"abc.m4a\""), html)
        XCTAssertTrue(html.contains("data-nn-file-name=\"Tom &amp; &quot;Jerry&quot; &lt;live&gt;\""), html)
        XCTAssertTrue(html.contains("data-nn-size-bytes=\"12\""), html)
        XCTAssertTrue(html.contains("data-nn-uploaded-at=\"1970-01-01T00:00:00.000Z\""), html)
        XCTAssertFalse(html.contains("<live>"), html)
        XCTAssertEqual(ReadingHTML.embeddedAudio(in: html).first?.storagePath, "abc.m4a")
    }

    func testClockFormats() {
        XCTAssertEqual(AudioTimeFormat.clock(0), "00:00.00")
        XCTAssertEqual(AudioTimeFormat.clock(65.429), "01:05.42")
        XCTAssertEqual(AudioTimeFormat.clock(3_725.5), "1:02:05.50")
        XCTAssertEqual(AudioTimeFormat.clock(-3), "00:00.00")
        XCTAssertEqual(AudioTimeFormat.short(7.9), "00:07")
        XCTAssertEqual(AudioTimeFormat.short(750), "12:30")
        XCTAssertEqual(AudioTimeFormat.short(3_723), "1:02:03")
    }

    func testLevelsKeepRoomNoiseLowAndClampLoudSpeech() {
        XCTAssertEqual(AudioLevel.normalized(rms: 0), 0)
        XCTAssertEqual(AudioLevel.normalized(rms: 0.0005), 0)
        XCTAssertEqual(AudioLevel.normalized(rms: 1), 1)
        XCTAssertEqual(AudioLevel.normalized(rms: 4), 1)
        let quiet = AudioLevel.normalized(rms: 0.003)
        let speech = AudioLevel.normalized(rms: 0.1)
        XCTAssertLessThan(quiet, 0.1)
        XCTAssertGreaterThan(speech, quiet)
    }

    func testVisibleRangeFindsSamplesInsideTheWindow() {
        let samples = (0..<10).map { LevelSample(time: Double($0) * 0.5, level: 0.5) }
        XCTAssertEqual(AudioLevel.visibleRange(of: samples, from: 1, to: 2.4), 2..<5)
        XCTAssertEqual(AudioLevel.visibleRange(of: samples, from: -3, to: 0.1), 0..<1)
        XCTAssertEqual(AudioLevel.visibleRange(of: samples, from: 10, to: 20), 10..<10)
        XCTAssertEqual(AudioLevel.visibleRange(of: [], from: 0, to: 1), 0..<0)
    }

    func testOnlyCaptureStatesHaveCapture() {
        XCTAssertTrue(VoiceRecorderPhase.recording.hasCapture)
        XCTAssertTrue(VoiceRecorderPhase.paused.hasCapture)
        XCTAssertFalse(VoiceRecorderPhase.idle.hasCapture)
        XCTAssertFalse(VoiceRecorderPhase.finalizing.hasCapture)
        XCTAssertFalse(VoiceRecorderPhase.failed(.interrupted).hasCapture)
    }

    func testWordsGroupIntoSentencesAndPauses() {
        let words = [
            TranscriptWord(text: "So", start: 0, duration: 0.2),
            TranscriptWord(text: "anyway.", start: 0.3, duration: 0.4),
            TranscriptWord(text: "My", start: 1.0, duration: 0.2),
            TranscriptWord(text: "landlord", start: 1.3, duration: 0.5),
            TranscriptWord(text: "texts", start: 4.0, duration: 0.3),
            TranscriptWord(text: " ", start: 4.4, duration: 0.1),
            TranscriptWord(text: "me?", start: 4.5, duration: 0.2),
        ]
        let segments = AudioTranscript.segments(from: words)
        XCTAssertEqual(segments.map(\.text), ["So anyway.", "My landlord", "texts me?"])
        XCTAssertEqual(segments[0].start, 0)
        XCTAssertEqual(segments[0].duration, 0.7, accuracy: 0.0001)
        XCTAssertEqual(segments[2].start, 4.0)
        XCTAssertEqual(AudioTranscript.segments(from: []), [])
    }

    func testTranscriptRoundTripsAndIgnoresChangedAudio() throws {
        let hash = AudioTranscript.sourceHash(of: Data("audio".utf8))
        let transcript = AudioTranscript(
            storagePath: "user/scope/clip.mp3",
            sourceHash: hash,
            localeIdentifier: "en_US",
            engine: "Apple Speech (on-device)",
            createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            segments: [TranscriptSegment(start: 0, duration: 1, text: "Hello.")]
        )
        try TranscriptStorage.save(transcript, in: root)

        let url = try XCTUnwrap(TranscriptStorage.url(forStoragePath: "user/scope/clip.mp3", in: root))
        XCTAssertEqual(url.lastPathComponent, "clip.mp3.transcript.json")
        XCTAssertEqual(
            TranscriptStorage.transcript(forStoragePath: "user/scope/clip.mp3", sourceHash: hash, in: root),
            transcript
        )
        let otherHash = AudioTranscript.sourceHash(of: Data("edited".utf8))
        XCTAssertNil(TranscriptStorage.transcript(forStoragePath: "user/scope/clip.mp3", sourceHash: otherHash, in: root))
        XCTAssertNil(TranscriptStorage.url(forStoragePath: "..", in: root))
    }
}
