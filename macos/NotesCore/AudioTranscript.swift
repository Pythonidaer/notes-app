import CryptoKit
import Foundation
import NaturalLanguage

/// A recognized word with its place on the clip's timeline.
struct TranscriptWord: Equatable {
    var text: String
    var start: TimeInterval
    var duration: TimeInterval
}

/// Clip-relative timing attached to a range in the exact stored passage text.
struct TranscriptTimedSpan: Codable, Equatable, Sendable {
    /// Zero-based UTF-16 code-unit offset and length. Both ends must be character boundaries.
    var textOffset: Int
    var textLength: Int
    var start: TimeInterval
    var duration: TimeInterval

    func textRange(in text: String) -> Range<String.Index>? {
        guard textOffset >= 0, textLength > 0, textOffset <= text.utf16.count,
              textLength <= text.utf16.count - textOffset else { return nil }
        let offsets = NSRange(location: textOffset, length: textLength)
        guard let range = Range(offsets, in: text), NSRange(range, in: text) == offsets,
              text.indices.contains(range.lowerBound),
              range.upperBound == text.endIndex || text.indices.contains(range.upperBound) else { return nil }
        return range
    }

    func contains(_ time: TimeInterval) -> Bool {
        time >= start && time < start + duration
    }
}

/// A timestamped run of verbatim text, usually one sentence.
struct TranscriptSegment: Codable, Equatable, Identifiable, Sendable {
    var start: TimeInterval
    var duration: TimeInterval
    var text: String

    var timedSpans: [TranscriptTimedSpan]? = nil

    private enum CodingKeys: String, CodingKey {
        case start, duration, text, timedSpans
    }

    init(start: TimeInterval, duration: TimeInterval, text: String, timedSpans: [TranscriptTimedSpan]? = nil) {
        self.start = start
        self.duration = duration
        self.text = text
        self.timedSpans = timedSpans
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        start = try values.decode(TimeInterval.self, forKey: .start)
        duration = try values.decode(TimeInterval.self, forKey: .duration)
        text = try values.decode(String.self, forKey: .text)
        timedSpans = try? values.decodeIfPresent([TranscriptTimedSpan].self, forKey: .timedSpans)
    }

    var id: TimeInterval { start }

    var isUsable: Bool {
        start.isFinite && duration.isFinite && start >= 0 && duration >= 0
            && (start + duration).isFinite && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Resolves only complete, unambiguous words from supplied timing.
struct TranscriptWordTiming {
    struct Word: Equatable {
        let passageIndex: Int
        let range: NSRange
    }

    private struct Entry {
        let span: TranscriptTimedSpan
        let word: Word?
    }

    private let entries: [Entry]

    init(segments: [TranscriptSegment], locale: Locale) {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(NLLanguage(rawValue: locale.language.languageCode?.identifier ?? "und"))

        entries = segments.enumerated().flatMap { index, segment -> [Entry] in
            guard let spans = segment.timedSpans else { return [] }
            let text = segment.text
            tokenizer.string = text
            let words = tokenizer.tokens(for: text.startIndex..<text.endIndex)
            let padding = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
            return spans.compactMap { span in
                guard span.start.isFinite, span.duration.isFinite, span.duration > 0,
                      span.start >= segment.start, span.start + span.duration <= segment.start + segment.duration,
                      let range = span.textRange(in: text) else { return nil }
                let overlapping = words.filter { $0.overlaps(range) }
                let word: Word?
                if overlapping.count == 1, let token = overlapping.first,
                   range.lowerBound <= token.lowerBound, token.upperBound <= range.upperBound,
                   text[range.lowerBound..<token.lowerBound].unicodeScalars.allSatisfy(padding.contains),
                   text[token.upperBound..<range.upperBound].unicodeScalars.allSatisfy(padding.contains) {
                    word = Word(passageIndex: index, range: NSRange(token, in: text))
                } else {
                    word = nil
                }
                return Entry(span: span, word: word)
            }
        }
    }

    /// Returns the one active word, or nil during gaps and overlapping intervals.
    func word(at time: TimeInterval) -> Word? {
        var active: Entry?
        for entry in entries where entry.span.contains(time) {
            guard active == nil else { return nil }
            active = entry
        }
        return active?.word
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

    /// Captures exactly the bytes of the displayed transcript for a later compare-and-replace.
    static func replacementBytes(
        matching displayed: AudioTranscript, storagePath: String, in root: URL
    ) throws -> Data {
        guard let url = url(forStoragePath: storagePath, in: root),
              url == self.url(forStoragePath: displayed.storagePath, in: root) else {
            throw SavedFileTranscription.Failure.sourceChanged
        }
        let bytes = try Data(contentsOf: url)
        // The cache stores dates at whole-second precision. A result just saved
        // in this window may still have its original subsecond timestamp.
        let persistedDisplay = try decoder.decode(AudioTranscript.self, from: encoder.encode(displayed))
        guard try decoder.decode(AudioTranscript.self, from: bytes) == persistedDisplay else {
            throw SavedFileTranscription.Failure.sourceChanged
        }
        return bytes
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
