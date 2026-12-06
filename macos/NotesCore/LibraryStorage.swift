import Foundation
#if NOTES_DEV
import Security
#endif

/// The database, writable audio, and ordered playback roots for one library.
struct LibraryStorage {
    let database: URL
    let managedAudio: URL
    let audioRoots: [URL]

    /// The practice sidecar directory beside this library's database.
    var practiceResultsDirectory: URL {
        database.deletingLastPathComponent().appendingPathComponent("practice", isDirectory: true)
    }

    static func current() throws -> LibraryStorage {
        #if NOTES_DEV
        try DevelopmentLibrary.runtime().validatedStorage()
        #elseif NOTES_DEV_TESTS
        throw LibraryError.message("Isolated tests must supply a disposable library.")
        #else
        LibraryStorage(
            database: LibraryDatabase.libraryURL,
            managedAudio: AudioLocator.copyRoot,
            audioRoots: [AudioLocator.copyRoot, AudioLocator.audioRoot]
        )
        #endif
    }
}

#if NOTES_DEV || NOTES_DEV_TESTS
import Darwin

/// A fixture library inside a trusted directory. Runtime callers use the app's own sandbox container.
struct DevelopmentLibrary {
    static let bundleIdentifier = "com.pythonidaer.notes.swift.dev"
    static let markerName = ".notes-dev-fixture"
    static let marker = Data("Notes Dev synthetic library v1\n".utf8)
    private static let selectionFileName = ".notes-dev-selected-fixture"

    let directory: URL

    var root: URL { directory.appendingPathComponent("fixture", isDirectory: true) }

    var storage: LibraryStorage {
        let managed = root.appendingPathComponent("note-audio", isDirectory: true)
        let legacy = root.appendingPathComponent("legacy-audio", isDirectory: true)
        return LibraryStorage(
            database: root.appendingPathComponent("notes.sqlite"),
            managedAudio: managed,
            audioRoots: [managed, legacy]
        )
    }

    #if NOTES_DEV
    private static let runtimeLibrary = Result { try resolveRuntime() }

    static func runtime() throws -> DevelopmentLibrary {
        try runtimeLibrary.get()
    }

