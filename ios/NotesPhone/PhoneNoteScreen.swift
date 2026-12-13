import SwiftUI

struct PhoneNoteScreen: View {
    let library: PhoneLibrary
    let noteID: String
    let startsEditing: Bool
    @StateObject private var editor = PhoneEditor()
    @State private var showsTextStyles = false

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
            .background(PhonePalette.surface.ignoresSafeArea())
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(PhonePalette.surface, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                if editor.isEditing {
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
                if editor.isEditing {
                    formattingBar
                }
            }
            .onChange(of: editor.isEditing) { _, isEditing in
                if !isEditing { showsTextStyles = false }
            }
    }

    private var doneButton: some View {
        Button {
            editor.finishEditing()
            library.retrySaves()
        } label: {
            let checkmark = Image(systemName: "checkmark")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
            if #available(iOS 26, *) {
                checkmark.glassEffect(.regular.tint(PhonePalette.confirmation).interactive(), in: Circle())
            } else {
                checkmark.background(PhonePalette.confirmation, in: Circle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Done")
        .accessibilityIdentifier("finish-editing")
    }

    private var formattingBar: some View {
        let controls = ScrollView(.horizontal) {
            HStack(spacing: 0) {
                Button {
                    showsTextStyles.toggle()
                } label: {
                    Text("Aa")
                        .font(.system(size: 23, weight: .medium))
                        .frame(width: 70, height: 48)
                        .foregroundStyle(showsTextStyles ? PhonePalette.accent : PhonePalette.ink)
                }
                .accessibilityLabel("Text Styles")
                .accessibilityAddTraits(showsTextStyles ? .isSelected : [])

                ForEach(showsTextStyles ? Format.textStyles : Format.insertions) { format in
                    formatButton(format)
                }
            }
            .padding(.horizontal, 2)
        }
        .scrollIndicators(.hidden)
        .id(showsTextStyles)
        .clipShape(Capsule())
        .buttonStyle(.plain)
        .accessibilityIdentifier("formatting-bar")

        return Group {
            if #available(iOS 26, *) {
                controls.glassEffect(.regular, in: Capsule())
            } else {
                controls
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(PhonePalette.divider))
            }
        }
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

        static let textStyles: [Format] = [
            .init(name: "Bold", symbol: "bold", command: "bold"),
            .init(name: "Italic", symbol: "italic", command: "italic"),
            .init(name: "Underline", symbol: "underline", command: "underline"),
            .init(name: "Strikethrough", symbol: "strikethrough", command: "strike"),
            .init(name: "Heading", symbol: "textformat.size.larger", command: "heading"),
            .init(name: "Body Text", symbol: "text.alignleft", command: "body"),
            .init(name: "Pink Highlight", symbol: "highlighter", command: "highlight:pink")
        ]
    }
}
