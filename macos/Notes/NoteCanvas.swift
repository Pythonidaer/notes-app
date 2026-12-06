import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

enum NoteChrome {
    static func noteFill(for colorSchemeName: String) -> Color {
        if colorSchemeName == "dark" {
            Color(red: 30.0 / 255, green: 30.0 / 255, blue: 30.0 / 255)
        } else {
            Color(nsColor: .textBackgroundColor)
        }
    }

    static func barFill(for colorSchemeName: String) -> Color {
        if colorSchemeName == "dark" {
            Color(red: 35.0 / 255, green: 40.0 / 255, blue: 43.0 / 255)
        } else {
            Color(nsColor: .windowBackgroundColor)
        }
    }
}

/// The note page shared by the detail column and a note window: editor, date heading, and find.
struct NoteCanvas: View {
    @ObservedObject var editor: EditorBridge
    var store: LibraryStore
    var note: NoteDetail?
    var isLoading: Bool
    var colorSchemeName: String
    /// Moves the caret to the title when the editor first appears. Used for a new note.
    var focusWhenReady: Bool
    /// Adds HTML to the end of a stored note. A recording uses it when its note is no longer in this editor.
    var onAppendToNote: (_ html: String, _ noteID: String) -> Void = { _, _ in }
    var onEditStoredAudio: (ReadingHTML.AudioEdit, String, String) -> Bool = { _, _, _ in false }
    var onEmptyClick: () -> Void = {}

    /// Stays true after the first paint so a note click does not swap in the reading page.
    @State private var editorReady = false
    @State private var editorFailed = false
    @State private var findBarShown = false
    @State private var findQuery = ""
    @State private var replaceQuery = ""
    @State private var replaceShown = false
    @State private var findCount = 0
    @State private var findFocused = false
    /// Height of the find panel, so the note starts under it instead of running through it.
    @State private var findPanelHeight: CGFloat = 0
    @State private var hostWindow: NSWindow?
    @StateObject private var recorder = VoiceRecorderCoordinator()

    @State private var importTask: Task<Void, Never>?
    @State private var importIsStopping = false
    @State private var importDestinationID: String?
    @State private var importDropHighlighted = false
    @State private var importReport: AudioImportReport?

    @ViewBuilder
    var body: some View {
        VStack(spacing: 0) {
            canvas
            if let importTask {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(importIsStopping ? "Canceling audio import…" : "Importing audio…")
                    Spacer()
                    Button("Cancel") {
                        importIsStopping = true
                        importTask.cancel()
                    }
                    .disabled(importIsStopping)
                }
                .padding(8)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .importAudio)) { notification in
            guard let hostWindow, (notification.object as? NSWindow) === hostWindow,
                  importDestinationID == nil, importTask == nil, importReport == nil else { return }
            guard let note else {
                importReport = AudioImportReport(error: "Create or select the destination note first.")
                return
            }
            chooseAudio(for: note.id, in: hostWindow)
        }
        .background {
            FirstLetterOrigin(note: isLoading ? nil : note, editor: editor, usesNativeReader: editorFailed)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .onDisappear { importTask?.cancel() }
        .sheet(item: $importReport) { AudioImportResults(report: $0) }
    }

    private func chooseAudio(for noteID: String, in window: NSWindow) {
        importDestinationID = noteID
        Task {
            let urls = await AudioImportPanel.chooseFiles(in: window)
            importDestinationID = nil
            startImport(urls, into: noteID)
        }
    }

    private func audioDropTarget(for noteID: String) -> AudioImportDropTarget {
        AudioImportDropTarget(
            noteID: noteID,
            canImport: importDestinationID == nil && importTask == nil && importReport == nil,
            setHighlighted: { importDropHighlighted = $0 },
            importFiles: { startImport($0, into: $1) }
        )
    }

