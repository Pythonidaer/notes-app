import Foundation

/// Where a recording is in its life. Repeated Done from `finalizing` or `idle` does nothing.
enum VoiceRecorderPhase: Equatable {
    case idle
    case requestingPermission
    case recording
    case paused
    case finalizing
    case failed(VoiceRecorderFailure)

    /// Capture has started and not yet been finalized or discarded.
    var hasCapture: Bool {
        self == .recording || self == .paused
    }
}

enum VoiceRecorderFailure: Equatable {
    case permissionDenied
    case inputUnavailable
    case diskFull
    case interrupted
    case unreadable(String)

    var message: String {
        switch self {
        case .permissionDenied:
            "Notes can't use the microphone. Turn it on in System Settings › Privacy & Security › Microphone."
        case .inputUnavailable:
            "No microphone is available."
        case .diskFull:
            "There isn't enough disk space to keep recording."
        case .interrupted:
            "The recording stopped unexpectedly. Audio captured before it stopped was kept when possible."
        case .unreadable(let detail):
            detail
        }
    }
}

/// A finished audio file in managed storage, ready to embed in a note.
struct RecordedAudio: Equatable, Encodable {
    /// The managed file name, such as `3f1c….m4a`. New recordings never contain a folder.
    var storagePath: String
    var fileName: String
    var mimeType: String
    var sizeBytes: Int
    /// ISO 8601, matching the imported `data-nn-uploaded-at` values.
    var uploadedAt: String

    static let defaultName = "New Recording"

    init(storagePath: String, fileName: String, mimeType: String, sizeBytes: Int, uploadedAt: Date) {
        self.storagePath = storagePath
        self.fileName = fileName
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.uploadedAt = Self.timestamp(uploadedAt)
    }

    /// The same figure the editor writes, for a note that is not open in the editor.
    var figureHTML: String {
        let attributes = [
            ("class", "nn-audio-embed"),
            ("data-nn-storage-path", storagePath),
            ("data-nn-file-name", fileName),
            ("data-nn-mime-type", mimeType),
            ("data-nn-size-bytes", String(sizeBytes)),
            ("data-nn-uploaded-at", uploadedAt),
        ]
            .map { "\($0.0)=\"\(Self.escaped($0.1))\"" }
            .joined(separator: " ")
        return "<figure \(attributes)><figcaption class=\"nn-audio-caption\">\(Self.escaped(fileName))</figcaption></figure>"
    }

    static func timestamp(_ date: Date) -> String {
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

/// New recordings in the app-owned audio folder. Capture writes a hidden staging file;
/// finishing renames it to a UUID name so a half-written file is never embedded.
enum RecordingStorage {
    static let fileExtension = "m4a"
    static let mimeType = "audio/mp4"
    private static let stagingPrefix = ".recording-"

    static func makeStagingURL(in root: URL) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let name = "\(stagingPrefix)\(UUID().uuidString.lowercased()).\(fileExtension)"
        return root.appendingPathComponent(name, isDirectory: false)
    }

    /// Moves a finished staging file to its managed name and describes it for the note.
    ///
    /// Throws when the file is missing or empty; the staging file is left in place for recovery.
    static func finalize(
        stagingURL: URL,
        in root: URL,
        named fileName: String,
        recordedAt: Date
    ) throws -> RecordedAudio {
        let values = try stagingURL.resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize, size > 0 else {
            throw VoiceRecorderError.emptyRecording
        }
        let storagePath = "\(UUID().uuidString.lowercased()).\(fileExtension)"
        let destination = root.appendingPathComponent(storagePath, isDirectory: false)
        try FileManager.default.moveItem(at: stagingURL, to: destination)
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        return RecordedAudio(
            storagePath: storagePath,
            fileName: trimmed.isEmpty ? RecordedAudio.defaultName : trimmed,
            mimeType: mimeType,
            sizeBytes: size,
            uploadedAt: recordedAt
        )
    }

    /// Staging files left by a recording that never finished, oldest first.
    static func abandonedStagingFiles(in root: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names
            .filter { $0.hasPrefix(stagingPrefix) }
            .sorted()
            .map { root.appendingPathComponent($0, isDirectory: false) }
    }
}

enum VoiceRecorderError: LocalizedError, Equatable {
    case emptyRecording

    var errorDescription: String? {
        switch self {
        case .emptyRecording:
            "The recording has no audio."
        }
    }
}

/// One waveform bar: loudness from 0 to 1 at a point on the clip's timeline.
struct LevelSample: Equatable {
    var time: TimeInterval
    var level: Float
}

enum AudioLevel {
    /// Maps RMS amplitude to a bar height from 0 to 1. Room noise stays near zero and speech peaks near one.
    static func normalized(rms: Float, floorDecibels: Float = -55) -> Float {
        guard rms > 0 else { return 0 }
        let decibels = 20 * log10(rms)
        let linear = max(0, min(1, (decibels - floorDecibels) / -floorDecibels))
        return linear * linear
    }

    /// Index range of `samples` (sorted by time) that fall between `start` and `end`.
    static func visibleRange(of samples: [LevelSample], from start: TimeInterval, to end: TimeInterval) -> Range<Int> {
        func firstIndex(atOrAfter time: TimeInterval) -> Int {
            var low = 0
            var high = samples.count
            while low < high {
                let mid = (low + high) / 2
                if samples[mid].time < time { low = mid + 1 } else { high = mid }
            }
            return low
        }
        let lower = firstIndex(atOrAfter: start)
        let upper = max(lower, firstIndex(atOrAfter: end))
        return lower..<upper
    }
}

enum AudioTimeFormat {
    /// The recorder's large clock: `01:05.42`, or `1:01:05.42` past an hour.
    static func clock(_ seconds: TimeInterval) -> String {
        let hundredths = Int((max(0, seconds) * 100).rounded(.down))
        let fraction = hundredths % 100
        let whole = hundredths / 100
        let hours = whole / 3600
        let minutes = (whole % 3600) / 60
        let secs = whole % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d.%02d", hours, minutes, secs, fraction)
        }
        return String(format: "%02d:%02d.%02d", minutes, secs, fraction)
    }

    /// The small header time and waveform ticks: `00:07`, `12:30`, `1:02:03`.
    static func short(_ seconds: TimeInterval) -> String {
        let whole = Int(max(0, seconds).rounded(.down))
        let hours = whole / 3600
        let minutes = (whole % 3600) / 60
        let secs = whole % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}
