import CryptoKit
import Foundation

/// A recognized word with its place on the clip's timeline.
struct TranscriptWord: Equatable {
    var text: String
    var start: TimeInterval
    var duration: TimeInterval
}

/// A timestamped run of verbatim text, usually one sentence.
struct TranscriptSegment: Codable, Equatable, Identifiable, Sendable {
    var start: TimeInterval
    var duration: TimeInterval
    var text: String

    var id: TimeInterval { start }

    var isUsable: Bool {
        start.isFinite && duration.isFinite && start >= 0 && duration >= 0
            && (start + duration).isFinite && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// The verbatim transcript of one audio file. Formatting is never applied here.
struct AudioTranscript: Codable, Equatable {
    var storagePath: String
    /// SHA-256 of the audio when it was transcribed. A different hash means the transcript is stale.
    var sourceHash: String
    var localeIdentifier: String
    var engine: String
    var createdAt: Date
    var segments: [TranscriptSegment]

    var isUsable: Bool { !segments.isEmpty && segments.allSatisfy(\.isUsable) }

    struct SidebarRow: Identifiable {
        let id: Int
        let segment: TranscriptSegment
    }

    /// Rows in stored order. Their identities are local to this immutable display snapshot.
    /// - Complexity: O(n) in the number of passages.
    var sidebarRows: [SidebarRow] {
        segments.enumerated().map { SidebarRow(id: $0.offset, segment: $0.element) }
    }

    /// Every segment's text as one passage.
    var text: String {
        segments.map(\.text).joined(separator: " ")
    }

    /// Groups words into segments that end at sentence punctuation or a pause longer than `pause`.
    static func segments(from words: [TranscriptWord], pause: TimeInterval = 1.5) -> [TranscriptSegment] {
        var segments: [TranscriptSegment] = []
        var current: [TranscriptWord] = []

        func close() {
            guard let first = current.first, let last = current.last else { return }
            let text = current.map(\.text).joined(separator: " ")
            segments.append(TranscriptSegment(
                start: first.start,
                duration: last.start + last.duration - first.start,
                text: text
            ))
            current = []
        }

        for word in words where !word.text.trimmingCharacters(in: .whitespaces).isEmpty {
            if let last = current.last, word.start - (last.start + last.duration) > pause {
                close()
            }
            current.append(word)
            if let end = word.text.last, ".?!".contains(end) {
                close()
            }
        }
        close()
        return segments
    }

    static func sourceHash(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Transcripts saved beside the app-owned audio, one JSON file per clip.
///
/// Imported clips are read-only, so their transcripts also live in the app-owned folder.
enum TranscriptStorage {
    static func url(forStoragePath storagePath: String, in root: URL) -> URL? {
        let unescaped = AudioLocator.unescape(storagePath)
        guard let name = unescaped.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init),
              AudioLocator.isFileName(name)
        else {
            return nil
        }
        return root
            .appendingPathComponent("transcripts", isDirectory: true)
            .appendingPathComponent("\(name).transcript.json", isDirectory: false)
    }

    /// The saved transcript, if one exists and was made from audio with `sourceHash`.
    static func transcript(forStoragePath storagePath: String, sourceHash: String, in root: URL) -> AudioTranscript? {
        guard let url = url(forStoragePath: storagePath, in: root),
              let data = try? Data(contentsOf: url),
              let transcript = try? decoder.decode(AudioTranscript.self, from: data),
              transcript.sourceHash == sourceHash, transcript.isUsable
        else {
            return nil
        }
        return transcript
    }

    /// Saves a completed transcript unless an existing sidecar already matches the source.
    static func saveIfNeeded(_ completed: AudioTranscript, in root: URL) throws -> AudioTranscript {
        if let existing = transcript(forStoragePath: completed.storagePath, sourceHash: completed.sourceHash, in: root) {
            return existing
        }
        guard completed.isUsable else { throw SavedFileTranscription.Failure.emptyFinalResult }
        try save(completed, in: root)
        return completed
    }

    static func checkReplacement(at url: URL?, previousBytes: Data) throws {
        guard let url, try Data(contentsOf: url) == previousBytes else {
            throw LibraryError.message("The saved transcript changed. Reopen the audio card before trying again.")
        }
    }

    /// Atomically replaces the sidecar the caller explicitly agreed to replace.
    static func replace(_ transcript: AudioTranscript, in root: URL, previousBytes: Data) throws {
        guard transcript.isUsable else { throw SavedFileTranscription.Failure.emptyFinalResult }
        try checkReplacement(at: url(forStoragePath: transcript.storagePath, in: root), previousBytes: previousBytes)
        try save(transcript, in: root)
    }

    /// Writes `transcript` atomically, replacing an earlier transcript of the same clip.
    static func save(_ transcript: AudioTranscript, in root: URL) throws {
        guard let url = url(forStoragePath: transcript.storagePath, in: root) else {
            throw AudioPathError.invalid
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try encoder.encode(transcript).write(to: url, options: .atomic)
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