    private func startImport(_ urls: [URL], into noteID: String) {
        guard !urls.isEmpty else { return }
        guard importTask == nil, importReport == nil else {
            urls.forEach { $0.stopAccessingSecurityScopedResource() }
            return
        }
        importTask = Task {
            defer {
                // AppKit can start access when it delivers the selected or dropped URLs.
                urls.forEach { $0.stopAccessingSecurityScopedResource() }
                importTask = nil
                importIsStopping = false
            }
            do {
                let storage = try LibraryStorage.current()
                let result = try await AudioImport.run(sources: urls, into: noteID, managedAudio: storage.managedAudio) {
                    html, destinationID in
                    try store.flushEditorDrafts(for: destinationID)
                    try store.appendImportedAudio(html, toNoteWithID: destinationID)
                }
                importReport = AudioImportReport(result: result, error: result.saveError)
            } catch is CancellationError {
                importReport = AudioImportReport(canceled: true)
            } catch {
                importReport = AudioImportReport(error: error.localizedDescription)
            }
        }
    }

    private var canvas: some View {
        GeometryReader { geometry in
            let panelWidth: CGFloat = 300
            let minimumNoteWidth: CGFloat = 220
            // Keep the editor readable when the library columns leave a narrow detail column.
            let panelBelowNote = geometry.size.width < panelWidth + minimumNoteWidth
            let layout = panelBelowNote
                ? AnyLayout(VStackLayout(spacing: 0))
                : AnyLayout(HStackLayout(spacing: 0))

            layout {
                notePage
                if recorder.isPresented {
                    VoiceRecorderPanel(recorder: recorder, colorSchemeName: colorSchemeName)
                        .frame(
                            width: panelBelowNote ? geometry.size.width : panelWidth,
                            height: panelBelowNote ? geometry.size.height * 0.55 : nil
                        )
                        .overlay(alignment: panelBelowNote ? .top : .leading) {
                            Rectangle()
                                .fill(Color(nsColor: .separatorColor))
                                .frame(width: panelBelowNote ? nil : 1, height: panelBelowNote ? 1 : nil)
                        }
                        .transition(.move(edge: panelBelowNote ? .bottom : .trailing))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .onAppear {
            recorder.clipLibrary = store
            recorder.destination = VoiceRecorderDestination(
                editor: editor, appendToStoredNote: onAppendToNote,
                containsAudio: { storagePath, noteID in
                    store.containsSavedAudio(at: storagePath, in: noteID)
                },
                editStoredAudio: onEditStoredAudio
            )
            recorder.noteDidChange(to: note?.id)
        }
        .onDisappear { recorder.releasePreview() }
        .cancelSavedFileTranscription(onClosing: hostWindow) {
            recorder.cancelSavedFileWork()
            recorder.closeClipEditor()
        }
        .onChange(of: note?.id) { _, id in
            importDropHighlighted = false
            recorder.noteDidChange(to: id)
            if id == nil {
                editorReady = false
                closeFindBar()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .recordAudio)) { notification in
            guard let hostWindow, (notification.object as? NSWindow) === hostWindow else { return }
            startRecording()
        }
        .onChange(of: findQuery) { _, _ in
            guard findBarShown else { return }
            Task { await refreshFind() }
        }
        .onChange(of: findBarShown) { _, shown in
            if !shown { findPanelHeight = 0 }
        }
        .onReceive(NotificationCenter.default.publisher(for: .showNoteFind)) { notification in
            guard let hostWindow else { return }
            guard (notification.object as? NSWindow) === hostWindow else { return }
            showFindBar()
        }
        .background(alignment: .topLeading) {
            HostWindowReader(onChange: { hostWindow = $0 }, onFind: showFindBar)
                .frame(width: 0, height: 0)
        }
    }

    private var notePage: some View {
        noteContent
            .padding(.top, findInset)
            .overlay(alignment: .top) {
                if findBarShown, note != nil {
                    findPanel
                }
            }
            .overlay {
                if importDropHighlighted {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(.tint.opacity(0.10))
                        .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .overlay(alignment: .bottom) {
                            Text("Drop files to import audio")
                                .padding(8)
                                .background(.regularMaterial, in: Capsule())
                                .padding(.bottom, 12)
                        }
                        .padding(4)
                        .allowsHitTesting(false)
                }
            }
            .onPreferenceChange(FindPanelHeightKey.self) { findPanelHeight = $0 }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func startRecording() {
        guard let note else { return }
        recorder.noteDidChange(to: note.id)
        recorder.presentNewRecording(forNoteID: note.id)
    }

    private var noteContent: some View {
        Group {
            if let note {
                ZStack {
                    if editorFailed {
                        let reader = NativeNoteReader(note: note, store: store, onAudioSelected: { clip in
                            recorder.presentClip(clip, inNoteID: note.id)
                        })
                        AudioImportReaderDropView(target: audioDropTarget(for: note.id), content: reader)
                    } else {
                        if !editorReady {
                            #if NOTES_DEV
                            NativeNoteReader(note: note, showsStatus: false) { _ in }
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                            #else
                            NoteReadWebView(
                                html: note.bodyHTML,
                                title: note.title,
                                dateHeading: NoteCalendar.heading(note.createdAtSource),
                                colorScheme: colorSchemeName
                            )
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                            #endif
                        }
                        NoteEditorWebView(
                            bridge: editor,
                            noteID: note.id,
                            store: store,
                            title: note.title,
                            html: note.bodyHTML,
                            dateHeading: NoteCalendar.heading(note.createdAtSource),
                            colorScheme: colorSchemeName,
                            onReady: {
                                revealEditor()
                                guard focusWhenReady else { return }
                                Task { await editor.focusAtStart() }
                            },
                            onFailure: {
                                editorReady = false
                                editorFailed = true
                                closeFindBar()
                            },
                            onAudioSelected: { clip in
                                guard let id = self.note?.id else { return }
                                recorder.presentClip(clip, inNoteID: id)
                            }
                        )
                        .audioImportDropTarget(audioDropTarget(for: note.id))
                        .opacity(editorReady ? 1 : 0)
                        .allowsHitTesting(editorReady)
                        .animation(nil, value: editorReady)
                    }
                }
                .animation(nil, value: editorReady)
                .padding(.horizontal, 20)
            } else if isLoading {
                ProgressView("Loading")
            } else {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onEmptyClick)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var findPanel: some View {
        NoteFindBar(
            query: $findQuery,
            replacement: $replaceQuery,
            showsReplace: $replaceShown,
            matchCount: findCount,
            focused: findFocused,
            onPrevious: { Task { await stepFind(by: -1) } },
            onNext: { Task { await stepFind(by: 1) } },
            onReplace: { Task { await replaceFind(everyMatch: false) } },
            onReplaceAll: { Task { await replaceFind(everyMatch: true) } },
            onDone: closeFindBar,
            onFocusChange: { findFocused = $0 }
        )
        .padding(.horizontal, 6)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NoteChrome.barFill(for: colorSchemeName))
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: FindPanelHeightKey.self, value: proxy.size.height)
            }
        }
    }

    /// The note starts below the panel. Until the panel is measured, a stand-in keeps the title uncovered.
    private var findInset: CGFloat {
        guard findBarShown, note != nil else { return 0 }
        if findPanelHeight > 1 { return findPanelHeight }
        return replaceShown ? 80 : 46
    }

    private func revealEditor() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            editorReady = true
        }
    }

