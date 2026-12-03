import AVFoundation
import XCTest

@MainActor
final class AudioImportTests: XCTestCase {
    func testOrderedMixedImportReopensAndPlaysWithOriginalBytes() async throws {
        let fixture = try ImportFixture()
        let wav = try fixture.makeWAV(named: "same.wav", in: "first")
        let secondWAV = try fixture.makeWAV(named: "same.wav", in: "second", frequency: 660)
        let wrongExtension = try fixture.write(Data(contentsOf: wav), named: "tone.mp3")
        let speech = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("DevFixtures/synthetic-speech.m4a")
        let mp3 = try fixture.write(Self.syntheticMP3, named: "tone & <test>.mp3")
        let corrupt = try fixture.write(Data("not audio".utf8), named: "corrupt.wav")
        let aiff = try fixture.makeWAV(named: "unsupported.aiff")
        let sources = [secondWAV, corrupt, wav, mp3, speech, wrongExtension, aiff]
        let originalBytes = try sources.map { try Data(contentsOf: $0) }
        let original = try fixture.createNote()
        let other = try fixture.createNote()
        var selectedID = original.id

        let task = Task { [destinationID = selectedID] in
            try await fixture.run(sources, into: destinationID)
        }
        selectedID = other.id
        let result = try await task.value
        XCTAssertEqual(result.importedCount, 5)
        XCTAssertNil(result.saveError)
        XCTAssertEqual(result.failures.map(\.fileName), ["corrupt.wav", "unsupported.aiff"])
        XCTAssertEqual(try sources.map { try Data(contentsOf: $0) }, originalBytes)
        let reopened = try LibraryDatabase.open(file: fixture.databaseURL)
        XCTAssertEqual(try reopened.note(id: selectedID), other)
        let saved = try reopened.note(id: original.id)
        XCTAssertEqual(saved.title, original.title)
        XCTAssertTrue(saved.bodyHTML.hasPrefix(original.bodyHTML))

        let attachments = Array(ReadingHTML.embeddedAudio(in: saved.bodyHTML).dropFirst())
        let displayedNames = ReadingHTML.readingBlocks(in: saved.bodyHTML).compactMap { block -> String? in
            if case .audio(_, let name, _) = block { return name }
            return nil
        }
        XCTAssertEqual(Array(displayedNames.dropFirst()), [
            "same.wav", "same.wav", "tone & <test>.mp3", "synthetic-speech.m4a", "tone.mp3"
        ])
        XCTAssertEqual(Set(attachments.map(\.storagePath)).count, 5)
        let paths = try attachments.map { try AudioLocator.fileURL(storagePath: $0.storagePath, roots: [fixture.managed]) }
        XCTAssertEqual(paths.map(\.pathExtension), ["wav", "wav", "mp3", "m4a", "wav"])
        XCTAssertEqual(try paths.map { try Data(contentsOf: $0) }, [0, 2, 3, 4, 5].map { originalBytes[$0] })

        // Removing access to the original locations must leave every reopened card playable.
        for (index, source) in sources.enumerated() where source != speech {
            let moved = fixture.root.appendingPathComponent("relocated-\(index)")
            try FileManager.default.moveItem(at: source, to: moved)
        }
        let playback = AudioPlaybackCoordinator()
        defer { if let source = playback.state.source { playback.stopPlayback(for: source) } }
        for path in paths {
            playback.toggleAttachment(at: path)
            for _ in 0..<100 {
                if playback.state.elapsed > 0 { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(playback.state.source, .attachment(path))
            XCTAssertGreaterThan(playback.state.elapsed, 0, path.pathExtension)
        }
    }

    func testLargeBatchAndMissingDestinationCleanup() async throws {
        let fixture = try ImportFixture()
        let tone = try fixture.makeWAV(named: "template.wav")
        let sourceBytes = try Data(contentsOf: tone)
        let sources = try (1...180).map { try fixture.write(sourceBytes, named: "\($0).wav") }
        let original = try fixture.createNote()
        let missingDestination = try fixture.createNote()
        try fixture.database.deleteNote(id: missingDestination.id)
        let failed = try await fixture.run(Array(sources.prefix(3)), into: missingDestination.id)
        XCTAssertEqual(failed.importedCount, 0)
        XCTAssertNotNil(failed.saveError)
        XCTAssertEqual(try fixture.managedNames(), [])

        let result = try await fixture.run(sources, into: original.id)
        XCTAssertEqual(result.importedCount, 180)
        XCTAssertEqual(result.failures.count, 0)
        XCTAssertNil(result.saveError)
        XCTAssertEqual(try fixture.managedNames().count, 180)
        let saved = try fixture.database.note(id: original.id)
        XCTAssertEqual(ReadingHTML.embeddedAudio(in: saved.bodyHTML).dropFirst().map(\.fileName),
                       sources.map(\.lastPathComponent))
        XCTAssertTrue(try sources.allSatisfy { try Data(contentsOf: $0) == sourceBytes })
    }

    func testCancellationAfterAFileIsPreparedLeavesNoCopiesOrReferences() async throws {
        let fixture = try ImportFixture()
        let original = try fixture.createNote()
        let first = try fixture.makeWAV(named: "first.wav")
        let long = try fixture.makeWAV(named: "long.wav", seconds: 120)
        let task = Task {
            try await fixture.run([first] + Array(repeating: long, count: 180), into: original.id)
        }
        var sawPreparedFile = false
        for _ in 0..<250 {
            if try fixture.managedNames().contains(where: { $0.hasSuffix(".wav") }) {
                sawPreparedFile = true
                break
            }
            try await Task.sleep(for: .milliseconds(4))
        }
        task.cancel()
        XCTAssertTrue(sawPreparedFile)
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        XCTAssertEqual(try fixture.managedNames(), [])
        XCTAssertEqual(try fixture.database.note(id: original.id), original)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: long.path))
    }

