import CryptoKit
import Darwin
import Foundation

struct FirstLetterRevision: Codable, Equatable {
    let sourceHash: String
    let extractionVersion: Int
    let tokenizationVersion: Int

    init(body: String) {
        sourceHash = Self.digest(body.precomposedStringWithCanonicalMapping)
        extractionVersion = ReadingHTML.practiceExtractionVersion
        tokenizationVersion = FirstLetterSource.tokenizationVersion
    }

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct FirstLetterBest: Codable, Equatable {
    var version = 1
    let score: FirstLetterScore
    let revision: FirstLetterRevision
}

/// Serializes the read, comparison and atomic replacement across all practice windows.
actor FirstLetterResults {
    struct Location {
        let directory: URL
        let file: URL

        func checkFile() throws -> Bool {
            guard let info = try FirstLetterResults.entry(at: file) else { return false }
            guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1 else {
                throw LibraryError.message("The practice result is not a regular library file.")
            }
            return true
        }
    }

    /// The Mac library root must be a real directory all the way from `/`.
    /// The phone container may hide or link an ancestor, so it checks Application Support directly.
    enum Root: Sendable {
        case library
        case phoneContainer
    }

    private let practiceDirectory: @Sendable () throws -> URL
    private let root: Root
    private let write: @Sendable (Data, URL) throws -> Void

    init(practiceDirectory: @escaping @Sendable () throws -> URL,
         root: Root = .library,
         write: @escaping @Sendable (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) {
        self.practiceDirectory = practiceDirectory
        self.root = root
        self.write = write
    }

    func best(forNoteID noteID: String) throws -> FirstLetterBest? {
        try read(at: location(forNoteID: noteID))
    }

    /// Calls onWrite only when the completed result needs a disk write.
    func save(_ result: FirstLetterBest, forNoteID noteID: String,
              onWrite: @Sendable () -> Void = {}) throws -> FirstLetterBest {
        guard result.score.isValid, result.version == 1 else {
            throw LibraryError.message("The practice result is invalid.")
        }
        let location = try location(forNoteID: noteID)
        if let best = try read(at: location), !result.score.exceeds(best.score) { return best }
        onWrite()
        if try Self.entry(at: location.directory) == nil {
            try FileManager.default.createDirectory(at: location.directory, withIntermediateDirectories: false)
        }
        try Self.checkResultsDirectory(location.directory)
        _ = try location.checkFile()
        try write(JSONEncoder().encode(result), location.file)
        return result
    }

    private func location(forNoteID noteID: String) throws -> Location {
        let directory = try practiceDirectory()
        switch root {
        case .library:
            try Self.checkLibraryRoot(directory.deletingLastPathComponent())
        case .phoneContainer:
            try Self.checkPhoneContainer(directory)
        }
        if try Self.entry(at: directory) != nil { try Self.checkResultsDirectory(directory) }
        let file = directory.appendingPathComponent(FirstLetterRevision.digest(noteID) + ".json")
        return Location(directory: directory, file: file)
    }

    /// Accepts Application Support/practice in the app container.
    /// A linked ancestor is allowed. A linked results file is still rejected.
    private static func checkPhoneContainer(_ directory: URL) throws {
        let support = directory.deletingLastPathComponent()
        guard directory.isFileURL, directory.path.hasPrefix("/"),
              !directory.pathComponents.contains("."), !directory.pathComponents.contains(".."),
              directory.lastPathComponent == "practice",
              support.lastPathComponent == "Application Support" else {
            throw LibraryError.message("The practice library path is invalid.")
        }
        guard let info = try entry(at: support), info.st_mode & S_IFMT == S_IFDIR else {
            throw LibraryError.message("The practice library path is missing or linked.")
        }
    }

    /// Checks ancestors without following links. Only the results directory may be created.
    private static func checkLibraryRoot(_ root: URL) throws {
        guard root.isFileURL, root.path.hasPrefix("/"),
              !root.pathComponents.contains("."), !root.pathComponents.contains("..") else {
            throw LibraryError.message("The practice library path is invalid.")
        }
        var current = URL(fileURLWithPath: "/", isDirectory: true)
        for component in root.pathComponents.dropFirst() {
            current.appendPathComponent(component, isDirectory: true)
            guard let info = try entry(at: current), info.st_mode & S_IFMT == S_IFDIR else {
                throw LibraryError.message("The practice library path is missing or linked.")
            }
        }
    }

    private static func checkResultsDirectory(_ directory: URL) throws {
        guard let info = try entry(at: directory), info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == getuid() else {
            throw LibraryError.message("The practice results directory is linked or invalid.")
        }
    }

    private static func entry(at url: URL) throws -> stat? {
        var info = stat()
        if lstat(url.path, &info) == 0 { return info }
        if errno == ENOENT { return nil }
        throw LibraryError.message("Practice could not inspect \(url.lastPathComponent).")
    }

    private func read(at location: Location) throws -> FirstLetterBest? {
        guard try location.checkFile() else { return nil }
        let result = try JSONDecoder().decode(FirstLetterBest.self, from: Data(contentsOf: location.file))
        guard result.version == 1, result.score.isValid else {
            throw LibraryError.message("The saved practice result is invalid.")
        }
        return result
    }
}