    private func showFindBar() {
        guard !editorFailed else { return }
        guard note != nil else { return }
        findBarShown = true
        findFocused = true
        Task { await refreshFind() }
    }

    private func closeFindBar() {
        guard findBarShown || !findQuery.isEmpty else {
            findBarShown = false
            return
        }
        findBarShown = false
        findCount = 0
        findFocused = false
        Task { await editor.clearFind() }
    }

    private func refreshFind() async {
        guard findBarShown else { return }
        findCount = await editor.updateFind(query: findQuery).count
    }

    private func stepFind(by delta: Int) async {
        let summary = delta < 0 ? await editor.findPrevious() : await editor.findNext()
        findCount = summary.count
    }

    private func replaceFind(everyMatch: Bool) async {
        let summary = everyMatch
            ? await editor.replaceEveryFind(with: replaceQuery)
            : await editor.replaceFind(with: replaceQuery)
        findCount = summary.count
    }
}

/// Aa, tasks, table, and attachments in one pill. Aa is the leftmost button.
struct NoteFormatToolbarItem: ToolbarContent {
    var editor: EditorBridge
    var enabled: Bool
    var noteID: String?

    var body: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarItem(id: "format", placement: .primaryAction) {
                controls
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(id: "format", placement: .primaryAction) {
                controls
            }
        }
    }

    private var controls: some View {
        NoteFormatControls(editor: editor, enabled: enabled, noteID: noteID)
            .accessibilityElement(children: .contain)
    }
}

