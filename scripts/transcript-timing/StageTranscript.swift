import AVFoundation
import Foundation
import NaturalLanguage
import Speech

/// Read-only inspection and modern-only recognition into a caller-owned staging directory.
@main
enum StageTranscript {
    struct Coverage: Codable {
        let duration: Double
        let textWords: Int
        let timedWords: Int
        let passageWindows: [Int]
        let timedWindows: [Int]
        let timedPassages: Int
        let passageCount: Int

        var adequate: Bool {
            textWords > 0 && timedWords >= (duration < 10 ? min(3, textWords) : 3)
                && Double(timedWords) / Double(textWords) >= 0.8
                && Set(passageWindows).subtracting(timedWindows).isEmpty
        }
    }

    static func coverage(_ transcript: AudioTranscript, duration: Double) -> Coverage {
        let locale = Locale(identifier: transcript.localeIdentifier)
        let timing = TranscriptWordTiming(segments: transcript.segments, locale: locale)
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(NLLanguage(rawValue: locale.language.languageCode?.identifier ?? "und"))
        var words = 0
        var timedWords = 0
        var passageWindows: Set<Int> = []
        var timedWindows: Set<Int> = []
        var timedPassages = 0
        for (index, passage) in transcript.segments.enumerated() {
            tokenizer.string = passage.text
            let tokens = tokenizer.tokens(for: passage.text.startIndex..<passage.text.endIndex)
            words += tokens.count
            guard passage.start < duration else { continue }
            // Compare where recognized text occurs across the clip, allowing long silences.
            let windowLength = max(10, duration / 20)
            passageWindows.insert(Int(passage.start / windowLength))
            var ranges: Set<NSRange> = []
            for span in passage.timedSpans ?? [] {
                let midpoint = span.start + span.duration / 2
                guard midpoint >= 0, midpoint < duration,
                      let word = timing.word(at: midpoint), word.passageIndex == index,
                      let spanRange = span.textRange(in: passage.text),
                      NSIntersectionRange(word.range, NSRange(spanRange, in: passage.text)) == word.range
                else { continue }
                ranges.insert(word.range)
                timedWindows.insert(Int(passage.start / windowLength))
            }
            timedWords += ranges.count
            if !ranges.isEmpty { timedPassages += 1 }
        }
        return Coverage(duration: duration, textWords: words, timedWords: timedWords,
                        passageWindows: passageWindows.sorted(), timedWindows: timedWindows.sorted(),
                        timedPassages: timedPassages, passageCount: transcript.segments.count)
    }

    static func main() async {
        do {
            try await run(Array(CommandLine.arguments.dropFirst()))
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func run(_ args: [String]) async throws {
        guard args.count == 3 || args.count == 5 else { throw LibraryError.message("Invalid staging arguments.") }
        let source = URL(fileURLWithPath: args[1])
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0,
              try await !asset.loadTracks(withMediaType: .audio).isEmpty else {
            throw SavedFileTranscription.Failure.unsupportedAudioFormat
        }

        let transcript: AudioTranscript
        switch args[0] {
        case "inspect" where args.count == 3:
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            transcript = try decoder.decode(AudioTranscript.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
            guard transcript.isUsable, try await SavedFileTranscription.hashSource(fileAt: source) == transcript.sourceHash
            else { throw LibraryError.message("The sidecar is invalid or belongs to different audio.") }
        case "stage" where args.count == 5:
            guard #available(macOS 26, *), SpeechTranscriber.isAvailable,
                  let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: args[3]))
            else {
                FileHandle.standardError.write(Data("Modern on-device recognition is unsupported for this locale.\n".utf8))
                exit(3)
            }
            transcript = try await SavedFileTranscription.transcript(
                fileAt: source, storagePath: args[2], cacheRoot: nil
            ) { url in
                try await ModernFileTranscriber.recognize(fileAt: url, supportedLocale: locale)
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(transcript).write(to: URL(fileURLWithPath: args[4]), options: .withoutOverwriting)
        default:
            throw LibraryError.message("Invalid staging command.")
        }
        let report = coverage(transcript, duration: duration)
        struct Result: Encodable {
            let coverage: Coverage
            let adequate: Bool
        }
        print(String(decoding: try JSONEncoder().encode(Result(coverage: report, adequate: report.adequate)), as: UTF8.self))
    }
}
