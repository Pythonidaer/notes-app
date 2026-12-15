import AVFoundation
import Foundation

/// Converts a playable audio file between MP3, M4A, and WAV.
///
/// M4A and WAV use AVFoundation. MP3 uses macOS `afconvert` because AVAssetExportSession
/// does not encode MPEG Layer III.
enum AudioFormatConversion {
    /// Writes a converted copy at `output` and verifies it decodes before returning.
    ///
    /// iPhone can write WAV and M4A. Choosing MP3 there throws before any file is written.
    static func convert(from source: URL, to format: AudioLibraryFormat, output: URL) async throws {
        #if !os(macOS)
        if format == .mp3 {
            throw LibraryError.message("MP3 encoding is not available on iPhone.")
        }
        #endif
        if FileManager.default.fileExists(atPath: output.path) {
            try FileManager.default.removeItem(at: output)
        }
        switch format {
        case .m4a:
            try await exportM4A(from: source, to: output)
        case .wav:
            try await exportWAV(from: source, to: output)
        case .mp3:
            #if os(macOS)
            try await exportMP3(from: source, to: output)
            #else
            throw LibraryError.message("MP3 encoding is not available on iPhone.")
            #endif
        }
        try await verifyPlayable(at: output)
    }

    private static func exportM4A(from source: URL, to output: URL) async throws {
        let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let preset = AVAssetExportPresetAppleM4A
        guard await AVAssetExportSession.compatibility(ofExportPreset: preset, with: asset, outputFileType: .m4a),
              let session = AVAssetExportSession(asset: asset, presetName: preset),
              session.supportedFileTypes.contains(.m4a)
        else {
            throw LibraryError.message("This recording can’t be converted to M4A.")
        }
        session.outputURL = output
        session.outputFileType = .m4a
        try Task.checkCancellation()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously { continuation.resume() }
            }
        } onCancel: {
            session.cancelExport()
        }
        try Task.checkCancellation()
        guard session.status == .completed else {
            throw session.error ?? LibraryError.message("The M4A conversion did not finish.")
        }
    }

    private static func exportWAV(from source: URL, to output: URL) async throws {
        let reader = try AVAudioFile(forReading: source)
        let format = reader.processingFormat
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let writer = try AVAudioFile(forWriting: output, settings: settings)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_192) else {
            throw LibraryError.message("This recording can’t be converted to WAV.")
        }
        while reader.framePosition < reader.length {
            try Task.checkCancellation()
            try reader.read(into: buffer)
            guard buffer.frameLength > 0 else { break }
            try writer.write(from: buffer)
        }
        guard writer.length > 0 else {
            throw LibraryError.message("The WAV conversion produced an empty file.")
        }
    }

    #if os(macOS)
    private static func exportMP3(from source: URL, to output: URL) async throws {
        // macOS still reads MP3, but Apple no longer ships an MP3 encoder. Notes Dev uses LAME when installed.
        guard let lame = lameExecutable() else {
            throw LibraryError.message(
                "Convert to MP3 needs the LAME encoder. Install it with Homebrew (`brew install lame`), then try again."
            )
        }
        try Task.checkCancellation()
        let staging = output.deletingLastPathComponent()
            .appendingPathComponent(".mp3-pcm-\(UUID().uuidString.lowercased()).wav")
        defer { try? FileManager.default.removeItem(at: staging) }
        if source.pathExtension.lowercased() == "wav" {
            try FileManager.default.copyItem(at: source, to: staging)
        } else {
            try await exportWAV(from: source, to: staging)
        }
        try await runProcess(
            executable: lame,
            arguments: ["--silent", "-b", "128", staging.path, output.path]
        )
        guard FileManager.default.fileExists(atPath: output.path) else {
            throw LibraryError.message("Couldn’t convert to MP3.")
        }
    }

    private static func lameExecutable() -> URL? {
        var candidates: [URL] = [
            Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/lame", isDirectory: false)
        ]
        if let bundled = Bundle.main.url(forResource: "lame", withExtension: nil) {
            candidates.append(bundled)
        }
        candidates.append(contentsOf: [
            URL(fileURLWithPath: "/opt/homebrew/bin/lame"),
            URL(fileURLWithPath: "/usr/local/bin/lame"),
        ])
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private static func runProcess(executable: URL, arguments: [String]) async throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let stderr = Pipe()
        process.standardOutput = Pipe()
        process.standardError = stderr
        try process.run()
        while process.isRunning {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(50))
        }
        try Task.checkCancellation()
        guard process.terminationStatus == 0 else {
            let message = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw LibraryError.message(
                message?.isEmpty == false
                    ? "Couldn’t convert to MP3. \(message!)"
                    : "Couldn’t convert to MP3."
            )
        }
    }
    #endif

    /// Confirms the converted file has a finite duration and decodable samples.
    static func verifyPlayable(at url: URL) async throws {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else {
            throw LibraryError.message("The converted file isn’t playable.")
        }
        let file = try AVAudioFile(forReading: url)
        guard file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4_096)
        else {
            throw LibraryError.message("The converted file isn’t playable.")
        }
        try file.read(into: buffer)
        guard buffer.frameLength > 0 else {
            throw LibraryError.message("The converted file isn’t playable.")
        }
    }
}
