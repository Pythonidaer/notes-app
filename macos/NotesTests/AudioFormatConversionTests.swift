import AVFoundation
import XCTest

final class AudioFormatConversionTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("notes-audio-convert-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testConversionRoundTripsBetweenSupportedFormatsAndRejectsUnplayableOutput() async throws {
        let wav = try makeTone(named: "source.wav")
        let m4a = root.appendingPathComponent("from-wav.m4a")
        try await AudioFormatConversion.convert(from: wav, to: .m4a, output: m4a)
        try await AudioFormatConversion.verifyPlayable(at: m4a)

        let backToWav = root.appendingPathComponent("from-m4a.wav")
        try await AudioFormatConversion.convert(from: m4a, to: .wav, output: backToWav)
        try await AudioFormatConversion.verifyPlayable(at: backToWav)

        let hasLAME = ["/opt/homebrew/bin/lame", "/usr/local/bin/lame"].contains {
            FileManager.default.isExecutableFile(atPath: $0)
        }
        guard hasLAME else {
            throw XCTSkip("Convert to MP3 requires a LAME install for this host.")
        }
        let mp3 = root.appendingPathComponent("from-wav.mp3")
        try await AudioFormatConversion.convert(from: wav, to: .mp3, output: mp3)
        try await AudioFormatConversion.verifyPlayable(at: mp3)

        let fromMP3 = root.appendingPathComponent("from-mp3.m4a")
        try await AudioFormatConversion.convert(from: mp3, to: .m4a, output: fromMP3)
        try await AudioFormatConversion.verifyPlayable(at: fromMP3)
    }

    private func makeTone(named name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        let format = try XCTUnwrap(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)
        )
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames: AVAudioFrameCount = 16_000
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        for index in 0..<Int(frames) {
            samples[index] = Float(0.4 * sin(2 * .pi * 440 * Double(index) / 16_000))
        }
        try file.write(from: buffer)
        return url
    }
}
