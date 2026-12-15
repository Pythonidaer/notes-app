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
    private let results = FirstLetterResults(practiceDirectory: {
        try LibraryStorage.current().practiceResultsDirectory
    })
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
            let content = try await origin.capture(forNoteID: note.id, in: window)
            return FirstLetterDocument(title: content.title, html: content.html)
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