struct NoteFormatControls: View {
    private static let controlWidth: CGFloat = 36
    private static let spacing: CGFloat = 2
    private static let horizontalPadding: CGFloat = 4
    static let pillWidth = pillWidth(for: 4)

    static func pillWidth(for count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        return CGFloat(count) * controlWidth + CGFloat(count - 1) * spacing + 2 * horizontalPadding
    }
    // The borderless menu draws its label through AppKit's pop-up button.
    private static let attachmentSymbol = NSImage(systemSymbolName: "paperclip", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 16.5, weight: .regular))
    private static let overflowSymbol = NSImage(systemSymbolName: "chevron.right.2", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 17, weight: .regular))

    var editor: EditorBridge
    var enabled: Bool
    var noteID: String?
    var visibleCount = 4
    var offersOverflow = false
    var createNoteInOverflow: (() -> Void)?
    var listArrangementInOverflow: Binding<NoteListArrangement>?
    var stretchesAcrossToolbar = false

    @State private var formatMenuShown = false
    @State private var formatMenuClosedAt = Date.distantPast
    @State private var highlightColor = NoteHighlight.purple
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        HStack(spacing: 0) {
            if stretchesAcrossToolbar {
                ToolbarDragSpace(minLength: visibleCount > 0 || createNoteInOverflow == nil ? 4 : 0)
            }
            if visibleCount > 0 {
                pill
                    .fixedSize()
                    .transition(.opacity)
            }
            if stretchesAcrossToolbar { ToolbarDragSpace(minLength: visibleCount > 0 ? 4 : 0) }
            if offersOverflow {
                overflowMenu
                    .padding(.trailing, 4)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: visibleCount)
        .onChange(of: noteID) { _, _ in
            formatMenuShown = false
        }
    }

    private var pill: some View {
        HStack(spacing: Self.spacing) {
            formatButton
            if visibleCount >= 2 {
                commandButton("checklist", help: "Tasks", label: "Tasks", action: insertChecklist)
                    .transition(.opacity)
            }
            if visibleCount >= 3 {
                commandButton("tablecells", help: "Table", label: "Table", action: insertTable)
                    .transition(.opacity)
            }
            if visibleCount >= 4 {
                attachmentMenu
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, Self.horizontalPadding)
        .padding(.vertical, 3)
        .background {
            Capsule()
                .fill(pillFill)
                .overlay { Capsule().strokeBorder(pillStroke, lineWidth: 1) }
        }
    }

    private var overflowMenu: some View {
        Menu {
            if let createNoteInOverflow {
                Button("Create a note", systemImage: "square.and.pencil", action: createNoteInOverflow)
            }
            if visibleCount < 1 {
                Button("Format…") { formatMenuShown = true }
                    .disabled(!enabled)
            }
            if visibleCount < 2 {
                Button("Tasks", systemImage: "checklist", action: insertChecklist)
                    .disabled(!enabled)
            }
            if visibleCount < 3 {
                Button("Table", systemImage: "tablecells", action: insertTable)
                    .disabled(!enabled)
            }
            if visibleCount < 4 {
                Menu("Attachment", systemImage: "paperclip") { attachmentActions }
                    .disabled(!enabled)
            }
            if let listArrangementInOverflow {
                Divider()
                NoteListMenuActions(arrangement: listArrangementInOverflow)
            }
        } label: {
            Group {
                if let symbol = Self.overflowSymbol {
                    Image(nsImage: symbol)
                } else {
                    Image(systemName: "chevron.right.2")
                }
            }
            .frame(width: Self.controlWidth, height: 30)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: Self.controlWidth, height: 36)
        .opacity(appearsActive ? 1 : 0.48)
        .modifier(NoteOverflowChrome())
        .help("More note commands")
        .accessibilityLabel("More note commands")
        .popover(isPresented: Binding(
            get: { visibleCount == 0 && formatMenuShown },
            set: { formatMenuShown = $0 }
        ), arrowEdge: .top) {
            FormatStyleMenu(editor: editor, chosen: $highlightColor)
        }
    }

    private func insertChecklist() {
        Task { await editor.format("task") }
    }

    private func insertTable() {
        Task { await editor.format("table") }
    }

    private var formatButton: some View {
        Button {
            if Date().timeIntervalSince(formatMenuClosedAt) < 0.3 {
                return
            }
            formatMenuShown.toggle()
        } label: {
            Text("Aa")
                .font(.system(size: 18))
                .accessibilityHidden(true)
                .frame(width: Self.controlWidth, height: 30)
                .modifier(FormatControlBackground(enabled: enabled))
        }
        .buttonStyle(.plain)
        .help("Format")
        .accessibilityLabel("Format")
        .disabled(!enabled)
        .popover(isPresented: $formatMenuShown, arrowEdge: .top) {
            FormatStyleMenu(editor: editor, chosen: $highlightColor)
        }
        .onChange(of: formatMenuShown) { _, shown in
            if !shown {
                formatMenuClosedAt = Date()
            }
        }
    }

    private func commandButton(
        _ symbol: String,
        help: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17))
                .frame(width: Self.controlWidth, height: 30)
                .modifier(FormatControlBackground(enabled: enabled))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(label)
        .disabled(!enabled)
    }

    private var attachmentMenu: some View {
        Menu {
            attachmentActions
        } label: {
            Group {
                if let symbol = Self.attachmentSymbol {
                    Image(nsImage: symbol)
                } else {
                    Image(systemName: "paperclip")
                }
            }
            .frame(width: Self.controlWidth, height: 30)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .help("Attachment")
        .accessibilityLabel("Attachment")
        .disabled(!enabled)
        .frame(width: Self.controlWidth, height: 30)
        .modifier(FormatControlBackground(enabled: enabled))
    }

    @ViewBuilder
    private var attachmentActions: some View {
        Button(action: choosePhotoOrVideo) {
            Label("Choose Photo or Video", systemImage: "photo.on.rectangle")
        }
        Button(action: recordAudio) {
            Label("Record Audio", systemImage: "waveform")
        }
        Button {
            NotificationCenter.default.post(name: .importAudio, object: attachmentWindow)
        } label: {
            Label("Import Audio…", systemImage: "waveform.badge.plus")
        }
        Button(action: attachFile) {
            Label("Attach File", systemImage: "doc")
        }
    }

    private var attachmentWindow: NSWindow? {
        editor.webView?.window ?? NSApp.keyWindow
    }

    @Environment(\.colorScheme) private var colorScheme

    /// A single capsule, matching the Notes format control. Dark and light each get their own fill.
    private var pillFill: Color {
        colorScheme == .dark
            ? Color(red: 25 / 255, green: 29 / 255, blue: 30 / 255)
            : Color(nsColor: .controlBackgroundColor)
    }

    private var pillStroke: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.12)
    }

    /// Opens the recorder beside the note in the window that owns this toolbar.
    private func recordAudio() {
        NotificationCenter.default.post(name: .recordAudio, object: attachmentWindow)
    }

    private func choosePhotoOrVideo() {
        presentAttachmentPanel(types: [.image, .movie])
    }

    private func attachFile() {
        presentAttachmentPanel(types: nil)
    }

    private func presentAttachmentPanel(types: [UTType]?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        if let types {
            panel.allowedContentTypes = types
        }
        guard panel.runModal() == .OK else { return }
        let html = panel.urls.map { url in
            let name = Self.escapedText(url.lastPathComponent)
            let href = Self.escapedText(url.absoluteString)
            return "<a href=\"\(href)\">\(name)</a>"
        }.joined(separator: " ")
        guard !html.isEmpty else { return }
        Task { await editor.insertHTML(html) }
    }

    private static func escapedText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