    // 120 ms of a synthesized 440 Hz tone encoded as mono MP3, without an ID3 header.
    private static let syntheticMP3 = Data(base64Encoded: """
    //MoxAAM8ALRv0EYAqkAZLh//+AD4Pg+D58EInB85dLg+D4P8EOD7//D/AjsoD+sHDmIAf1gQ5kAf4EOcP9Hv6F0mHf/+icy
    //MoxAcN6LKQAZt4AB+C/jJgQ6bAkBYgNkOQqEHJhYD2HKTkJKl9APCq7ErldB////evbWhfBUJA1+JToNKAXbQD///1lTbv
    //MoxAoPIGpQH90IADWhCAQsCRgQDZiAZ5xYUR8ybxkiTRi0IJhkOo6E4cBLu0FrIn/+j//k//+3b/Tb/6v+ujACJuD//v6q
    //MoxAgNgGZZeV0AAFJZlLW0xxQDDBwMDG4xDLz4jccFTC8FTAEDwqF5asHAey+R4AhiD/1eH/9vU6mtEx0ycJkjsLaANnEL
    //MoxA0OMK6wAZNYAA4sABA5Bsbfk8+85LWx/sYfeBgqGsoGAfee8oGAfAn8MA+UOH/9JSfRf/+iTEFNRTQuMKqqqqqqqqqq
    //MoxA8AAANIAcAAAKqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq
    """, options: .ignoreUnknownCharacters)!
}

private final class ImportFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("notes-audio-import-\(UUID())")
    var managed: URL { root.appendingPathComponent("managed") }
    var databaseURL: URL { root.appendingPathComponent("notes.sqlite") }
    let database: LibraryDatabase

    init() throws {
        let managed = root.appendingPathComponent("managed")
        let databaseURL = root.appendingPathComponent("notes.sqlite")
        try FileManager.default.createDirectory(at: managed, withIntermediateDirectories: true)
        try Fixture.write(databaseURL, Fixture.baseSQL)
        database = try LibraryDatabase.open(file: databaseURL)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func createNote() throws -> NoteDetail {
        let note = try database.createNote(folderID: LibraryDatabase.comedyFolderID)
        let existing = RecordedAudio(storagePath: "existing.wav", fileName: "Earlier recording",
                                     mimeType: "audio/wav", sizeBytes: 10, uploadedAt: Date())
        return try database.saveNote(id: note.id, title: "Test destination",
                                     bodyHTML: "<p><strong>Original</strong> <em>text</em></p>" + existing.figureHTML,
                                     createdAtSource: note.createdAtSource)
    }

    @MainActor
    func run(_ sources: [URL], into noteID: String) async throws -> AudioImport.Result {
        try await AudioImport.run(sources: sources, into: noteID, managedAudio: managed) { html, id in
            try database.appendImportedAudio(html, toNoteWithID: id)
        }
    }

    func managedNames() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: managed.path) }

    func write(_ data: Data, named name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    func makeWAV(named name: String, in folder: String? = nil, frequency: Double = 440, seconds: Int = 1) throws -> URL {
        let directory = folder.map { root.appendingPathComponent($0) } ?? root
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000)!
        buffer.frameLength = 16_000
        for frame in 0..<Int(buffer.frameLength) {
            buffer.floatChannelData![0][frame] = Float(sin(Double(frame) * frequency * 2 * .pi / format.sampleRate) * 0.05)
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        for _ in 0..<seconds { try file.write(from: buffer) }
        return url
    }
}