    private static func resolveRuntime() throws -> DevelopmentLibrary {
        guard Bundle.main.bundleIdentifier == bundleIdentifier,
              let task = SecTaskCreateFromSelf(nil),
              SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil) as? Bool == true,
              SecTaskCopyValueForEntitlement(task, "com.apple.security.network.client" as CFString, nil) as? Bool == true,
              SecTaskCopyValueForEntitlement(
                task, "com.apple.security.temporary-exception.files.absolute-path.read-only" as CFString, nil
              ) == nil,
              SecTaskCopyValueForEntitlement(
                task, "com.apple.security.temporary-exception.files.absolute-path.read-write" as CFString, nil
              ) == nil,
              let user = getpwuid(getuid()) else {
            throw error("Notes Dev requires its own app bundle and sandbox container.")
        }
        let home = URL(fileURLWithPath: String(cString: user.pointee.pw_dir), isDirectory: true)
            .resolvingSymlinksInPath()
        let container = home.appendingPathComponent("Library/Containers/\(bundleIdentifier)/Data", isDirectory: true)
        guard URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).standardizedFileURL.path == container.path else {
            throw error("Notes Dev must run inside its own macOS App Sandbox container.")
        }
        let support = container.appendingPathComponent("Library/Application Support", isDirectory: true)
        let arguments = CommandLine.arguments
        let selections = arguments.indices.filter { arguments[$0] == "--dev-fixture" }
        var name: String?
        if let index = selections.first {
            guard selections.count == 1, arguments.indices.contains(index + 1) else {
                throw error("Specify one Notes Dev fixture directory name.")
            }
            name = arguments[index + 1]
        }
        let maintenance = ["--seed-dev-library", "--reset-dev-library", "--update-dev-library"]
            .contains(arguments.dropFirst().first ?? "")
        return try selectedLibrary(in: support, explicitName: name, reuseSelection: !maintenance)
    }
    #endif

    /// Resolves one fixture name inside Application Support. A malformed saved choice is an error.
    static func selectedLibrary(in support: URL, explicitName: String? = nil,
                                reuseSelection: Bool = true) throws -> DevelopmentLibrary {
        let selection = support.appendingPathComponent(selectionFileName)
        let name: String
        if let explicitName {
            name = explicitName
        } else if reuseSelection, try entry(at: support) != nil {
            try checkDirectory(support)
            name = try validateSelectionFile(selection)
                ? String(contentsOf: selection, encoding: .utf8) : "Notes Dev"
        } else {
            name = "Notes Dev"
        }
        guard !name.isEmpty, !name.hasPrefix("."), !name.hasPrefix("-"), !name.contains("/"),
              name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw error("Use a fixture directory name inside Notes Dev Application Support.")
        }
        return DevelopmentLibrary(directory: support.appendingPathComponent(name, isDirectory: true))
    }

    /// Records the validated choice for the next GUI launch. Call with the GUI lock held.
    func rememberSelection() throws {
        let storage = try validatedStorage()
        _ = try LibraryDatabase.open(file: storage.database, readOnly: true).loadLibrarySnapshot()
        let selection = directory.deletingLastPathComponent().appendingPathComponent(Self.selectionFileName)
        _ = try Self.validateSelectionFile(selection)
        try Data(directory.lastPathComponent.utf8).write(to: selection, options: .atomic)
    }

    private static func validateSelectionFile(_ url: URL) throws -> Bool {
        guard let info = try entry(at: url) else { return false }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1 else {
            throw error("Notes Dev refused an invalid saved fixture selection.")
        }
        return true
    }

    /// Checks existing ancestors without resolving symlinks and optionally creates missing directories.
    static func checkDirectory(_ url: URL, create: Bool = false) throws {
        // macOS temporary directories commonly begin with /var, a system symlink.
        // Callers use canonical roots so no development ancestor needs symlink traversal.
        guard url.isFileURL, url.path.hasPrefix("/"),
              !url.pathComponents.contains("."), !url.pathComponents.contains("..") else {
            throw error("Invalid Notes Dev directory.")
        }
        var current = URL(fileURLWithPath: "/", isDirectory: true)
        for component in url.pathComponents.dropFirst() {
            current.appendPathComponent(component, isDirectory: true)
            if let info = try entry(at: current) {
                guard info.st_mode & S_IFMT == S_IFDIR else {
                    throw error("Notes Dev rejected a linked or invalid directory: \(current.lastPathComponent).")
                }
            } else if create {
                try FileManager.default.createDirectory(at: current, withIntermediateDirectories: false)
            } else {
                throw error("Notes Dev library is missing. Run npm run dev:seed.")
            }
        }
    }

    func validatedStorage() throws -> LibraryStorage {
        try validateFixture()
        try Self.checkDirectory(storage.managedAudio)
        try Self.checkDirectory(storage.audioRoots[1])
        try Self.checkDirectory(storage.managedAudio.appendingPathComponent("transcripts", isDirectory: true))
        guard let info = try Self.entry(at: storage.database), info.st_mode & S_IFMT == S_IFREG else {
            throw Self.error("Notes Dev database is missing. Run npm run dev:reset.")
        }
        return storage
    }

    /// Checks the marker and rejects symlinks, hard links, special files, and foreign-owned entries.
    func validateFixture() throws {
        try Self.checkDirectory(root)
        try Self.validateTree(root)
        guard (try? Data(contentsOf: root.appendingPathComponent(Self.markerName))) == Self.marker else {
            throw Self.error("Notes Dev refused a library without the synthetic fixture marker.")
        }
    }

    func fixtureExists() throws -> Bool {
        try Self.entry(at: root) != nil
    }

    func lock(exclusive: Bool) throws -> DevelopmentLibraryLock {
        try Self.checkDirectory(directory, create: exclusive)
        return try DevelopmentLibraryLock(
            file: directory.appendingPathComponent(".fixture.lock"),
            exclusive: exclusive
        )
    }

    private static func validateTree(_ url: URL) throws {
        for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
            guard let info = try entry(at: child) else { continue }
            guard info.st_uid == getuid() else {
                throw error("Notes Dev rejected a foreign-owned fixture entry.")
            }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                try validateTree(child)
            case S_IFREG where info.st_nlink == 1:
                break
            default:
                throw error("Notes Dev rejected a linked or special fixture file: \(child.lastPathComponent).")
            }
        }
    }

    fileprivate static func entry(at url: URL) throws -> stat? {
        var info = stat()
        if lstat(url.path, &info) == 0 { return info }
        if errno == ENOENT { return nil }
        throw error("Notes Dev could not inspect \(url.lastPathComponent).")
    }

    static func error(_ message: String) -> LibraryError { .message(message) }
}

/// Holds a process lock until the app closes or a seed/reset operation finishes.
final class DevelopmentLibraryLock {
    private let descriptor: Int32

    init(file: URL, exclusive: Bool) throws {
        let flags = O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | (exclusive ? O_CREAT : 0)
        let descriptor = open(file.path, flags, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else {
            throw DevelopmentLibrary.error("Notes Dev could not open its fixture lock. Run npm run dev:seed if needed.")
        }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1,
              flock(descriptor, (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 else {
            close(descriptor)
            throw DevelopmentLibrary.error("Notes Dev fixture is busy or its lock is invalid. Quit Notes Dev before resetting.")
        }
        self.descriptor = descriptor
    }

    deinit { close(descriptor) }
}
#endif
