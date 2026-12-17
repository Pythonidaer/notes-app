import AppKit
import Darwin
import SwiftUI

@main
enum NotesMain {
    @MainActor
    static func main() {
        #if NOTES_DEV
        #endif
        NotesApp.main()
    }
}

struct NotesApp: App {
    @NSApplicationDelegateAdaptor(NotesApplicationDelegate.self) private var applicationDelegate
    private var store: LibraryStore { applicationDelegate.store }

    #if NOTES_DEV
    private static let developmentStartup = Result {
        let library = try DevelopmentLibrary.runtime()
        let instance = try NotesDevInstanceLock(in: library.directory.deletingLastPathComponent())
        let fixtureLock = try library.lock(exclusive: false)
        if CommandLine.arguments.contains("--dev-fixture") {
            try library.rememberSelection()
        }
        return (instance, fixtureLock)
    }
    private let displayName = "Notes Dev"
    #else
    private let displayName = "Notes"
    #endif

    init() {
        #if NOTES_DEV
        Self.runDevelopmentCommand()
        _ = Self.developmentStartup
        #endif
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    /// One library window, as in Notes. A note can still open in its own window from the list.
    var body: some Scene {
        Window(displayName, id: "main") {
            Group {
                #if NOTES_DEV
                if case .failure(let error) = Self.developmentStartup {
                    ContentUnavailableView("Notes Dev", systemImage: "lock.shield",
                                           description: Text(error.localizedDescription))
                } else {
                    ContentView(store: store)
                }
                #else
                ContentView(store: store)
                #endif
            }
            .frame(minWidth: 501, minHeight: 560)
        }
        .defaultSize(width: 1180, height: 760)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            #if NOTES_DEV
            SyncReviewCommands()
            #endif
            FirstLetterCommands(presenter: .shared)
            CommandGroup(after: .pasteboard) {
                Divider()
                Button {
                    NotificationCenter.default.post(name: .recordAudio, object: NSApp.keyWindow)
                } label: {
                    Label("Record Audio…", systemImage: "waveform")
                }
                Button("Import Audio…") {
                    NotificationCenter.default.post(name: .importAudio, object: NSApp.keyWindow)
                }
                BatchTranscriptionMenu(store: store)
                Divider()
                Button("Find") {
                    NotificationCenter.default.post(name: .showNoteFind, object: NSApp.keyWindow)
                }
                .keyboardShortcut("f", modifiers: .command)
            }
        }
        #if NOTES_DEV
        Window("Review Changes", id: "sync-review") {
            SyncReviewRoot(store: store, windowID: "sync-review", startupError: Self.developmentStartup.failure)
        }
        .defaultSize(width: 980, height: 810)
        .windowToolbarStyle(.unified(showsTitle: false))
        #endif
    }

    #if NOTES_DEV
    private static func runDevelopmentCommand() {
        guard let command = CommandLine.arguments.dropFirst().first,
              ["--seed-dev-library", "--reset-dev-library", "--check-dev-library", "--update-dev-library",
               "--prepare-dev-library", "--export-review-snapshot"].contains(command)
        else { return }
        do {
            let library = try DevelopmentLibrary.runtime()
            let lock = try library.lock(exclusive: command != "--check-dev-library" && command != "--export-review-snapshot")
            try withExtendedLifetime(lock) {
                if command == "--check-dev-library" {
                    let storage = try library.validatedStorage()
                    _ = try LibraryDatabase.open(file: storage.database, readOnly: true).loadLibrarySnapshot()
                    print("Notes Dev database: \(storage.database.path)")
                    return
                }
                if command == "--export-review-snapshot" {
                    let review = MacReviewLibraries(storage: try library.validatedStorage())
                    let file = try review.exchange.export(review.snapshot())
                    print(file.path)
                    return
                }
                if command == "--prepare-dev-library" {
                    try library.prepareReviewNotes()
                    print("Notes Dev review notes are ready at \(library.root.path)")
                    return
                }
                if command == "--reset-dev-library" {
                    try library.validateFixture()
                    guard isatty(STDIN_FILENO) != 0 else {
                        throw DevelopmentLibrary.error("Reset requires an interactive terminal.")
                    }
                    print("Reset only the synthetic library at \(library.root.path)?")
                    print("Type RESET NOTES DEV to confirm.")
                    guard readLine() == "RESET NOTES DEV" else {
                        throw DevelopmentLibrary.error("Notes Dev reset canceled.")
                    }
                }
                guard let speech = Bundle.main.url(forResource: "synthetic-speech", withExtension: "m4a") else {
                    throw DevelopmentLibrary.error("The bundled speech fixture is missing.")
                }
                if command == "--update-dev-library" {
                    try library.updateSpeechFixtures(speechSource: speech)
                } else {
                    try library.seed(speechSource: speech, replacingExisting: command == "--reset-dev-library")
                }
                print("Notes Dev fixture is ready at \(library.root.path)")
            }
            exit(EXIT_SUCCESS)
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }
    #endif
}

#if NOTES_DEV
private struct SyncReviewRoot: View {
    let store: LibraryStore
    let windowID: String
    let startupError: Error?