private struct NoteOverflowChrome: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Circle())
        } else {
            content
                .background(.regularMaterial, in: Circle())
                .overlay { Circle().strokeBorder(.primary.opacity(colorScheme == .dark ? 0.14 : 0.12)) }
                .modifier(FormatControlBackground(enabled: true))
        }
    }
}

private struct FormatControlBackground: ViewModifier {
    var enabled: Bool
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .background {
                if enabled && isHovered {
                    Capsule().fill(.primary.opacity(0.10))
                }
            }
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }
}

private struct FindPanelHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Reads the window that owns this note, so Command-F opens find in that window only.
///
/// Command-F pressed anywhere in that window calls `onFind`, whichever view has focus.
private struct HostWindowReader: NSViewRepresentable {
    var onChange: (NSWindow?) -> Void
    var onFind: () -> Void

    func makeNSView(context: Context) -> NSView {
        let view = HostWindowView()
        view.onChange = onChange
        view.onFind = onFind
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? HostWindowView else { return }
        view.onChange = onChange
        view.onFind = onFind
    }
}

private final class HostWindowView: NSView {
    var onChange: (NSWindow?) -> Void = { _ in }
    var onFind: () -> Void = {}
    private var findMonitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        installFindMonitor(window != nil)
        onChange(window)
    }

    /// Watches key-downs while this view is in a window. Only that window's Command-F is consumed.
    private func installFindMonitor(_ install: Bool) {
        if install {
            guard findMonitor == nil else { return }
            findMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window, event.window === window, isNoteFindKeyEquivalent(event) else {
                    return event
                }
                onFind()
                return nil
            }
            return
        }
        guard let findMonitor else { return }
        NSEvent.removeMonitor(findMonitor)
        self.findMonitor = nil
    }

    deinit {
        if let findMonitor {
            NSEvent.removeMonitor(findMonitor)
        }
    }
}


