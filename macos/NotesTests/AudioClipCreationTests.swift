import AVFoundation
import XCTest

final class AudioClipCreationTests: XCTestCase {
    private let sampleRate = 24_000.0
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("notes-clip-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testRangeValidationAndExactEOF() throws {
        let duration = CMTime(value: 24_001, timescale: 24_000)
        for (start, end) in [(Double.nan, 1), (0, Double.infinity), (-0.01, 1), (1, 1), (1, 0.5), (0, 2)] {
            XCTAssertThrowsError(try AudioClipRange(start: start, end: end, sourceDuration: duration))
        }
        let whole = try AudioClipRange(start: 0, end: duration.seconds, sourceDuration: duration)
        XCTAssertEqual(whole.timeRange.end, duration)
    }

    @MainActor
    func testPreviewAndDecodedExportAgreeAtOffPacketBoundaries() async throws {
        let start = 62.1234
        let end = 63.7891
        let markers = [(start - 0.20, start - 0.01), (start + 0.10, start + 0.24),
                       (end - 0.24, end - 0.10), (end + 0.01, end + 0.20)]
        let source = try makeMarkerRecording(seconds: 185, markers: markers)
        let range = try AudioClipRange(start: start, end: end, sourceDuration: CMTime(seconds: 185, preferredTimescale: 1))
        let preview = try await AudioClipExport.composition(from: source, range: range)
        XCTAssertEqual(preview.duration.seconds, range.duration, accuracy: 0.001)
        let track = try XCTUnwrap(preview.tracks(withMediaType: .audio).first)
        let segment = try XCTUnwrap(track.segments.first)
        XCTAssertEqual(segment.timeMapping.target.start, .zero)
        XCTAssertEqual(segment.timeMapping.source.start.seconds, start, accuracy: 0.001)
        XCTAssertEqual(segment.timeMapping.source.end.seconds, end, accuracy: 0.001)

        let output = root.appendingPathComponent("export.m4a")
        try await AudioClipExport.export(from: source, range: range, to: output)
        let file = try AVAudioFile(forReading: output)
        let rate = file.processingFormat.sampleRate
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                    frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        let hop = Int(rate / 500)
        let firstFrames = stride(from: 0, to: Int(buffer.frameLength) - hop, by: hop)
        let audible = firstFrames.filter { offset in
            (offset..<(offset + hop)).contains { abs(samples[$0]) > 0.18 }
        }
        let first = Double(try XCTUnwrap(audible.first)) / rate
        let last = Double(try XCTUnwrap(audible.last) + hop) / rate
        let decodedDuration = Double(buffer.frameLength) / rate
        print(String(format: "CLIP BOUNDARIES first-marker error %.3f ms, last-marker error %.3f ms, decoded-duration error %.3f ms",
                     (first - 0.10) * 1000, (last - (range.duration - 0.10)) * 1000,
                     (decodedDuration - range.duration) * 1000))
        XCTAssertEqual(first, 0.10, accuracy: 0.012)
        XCTAssertEqual(last, range.duration - 0.10, accuracy: 0.012)
        XCTAssertEqual(decodedDuration, range.duration, accuracy: 0.012)

        let playback = AudioPlaybackCoordinator()
        let previewID = UUID()
        let previewSource = AudioPlaybackCoordinator.Source.recordingPreview(previewID)
        playback.preparePreview(preview, id: previewID, duration: range.duration)
        playback.togglePlayback(for: previewSource)
        try await waitForPlayback { playback.state.elapsed > 0.15 }
        playback.togglePlayback(for: previewSource)
        XCTAssertFalse(playback.state.isPlaying)
        try await Task.sleep(for: .milliseconds(100))
        let paused = playback.state.elapsed
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(playback.state.elapsed, paused, accuracy: 0.02)
        playback.togglePlayback(for: previewSource)
        try await waitForPlayback { playback.state.elapsed > paused + 0.10 }
        XCTAssertTrue(playback.state.isPlaying)
        playback.seek(to: range.duration - 0.25, in: previewSource)
        XCTAssertEqual(playback.state.elapsed, range.duration - 0.25, accuracy: 0.001)
        try await waitForPlayback { playback.state.isComplete }
        XCTAssertTrue(playback.state.isComplete)
        XCTAssertEqual(playback.state.elapsed, decodedDuration, accuracy: 0.012)
        playback.togglePlayback(for: previewSource)
        XCTAssertEqual(playback.state.elapsed, 0, accuracy: 0.001)
        try await waitForPlayback { playback.state.elapsed > 0.10 }
        XCTAssertTrue(playback.state.isPlaying)
        playback.stopPlayback(for: previewSource)
        XCTAssertNil(playback.state.source)
    }