    var body: some View {
        let library = Result {
            if let startupError { throw startupError }
            let library = try DevelopmentLibrary.runtime()
            let storage = try library.validatedStorage()
            return try NearbyReviewSession(repository: NearbyLibrary(device: .mac, databaseURL: storage.database,
                audioRoot: storage.managedAudio, audioRoots: storage.audioRoots, name: library.directory.lastPathComponent),
                beforeAccess: { try await store.prepareForNearbyReview() }, didApply: { try store.reloadAfterNearbySync() })
        }
        switch library {
        case .success(let review):
            SyncReviewView(review: review, windowID: windowID)
        case .failure(let error):
            ContentUnavailableView("Review Changes", systemImage: "lock.shield",
                                   description: Text(error.localizedDescription))
        }
    }
}

private extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}

private struct SyncReviewCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Review Changes…") { openWindow(id: "sync-review") }
        }
    }
}

/// Serializes GUI startup across all builds and fixtures in the Notes Dev container.
private final class NotesDevInstanceLock {
    private let descriptor: Int32

    init(in support: URL) throws {
        try DevelopmentLibrary.checkDirectory(support)
        let file = support.appendingPathComponent(".notes-dev-gui.lock")
        let descriptor = open(file.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw DevelopmentLibrary.error("Could not open the Notes Dev GUI lock.") }
        var info = stat()
        var lock = flock()
        lock.l_type = Int16(F_WRLCK)
        lock.l_whence = Int16(SEEK_SET)
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1 else {
            close(descriptor)
            throw DevelopmentLibrary.error("Invalid Notes Dev GUI lock.")
        }
        for _ in 0..<3 {
            if fcntl(descriptor, F_SETLK, &lock) == 0 {
                self.descriptor = descriptor
                return
            }
            guard errno == EAGAIN || errno == EACCES else { break }
            var owner = lock
            guard fcntl(descriptor, F_GETLK, &owner) == 0 else { break }
            if owner.l_type != Int16(F_UNLCK) {
                if let app = NSRunningApplication(processIdentifier: owner.l_pid),
                   app.bundleIdentifier == DevelopmentLibrary.bundleIdentifier {
                    app.activate()
                }
                close(descriptor)
                exit(EXIT_SUCCESS)
            }
        }
        close(descriptor)
        throw DevelopmentLibrary.error("Could not acquire the Notes Dev GUI lock.")
    }

    deinit { close(descriptor) }
}

#endif

@MainActor
private final class NotesApplicationDelegate: NSObject, NSApplicationDelegate {
    let store = LibraryStore()
    private var isSaving = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isSaving else { return .terminateLater }
        isSaving = true
        Task {
            do {
                try await store.saveBeforeQuitting()
                sender.reply(toApplicationShouldTerminate: true)
            } catch {
                isSaving = false
                sender.reply(toApplicationShouldTerminate: false)
                let alert = NSAlert(error: error)
                alert.messageText = "Could not save notes before quitting"
                alert.runModal()
            }
        }
        return .terminateLater
    }
}

private struct BatchTranscriptionMenu: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject private var queue = AudioTranscriptionQueue.shared

    var body: some View {
        Button("Transcribe Missing Audio") {
            queue.start(readNoteBodies: store.savedNoteBodies, storage: { try LibraryStorage.current() })
        }
        .disabled(store.snapshot == nil || queue.isBatchActive || queue.hasReplacementWork)

        if queue.isBatchActive {
            Button("Stop Audio Transcription", action: queue.stop)
                .disabled(queue.state == .stopping)
        }

        Button("Audio Transcription Results…") {
            NotificationCenter.default.post(name: .showAudioTranscriptionResults, object: nil)
        }
        .disabled(queue.state != .finished && queue.state != .stopped)
    }
}
