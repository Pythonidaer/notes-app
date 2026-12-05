import AppKit
import Darwin
import SwiftUI

@main
struct NotesApp: App {
    @StateObject private var store = LibraryStore()
    #if NOTES_DEV
    private static let developmentStartup = Result {
        try DevelopmentLibrary.runtime().lock(exclusive: false)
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
                VStack(spacing: 0) {
                    Text("Notes Dev · Synthetic Library")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(.yellow)
                    if case .failure(let error) = Self.developmentStartup {
                        ContentUnavailableView("Notes Dev", systemImage: "lock.shield",
                                               description: Text(error.localizedDescription))
                    } else {
                        ContentView(store: store)
                    }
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
    }

    #if NOTES_DEV
    private static func runDevelopmentCommand() {
        guard let command = CommandLine.arguments.dropFirst().first,
              ["--seed-dev-library", "--reset-dev-library", "--check-dev-library", "--update-dev-library"].contains(command)
        else { return }
        do {
            let library = try DevelopmentLibrary.runtime()
            let lock = try library.lock(exclusive: command != "--check-dev-library")
            try withExtendedLifetime(lock) {
                if command == "--check-dev-library" {
                    let storage = try library.validatedStorage()
                    _ = try LibraryDatabase.open(file: storage.database, readOnly: true).loadLibrarySnapshot()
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