/// A local SwiftUI reader used if the system WebKit subprocess cannot start.
private struct NativeNoteReader: View {
    let note: NoteDetail
    var showsStatus = true
    var store: LibraryStore? = nil
    var onAudioSelected: (EmbeddedAudioClip) -> Void

    @State private var moveError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if showsStatus {
                    Text("The editor is unavailable. You can still read this note and use audio attachments.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Text(NoteCalendar.heading(note.createdAtSource))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                Text(OpenNoteWindows.title(for: note.title))
                    .font(.system(size: NoteTypography.editorTitleSize, weight: .bold))
                    .textSelection(.enabled)
                let blocks = ReadingHTML.readingBlocks(in: note.bodyHTML)
                let figures = ReadingHTML.audioFigures(in: note.bodyHTML)
                let positions = blocks.indices.filter { index in
                    if case .audio = blocks[index] { return true }
                    return false
                }
                ForEach(Array(blocks.enumerated()), id: \.offset) { offset, block in
                    switch block {
                    case .text(let text):
                        Text(text).textSelection(.enabled)
                    case .audio(let storagePath, let fileName, let uploadedAt):
                        let clip = EmbeddedAudioClip(storagePath: storagePath, fileName: fileName, uploadedAt: uploadedAt)
                        NativeAudioCard(clip: clip) { onAudioSelected(clip) }
                            .contextMenu {
                                if let store, let figures, figures.count == positions.count,
                                   let index = positions.firstIndex(of: offset), figures[index].readerPath == storagePath {
                                    moveMenu(store: store, request: AudioMoveRequest(
                                        noteID: note.id, editorID: nil, generation: 0,
                                        selection: AudioMoveSelection(index: index, paths: figures.map(\.path), content: AudioMoveContent(note))
                                    ))
                                }
                            }
                    }
                }
            }
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .alert("Couldn’t Move Audio", isPresented: Binding(
            get: { moveError != nil }, set: { if !$0 { moveError = nil } }
        )) {
            Button("OK") { moveError = nil }
        } message: {
            Text(moveError ?? "")
        }
    }

