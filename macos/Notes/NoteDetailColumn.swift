import SwiftUI

struct NoteDetailColumn: View {
    @ObservedObject var store: LibraryStore
    var windowWidth: CGFloat
    var folderSidebarRequested: Bool
    var compactHeader: Bool
    @StateObject private var editor = EditorBridge()
    @State private var detailWidth: CGFloat = 0
    @State private var allocatedToolbarWidth: CGFloat?
    @State private var searchPresentation = NoteSearchPresentation()
    @State private var focusSearchOnExpansion = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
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
        .background { NoteToolbarSizing(compactHeader: compactHeader).frame(width: 0, height: 0) }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            detailWidth = $0
        }
        .background {
            if store.colorSchemeName == "dark" {
                NoteChrome.noteFill(for: store.colorSchemeName)
            }
        }
        .toolbar {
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

    private var openNote: NoteDetail? {
        store.openNote
    }

    private var noteIsOpen: Bool {
        openNote != nil
    }

    private var sidebarOpen: Bool {
        folderSidebarRequested && (detailWidth == 0 || windowWidth - detailWidth >= 380)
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

    private var preferredToolbarWidth: CGFloat {
        // The native item margins are 8 points on each side. The collapsed sidebar
        // also leaves a 44-point overflow item at the trailing edge.
        if !sidebarOpen {
            // The unified title and note-list menu retain a minimum width even
            // when the divider is dragged to their left.
            return max(0, min(detailWidth - 16, windowWidth - 400))
        }
        return max(0, detailWidth - 16)
    }

    private var toolbarWidth: CGFloat {
        if compactHeader { return allocatedToolbarWidth ?? preferredToolbarWidth }
        return min(allocatedToolbarWidth ?? preferredToolbarWidth, preferredToolbarWidth)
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
        let needsOverflow = compactHeader || roomForCommands < 36 + NoteFormatControls.pillWidth + 8 + 40
        let overflowSlot: CGFloat = needsOverflow ? 40 : 0
        let showsCreate = !needsOverflow || roomForCommands >= overflowSlot + 40
        let pillBudget = roomForCommands - overflowSlot - (showsCreate ? 36 : 0) - 8
        let visibleCount = (1...4).last { NoteFormatControls.pillWidth(for: $0) <= pillBudget } ?? 0
        let createAction: (() -> Void)? = showsCreate ? nil : { store.createNote() }
        let formatting = NoteFormatControls(
            editor: editor,
            enabled: noteIsOpen,
            noteID: openNote?.id,
            visibleCount: visibleCount,
            offersOverflow: needsOverflow,
            createNoteInOverflow: createAction,
            listArrangementInOverflow: compactHeader ? $store.listArrangement : nil,
            stretchesAcrossToolbar: true
        )

        return HStack(spacing: 0) {
            if showsCreate {
                createButton.fixedSize()
            }
            formatting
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
