import AppKit
import Combine
import SwiftUI

#if !NOTES_DEV_TESTS
struct FirstLetterCommands: Commands {
    @ObservedObject var presenter: FirstLetterPresenter

    var body: some Commands {
        CommandMenu("Practice") {
            Button("First Letter", action: presenter.openFromKeyWindow)
                .disabled(!presenter.canOpen)
        }
    }
}

@MainActor
final class FirstLetterPresenter: ObservableObject {
    static let shared = FirstLetterPresenter()

    @Published private(set) var canOpen = false
    private let origins = NSMapTable<NSWindow, FirstLetterOriginView>.weakToWeakObjects()
    private let results = FirstLetterResults(storage: { try LibraryStorage.current() })
    private var windows: [UUID: FirstLetterWindow] = [:]
    private var keyObserver: AnyCancellable?

    init() {
        keyObserver = NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification))
            .sink { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
    }

    func register(_ origin: FirstLetterOriginView, in window: NSWindow) {
        origins.setObject(origin, forKey: window)
        scheduleRefresh()
    }

    func unregister(_ origin: FirstLetterOriginView, from window: NSWindow) {
        if origins.object(forKey: window) === origin { origins.removeObject(forKey: window) }
        scheduleRefresh()
    }

    func scheduleRefresh() {
        Task { @MainActor [weak self] in self?.refresh() }
    }

    private var keyOrigin: FirstLetterOriginView? {
        NSApp.keyWindow.flatMap { origins.object(forKey: $0) }
    }

    private func refresh() {
        let enabled = keyOrigin?.note != nil
        if enabled != canOpen { canOpen = enabled }
    }

    func openFromKeyWindow() {
        guard let origin = keyOrigin, let window = origin.window, let note = origin.note else { return }
        let id = UUID()
        let model = FirstLetterModel(note: note, results: results) { [weak origin, weak window] in
            guard let origin, let window else {
                throw LibraryError.message("The originating note window closed.")
            }
            return try await origin.capture(forNoteID: note.id, in: window)
        }
        let controller = FirstLetterWindow(model: model, origin: window) { [weak self] in
            self?.windows[id] = nil
        }
        windows[id] = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }
}

/// Registers the note displayed by this canvas against its actual AppKit window.
struct FirstLetterOrigin: NSViewRepresentable {
    let note: NoteDetail?
    let editor: EditorBridge
    let usesNativeReader: Bool

    func makeNSView(context: Context) -> FirstLetterOriginView { FirstLetterOriginView() }

    func updateNSView(_ view: FirstLetterOriginView, context: Context) {
        view.update(note: note, editor: editor, usesNativeReader: usesNativeReader)
    }
}

@MainActor
final class FirstLetterOriginView: NSView {
    private(set) var note: NoteDetail?
    private weak var editor: EditorBridge?
    private var usesNativeReader = false
    private var identity = UUID()

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window { FirstLetterPresenter.shared.unregister(self, from: window) }
        identity = UUID()
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window { FirstLetterPresenter.shared.register(self, in: window) }
    }

    func update(note: NoteDetail?, editor: EditorBridge, usesNativeReader: Bool) {
        if self.note?.id != note?.id || self.editor !== editor || self.usesNativeReader != usesNativeReader {
            identity = UUID()
            FirstLetterPresenter.shared.scheduleRefresh()
        }
        self.note = note
        self.editor = editor
        self.usesNativeReader = usesNativeReader
    }

    func capture(forNoteID noteID: String, in window: NSWindow) async throws -> AudioMoveContent {
        guard let note, note.id == noteID, self.window === window, window.isVisible else {
            throw LibraryError.message("Return to the originating note, then try Start again.")
        }
        if usesNativeReader { return AudioMoveContent(note) }
        guard let editor else { throw LibraryError.message("The editor is loading. Try Start again.") }
        let identity = self.identity
        let content = try await editor.practiceContent(forNoteID: noteID, in: window)
        guard self.identity == identity, self.window === window, window.isVisible,
              self.note?.id == noteID else {
            throw LibraryError.message("The originating note changed. Try Start again.")
        }
        return content
    }
}

@MainActor
private final class FirstLetterWindow: NSWindowController, NSWindowDelegate {
    private weak var origin: NSWindow?
    private let onClose: () -> Void

