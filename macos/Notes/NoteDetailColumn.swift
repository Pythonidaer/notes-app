import AppKit
import SwiftUI

struct NoteWorkspace: View {
    @ObservedObject var store: LibraryStore
    var windowWidth: CGFloat
    var compactHeader: Bool
    var sidebarOpen: Bool
    var preferredFolderWidth: CGFloat
    @Binding var newFolderShown: Bool
    var onToggleSidebar: () -> Void
    var onFolderWidthChange: (CGFloat) -> Void
    var onOpenInNewWindow: (String) -> Void
    var onWindowWidthChange: (CGFloat) -> Void
    @SceneStorage("library.files.width") private var preferredFilesWidth = 320.0
    @State private var dragOrigin: FolderSplitLayout.Columns?
    @StateObject private var editor = EditorBridge()
    @State private var allocatedToolbarWidth: CGFloat?
    @State private var headerOrigin: CGFloat = 92
    @State private var fullScreen = false
    @State private var searchPresentation = NoteSearchPresentation()
    @State private var focusSearchOnExpansion = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            LibraryWorkspaceColumns(
                width: geometry.size.width, reveal: sidebarOpen ? 1 : 0, fullScreen: fullScreen,
                folderPreference: preferredFolderWidth, filesPreference: CGFloat(preferredFilesWidth),
                folder: FolderSidebar(store: store, newFolderShown: $newFolderShown),
                files: Group {
                    if store.isShowingAudioLibrary {
                        audioContent
                    } else {
                        NoteListColumn(store: store, onOpenInNewWindow: onOpenInNewWindow)
                    }
                },
                editor: noteContent,
                combinesContentColumns: store.isShowingAudioLibrary,
                onDrag: { column, translation in
                    resizeColumn(column, by: translation, availableWidth: geometry.size.width)
                },
                onEndDrag: { dragOrigin = nil }
            )
        }
        .background {
            NoteToolbarSizing(
                onWindowWidthChange: onWindowWidthChange, onFullScreenChange: { fullScreen = $0 }
            )
                .frame(width: 0, height: 0)
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .toolbar {
            if #available(macOS 26.0, *), fullScreen {
                FullScreenWorkspaceToolbar(windowWidth: windowWidth) {
                    HStack(spacing: 8) {
                        workspaceHeader
                            .accessibilityElement(children: .contain)
                        if !compactHeader {
                            stableListMoreSlot
                        }
                        styledNoteControls
                    }
                    .accessibilityElement(children: .contain)
                }
            } else {
                standardToolbar
            }
        }
        .onChange(of: roomySearch) { _, roomy in
            searchPresentation.layoutChanged(isRoomy: roomy)
        }
        .onChange(of: showsSearchField) { _, shown in
            if !shown { focusSearchOnExpansion = false }
        }
    }

    @ToolbarContentBuilder private var standardToolbar: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarItem(id: "workspace-headers", placement: .navigation) { workspaceHeader }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(id: "workspace-headers", placement: .navigation) { workspaceHeader }
        }
        if !compactHeader {
            if #available(macOS 26.0, *) {
                ToolbarItem(id: "note-list-more", placement: .primaryAction) { stableListMoreSlot }
                    .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(id: "note-list-more", placement: .primaryAction) { stableListMoreSlot }
            }
        }
        if #available(macOS 26.1, *) {
            glassNoteControls.visibilityPriority(.high)
        } else if #available(macOS 26.0, *) {
            glassNoteControls
        } else {
            ToolbarItem(id: NoteToolbarSizing.itemIdentifier.rawValue, placement: .primaryAction) {
                styledNoteControls
            }
        }
    }

    private var listMoreMenu: some View {
        Menu {
            NoteListMenuActions(arrangement: $store.listArrangement)
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuIndicator(.hidden)
        .help("More")
        .accessibilityLabel("More")
    }

    private var stableListMoreSlot: some View {
        Color.clear
            .frame(width: 36, height: 36)
            .overlay {
                if !store.isShowingAudioLibrary {
                    if #available(macOS 26.0, *) {
                        listMoreMenu
                            .frame(width: 36, height: 36)
                            .glassEffect(.regular.interactive(), in: .circle)
                    } else {
                        listMoreMenu
                    }
                }
            }
            .animation(nil, value: store.isShowingAudioLibrary)
    }

    private var workspaceHeader: some View {
        LibraryWorkspaceHeader(
            windowWidth: windowWidth, origin: headerOrigin, reveal: sidebarOpen ? 1 : 0, fullScreen: fullScreen,
            folderPreference: preferredFolderWidth, filesPreference: CGFloat(preferredFilesWidth),
            compact: compactHeader,
            title: store.isShowingAudioLibrary ? "Audio" : NoteListHeader.title(for: store),
            count: store.isShowingAudioLibrary
                ? "\(store.audioLibraryItemsMatchingSearch().count) recordings"
                : NoteListHeader.subtitle(for: store, count: store.notesMatchingSearch().count),
            sidebarOpen: sidebarOpen,
            onNewFolder: { newFolderShown = true }, onToggle: onToggleSidebar
        )
        .background {
            ToolbarHeaderOrigin { headerOrigin = $0 }
                .frame(width: 0, height: 0)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func resizeColumn(_ column: WorkspaceDivider.Column, by translation: CGFloat, availableWidth: CGFloat) {
        guard abs(translation) > 0.5 || dragOrigin != nil else { return }
        let origin = dragOrigin ?? FolderSplitLayout.columns(
            in: availableWidth, folderPreference: preferredFolderWidth,
            filesPreference: CGFloat(preferredFilesWidth), reveal: sidebarOpen ? 1 : 0
        )
        dragOrigin = origin
        if column == .folders {
            let initialWidth = origin.folders - FolderSplitLayout.folderLeadingSpace
            let preference = FolderSplitLayout.folderPreference(after: translation, from: initialWidth)
            onFolderWidthChange(preference)
            guard !store.isShowingAudioLibrary else { return }
            let current = FolderSplitLayout.folderWidth(for: availableWidth, preferredWidth: preference)
            let workspace = availableWidth - current - FolderSplitLayout.folderLeadingSpace
            preferredFilesWidth = Double(FolderSplitLayout.filesWidth(in: workspace, holdingEditorWidth: origin.editor))
        } else {
            preferredFilesWidth = Double(FolderSplitLayout.filesWidth(
                in: availableWidth - origin.folders, preferredWidth: origin.files + translation
            ))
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

    private var audioContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let message = statusMessage {
                Text(message)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
            AudioLibraryTable(
                items: store.audioLibraryItemsMatchingSearch(),
                sort: store.audioLibrarySort,
                playback: AudioPlaybackCoordinator.shared,
                onSort: { store.sortAudioLibrary(by: $0) },
                onUnavailable: { store.refreshAudioLibrary() },
                onMenuAction: handleAudioLibraryAction,
                onOpenNote: { store.openAudioLibraryNote(id: $0) }
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func handleAudioLibraryAction(_ item: AudioLibraryItem, _ action: AudioLibraryMenuAction) {
        switch action {
        case .rename:
            presentAudioLibraryRename(item)
        case .delete:
            store.askToDeleteAudioLibraryItem(item)
        case .convertToMP3:
            store.convertAudioLibraryItem(item, to: .mp3)
        case .convertToM4A:
            store.convertAudioLibraryItem(item, to: .m4a)
        case .convertToWAV:
            store.convertAudioLibraryItem(item, to: .wav)
        }
    }

    private func presentAudioLibraryRename(_ item: AudioLibraryItem) {
        let alert = NSAlert()
        alert.messageText = "Rename"
        alert.informativeText = "Choose a name for this recording."
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: item.displayName)
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        DispatchQueue.main.async {
            field.currentEditor()?.selectAll(nil)
        }
        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return }
        store.renameAudioLibraryItem(item, to: field.stringValue)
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
            styledNoteControls
        }
        .sharedBackgroundVisibility(.hidden)
    }

    @ViewBuilder private var styledNoteControls: some View {
        if #available(macOS 26.0, *) {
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
        } else {
            noteControls(createButton: createNoteButton.buttonStyle(.bordered),
                         compactSearchButton: compactSearchButton.buttonStyle(.bordered))
        }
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
            // Both sources use the same toolbar item, command footprint and search field.
            ZStack {
                ToolbarDragSpace(minLength: 0)
                HStack(spacing: 0) {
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
                }
                .opacity(store.isShowingAudioLibrary ? 0 : 1)
                .allowsHitTesting(!store.isShowingAudioLibrary)
                .accessibilityHidden(store.isShowingAudioLibrary)
            }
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
        .animation(nil, value: store.isShowingAudioLibrary)
        .accessibilityElement(children: .contain)
    }

    private func inlineSearch(width: CGFloat) -> some View {
        let isAudio = store.isShowingAudioLibrary
        return NoteSearchField(
            text: isAudio ? $store.audioSearchText : $store.searchText,
            scope: isAudio ? .constant(nil) : $store.searchScope,
            isAudioSearch: isAudio,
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

/// Aligns the toolbar content with the same edges used by the workspace below it.
private struct LibraryWorkspaceHeader: View, Animatable {
    var windowWidth: CGFloat
    var origin: CGFloat
    var reveal: CGFloat
    var fullScreen: Bool
    var folderPreference: CGFloat
    var filesPreference: CGFloat
    var compact: Bool
    var title: String
    var count: String
    var sidebarOpen: Bool
    var onNewFolder: () -> Void
    var onToggle: () -> Void
    @Environment(\.appearsActive) private var appearsActive
    private let buttonWidth: CGFloat = 44

    var animatableData: CGFloat {
        get { reveal }
        set { reveal = newValue }
    }

    var body: some View {
        let widths = FolderSplitLayout.columns(
            in: windowWidth, folderPreference: folderPreference, filesPreference: filesPreference, reveal: reveal
        )
        let showsNewFolder = sidebarOpen
            && widths.folderHeaderLeadingSpace(toolbarOrigin: origin, controlsWidth: 2 * buttonWidth) != nil
        let controlsWidth = showsNewFolder ? 2 * buttonWidth : buttonWidth
        let leadingSpace = widths.folderHeaderLeadingSpace(toolbarOrigin: origin, controlsWidth: controlsWidth) ?? 0
        let titlePadding: CGFloat = compact || widths.folders == 0 ? 4 : 16
        let controlsEdge = origin + leadingSpace + controlsWidth
        let titleSpace = max(0, widths.folders + widths.files - controlsEdge - titlePadding - 8)
        HStack(spacing: 0) {
            Color.clear.frame(width: leadingSpace, height: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if showsNewFolder {
                headerButton("New Folder", symbol: "folder.badge.plus", action: onNewFolder)
            }
            headerButton(sidebarOpen ? "Hide Sidebar" : "Show Sidebar", symbol: "sidebar.left", action: onToggle)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .bold))
                Text(count).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .frame(width: min(compact ? 51 : 112, titleSpace), alignment: .leading)
            .padding(.leading, titlePadding)
            .opacity(appearsActive ? 1 : 0.48)
            .accessibilityElement(children: .combine)
        }
        .frame(height: 36)
        .background(alignment: .leading) {
            if fullScreen && widths.folders > 9 {
                // In a full-screen space AppKit clips the workspace backing at the toolbar edge.
                FolderSidebarSurface(fullScreen: true, titlebarCap: true)
                    .frame(width: widths.folders - 9, height: 45)
                    .frame(height: 44, alignment: .top)
                    .clipped()
                    .offset(x: 8 - origin, y: 4)
            }
        }
    }

    private func headerButton(_ label: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17))
                .frame(width: buttonWidth, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Reads the native toolbar's leading margin, which changes in full screen.
private struct ToolbarHeaderOrigin: NSViewRepresentable {
    var onChange: (CGFloat) -> Void

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ anchor: Anchor, context: Context) {
        anchor.onChange = onChange
        anchor.report()
    }

    final class Anchor: NSView {
        var onChange: ((CGFloat) -> Void)?
        private var lastOrigin: CGFloat?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            report()
        }

        override func layout() {
            super.layout()
            report()
        }

        func report() {
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                let origin = self.convert(.zero, to: nil).x.rounded()
                guard self.lastOrigin != origin else { return }
                self.lastOrigin = origin
                self.onChange?(origin)
            }
        }
    }
}

/// A single layout owns the columns. The reveal fraction is the only animated sizing input.
private struct LibraryWorkspaceColumns<Folder: View, Files: View, Editor: View>: View, Animatable {
    var width: CGFloat
    var reveal: CGFloat
    var fullScreen: Bool
    var folderPreference: CGFloat
    var filesPreference: CGFloat
    var folder: Folder
    var files: Files
    var editor: Editor
    var combinesContentColumns: Bool
    var onDrag: (WorkspaceDivider.Column, CGFloat) -> Void
    var onEndDrag: () -> Void

    var animatableData: CGFloat {
        get { reveal }
        set { reveal = newValue }
    }

    var body: some View {
        let widths = FolderSplitLayout.columns(
            in: width, folderPreference: folderPreference, filesPreference: filesPreference, reveal: reveal
        )
        let paneWidth = max(0, widths.folders - 1)
        let revealedWidth = FolderSplitLayout.folderWidth(for: width, preferredWidth: folderPreference)
            + FolderSplitLayout.folderLeadingSpace - 1
        HStack(spacing: 0) {
            folder.padding(.leading, FolderSplitLayout.folderLeadingSpace)
                .frame(width: min(width, revealedWidth))
                .frame(width: paneWidth, alignment: .trailing)
                .padding(.bottom, 8)
                .clipped()
                .background {
                    FolderSidebarSurface(fullScreen: fullScreen)
                        .padding(.leading, 8)
                        .padding(.top, 8)
                        .padding(.bottom, 8)
                        .ignoresSafeArea(.container, edges: .top)
                }
                .accessibilityHidden(reveal < 1 || widths.folders == 0)
                .allowsHitTesting(reveal >= 1 && widths.folders > 0)
            Color.clear
                .frame(width: min(1, widths.folders))
                .accessibilityHidden(true)
            if combinesContentColumns {
                files.frame(width: widths.files + widths.editor + 1).clipped()
                editor.frame(width: 0).clipped().accessibilityHidden(true)
            } else {
                files.frame(width: widths.files).clipped()
                Rectangle().fill(Color(nsColor: .separatorColor))
                    .frame(width: 1)
                    .accessibilityHidden(true)
                editor.frame(width: widths.editor).clipped()
            }
        }
        .frame(maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
            GeometryReader { geometry in
                if reveal >= 1 && widths.folders > 0 {
                    divider(.folders, name: "Folders divider", edge: widths.folders, height: geometry.size.height)
                }
                if !combinesContentColumns {
                    divider(.files, name: "Files divider", edge: widths.folders + widths.files, height: geometry.size.height)
                }
            }
        }
    }

    private func divider(_ column: WorkspaceDivider.Column, name: String, edge: CGFloat, height: CGFloat) -> some View {
        WorkspaceDivider(onDrag: { onDrag(column, $0) }, onEnd: onEndDrag)
            .frame(width: 9, height: height)
            .offset(x: edge - 4.5)
            .accessibilityLabel(name)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: onDrag(column, 10)
                case .decrement: onDrag(column, -10)
                @unknown default: return
                }
                onEndDrag()
            }
    }
}

/// Keeps the visible rule thin while giving the pointer a native resize cursor and a wider target.
private struct WorkspaceDivider: NSViewRepresentable {
    enum Column { case folders, files }

    var onDrag: (CGFloat) -> Void
    var onEnd: () -> Void

    func makeNSView(context: Context) -> Handle { Handle() }

    func updateNSView(_ handle: Handle, context: Context) {
        handle.onDrag = onDrag
        handle.onEnd = onEnd
    }

    final class Handle: NSView {
        var onDrag: ((CGFloat) -> Void)?
        var onEnd: (() -> Void)?
        private var start: CGFloat?

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }

        override func mouseDown(with event: NSEvent) {
            start = event.locationInWindow.x
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            onDrag?(event.locationInWindow.x - start)
        }

        override func mouseUp(with event: NSEvent) {
            start = nil
            onEnd?()
        }
    }
}
