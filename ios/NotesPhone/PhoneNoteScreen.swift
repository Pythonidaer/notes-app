import SwiftUI

struct PhoneNoteScreen: View {
    let library: PhoneLibrary
    let noteID: String
    let startsEditing: Bool
    let createNote: () -> Void
    @StateObject private var editor = PhoneEditor()
    @State private var showsRecordingInfo = false
    @State private var preferredHighlight = PhoneHighlightColor.pink
    @State private var highlightPaletteAnchor: CGRect?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var highlightColor: PhoneHighlightColor {
        PhoneHighlightColor(rawValue: editor.formatState.highlight) ?? preferredHighlight
    }

    var body: some View {
        PhoneEditorWebView(noteID: noteID, library: library, editor: editor, startsEditing: startsEditing)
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
                if editor.isEditing || editor.showsFormatPanel {
                    if #available(iOS 26, *) {
                        ToolbarItem(placement: .confirmationAction) {
                            doneButton
                        }
                        .sharedBackgroundVisibility(.hidden)
                    } else {
                        ToolbarItem(placement: .confirmationAction) {
                            doneButton
                        }
                    }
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
            .alert("Record Audio", isPresented: $showsRecordingInfo) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Audio recording will be available in the iPhone device trial.")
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
                    Button { showsRecordingInfo = true } label: {
                        Label("Record Audio", systemImage: "waveform")
                    }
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
