import AVFoundation
import Foundation

/// The five synthetic recordings installed into the phone sandbox.
struct PhoneAudioSample {
    var storageName: String
    var displayName: String
    var noteIDs: [String]
    var createdAt: Date
    var isManaged: Bool
    var format: AudioLibraryFormat
    /// Omitted for the bundled MP3, whose duration comes from the file.
    var duration: TimeInterval?

    var fileURL: URL {
        let root = isManaged ? PhoneAudioSamples.managedRoot : PhoneAudioSamples.legacyRoot
        return root.appendingPathComponent(storageName, isDirectory: false)
    }

    func figureHTML() throws -> String {
        let size = try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 else {
            throw LibraryError.message("The sample recording is empty.")
        }
        return PhoneAudioSamples.figureHTML(
            storagePath: storageName,
            fileName: displayName,
            mimeType: format.mimeType,
            sizeBytes: size,
            uploadedAt: createdAt
        )
    }
}

enum PhoneAudioSamples {
    static var managedRoot: URL {
        URL.applicationSupportDirectory.appending(path: "note-audio", directoryHint: .isDirectory)
    }

    static var legacyRoot: URL {
        URL.applicationSupportDirectory.appending(path: "legacy-audio", directoryHint: .isDirectory)
    }

    /// Managed audio first, then the sandbox legacy directory.
    static var roots: [URL] { [managedRoot, legacyRoot] }

    static func transcriptSidecar(forStoragePath storagePath: String) -> URL? {
        guard let name = AudioLocator.storageFileName(in: storagePath) else { return nil }
        return managedRoot
            .appendingPathComponent("transcripts", isDirectory: true)
            .appendingPathComponent("\(name).transcript.json", isDirectory: false)
    }

    /// Writes any sample file that is not already in the sandbox and returns the five descriptions.
    static func installMissingFiles(now: Date = .now) throws -> [PhoneAudioSample] {
        let samples = makeSamples(now: now)
        for sample in samples {
            let root = sample.isManaged ? managedRoot : legacyRoot
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            guard !FileManager.default.fileExists(atPath: sample.fileURL.path) else { continue }
            if sample.format == .mp3 {
                guard let bundled = Bundle.main.url(forResource: "shared-callback", withExtension: "mp3") else {
                    throw LibraryError.message("The sample recording is missing.")
                }
                try FileManager.default.copyItem(at: bundled, to: sample.fileURL)
            } else if let duration = sample.duration {
                try writeTone(to: sample.fileURL, seconds: duration, format: sample.format)
            }
            try FileManager.default.setAttributes([.creationDate: sample.createdAt], ofItemAtPath: sample.fileURL.path)
        }
        return samples
    }

    static func figureHTML(
        storagePath: String,
        fileName: String,
        mimeType: String,
        sizeBytes: Int,
        uploadedAt: Date
    ) -> String {
        let attributes = [
            ("class", "nn-audio-embed"),
            ("data-nn-storage-path", storagePath),
            ("data-nn-file-name", fileName),
            ("data-nn-mime-type", mimeType),
            ("data-nn-size-bytes", String(sizeBytes)),
            ("data-nn-uploaded-at", timestamp(uploadedAt)),
        ]
            .map { "\($0.0)=\"\(escaped($0.1))\"" }
            .joined(separator: " ")
        return "<figure \(attributes)><figcaption class=\"nn-audio-caption\">\(escaped(fileName))</figcaption></figure>"
    }

    private static func makeSamples(now: Date) -> [PhoneAudioSample] {
        [
            PhoneAudioSample(
                storageName: "shared-callback.mp3",
                displayName: "Shared callback",
                noteIDs: ["field-notes", "opening-lines"],
                createdAt: date(daysAgo: 0, hour: 16, minute: 44, now: now),
                isManaged: true,
                format: .mp3,
                duration: nil
            ),
            PhoneAudioSample(
                storageName: "studio-room.m4a",
                displayName: "Studio room",
                noteIDs: ["studio-check"],
                createdAt: date(daysAgo: 4, hour: 11, minute: 5, now: now),
                isManaged: true,
                format: .m4a,
                duration: 3
            ),
            PhoneAudioSample(
                storageName: "unattached-audio.wav",
                displayName: "Unattached audio",
                noteIDs: [],
                createdAt: date(daysAgo: 10, hour: 9, minute: 8, now: now),
                isManaged: true,
                format: .wav,
                duration: 4
            ),
            PhoneAudioSample(
                storageName: "legacy-kept.wav",
                displayName: "Legacy tone",
                noteIDs: ["weekend"],
                createdAt: date(daysAgo: 2, hour: 9, minute: 43, now: now),
                isManaged: false,
                format: .wav,
                duration: 7
            ),
            PhoneAudioSample(
                storageName: "legacy-unused.m4a",
                displayName: "Unused legacy",
                noteIDs: [],
                createdAt: date(daysAgo: 0, hour: 16, minute: 44, yearOffset: 1, now: now),
                isManaged: false,
                format: .m4a,
                duration: 2
            ),
        ]
    }

    private static func date(daysAgo: Int, hour: Int, minute: Int, yearOffset: Int = 0, now: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let shifted = calendar.date(byAdding: .day, value: -daysAgo, to: now) ?? now
        var parts = calendar.dateComponents([.year, .month, .day], from: shifted)
        if let year = parts.year {
            parts.year = year - yearOffset
        }
        parts.hour = hour
        parts.minute = minute
        parts.second = 0
        return calendar.date(from: parts) ?? shifted
    }

    private static func writeTone(to url: URL, seconds: TimeInterval, format: AudioLibraryFormat) throws {
        let sampleRate: Double = format == .m4a ? 44_100 : 16_000
        let settings = toneSettings(format: format, sampleRate: sampleRate)
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let rate = file.processingFormat.sampleRate
        var remaining = AVAudioFrameCount((seconds * rate).rounded())
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8_192) else {
            throw LibraryError.message("The sample recording could not be created.")
        }
        var phase = 0.0
        while remaining > 0 {
            let count = min(remaining, 8_192)
            buffer.frameLength = count
            let step = 2 * Double.pi * 440 / rate
            if let samples = buffer.floatChannelData?[0] {
                for index in 0..<Int(count) {
                    samples[index] = Float(sin(phase) * 0.2)
                    phase += step
                }
            } else if let samples = buffer.int16ChannelData?[0] {
                for index in 0..<Int(count) {
                    samples[index] = Int16(sin(phase) * 6_000)
                    phase += step
                }
            } else {
                throw LibraryError.message("The sample recording could not be created.")
            }
            try file.write(from: buffer)
            remaining -= count
        }
    }

    private static func toneSettings(format: AudioLibraryFormat, sampleRate: Double) -> [String: Any] {
        switch format {
        case .wav:
            return [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
        case .m4a:
            return [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64_000,
            ]
        case .mp3:
            return [:]
        }
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private static func escaped(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

enum PhoneAudioCreatedDate {
    /// Today, the current year, or another year, matching the Audio list.
    static func text(for date: Date?, now: Date = .now, calendar: Calendar = .current) -> String {
        guard let date else { return "—" }
        let time = date.formatted(.dateTime.hour().minute())
        if calendar.isDateInToday(date) {
            return "Today at \(time)"
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let day = sameYear
            ? date.formatted(.dateTime.month(.abbreviated).day())
            : date.formatted(.dateTime.month(.abbreviated).day().year())
        return "\(day) at \(time)"
    }
}
