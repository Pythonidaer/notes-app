import AppKit
import SwiftUI

struct NoteWorkspace: View {
    @ObservedObject var store: LibraryStore
    var windowWidth: CGFloat
    var compactHeader: Bool
    var preferredFolderWidth: CGFloat?
    var fitFolderOnShow: Bool
    var onFolderWidthChange: (CGFloat) -> Void
    var onOpenInNewWindow: (String) -> Void
    var onWindowWidthChange: (CGFloat) -> Void
    @StateObject private var editor = EditorBridge()
    @State private var allocatedToolbarWidth: CGFloat?
    @State private var searchPresentation = NoteSearchPresentation()
    @State private var focusSearchOnExpansion = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HSplitView {
            NoteListColumn(store: store, onOpenInNewWindow: onOpenInNewWindow)
                .frame(minWidth: FolderSplitLayout.fileListMinimumWidth, idealWidth: 320, maxWidth: .infinity)
            noteContent
        }
        // A native split flush to the safe-area edge can extend into the unified toolbar.
        .padding(.top, 1)
        .background {
            NoteToolbarSizing(
                compactHeader: compactHeader,
                onWindowWidthChange: onWindowWidthChange,
                onFolderWidthChange: onFolderWidthChange,
                preferredFolderWidth: preferredFolderWidth,
                fitFolderOnShow: fitFolderOnShow
            )
                .frame(width: 0, height: 0)
        }
        .background {
            if !compactHeader {
                Color.clear
                    .navigationTitle(NoteListHeader.title(for: store))
                    .navigationSubtitle(NoteListHeader.subtitle(for: store, count: store.notesMatchingSearch().count))
            }
        }
        .toolbar {
            if !compactHeader {
                ToolbarItem(id: "note-list-more", placement: .primaryAction) {
                    Menu {
                        NoteListMenuActions(arrangement: $store.listArrangement)
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuIndicator(.hidden)
                    .help("More")
                    .accessibilityLabel("More")
                }
            }
            if #available(macOS 26.1, *) {
                glassNoteControls.visibilityPriority(.high)
            } else if #available(macOS 26.0, *) {
                glassNoteControls
            } else {
                ToolbarItem(id: NoteToolbarSizing.itemIdentifier.rawValue, placement: .primaryAction) {
                    noteControls(createButton: createNoteButton.buttonStyle(.bordered),
                                 compactSearchButton: compactSearchButton.buttonStyle(.bordered))
                }
            }
        }
        .onChange(of: roomySearch) { _, roomy in
            searchPresentation.layoutChanged(isRoomy: roomy)
        }
        .onChange(of: showsSearchField) { _, shown in
            if !shown { focusSearchOnExpansion = false }
        }
    }

    private var noteContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let message = statusMessage {
                Text(message)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }
            NoteCanvas(
                editor: editor,
                store: store,
                note: openNote,
                isLoading: store.isLoadingNote,
                colorSchemeName: store.colorSchemeName,
                focusWhenReady: store.editing,
                onAppendToNote: { html, noteID in store.appendHTML(html, toNoteWithID: noteID) },
                onEditStoredAudio: { edit, path, noteID in store.editAudio(edit, at: path, inNoteID: noteID) },
                onEmptyClick: { store.startNoteInEmptyFolder() }
            )
            BatchTranscriptionProgress()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if store.colorSchemeName == "dark" {
                NoteChrome.noteFill(for: store.colorSchemeName)
            }
        }
    }

    private var openNote: NoteDetail? {
        store.openNote
    }

    private var noteIsOpen: Bool {
        openNote != nil
    }

    private var statusMessage: String? {
        store.status.isEmpty ? nil : store.status
    }

    private var createNoteButton: some View {
        Button(action: store.createNote) {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 17))
                .offset(y: -1)
                .frame(width: 30, height: 30)
        }
        .help("Create a note")
        .accessibilityLabel("Create a note")
    }

    @available(macOS 26.0, *)
    private var glassNoteControls: some CustomizableToolbarContent {
        ToolbarItem(id: NoteToolbarSizing.itemIdentifier.rawValue, placement: .primaryAction) {
            noteControls(
                createButton: createNoteButton
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.small),
                compactSearchButton: compactSearchButton
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.small)
            )
        }
        .sharedBackgroundVisibility(.hidden)
    }

    private var formattingLayoutWidth: CGFloat {
        // Budget from window chrome so dragging the content divider cannot change the pill.
        max(0, windowWidth - 400)
    }

    private var listSeparatorWidth: CGFloat {
        compactHeader ? 0 : 9
    }

    private var toolbarWidth: CGFloat {
        max(0, (allocatedToolbarWidth ?? formattingLayoutWidth) - listSeparatorWidth)
    }

    private var roomySearch: Bool {
        toolbarWidth >= 36 + NoteFormatControls.pillWidth
            + NoteSearchField.fieldWidth + NoteSearchField.focusRingOutset * 2 + 16
    }

    private var showsSearchField: Bool {
        searchPresentation.showsField(isRoomy: roomySearch)
    }

    private var compactSearchButton: some View {
        Button {
            focusSearchOnExpansion = true
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.17)) {
                searchPresentation.expand()
            }
        } label: {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 17))
                .frame(width: 30, height: 30)
        }
        .help("Search")
        .accessibilityLabel("Search")
    }

    private func noteControls<CreateButton: View, SearchButton: View>(
        createButton: CreateButton,
        compactSearchButton: SearchButton
    ) -> some View {
        let ring = NoteSearchField.focusRingOutset
        let searchWidth = !showsSearchField || roomySearch ? NoteSearchField.fieldWidth
            : min(NoteSearchField.fieldWidth, max(116, toolbarWidth - 48))
        let searchSlot = (showsSearchField ? searchWidth : 36) + ring * 2
        let roomForCommands = toolbarWidth - searchSlot
        // Keep room for the menu during the final one-to-zero hidden-action transition.
        let needsOverflow = compactHeader || min(toolbarWidth, formattingLayoutWidth) - searchSlot
            < 36 + NoteFormatControls.pillWidth + 8 + 40
        let overflowSlot: CGFloat = needsOverflow ? 40 : 0
        let showsCreate = !needsOverflow || roomForCommands >= overflowSlot + 40
        let pillBudget = NoteToolbarSizing.formattingBudget(
            toolbarWidth: toolbarWidth,
            layoutWidth: formattingLayoutWidth,
            reservedWidth: searchSlot + overflowSlot + (showsCreate ? 36 : 0) + 8
        )
        let visibleCount = (1...4).last { NoteFormatControls.pillWidth(for: $0) <= pillBudget } ?? 0
        let groupsCompactActions = compactHeader && visibleCount <= 1
        let createAction: (() -> Void)? = showsCreate ? nil : { store.createNote() }
        let formatting = NoteFormatControls(
            editor: editor,
            enabled: noteIsOpen,
            noteID: openNote?.id,
            visibleCount: visibleCount,
            offersOverflow: needsOverflow,
            createNoteInOverflow: createAction,
            listArrangementInOverflow: compactHeader ? $store.listArrangement : nil,
            stretchesAcrossToolbar: !groupsCompactActions
        )

        return HStack(spacing: 0) {
            if !compactHeader {
                Divider()
                    .frame(width: 1, height: 28)
                    .padding(.trailing, listSeparatorWidth - 1)
            }
            if groupsCompactActions {
                ToolbarDragSpace(minLength: 0)
            }
            if showsCreate {
                createButton.fixedSize()
                    .padding(.trailing, groupsCompactActions ? 4 : 0)
            }
            formatting
                .padding(.trailing, groupsCompactActions ? 4 : 0)
            if showsSearchField {
                inlineSearch(width: searchWidth)
                    .transition(.identity)
            } else {
                compactSearchButton.fixedSize()
                    .padding(.horizontal, ring)
                    .transition(.identity)
            }
        }
        .frame(minWidth: NoteToolbarSizing.minimumWidth,
               idealWidth: NoteToolbarSizing.minimumWidth, maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            allocatedToolbarWidth = $0
        }
        .accessibilityElement(children: .contain)
    }

    private func inlineSearch(width: CGFloat) -> some View {
        NoteSearchField(
            text: $store.searchText,
            scope: $store.searchScope,
            focusOnAppear: focusSearchOnExpansion,
            width: width,
            onFocusChange: { focused in
                if !focused { focusSearchOnExpansion = false }
            }
        )
        .fixedSize()
    }
}

/// Makes an otherwise empty part of a hosted toolbar item act like the title bar.
struct ToolbarDragSpace: View {
    var minLength: CGFloat

    var body: some View {
        Spacer(minLength: minLength)
            .frame(height: 36)
            .background { DragSurface() }
            .accessibilityHidden(true)
    }

    private struct DragSurface: NSViewRepresentable {
        func makeNSView(context: Context) -> DragView { DragView() }

        func updateNSView(_ view: DragView, context: Context) {}
    }

    private final class DragView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}
