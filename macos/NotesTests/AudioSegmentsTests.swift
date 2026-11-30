import AVFoundation
import XCTest

final class AudioSegmentsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("notes-segments-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testPausedSegmentsMergeIntoOneFileInOrder() async throws {
        let first = try makeTone(seconds: 1.0, amplitude: 0.5)
        let second = try makeTone(seconds: 0.5, amplitude: 0.05)

        let merged = try await AudioSegments.merge([first, second], in: root)

        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
        let duration = try await AVURLAsset(url: merged).load(.duration).seconds
        XCTAssertEqual(duration, 1.5, accuracy: 0.1)

        let levels = try AudioSegments.levels(fileAt: merged, samplesPerSecond: 10)
        XCTAssertEqual(Double(levels.count), 15, accuracy: 2)
        XCTAssertEqual(levels.last?.time ?? 0, 1.5, accuracy: 0.1)
        let loud = levels.filter { $0.time > 0.2 && $0.time < 0.9 }.map(\.level)
        let soft = levels.filter { $0.time > 1.15 && $0.time < 1.45 }.map(\.level)
        XCTAssertGreaterThan(loud.min() ?? 0, soft.max() ?? 1)
    }

    func testASingleSegmentIsUsedAsIs() async throws {
        let only = try makeTone(seconds: 0.3, amplitude: 0.3)
        let merged = try await AudioSegments.merge([only], in: root)
        XCTAssertEqual(merged, only)
    }

    func testNoSegmentsIsAnEmptyRecording() async {
        do {
            _ = try await AudioSegments.merge([], in: root)
            XCTFail("Merging nothing should fail.")
        } catch {
            XCTAssertEqual(error as? VoiceRecorderError, .emptyRecording)
        }
    }

    @MainActor
    func testAttachmentPlaybackSwitchesItemsAndCanSeekAndReplay() async throws {
        let first = try makeTone(seconds: 2, amplitude: 0.05)
        let second = try makeTone(seconds: 0.5, amplitude: 0.05)
        let playback = AudioPlaybackCoordinator()

        playback.toggleAttachment(at: first)
        XCTAssertEqual(playback.state.source, .attachment(first))
        XCTAssertTrue(playback.state.isPlaying)
        try await waitForPlayback { playback.state.elapsed > 0 }
        playback.toggleAttachment(at: first)
        XCTAssertFalse(playback.state.isPlaying)
        playback.seekAttachment(at: first, to: 1)
        XCTAssertEqual(playback.state.elapsed, 1, accuracy: 0.1)

        playback.toggleAttachment(at: second)
        XCTAssertEqual(playback.state.source, .attachment(second))
        XCTAssertTrue(playback.state.isPlaying)
        try await waitForPlayback { playback.state.isComplete }
        XCTAssertFalse(playback.state.isPlaying)
        XCTAssertEqual(playback.state.elapsed, playback.state.duration)
        XCTAssertEqual(playback.state.duration, 0.5, accuracy: 0.1)
        playback.toggleAttachment(at: second)
        XCTAssertTrue(playback.state.isPlaying)
        XCTAssertEqual(playback.state.elapsed, 0, accuracy: 0.1)
        playback.seekAttachment(at: second, to: playback.state.duration)
        XCTAssertTrue(playback.state.isComplete)
        XCTAssertFalse(playback.state.isPlaying)
        playback.stopPlayback(for: .attachment(first))
        XCTAssertEqual(playback.state.source, .attachment(second))
        playback.stopPlayback(for: .attachment(second))
        XCTAssertNil(playback.state.source)
    }

    @MainActor
    func testPausedRecordingPreviewCanPlayAndReleaseWithoutStoppingAnAttachment() async throws {
        let first = try makeTone(seconds: 1, amplitude: 0.05)
        let second = try makeTone(seconds: 1, amplitude: 0.05)
        let composition = try await AudioSegments.composition(of: [first, second])
        let playback = AudioPlaybackCoordinator()
        let id = UUID()

        playback.toggleAttachment(at: first)
        playback.preparePreview(composition, id: id, duration: 2)
        XCTAssertFalse(playback.state.isPlaying)
        playback.togglePlayback(for: .recordingPreview(id))
        try await waitForPlayback { playback.state.elapsed > 0 }
        playback.stopPlayback(for: .recordingPreview(id))
        XCTAssertNil(playback.state.source)

        playback.toggleAttachment(at: second)
        playback.stopPlayback(for: .recordingPreview(id))
        XCTAssertEqual(playback.state.source, .attachment(second))
        XCTAssertTrue(playback.state.isPlaying)
        playback.toggleAttachment(at: second)
    }

    @MainActor
    private func waitForPlayback(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), "Playback state did not arrive before the deadline.")
    }

    /// A mono AAC sine tone written the same way capture writes a segment.
    private func makeTone(seconds: Double, amplitude: Float) throws -> URL {
        let sampleRate = 44_100.0
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ))
        let url = try RecordingStorage.makeStagingURL(in: root)
        do {
            let file = try AVAudioFile(
                forWriting: url,
                settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: sampleRate,
                    AVNumberOfChannelsKey: 1,
                ],
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
            let frames = AVAudioFrameCount(seconds * sampleRate)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
            buffer.frameLength = frames
            let samples = try XCTUnwrap(buffer.floatChannelData?[0])
            for index in 0..<Int(frames) {
                samples[index] = amplitude * sin(2 * .pi * 440 * Float(index) / Float(sampleRate))
            }
            try file.write(from: buffer)
        }
        return url
    }
}