    private func moveMenu(store: LibraryStore, request: AudioMoveRequest) -> some View {
        let folders = audioMoveFolderEntries(store.folders)
        return Menu("Move to", systemImage: "folder") {
            ForEach(folders, id: \.id) { folder in
                Menu(String(repeating: "  ", count: folder.depth) + folder.name) {
                    let notes = audioMoveNoteEntries(store.notes, folderID: folder.id, excluding: request.noteID)
                    if notes.isEmpty { Button("No other notes") {}.disabled(true) }
                    ForEach(notes, id: \.id) { note in
                        Button(note.label) { move(request, to: .existing(note.id), store: store) }
                    }
                }
            }
            Divider()
            Menu("New Note") {
                ForEach(folders, id: \.id) { folder in
                    Button(String(repeating: "  ", count: folder.depth) + folder.name) {
                        move(request, to: .newNote(title: "", folderID: folder.id), store: store)
                    }
                }
            }
        }
    }

    private func move(_ request: AudioMoveRequest, to destination: AudioMoveDestination, store: LibraryStore) {
        Task {
            do { try await store.moveAudio(request, to: destination) }
            catch { moveError = error.localizedDescription }
        }
    }
}

private struct NativeAudioCard: View {
    let clip: EmbeddedAudioClip
    var onSelect: () -> Void
    @ObservedObject private var playback = AudioPlaybackCoordinator.shared
    @State private var url: URL?
    @State private var duration: TimeInterval = 0

    private var active: Bool {
        guard let url else { return false }
        return playback.state.source == .attachment(url)
    }

    private var playing: Bool { active && playback.state.isPlaying }

    var body: some View {
        HStack {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(clip.fileName).fontWeight(.semibold)
                    if active, playback.state.duration > 0 {
                        Text("\(AudioTimeFormat.short(playback.state.elapsed)) / \(AudioTimeFormat.short(playback.state.duration))")
                            .foregroundStyle(.secondary)
                    } else if duration > 0 {
                        Text(AudioTimeFormat.short(duration)).foregroundStyle(.secondary)
                    } else if url == nil {
                        Text("Audio unavailable").foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button(playing ? "Pause" : "Play", systemImage: playing ? "pause.fill" : "play.fill") {
                guard let resolved = try? resolve(), resolved == url else { return }
                playback.toggleAttachment(at: resolved)
            }
            .disabled(url == nil)
        }
        .padding(10)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
        .task(id: clip.storagePath) {
            let target = try? resolve()
            url = target
            duration = 0
            guard let target, let seconds = try? await AVURLAsset(url: target).load(.duration).seconds,
                  !Task.isCancelled, seconds.isFinite else { return }
            duration = seconds
        }
    }

    private func resolve() throws -> URL {
        try AudioLocator.fileURL(storagePath: clip.storagePath, roots: LibraryStorage.current().audioRoots)
    }
}
