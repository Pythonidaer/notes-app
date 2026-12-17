import SwiftUI

struct PhoneNoteScreen: View {
    let library: PhoneLibrary
    let noteID: String
    let startsEditing: Bool
    let createNote: () -> Void
    var openCreatedNote: (String) -> Void = { _ in }
    let moveNote: () -> Void
    @StateObject private var editor = PhoneEditor()
    @StateObject private var recordingBox = RecordingBox()
    @State private var deletionError: String?
    @Environment(\.dismiss) private var dismiss
    @State private var preferredHighlight = PhoneHighlightColor.pink
    @State private var highlightPaletteAnchor: CGRect?
    @State private var showsFirstLetter = false
    @State private var practiceDocument: FirstLetterDocument?
    @State private var practiceError: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var highlightColor: PhoneHighlightColor {
        PhoneHighlightColor(rawValue: editor.formatState.highlight) ?? preferredHighlight
    }

    var body: some View {
        PhoneEditorWebView(noteID: noteID, library: library, editor: editor, startsEditing: startsEditing)
            .overlay(alignment: .top) { pulledDate }
            .opacity(editor.loadState == .ready ? 1 : 0)
            .accessibilityHidden(editor.loadState != .ready)
            .overlay {
                switch editor.loadState {
                case .loading:
                    ProgressView("Opening note…")
                case .ready:
                    EmptyView()
                case .failed:
                    ContentUnavailableView {
                        Label("Editor unavailable", systemImage: "exclamationmark.bubble")
                    } description: {
                        Text("Reopen the editor to continue writing.")
                    } actions: {
                        Button("Reload Editor", action: editor.reload).buttonStyle(.bordered)
                    }
                }
            }
            .background(PhonePalette.editorCanvas.ignoresSafeArea())
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                if #available(iOS 26, *) {
                    ToolbarItem(placement: .topBarTrailing) { noteToolbar }
                        .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .topBarTrailing) { noteToolbar }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if editor.isEditing, !editor.showsFormatPanel {
                    formattingBar
                }
            }
            .overlay(alignment: .bottom) {
                if editor.showsFormatPanel {
                    formatPanel
                        .transition(reduceMotion ? .opacity : .offset(y: 280).combined(with: .opacity))
                } else if editor.loadState == .ready, !editor.isEditing {
                    readingControls
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: editor.showsFormatPanel)
            .overlay {
                if editor.showsFormatPanel, let anchor = highlightPaletteAnchor {
                    highlightPalette(at: anchor)
                }
            }
            .onChange(of: editor.formatState.highlight) { _, value in
                if let color = PhoneHighlightColor(rawValue: value) { preferredHighlight = color }
            }
            .onChange(of: editor.showsFormatPanel) { _, shown in
                if !shown { highlightPaletteAnchor = nil }
            }
            .navigationDestination(isPresented: $showsFirstLetter) {
                if let practiceDocument {
                    PhoneFirstLetterScreen(
                        note: library.note(id: noteID),
                        noteID: noteID,
                        document: practiceDocument)
                }
            }
            .alert("First Letter", isPresented: Binding(
                get: { practiceError != nil }, set: { if !$0 { practiceError = nil } }
            )) {
                Button("OK", role: .cancel) { practiceError = nil }
            } message: {
                Text(practiceError ?? "")
            }
            .alert("Couldn’t Delete Note", isPresented: Binding(
                get: { deletionError != nil }, set: { if !$0 { deletionError = nil } }
            )) {
                Button("OK", role: .cancel) { deletionError = nil }
            } message: {
                Text(deletionError ?? "")
            }
            .sheet(isPresented: $recordingBox.showsSheet) {
                if let session = recordingBox.session {
                    PhoneAudioRecorderScreen(recording: session, onCreatedNote: openCreatedNote) {
                        recordingBox.finished(session)
                    }
                }
            }
            .onChange(of: recordingBox.showsSheet) { _, shown in
                guard !shown, let session = recordingBox.session, session.reviewsSavedFile, !session.isFinished else { return }
                if let playback = session.relinquishReviewPlayback() {
                    editor.adoptNotePlayback(playback)
                }
            }
            .onAppear {
                editor.onOpenRecording = { [recordingBox, library, editor, noteID] storagePath, fileName, uploadedAt in
                    editor.finishEditing()
                    if let live = recordingBox.liveCapture, !live.isFinished, live.storagePath == storagePath {
                        editor.pauseNotePlayback()
                        recordingBox.show(live)
                        return
                    }
                    if let session = recordingBox.session, !session.isFinished, session.storagePath == storagePath {
                        session.adoptReviewPlayback(editor.takeNotePlayback(for: storagePath))
                        recordingBox.showsSheet = true
                        return
                    }
                    let playback = editor.takeNotePlayback(for: storagePath)
                    if playback == nil { editor.pauseNotePlayback() }
                    guard let url = try? AudioLocator.fileURL(storagePath: storagePath, roots: PhoneAudioSamples.roots) else {
                        if let playback { editor.adoptNotePlayback(playback) }
                        return
                    }
                    let review = PhoneNoteRecording(
                        savedFileAt: url,
                        storagePath: storagePath,
                        fileName: fileName,
                        recordedAt: PhoneNoteRecording.recordedDate(from: uploadedAt),
                        noteID: noteID,
                        library: library,
                        editor: editor,
                        continuing: playback
                    )
                    recordingBox.show(review)
                }
            }
            .onDisappear {
                // A sheet does not leave the note. Pulling the recorder down keeps the take running.
                guard !recordingBox.showsSheet else { return }
                editor.onOpenRecording = nil
                let shown = recordingBox.session
                let live = recordingBox.liveCapture
                Task {
                    await shown?.closeBecauseNoteClosed()
                    if live !== shown { await live?.closeBecauseNoteClosed() }
                }
            }
    }

    private var formatPanel: some View {
        GeometryReader { geometry in
            PhoneFormatPanel(state: editor.formatState, highlightColor: highlightColor,
                             apply: editor.applyPanelFormat, showHighlightColors: showHighlightPalette) {
                editor.closeFormatPanel()
            }
            .accessibilityHidden(highlightPaletteAnchor != nil)
            .frame(width: geometry.size.width)
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .ignoresSafeArea(edges: .bottom)
    }

    private func highlightPalette(at anchor: CGRect) -> some View {
        GeometryReader { geometry in
            let frame = geometry.frame(in: .global)
            ZStack(alignment: .bottomTrailing) {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: dismissHighlightPalette)
                    .accessibilityHidden(true)
                PhoneHighlightPalette(selectedColor: highlightColor, choose: chooseHighlightColor,
                                      dismiss: dismissHighlightPalette)
                    .frame(width: min(250, max(0, frame.width - 40)))
                    .padding(.trailing, max(12, frame.maxX - anchor.maxX))
                    .padding(.bottom, max(0, frame.maxY - anchor.maxY))
            }
        }
        .transition(reduceMotion ? .opacity : .scale(scale: 0.95, anchor: .bottomTrailing).combined(with: .opacity))
    }

    private func showHighlightPalette(at anchor: CGRect) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { highlightPaletteAnchor = anchor }
    }

    private func dismissHighlightPalette() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { highlightPaletteAnchor = nil }
    }

    private func chooseHighlightColor(_ color: PhoneHighlightColor) {
        preferredHighlight = color
        editor.applyPanelFormat("set-highlight:\(color.rawValue)")
        dismissHighlightPalette()
    }

    /// The document date stays out of the text layout. This label fills only the gap opened by a pull.
    private var pulledDate: some View {
        Group {
            if !editor.isEditing, editor.pullDistance > 1, !editor.dateHeading.isEmpty {
                Text(editor.dateHeading)
                    .font(.footnote)
                    .foregroundStyle(PhonePalette.secondaryInk)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 6)
                    .frame(height: editor.pullDistance, alignment: .bottom)
                    .clipped()
                    .allowsHitTesting(false)
            }
        }
        .animation(nil, value: editor.pullDistance)
    }

    private var showsDone: Bool { editor.isEditing || editor.showsFormatPanel }

    // A persistent toolbar slot keeps insertion/removal out of navigation-bar layout.
    private var noteToolbar: some View {
        ZStack(alignment: .trailing) {
            Menu {
                Button(action: editor.findInNote) {
                    Label("Find in Note", systemImage: "magnifyingglass")
                }
                Button(action: moveNote) {
                    Label("Move Note", systemImage: "folder")
                }
                Button {} label: { Label("Use Light Background", systemImage: "sun.max") }
                    .disabled(true)
                Button(action: openFirstLetter) {
                    Label("First Letter", systemImage: "textformat.abc")
                }
                Divider()
                Button(role: .destructive, action: deleteNote) {
                    Label("Delete", systemImage: "trash")
                }
                .tint(.red)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(PhonePalette.ink)
                    .frame(width: 44, height: 44)
                    .phoneGlass(in: Circle(), interactive: true)
            }
            .buttonStyle(.plain)
            .frame(width: 44, height: 44)
            .menuOrder(.fixed)
            .tint(.white)
            .accessibilityLabel("Note Actions")
            .accessibilityIdentifier("note-actions")
            .offset(x: showsDone ? -56 : 0)

            doneButton
                .opacity(showsDone ? 1 : 0)
                .scaleEffect(showsDone || reduceMotion ? 1 : 0.65)
                .offset(x: showsDone || reduceMotion ? 0 : -28)
                .allowsHitTesting(showsDone)
                .accessibilityHidden(!showsDone)
        }
        .frame(width: 100, height: 44, alignment: .trailing)
        .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: showsDone)
        .disabled(editor.loadState != .ready)
    }

    private func openFirstLetter() {
        editor.finishEditing()
        Task {
            var lastError = "The editor is loading. Try Start again."
            for _ in 0..<8 {
                do {
                    practiceDocument = try await editor.practiceDocument()
                    showsFirstLetter = true
                    return
                } catch {
                    lastError = error.localizedDescription
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
            practiceError = lastError
        }
    }

    private func deleteNote() {
        editor.finishEditing()
        do {
            try library.deleteNote(id: noteID)
            dismiss()
        } catch {
            deletionError = error.localizedDescription
        }
    }

    private var doneButton: some View {
        PhoneGlassButton(symbol: "checkmark", title: "Done", fill: PhonePalette.confirmation, symbolSize: 18) {
            editor.finishEditing()
            library.retrySaves()
        }
        .accessibilityIdentifier("finish-editing")
    }

    private var readingControls: some View {
        HStack {
            HStack(spacing: 0) {
                Button(action: editor.insertChecklistAtEnd) {
                    readingSymbol("checklist")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Checklist")

                Menu {
                    Button(action: openRecorder) {
                        Label {
                            Text("Record Audio")
                        } icon: {
                            Image(systemName: "waveform")
                                .foregroundStyle(PhonePalette.ink)
                        }
                    }
                    .tint(PhonePalette.ink)
                } label: {
                    readingSymbol("paperclip")
                }
                .accessibilityLabel("Attachment")
            }
            .phoneGlass(in: Capsule())

            Spacer()
            PhoneComposeButton(action: createNote)
        }
        .padding(.horizontal, PhoneBrowseLayout.inset + 4)
        .padding(.vertical, 7)
    }

    private func openRecorder() {
        editor.pauseNotePlayback()
        if let live = recordingBox.liveCapture, !live.isFinished {
            recordingBox.show(live)
            return
        }
        let session = PhoneNoteRecording(noteID: noteID, library: library, editor: editor)
        recordingBox.rememberCapture(session)
        recordingBox.show(session)
    }

    private func readingSymbol(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 22, weight: .medium))
            .foregroundStyle(PhonePalette.ink)
            .frame(width: 56, height: 52)
            .contentShape(Rectangle())
    }

    private var formattingBar: some View {
        let controls = ScrollView(.horizontal) {
            HStack(spacing: 0) {
                Button(action: editor.showFormatPanel) {
                    Image(systemName: "textformat")
                        .font(.system(size: 22, weight: .medium))
                        .frame(width: 56, height: 48)
                        .foregroundStyle(PhonePalette.ink)
                }
                .accessibilityLabel("Text Styles")

                ForEach(Format.insertions) { format in
                    formatButton(format)
                }
            }
            .padding(.horizontal, 2)
        }
        .scrollIndicators(.hidden)
        .clipShape(Capsule())
        .buttonStyle(.plain)
        .accessibilityIdentifier("formatting-bar")

        return controls
            .phoneGlass(in: Capsule())
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
    }

    private func formatButton(_ format: Format) -> some View {
        Button {
            if let command = format.command { editor.format(command) }
        } label: {
            Image(systemName: format.symbol)
                .font(.system(size: 23, weight: .medium))
                .frame(width: 70, height: 48)
                .foregroundStyle(format.command == nil ? PhonePalette.secondaryInk.opacity(0.5) : PhonePalette.ink)
        }
        .disabled(format.command == nil)
        .accessibilityLabel(format.name)
    }

    private struct Format: Identifiable {
        let name: String
        let symbol: String
        let command: String?
        var id: String { name }

        static let insertions: [Format] = [
            .init(name: "Checklist", symbol: "checklist", command: "task"),
            .init(name: "Table", symbol: "tablecells", command: "table"),
            .init(name: "Attachment", symbol: "paperclip", command: nil),
            .init(name: "Drawing", symbol: "pencil.tip.crop.circle", command: nil),
            .init(name: "Bulleted List", symbol: "list.bullet", command: "bullet"),
            .init(name: "Numbered List", symbol: "list.number", command: "ordered"),
            .init(name: "Quote", symbol: "text.quote", command: "quote")
        ]
    }
}

/// Keeps a capture alive after the recorder sheet is pulled down, and while another card is open.
@MainActor
final class RecordingBox: ObservableObject {
    /// The recording the sheet is showing.
    @Published var session: PhoneNoteRecording?
    @Published var showsSheet = false
    /// The unfinished take. Opening a different card does not replace or stop it.
    private(set) var liveCapture: PhoneNoteRecording?

    func show(_ recording: PhoneNoteRecording) {
        session = recording
        showsSheet = true
    }

    func rememberCapture(_ recording: PhoneNoteRecording) {
        liveCapture = recording
    }

    /// Dismisses the sheet and forgets a recording that was saved or deleted.
    func finished(_ recording: PhoneNoteRecording) {
        showsSheet = false
        if session === recording { session = nil }
        if liveCapture === recording { liveCapture = nil }
    }
}