    @MainActor
    private func waitForPlayback(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), "Playback did not reach the expected state.")
    }

    @MainActor
    func testIndependentFilesPreserveSourceAndPersistThroughPresentationFailure() async throws {
        let source = try makeMarkerRecording(seconds: 2, markers: [(0.1, 1.9)], name: "parent & markers.wav")
        let hash = try await SavedFileTranscription.hashSource(fileAt: source)
        let databaseURL = root.appendingPathComponent("notes.sqlite")
        try Fixture.write(databaseURL, Fixture.baseSQL)
        let database = try LibraryDatabase.open(file: databaseURL)
        let sourceNote = try database.createNote(folderID: LibraryDatabase.comedyFolderID)
        let sourceAudio = RecordedAudio(storagePath: source.lastPathComponent, fileName: "Parent",
                                        mimeType: "audio/wav", sizeBytes: 1, uploadedAt: Date())
        try database.appendImportedAudio(sourceAudio.figureHTML, toNoteWithID: sourceNote.id)
        let original = try database.note(id: sourceNote.id)
        let transcriptRoot = root.appendingPathComponent("transcripts", isDirectory: true)
        try FileManager.default.createDirectory(at: transcriptRoot, withIntermediateDirectories: false)
        let sidecar = try XCTUnwrap(TranscriptStorage.url(forStoragePath: sourceAudio.storagePath, in: root))
        let originalCache = Data("synthetic parent cache sentinel".utf8)
        try originalCache.write(to: sidecar)
        let range = try AudioClipRange(start: 0.25, end: 1.137, sourceDuration: CMTime(seconds: 2, preferredTimescale: 1))
        let creation = AudioClipCreation()
        let request = AudioClipCreation.Request(sourceURL: source, sourceHash: hash, range: range,
                                                name: "Bit & title", folderID: nil)
        var committed: [NoteDetail] = []
        func commit(_ audio: RecordedAudio, folder: String?) throws -> NoteDetail {
            let note = try database.createClipNote(audio: audio, from: sourceNote.id,
                                                   storagePath: sourceAudio.storagePath, in: folder)
            committed.append(note)
            return note
        }
        let outcome = try await creation.save(request, in: root, commit: commit) { _ in
            throw LibraryError.message("Synthetic presentation failure")
        }
        guard case .saved(let failure) = outcome else { return XCTFail("Expected a saved clip.") }
        XCTAssertEqual(failure, "Synthetic presentation failure")
        do {
            _ = try await creation.save(request, in: root, commit: commit, present: { _ in })
            XCTFail("Duplicate save should fail.")
        } catch {
            XCTAssertEqual(committed.count, 1)
        }
        let secondRequest = AudioClipCreation.Request(sourceURL: source, sourceHash: hash, range: range,
                                                      name: request.name, folderID: LibraryDatabase.comedyFolderID)
        _ = try await AudioClipCreation().save(secondRequest, in: root, commit: commit, present: { _ in })
        XCTAssertEqual(committed.map(\.folderID), [nil, LibraryDatabase.comedyFolderID])
        let reopened = try LibraryDatabase.open(file: databaseURL)
        var paths: [String] = []
        for note in committed {
            let loaded = try reopened.note(id: note.id)
            XCTAssertEqual(loaded.title, request.name)
            let attachment = try XCTUnwrap(ReadingHTML.audioFigures(in: loaded.bodyHTML)?.first)
            paths.append(attachment.path)
            XCTAssertEqual(attachment.fileName, request.name)
            let url = try AudioLocator.fileURL(storagePath: attachment.path, roots: [root])
            XCTAssertGreaterThan(try AVAudioFile(forReading: url).length, 0)
            let cache = try XCTUnwrap(TranscriptStorage.url(forStoragePath: attachment.path, in: root))
            XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
            XCTAssertNotEqual(cache, sidecar)
        }
        XCTAssertEqual(Set(paths).count, 2)
        XCTAssertEqual(try reopened.note(id: sourceNote.id), original)
        let currentHash = try await SavedFileTranscription.hashSource(fileAt: source)
        XCTAssertEqual(currentHash, hash)
        XCTAssertEqual(try Data(contentsOf: sidecar), originalCache)
    }

    func testTrimsAnAACSourceWithoutReusingOrChangingIt() async throws {
        let wav = try makeMarkerRecording(seconds: 2, markers: [(0.15, 1.8)])
        let aac = root.appendingPathComponent("parent.m4a")
        let whole = try AudioClipRange(start: 0, end: 2, sourceDuration: CMTime(value: 2, timescale: 1))
        try await AudioClipExport.export(from: wav, range: whole, to: aac)
        let original = try Data(contentsOf: aac)
        let aacDuration = try await AVURLAsset(url: aac).load(.duration)
        let range = try AudioClipRange(start: 0.2137, end: 1.1053, sourceDuration: aacDuration)
        let output = root.appendingPathComponent("clip.m4a")
        try await AudioClipExport.export(from: aac, range: range, to: output)
        let decoded = try AVAudioFile(forReading: output)
        XCTAssertEqual(Double(decoded.length) / decoded.processingFormat.sampleRate, range.duration, accuracy: 0.012)
        XCTAssertNotEqual(try Data(contentsOf: output), original)
        XCTAssertEqual(try Data(contentsOf: aac), original)
    }

    @MainActor
    func testExportDatabaseFailureAndCancellationCleanOnlyOperationOutput() async throws {
        let source = try makeMarkerRecording(seconds: 1, markers: [(0.1, 0.8)])
        let hash = try await SavedFileTranscription.hashSource(fileAt: source)
        let databaseURL = root.appendingPathComponent("notes.sqlite")
        try Fixture.write(databaseURL, Fixture.baseSQL)
        let database = try LibraryDatabase.open(file: databaseURL)
        let sourceNote = try database.createNote(folderID: nil)
        try database.appendImportedAudio(RecordedAudio(storagePath: source.lastPathComponent,
            fileName: "Source", mimeType: "audio/wav", sizeBytes: 1, uploadedAt: Date()).figureHTML,
            toNoteWithID: sourceNote.id)
        let range = try AudioClipRange(start: 0.1, end: 0.6, sourceDuration: CMTime(seconds: 1, preferredTimescale: 1))
        let request = AudioClipCreation.Request(sourceURL: source, sourceHash: hash, range: range,
                                                name: "Bit", folderID: "removed-folder")
        let initialFiles = try Set(FileManager.default.contentsOfDirectory(atPath: root.path))
        let creation = AudioClipCreation()
        do {
            _ = try await creation.save(request, in: root) { _, _, output in
                try Data("partial export".utf8).write(to: output)
                throw LibraryError.message("Export interrupted")
            } commit: { _, _ in
                XCTFail("Export failure must not reach the database.")
                return sourceNote
            } present: { _ in XCTFail("Failed clip cannot present.") }
            XCTFail("Expected export failure.")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Export interrupted")
        }
        do {
            _ = try await creation.save(request, in: root) { audio, folder in
                try database.createClipNote(audio: audio, from: sourceNote.id,
                                            storagePath: source.lastPathComponent, in: folder)
            } present: { _ in XCTFail("Failed clip cannot present.") }
            XCTFail("Expected folder validation failure.")
        } catch {
            XCTAssertEqual(error.localizedDescription, "The destination folder no longer exists.")
        }
        let task = Task {
            try await creation.save(request, in: root) { _, _, output in
                try Data("synthetic staged clip".utf8).write(to: output)
                withUnsafeCurrentTask { $0?.cancel() }
            } commit: { _, _ in
                XCTFail("Cancelled clip must not reach the database.")
                return sourceNote
            } present: { _ in XCTFail("Cancelled clip cannot present.") }
        }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation.")
        } catch is CancellationError {}
        XCTAssertEqual(try Set(FileManager.default.contentsOfDirectory(atPath: root.path)), initialFiles)
        XCTAssertEqual(try database.loadLibrarySnapshot().notes.map(\.id), [sourceNote.id])
    }

    @MainActor
    func testDoubleSaveDuringExportAndChangedSourceRejectPublication() async throws {
        let source = try makeMarkerRecording(seconds: 1, markers: [(0.1, 0.8)])
        let hash = try await SavedFileTranscription.hashSource(fileAt: source)
        let range = try AudioClipRange(start: 0.1, end: 0.6, sourceDuration: CMTime(value: 1, timescale: 1))
        let request = AudioClipCreation.Request(sourceURL: source, sourceHash: hash, range: range,
                                                name: "Bit", folderID: nil)
        let creation = AudioClipCreation()
        let (exportStarted, markStarted) = AsyncStream<Void>.makeStream()
        let (exportMayFinish, finishExport) = AsyncStream<Void>.makeStream()
        let commit: (RecordedAudio, String?) throws -> NoteDetail = { _, _ in
            XCTFail("A second save or a changed source cannot commit.")
            throw LibraryError.message("Unexpected commit")
        }
        let firstSave = Task {
            try await creation.save(request, in: root) { source, _, output in
                try FileManager.default.copyItem(at: source, to: output)
                markStarted.yield(())
                markStarted.finish()
                for await _ in exportMayFinish { break }
            } commit: { audio, folder in
                try commit(audio, folder)
            } present: { _ in XCTFail("Unexpected presentation.") }
        }
        for await _ in exportStarted { break }
        do {
            _ = try await creation.save(request, in: root, export: { _, _, _ in
                XCTFail("A second save cannot start another export.")
            }, commit: commit, present: { _ in })
            XCTFail("Expected duplicate save rejection.")
        } catch {
            XCTAssertEqual(error.localizedDescription, "This clip is already saving or saved.")
        }
        try Data("changed synthetic audio".utf8).write(to: source)
        finishExport.yield(())
        finishExport.finish()
        do {
            _ = try await firstSave.value
            XCTFail("Expected source hash rejection.")
        } catch {
            XCTAssertEqual(error.localizedDescription, "The source audio changed. Open Trim Clip again.")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [source.lastPathComponent])
    }

    private func makeMarkerRecording(seconds: Int, markers: [(Double, Double)], name: String = "markers.wav") throws -> URL {
        let url = root.appendingPathComponent(name)
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                                 channels: 1, interleaved: false))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                    frameCapacity: AVAudioFrameCount(sampleRate)))
        buffer.frameLength = buffer.frameCapacity
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        for second in 0..<seconds {
            let active = markers.filter { $0.0 < Double(second + 1) && $0.1 > Double(second) }
            for index in 0..<Int(buffer.frameLength) {
                let time = Double(second) + Double(index) / sampleRate
                samples[index] = active.contains { $0.0 <= time && time < $0.1 }
                    ? Float(0.7 * sin(2 * .pi * 880 * time)) : 0
            }
            try file.write(from: buffer)
        }
        return url
    }
}
