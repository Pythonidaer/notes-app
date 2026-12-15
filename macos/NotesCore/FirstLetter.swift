import Foundation

enum FirstLetterDifficulty: String, CaseIterable, Identifiable {
    case easy = "Easy"
    case medium = "Medium"
    case hard = "Hard"

    var id: Self { self }

    var harder: Self? {
        switch self {
        case .easy: .medium
        case .medium: .hard
        case .hard: nil
        }
    }
}

struct FirstLetterSource {
    static let tokenizationVersion = 1

    struct Part: Identifiable {
        let id: Int
        let text: String
        let answerIndex: Int?
        let wordRange: Range<Int>?
        let wordIndexInParagraph: Int?

        /// Keeps sentence punctuation separate from the entire lexical word, including its connectors.
        var wordSegments: (prefix: Substring, word: Substring, suffix: Substring)? {
            guard let wordRange else { return nil }
            return (text.prefix(wordRange.lowerBound),
                    text.dropFirst(wordRange.lowerBound).prefix(wordRange.count),
                    text.suffix(text.count - wordRange.upperBound))
        }
    }

    let title: String
    let body: String
    let paragraphs: [[Part]]
    let initials: [Character]

    init(title: String, body: String) {
        self.title = title
        self.body = body
        var initials: [Character] = []
        var partID = 0
        paragraphs = body.components(separatedBy: "\n").map { paragraph in
            var parts: [Part] = []
            let firstAnswerIndex = initials.count
            let characters = Array(paragraph)
            var start = 0
            while start < characters.count {
                var wordStart = start
                while wordStart < characters.count, !characters[wordStart].isWhitespace,
                      !Self.isAnswer(characters[wordStart]) {
                    wordStart += 1
                }
                var end = max(wordStart, start + 1)
                var answerIndex: Int?
                var wordRange: Range<Int>?
                if wordStart < characters.count, Self.isAnswer(characters[wordStart]) {
                    end = wordStart + 1
                    while end < characters.count {
                        let character = characters[end]
                        if Self.isAnswer(character) {
                            end += 1
                        } else if end + 1 < characters.count,
                                  Self.joinsWord(character, between: characters[end - 1], and: characters[end + 1]) {
                            end += 2
                        } else {
                            break
                        }
                    }
                    wordRange = (wordStart - start)..<(end - start)
                    answerIndex = initials.count
                    initials.append(characters[wordStart])
                    while end < characters.count, !characters[end].isWhitespace, !Self.isAnswer(characters[end]) {
                        end += 1
                    }
                }
                parts.append(Part(id: partID, text: String(characters[start..<end]),
                                  answerIndex: answerIndex, wordRange: wordRange,
                                  wordIndexInParagraph: answerIndex.map { $0 - firstAnswerIndex }))
                partID += 1
                start = end
            }
            return parts
        }
        self.initials = initials
    }

    static func isAnswer(_ character: Character) -> Bool {
        character.isLetter || isDecimalDigit(character)
    }

    private static func isDecimalDigit(_ character: Character) -> Bool {
        character.unicodeScalars.count == 1 && character.unicodeScalars.first?.properties.numericType == .decimal
    }

    private static func joinsWord(_ character: Character, between previous: Character, and next: Character) -> Bool {
        if ["'", "’", "-", "‐", "‑"].contains(character) { return isAnswer(next) }
        return [".", ",", "٫", "٬"].contains(character) && isDecimalDigit(previous) && isDecimalDigit(next)
    }
}

struct FirstLetterScore: Codable, Equatable {
    let correct: Int
    let total: Int

    var isValid: Bool { total > 0 && correct >= 0 && correct <= total }
    var isPerfect: Bool { isValid && correct == total }
    var fraction: Double { isValid ? Double(correct) / Double(total) : 0 }

    var percentage: Int {
        guard isValid else { return 0 }
        if isPerfect { return 100 }
        let (quotient, remainder) = total.dividingFullWidth(correct.multipliedFullWidth(by: 100))
        return min(99, quotient + (remainder >= total - remainder ? 1 : 0))
    }

    var recallLabel: String {
        switch percentage {
        case 100: "Perfect recall"
        case 90...99: "Nearly mastered"
        case 60...89: "Almost there"
        default: "Needs more practice"
        }
    }

    func exceeds(_ other: FirstLetterScore) -> Bool {
        let left = correct.multipliedFullWidth(by: other.total)
        let right = other.correct.multipliedFullWidth(by: total)
        return (left.high, left.low) > (right.high, right.low)
    }
}

struct FirstLetterAttempt {
    enum WordState: Equatable {
        case visible
        case masked
        case answered(correct: Bool)
    }

    let source: FirstLetterSource
    let difficulty: FirstLetterDifficulty
    private(set) var answers: [Bool] = []
    private(set) var correctCount = 0

    var isComplete: Bool { !source.initials.isEmpty && answers.count == source.initials.count }
    var progress: Double { source.initials.isEmpty ? 0 : Double(answers.count) / Double(source.initials.count) }
    var score: FirstLetterScore { FirstLetterScore(correct: correctCount, total: source.initials.count) }

    var nextDifficulty: FirstLetterDifficulty? {
        isComplete ? difficulty.harder : nil
    }

    init(source: FirstLetterSource, difficulty: FirstLetterDifficulty = .easy) {
        self.source = source
        self.difficulty = difficulty
    }

    /// Gives the display state without exposing an unanswered word's initial.
    func wordState(for part: FirstLetterSource.Part) -> WordState {
        guard let index = part.answerIndex, let paragraphIndex = part.wordIndexInParagraph else { return .visible }
        if answers.indices.contains(index) { return .answered(correct: answers[index]) }
        switch difficulty {
        case .easy: return .visible
        case .medium: return paragraphIndex.isMultiple(of: 2) ? .visible : .masked
        case .hard: return .masked
        }
    }

    /// Consumes one committed answer grapheme when a word remains.
    mutating func submit(_ text: String) {
        guard text.count == 1, let answer = text.first, FirstLetterSource.isAnswer(answer),
              answers.count < source.initials.count else { return }
        let expected = source.initials[answers.count]
        let matches = Self.folded(answer) == Self.folded(expected)
        answers.append(matches)
        if matches { correctCount += 1 }
    }

    private static func folded(_ character: Character) -> String {
        String(character).precomposedStringWithCanonicalMapping.folding(
            options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX")
        )
    }
}

struct PracticeEditorCapture: Decodable {
    let status: String
    let generation: Int?
    let documentRevision: Int?
    let title: String?
    let html: String?
}

/// The title and HTML captured for one practice attempt.
struct FirstLetterDocument: Equatable {
    let title: String
    let html: String
}