    init(model: FirstLetterModel, origin: NSWindow, onClose: @escaping () -> Void) {
        self.origin = origin
        self.onClose = onClose
        let style: NSWindow.StyleMask = [.titled, .closable, .resizable]
        let desiredSize = NSRect(x: 0, y: 0, width: 760, height: 600)
        let screen = origin.screen ?? NSScreen.main
        let available = screen.map { NSWindow.contentRect(forFrameRect: $0.visibleFrame, styleMask: style) }
        let contentRect = NSRect(x: 0, y: 0,
                                 width: min(desiredSize.width, available?.width ?? desiredSize.width),
                                 height: min(desiredSize.height, available?.height ?? desiredSize.height))
        let window = NSWindow(contentRect: contentRect, styleMask: style, backing: .buffered, defer: false)
        #if NOTES_DEV
        window.title = "Notes Dev — First Letter"
        #else
        window.title = "Notes — First Letter"
        #endif
        window.appearance = origin.effectiveAppearance
        window.contentMinSize = NSSize(width: min(360, contentRect.width), height: min(300, contentRect.height))
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.contentView = NSHostingView(rootView: FirstLetterView(model: model))
        if let visibleFrame = screen?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: visibleFrame.midX - window.frame.width / 2,
                                          y: visibleFrame.midY - window.frame.height / 2))
        } else {
            window.center()
        }
    }

    required init?(coder: NSCoder) { nil }

    func windowWillClose(_ notification: Notification) {
        let origin = origin
        onClose()
        Task { @MainActor [weak origin] in
            if let origin, origin.isVisible { origin.makeKeyAndOrderFront(nil) }
        }
    }
}

#endif

@MainActor
final class FirstLetterModel: ObservableObject {
    @Published private(set) var title: String
    @Published private(set) var attempt: FirstLetterAttempt?
    @Published private(set) var best: FirstLetterBest?
    private(set) var revision: FirstLetterRevision?
    @Published private(set) var captureError: String?
    @Published private(set) var bestError: String?
    @Published private(set) var isCapturing = false
    @Published private(set) var isEmpty = false
    @Published private(set) var saveState = SaveState.idle

    enum SaveState: Equatable { case idle, checking, writing, failed(String) }

    private enum SaveEvent: Sendable {
        case writing
        case confirmed(FirstLetterBest)
        case failed(String)
    }

    private let noteID: String
    private let results: FirstLetterResults
    private let capture: @MainActor () async throws -> AudioMoveContent

    init(note: NoteDetail, results: FirstLetterResults,
         capture: @escaping @MainActor () async throws -> AudioMoveContent) {
        noteID = note.id
        title = note.title
        self.results = results
        self.capture = capture
    }

    func loadSetup() async {
        do {
            let savedBest = try await results.best(forNoteID: noteID)
            if attempt == nil { best = savedBest }
        } catch {
            if attempt == nil { bestError = error.localizedDescription }
        }
        guard attempt == nil, !isCapturing, let content = try? await capture(),
              attempt == nil, !isCapturing else { return }
        title = content.title
    }

    func start(difficulty: FirstLetterDifficulty = .easy) async {
        guard !isCapturing, attempt == nil else { return }
        isCapturing = true
        captureError = nil
        isEmpty = false
        defer { isCapturing = false }
        do {
            let source = try await readSource()
            try Task.checkCancellation()
            title = source.title
            revision = FirstLetterRevision(body: source.body)
            guard !source.initials.isEmpty else {
                isEmpty = true
                return
            }
            attempt = FirstLetterAttempt(source: source, difficulty: difficulty)
        } catch is CancellationError {
            return
        } catch {
            captureError = error.localizedDescription
        }
    }

    func submit(_ text: String) {
        guard var attempt, !attempt.isComplete else { return }
        let previousCount = attempt.answers.count
        attempt.submit(text)
        guard attempt.answers.count != previousCount else { return }
        self.attempt = attempt
        if attempt.isComplete { saveResult() }
    }

    func playAgain() {
        guard let attempt, attempt.isComplete, saveState == .idle else { return }
        self.attempt = FirstLetterAttempt(source: attempt.source, difficulty: attempt.difficulty)
    }

    func playHarderLevel() {
        guard let attempt, let difficulty = attempt.nextDifficulty, saveState == .idle else { return }
        self.attempt = FirstLetterAttempt(source: attempt.source, difficulty: difficulty)
    }

    func saveResult() {
        guard let attempt, attempt.isComplete, let revision,
              saveState != .checking, saveState != .writing else { return }
        saveState = .checking
        let result = FirstLetterBest(score: attempt.score, revision: revision)
        let (events, continuation) = AsyncStream<SaveEvent>.makeStream()
        // A completed attempt owns the write independently of the window's lifetime.
        Task { [results, noteID] in
            defer { continuation.finish() }
            do {
                let confirmed = try await results.save(result, forNoteID: noteID) {
                    continuation.yield(.writing)
                }
                continuation.yield(.confirmed(confirmed))
            } catch {
                continuation.yield(.failed(error.localizedDescription))
            }
        }
        Task {
            for await event in events {
                switch event {
                case .writing:
                    saveState = .writing
                case .confirmed(let confirmed):
                    best = confirmed
                    bestError = nil
                    saveState = .idle
                case .failed(let message):
                    saveState = .failed(message)
                }
            }
        }
    }

    private func readSource() async throws -> FirstLetterSource {
        let content = try await capture()
        return FirstLetterSource(title: content.title, body: try ReadingHTML.practiceBody(in: content.html))
    }
}
