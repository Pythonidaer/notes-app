import AppKit
import SwiftUI

private let headerTextInset: CGFloat = 16

struct NoteTable: NSViewRepresentable {
    var groups: [NoteCalendar.Group]
    var selectedID: String?
    var query: String = ""
    /// Search results show the folder name, including a suggestion with no typed words.
    var showsResultFolder: Bool = false
    var folderNames: [String: String] = [:]
    var folders: [Folder] = []
    /// Opens the clicked note. Returns false when it could not open, and the previous row is selected again.
    var onSelect: (String) -> Bool
    var onMove: (String, String) -> Void = { _, _ in }
    var onDuplicate: (String) -> Void = { _ in }
    var onDelete: (String) -> Void = { _ in }
    var onOpenInNewWindow: (String) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NoteListView()
        table.headerView = nil
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.allowsColumnResizing = false
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        table.selectionHighlightStyle = .none
        table.style = .plain
        table.rowSizeStyle = .custom
        table.backgroundColor = .clear
        table.gridStyleMask = []
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.focusRingType = .none
        table.usesAutomaticRowHeights = false
        let column = NSTableColumn(identifier: Coordinator.columnID)
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = context.coordinator
        table.menu = menu
        context.coordinator.table = table
        context.coordinator.startTrackingClicks()

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.contentView.drawsBackground = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.onSelect = onSelect
        context.coordinator.onMove = onMove
        context.coordinator.onDelete = onDelete
        context.coordinator.onDuplicate = onDuplicate
        context.coordinator.onOpenInNewWindow = onOpenInNewWindow
        context.coordinator.apply(
            groups: groups,
            selectedID: selectedID,
            query: query,
            showsResultFolder: showsResultFolder,
            folderNames: folderNames,
            folders: folders
        )
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        static let columnID = NSUserInterfaceItemIdentifier("note")

        weak var table: NoteListView?
        private var clickMonitor: Any?
        var onSelect: (String) -> Bool = { _ in true }
        var onMove: (String, String) -> Void = { _, _ in }
        var onDelete: (String) -> Void = { _ in }
        var onDuplicate: (String) -> Void = { _ in }
        var onOpenInNewWindow: (String) -> Void = { _ in }
        private var contextNoteID: String?
        private var rows: [Row] = []
        private var signature = ""
        private var selectedID: String?
        private var query = ""
        private var showsResultFolder = false
        private var folderNames: [String: String] = [:]
        private var folders: [Folder] = []
        private var suppress = false

        deinit {
            if let clickMonitor {
                NSEvent.removeMonitor(clickMonitor)
            }
        }

        /// Clicks in the list use the accent fill. A click in the note, or anywhere else, switches it to gray.
        func startTrackingClicks() {
            guard clickMonitor == nil else { return }
            clickMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] event in
                self?.trackClick(event)
                return event
            }
        }

        func apply(
            groups: [NoteCalendar.Group],
            selectedID: String?,
            query: String,
            showsResultFolder: Bool,
            folderNames: [String: String],
            folders: [Folder]
        ) {
            self.selectedID = selectedID
            self.query = query
            self.showsResultFolder = showsResultFolder
            self.folderNames = folderNames
            self.folders = folders
            let next = Self.flatten(groups, query: query, folderNames: folderNames)
            let nextSignature = "\(showsResultFolder)\n" + next.map(\.signature).joined(separator: "\n")
            if nextSignature != signature {
                signature = nextSignature
                rows = next
                table?.reloadData()
            }
            showSelection()
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            rows.count
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            switch rows[row] {
            case .header:
                44
            case .note:
                showsSearchResult ? NoteListMetrics.searchRowHeight : NoteListMetrics.rowHeight
            }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            switch rows[row] {
            case .header(let title):
                let cell = (tableView.makeView(withIdentifier: Self.headerID, owner: self) as? NoteHeaderCell)
                    ?? NoteHeaderCell()
                cell.identifier = Self.headerID
                cell.configure(title)
                return cell
            case .note(let note, let query, let folder):
                let cell = (tableView.makeView(withIdentifier: Self.columnID, owner: self) as? NoteRowCell)
                    ?? NoteRowCell()
                cell.identifier = Self.columnID
                let excerpt = NoteSearch.excerpt(in: note.searchText, query: query)
                let detail = !query.isEmpty && !excerpt.isEmpty ? excerpt : NoteCalendar.listPreview(note.opening)
                cell.configure(
                    title: NoteCalendar.listTitle(note.title),
                    date: NoteCalendar.format(note),
                    detail: detail,
                    query: query,
                    folderName: showsSearchResult ? folder : ""
                )
                return cell
            }
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let identifier = NSUserInterfaceItemIdentifier("note-row")
            let view = (tableView.makeView(withIdentifier: identifier, owner: self) as? NotesSelectionRow)
                ?? NotesSelectionRow()
            view.identifier = identifier
            if case .header = rows[row] {
                view.kind = .plain
            } else {
                view.kind = .note
            }
            return view
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            if case .note = rows[row] { return true }
            return false
        }

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            guard case .note(let note, _, _) = rows[row] else { return nil }
            return LibraryDrag.writer(LibraryDrag.payload(noteID: note.id))
        }

        func tableView(
            _ tableView: NSTableView,
            draggingSession session: NSDraggingSession,
            willBeginAt screenPoint: NSPoint,
            forRowIndexes rowIndexes: IndexSet
        ) {
            guard let row = rowIndexes.first, case .note(let note, _, _) = rows[row] else { return }
            LibraryDrag.current = LibraryDrag.payload(noteID: note.id)
        }

        func tableView(
            _ tableView: NSTableView,
            draggingSession session: NSDraggingSession,
            endedAt screenPoint: NSPoint,
            operation: NSDragOperation
        ) {
            LibraryDrag.current = nil
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard let table else { return }
            table.enumerateAvailableRowViews { rowView, row in
                (rowView as? NotesSelectionRow)?.sync(selected: table.isRowSelected(row))
            }
            guard !suppress else { return }
            let row = table.selectedRow
            guard row >= 0, case .note(let note, _, _) = rows[row] else { return }
            guard note.id != selectedID else { return }
            let previousID = selectedID
            selectedID = note.id
            guard onSelect(note.id) else {
                selectedID = previousID
                showSelection()
                return
            }
        }

        private func showSelection() {
            guard let table else { return }
            let row = rows.firstIndex { item in
                if case .note(let note, _, _) = item { return note.id == selectedID }
                return false
            }
            suppress = true
            if let row {
                if table.selectedRow != row {
                    table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                    table.scrollRowToVisible(row)
                }
            } else if table.selectedRow >= 0 {
                table.deselectAll(nil)
            }
            suppress = false
        }

        private var showsSearchResult: Bool {
            showsResultFolder || !query.isEmpty
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let table, table.clickedRow >= 0, table.clickedRow < rows.count,
                  case .note(let note, _, _) = rows[table.clickedRow] else { return }
            contextNoteID = note.id
            if table.selectedRow != table.clickedRow {
                table.selectRowIndexes(IndexSet(integer: table.clickedRow), byExtendingSelection: false)
            }
            menu.addItem(command("Open Note in New Window", symbol: "arrow.up.right.square", action: #selector(openContextNoteInNewWindow(_:))))
            menu.addItem(.separator())
            menu.addItem(command("Duplicate Note", symbol: "plus.square.on.square", action: #selector(duplicateContextNote(_:))))
            menu.addItem(.separator())
            menu.addItem(moveMenu(excluding: note.folderID))
            menu.addItem(.separator())
            menu.addItem(command("Delete", symbol: "trash", action: #selector(deleteContextNote(_:))))
        }

        @objc func deleteContextNote(_ sender: Any?) {
            guard let contextNoteID else { return }
            onDelete(contextNoteID)
        }

        @objc func moveContextNote(_ sender: NSMenuItem) {
            guard let contextNoteID, let folderID = sender.representedObject as? String else { return }
            onMove(contextNoteID, folderID)
        }

        @objc func openContextNoteInNewWindow(_ sender: Any?) {
            guard let contextNoteID else { return }
            onOpenInNewWindow(contextNoteID)
        }

        @objc func duplicateContextNote(_ sender: Any?) {
            guard let contextNoteID else { return }
            onDuplicate(contextNoteID)
        }

        private func command(_ title: String, symbol: String, action: Selector) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            return item
        }

        private func moveMenu(excluding currentFolderID: String?) -> NSMenuItem {
            let item = command("Move to", symbol: "folder", action: #selector(moveContextNote(_:)))
            item.action = nil
            item.target = nil
            let submenu = NSMenu()
            submenu.autoenablesItems = false
            for entry in moveMenuFolderEntries(folders) {
                let destination = NSMenuItem(title: entry.folder.name, action: #selector(moveContextNote(_:)), keyEquivalent: "")
                destination.target = self
                destination.representedObject = entry.folder.id
                destination.indentationLevel = entry.depth
                destination.isEnabled = entry.folder.id != currentFolderID
                submenu.addItem(destination)
            }
            item.submenu = submenu
            item.isEnabled = !submenu.items.isEmpty
            return item
        }

        private func trackClick(_ event: NSEvent) {
            guard let table, let eventWindow = event.window, !eventWindow.className.contains("Menu") else { return }
            let host = table.enclosingScrollView ?? table
            let inList = eventWindow === table.window && host.bounds.contains(host.convert(event.locationInWindow, from: nil))
            let quiet = !inList
            guard table.noteSelectionIsQuiet != quiet else { return }
            table.noteSelectionIsQuiet = quiet
            table.refreshSelectionAppearance()
        }

        private static let headerID = NSUserInterfaceItemIdentifier("header")

        private static func flatten(
            _ groups: [NoteCalendar.Group],
            query: String,
            folderNames: [String: String]
        ) -> [Row] {
            groups.flatMap { group in
                let notes = group.notes.map { note in
                    Row.note(note, query: query, folder: folderNames[note.folderID ?? ""] ?? "")
                }
                guard !group.label.isEmpty else { return notes }
                return [Row.header(group.label)] + notes
            }
        }
    }
}

private enum Row {
    case header(String)
    case note(NoteSummary, query: String, folder: String)

    var signature: String {
        switch self {
        case .header(let title):
            return "header:\(title)"
        case .note(let note, let query, let folder):
            let excerpt = NoteSearch.excerpt(in: note.searchText, query: query)
            let detail = query.isEmpty || excerpt.isEmpty ? note.opening : excerpt
            return "note:\(note.id)|\(note.title)|\(NoteCalendar.format(note))|\(detail)|\(query)|\(folder)"
        }
    }
}

private final class NoteHeaderCell: NSTableCellView {
    private let divider = NSView()
    private var dividerHeight = NSLayoutConstraint()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let title = NSTextField(labelWithString: "")
        title.translatesAutoresizingMaskIntoConstraints = false
        title.font = NoteTypography.noteListSection
        title.textColor = .labelColor
        title.lineBreakMode = .byTruncatingTail
        title.isEditable = false
        title.isSelectable = false
        title.refusesFirstResponder = true
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.wantsLayer = true
        textField = title
        addSubview(title)
        addSubview(divider)
        dividerHeight = divider.heightAnchor.constraint(equalToConstant: 1)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: headerTextInset),
            title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            title.bottomAnchor.constraint(equalTo: divider.topAnchor, constant: -6),
            divider.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            divider.bottomAnchor.constraint(equalTo: bottomAnchor),
            dividerHeight
        ])
        refreshDivider()
    }

    required init?(coder: NSCoder) {
        nil
    }

    func configure(_ title: String) {
        textField?.stringValue = title
    }

    override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? 2
        dividerHeight.constant = 1 / scale
        refreshDivider()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshDivider()
    }

    private func refreshDivider() {
        divider.layer?.backgroundColor = NSColor.separatorColor.cgColor
    }
}

/// The note list. A click in the list draws the selection in the accent color. A click elsewhere draws it gray.
final class NoteListView: NSTableView {
    /// Starts quiet because the note column opens with the editor active.
    var noteSelectionIsQuiet = true
    private var keyObservers: [NSObjectProtocol] = []

    /// Accent fill while the list is the column that was just clicked, and the window is key.
    var showsAccentSelection: Bool {
        guard let window, window.isKeyWindow else { return false }
        return !noteSelectionIsQuiet
    }

    func refreshSelectionAppearance() {
        enumerateAvailableRowViews { rowView, _ in
            (rowView as? NotesSelectionRow)?.updateSelectionAppearance()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in keyObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        keyObservers.removeAll()
        guard let window else { return }
        let names = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification]
        for name in names {
            keyObservers.append(
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    self?.refreshSelectionAppearance()
                }
            )
        }
    }

    deinit {
        for observer in keyObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}

func moveMenuFolderEntries(_ folders: [Folder]) -> [(folder: Folder, depth: Int)] {
    let grouped = Dictionary(grouping: folders, by: { $0.parentID ?? "" })
    func ordered(_ parent: String) -> [Folder] {
        (grouped[parent] ?? []).sorted { left, right in
            if left.position != right.position { return left.position < right.position }
            return left.name.localizedCaseInsensitiveCompare(right.name) == .orderedAscending
        }
    }
    var entries: [(folder: Folder, depth: Int)] = []
    func walk(_ parent: String, depth: Int) {
        for folder in ordered(parent) {
            entries.append((folder, depth))
            walk(folder.id, depth: depth + 1)
        }
    }
    walk("", depth: 0)
    return entries
}


func audioMoveFolderEntries(_ folders: [Folder]) -> [(id: String?, name: String, depth: Int)] {
    [(nil, "Unfiled", 0)] + moveMenuFolderEntries(folders).map { ($0.folder.id, $0.folder.name, $0.depth) }
}

func audioMoveNoteEntries(_ notes: [NoteSummary], folderID: String?, excluding sourceID: String)
    -> [(id: String, label: String)] {
    let candidates = notes.filter { $0.folderID == folderID && $0.id != sourceID }.sorted {
        let order = NoteCalendar.listTitle($0.title).localizedStandardCompare(NoteCalendar.listTitle($1.title))
        return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
    }
    let groups = Dictionary(grouping: candidates) { NoteCalendar.listTitle($0.title) }
    return candidates.enumerated().map { index, note in
        let title = NoteCalendar.listTitle(note.title)
        guard (groups[title]?.count ?? 0) > 1 else { return (note.id, title) }
        let preview = note.opening.isEmpty ? NoteCalendar.heading(note.createdAtSource) : note.opening
        return (note.id, "\(title) — \(preview) (\(index + 1))")
    }
}

struct AudioLibraryTable: NSViewRepresentable {
    var items: [AudioLibraryItem]
    var sort: AudioLibrarySort
    @ObservedObject var playback: AudioPlaybackCoordinator
    var onSort: (AudioLibrarySortColumn) -> Void
    var onUnavailable: () -> Void
    var onMenuAction: (AudioLibraryItem, AudioLibraryMenuAction) -> Void
    var onOpenNote: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(playback: playback)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.headerView = AudioLibraryHeaderView()
        table.columnAutoresizingStyle = .reverseSequentialColumnAutoresizingStyle
        table.allowsColumnReordering = false
        table.allowsColumnResizing = true
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        table.selectionHighlightStyle = .none
        table.style = .plain
        table.rowHeight = 40
        table.intercellSpacing = .zero
        table.gridStyleMask = []
        table.backgroundColor = .clear
        table.focusRingType = .none
        for definition in Coordinator.columns {
            let column = NSTableColumn(identifier: definition.id)
            column.title = definition.title
            column.headerCell = AudioLibraryHeaderCell(title: definition.title, alignment: definition.alignment)
            column.width = definition.width
            column.minWidth = definition.minWidth
            column.maxWidth = definition.maxWidth
            column.resizingMask = definition.resizingMask
            table.addTableColumn(column)
        }
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        context.coordinator.table = table

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.contentView.drawsBackground = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.playback = playback
        context.coordinator.sort = sort
        context.coordinator.onSort = onSort
        context.coordinator.onUnavailable = onUnavailable
        context.coordinator.onMenuAction = onMenuAction
        context.coordinator.onOpenNote = onOpenNote
        context.coordinator.apply(items)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        struct Column {
            let id: NSUserInterfaceItemIdentifier
            let title: String
            let width: CGFloat
            let minWidth: CGFloat
            let maxWidth: CGFloat
            let resizingMask: NSTableColumn.ResizingOptions
            let alignment: NSTextAlignment
            let sortColumn: AudioLibrarySortColumn?
        }

        static let playID = NSUserInterfaceItemIdentifier("audio-play")
        static let nameID = NSUserInterfaceItemIdentifier("audio-name")
        static let lengthID = NSUserInterfaceItemIdentifier("audio-length")
        static let createdID = NSUserInterfaceItemIdentifier("audio-created")
        static let typeID = NSUserInterfaceItemIdentifier("audio-type")
        static let inNoteID = NSUserInterfaceItemIdentifier("audio-in-note")
        static let actionsID = NSUserInterfaceItemIdentifier("audio-actions")
        static let columns = [
            Column(
                id: playID, title: "", width: 52, minWidth: 52, maxWidth: 52, resizingMask: [],
                alignment: .center, sortColumn: nil
            ),
            Column(
                id: nameID, title: "Name", width: 320, minWidth: 160, maxWidth: 900,
                resizingMask: .autoresizingMask, alignment: .left, sortColumn: .name
            ),
            Column(
                id: lengthID, title: "Length", width: 78, minWidth: 72, maxWidth: 120,
                resizingMask: .userResizingMask, alignment: .left, sortColumn: .length
            ),
            Column(
                id: createdID, title: "Created", width: 190, minWidth: 150, maxWidth: 250,
                resizingMask: .userResizingMask, alignment: .left, sortColumn: .created
            ),
            Column(
                id: typeID, title: "Type", width: 64, minWidth: 56, maxWidth: 90,
                resizingMask: .userResizingMask, alignment: .left, sortColumn: .type
            ),
            Column(
                id: inNoteID, title: "In note", width: 90, minWidth: 76, maxWidth: 110,
                resizingMask: .userResizingMask, alignment: .center, sortColumn: .inNote
            ),
            Column(
                id: actionsID, title: "", width: 48, minWidth: 48, maxWidth: 48, resizingMask: [],
                alignment: .center, sortColumn: nil
            ),
        ]

        weak var table: NSTableView?
        var playback: AudioPlaybackCoordinator
        var sort = AudioLibrarySort()
        var onSort: (AudioLibrarySortColumn) -> Void = { _ in }
        var onUnavailable: () -> Void = {}
        var onMenuAction: (AudioLibraryItem, AudioLibraryMenuAction) -> Void = { _, _ in }
        var onOpenNote: (String) -> Void = { _ in }
        private var items: [AudioLibraryItem] = []
        private var signature = ""

        init(playback: AudioPlaybackCoordinator) {
            self.playback = playback
        }

        func apply(_ items: [AudioLibraryItem]) {
            self.items = items
            updateHeaderCells()
            let playbackSource: String
            switch playback.state.source {
            case .attachment(let url):
                playbackSource = url.path
            case .recordingPreview(let id):
                playbackSource = id.uuidString
            case nil:
                playbackSource = ""
            }
            let nextSignature = items.map {
                "\($0.id)|\($0.displayName)|\($0.fileType)|\($0.createdAt?.timeIntervalSince1970 ?? -1)|\($0.referenceCount)|\($0.duration ?? -1)"
            }.joined(separator: "\n")
                + "|\(sort.column.rawValue)|\(sort.ascending)|\(playbackSource)|\(playback.state.isPlaying)"
            guard signature != nextSignature else { return }
            signature = nextSignature
            table?.reloadData()
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            items.count
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            false
        }

        func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
            guard let definition = Self.columns.first(where: { $0.id == tableColumn.identifier }),
                  let sortColumn = definition.sortColumn else { return }
            onSort(sortColumn)
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard items.indices.contains(row), let identifier = tableColumn?.identifier else { return nil }
            let item = items[row]
            let showsBottomRule = row < items.count - 1
            switch identifier {
            case Self.playID:
                let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? AudioLibraryPlayCell)
                    ?? AudioLibraryPlayCell()
                cell.identifier = identifier
                let isActive = playback.state.source == .attachment(item.fileURL)
                cell.configure(
                    row: row,
                    name: item.displayName,
                    isPlaying: isActive && playback.state.isPlaying,
                    isAvailable: FileManager.default.fileExists(atPath: item.fileURL.path),
                    target: self,
                    action: #selector(togglePlayback(_:))
                )
                return cell
            case Self.nameID:
                return textCell(
                    in: tableView, identifier: identifier, text: item.displayName,
                    showsLeadingRule: false, showsBottomRule: showsBottomRule
                )
            case Self.lengthID:
                return textCell(
                    in: tableView,
                    identifier: identifier,
                    text: item.duration.map(AudioTimeFormat.short) ?? "—",
                    showsLeadingRule: true, showsBottomRule: showsBottomRule
                )
            case Self.createdID:
                return textCell(
                    in: tableView,
                    identifier: identifier,
                    text: Self.createdText(item.createdAt),
                    showsLeadingRule: true, showsBottomRule: showsBottomRule
                )
            case Self.typeID:
                return textCell(
                    in: tableView,
                    identifier: identifier,
                    text: item.fileType.isEmpty ? "—" : item.fileType,
                    showsLeadingRule: true, showsBottomRule: showsBottomRule
                )
            case Self.inNoteID:
                let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? AudioLibraryStatusCell)
                    ?? AudioLibraryStatusCell()
                cell.identifier = identifier
                cell.configure(isInNote: item.isInNote, name: item.displayName)
                cell.showsBottomRule = showsBottomRule
                return cell
            case Self.actionsID:
                let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? AudioLibraryActionsCell)
                    ?? AudioLibraryActionsCell()
                cell.identifier = identifier
                cell.configure(name: item.displayName, target: self, action: #selector(showActions(_:)), row: row)
                cell.showsBottomRule = showsBottomRule
                return cell
            default:
                return nil
            }
        }

        @objc private func togglePlayback(_ sender: NSButton) {
            guard items.indices.contains(sender.tag) else { return }
            let item = items[sender.tag]
            guard FileManager.default.fileExists(atPath: item.fileURL.path) else {
                onUnavailable()
                return
            }
            playback.toggleAttachment(at: item.fileURL)
        }

        @objc private func showActions(_ sender: NSButton) {
            guard items.indices.contains(sender.tag) else { return }
            let item = items[sender.tag]
            let menu = NSMenu()
            menu.autoenablesItems = false
            let actions = AudioLibraryMenuAction.options(for: item.fileURL)
            for action in actions where action != .rename && action != .delete {
                let entry = NSMenuItem(title: action.title, action: #selector(handleMenuAction(_:)), keyEquivalent: "")
                entry.target = self
                entry.image = NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil)
                entry.representedObject = MenuSelection(row: sender.tag, action: action)
                entry.isEnabled = true
                menu.addItem(entry)
            }
            if actions.contains(.rename) {
                let rename = NSMenuItem(title: AudioLibraryMenuAction.rename.title,
                                        action: #selector(handleMenuAction(_:)), keyEquivalent: "")
                rename.target = self
                rename.image = NSImage(systemSymbolName: AudioLibraryMenuAction.rename.symbol,
                                       accessibilityDescription: nil)
                rename.representedObject = MenuSelection(row: sender.tag, action: .rename)
                menu.addItem(rename)
            }
            menu.addItem(makeInNotesItem(for: item, row: sender.tag))
            if actions.contains(.delete) {
                menu.addItem(.separator())
                let delete = destructiveMenuItem(
                    title: AudioLibraryMenuAction.delete.title,
                    symbol: AudioLibraryMenuAction.delete.symbol,
                    action: #selector(handleMenuAction(_:))
                )
                delete.representedObject = MenuSelection(row: sender.tag, action: .delete)
                menu.addItem(delete)
            }
            let anchor = NSPoint(x: sender.bounds.maxX - menu.size.width,
                                 y: sender.isFlipped ? sender.bounds.maxY : sender.bounds.minY)
            menu.popUp(positioning: nil, at: anchor, in: sender)
        }

        private func destructiveMenuItem(title: String, symbol: String, action: Selector) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
                .withSymbolConfiguration(.init(hierarchicalColor: .systemRed))
            image?.isTemplate = false
            item.image = image
            item.attributedTitle = NSAttributedString(
                string: title,
                attributes: [
                    .foregroundColor: NSColor.systemRed,
                    .font: NSFont.menuFont(ofSize: 0),
                ]
            )
            return item
        }

        private func makeInNotesItem(for item: AudioLibraryItem, row: Int) -> NSMenuItem {
            let entry = NSMenuItem(title: "In Notes", action: nil, keyEquivalent: "")
            entry.image = NSImage(systemSymbolName: "note.text", accessibilityDescription: nil)
            let submenu = NSMenu()
            submenu.autoenablesItems = false
            if item.referencedNotes.isEmpty {
                let empty = NSMenuItem(title: "Not in any note", action: nil, keyEquivalent: "")
                empty.isEnabled = false
                submenu.addItem(empty)
            } else {
                for note in item.referencedNotes {
                    let noteItem = NSMenuItem(
                        title: OpenNoteWindows.title(for: note.title),
                        action: #selector(openReferencedNote(_:)),
                        keyEquivalent: ""
                    )
                    noteItem.target = self
                    noteItem.representedObject = note.id
                    noteItem.isEnabled = true
                    submenu.addItem(noteItem)
                }
            }
            entry.submenu = submenu
            return entry
        }

        @objc private func handleMenuAction(_ sender: NSMenuItem) {
            guard let selection = sender.representedObject as? MenuSelection,
                  items.indices.contains(selection.row)
            else { return }
            onMenuAction(items[selection.row], selection.action)
        }

        @objc private func openReferencedNote(_ sender: NSMenuItem) {
            guard let noteID = sender.representedObject as? String else { return }
            onOpenNote(noteID)
        }

        private struct MenuSelection {
            let row: Int
            let action: AudioLibraryMenuAction
        }

        private func textCell(
            in tableView: NSTableView,
            identifier: NSUserInterfaceItemIdentifier,
            text: String,
            showsLeadingRule: Bool,
            showsBottomRule: Bool
        ) -> AudioLibraryTextCell {
            let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? AudioLibraryTextCell)
                ?? AudioLibraryTextCell()
            cell.identifier = identifier
            cell.textField?.stringValue = text
            cell.showsLeadingRule = showsLeadingRule
            cell.showsBottomRule = showsBottomRule
            return cell
        }

        private func updateHeaderCells() {
            guard let table else { return }
            for definition in Self.columns {
                guard let column = table.tableColumns.first(where: { $0.identifier == definition.id }),
                      let cell = column.headerCell as? AudioLibraryHeaderCell else { continue }
                cell.sortDirection = definition.sortColumn == sort.column
                    ? (sort.ascending ? .ascending : .descending)
                    : nil
            }
            table.headerView?.needsDisplay = true
        }

        private static func createdText(_ date: Date?) -> String {
            guard let date else { return "—" }
            let formatter = DateFormatter()
            if Calendar.current.isDateInToday(date) {
                formatter.dateStyle = .none
                formatter.timeStyle = .short
                return "Today at \(formatter.string(from: date))"
            }
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            return formatter.string(from: date)
        }
    }
}

private final class AudioLibraryPlayCell: NSTableCellView {
    private let button = NSButton()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.bezelStyle = .inline
        addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: centerXAnchor),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
            button.widthAnchor.constraint(equalToConstant: 30),
            button.heightAnchor.constraint(equalToConstant: 30),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func configure(
        row: Int,
        name: String,
        isPlaying: Bool,
        isAvailable: Bool,
        target: AnyObject,
        action: Selector
    ) {
        button.tag = row
        button.target = target
        button.action = action
        button.isEnabled = isAvailable
        button.image = NSImage(
            systemSymbolName: isPlaying ? "pause.circle" : "play.circle",
            accessibilityDescription: nil
        )?.withSymbolConfiguration(.init(pointSize: 19, weight: .regular))
        button.contentTintColor = isAvailable ? .labelColor : .tertiaryLabelColor
        button.setAccessibilityLabel("\(isPlaying ? "Pause" : "Play") \(name)")
    }
}

private class AudioLibraryDataCell: NSTableCellView {
    var showsLeadingRule = false {
        didSet { if oldValue != showsLeadingRule { needsDisplay = true } }
    }

    var showsBottomRule = false {
        didSet { if oldValue != showsBottomRule { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        AudioLibraryRules.draw(in: bounds, flipped: isFlipped, leading: showsLeadingRule, bottom: showsBottomRule)
    }
}

private final class AudioLibraryTextCell: AudioLibraryDataCell {
    private let field = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        field.translatesAutoresizingMaskIntoConstraints = false
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        field.font = NoteTypography.audioLibraryRow
        field.textColor = .labelColor
        addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: AudioLibraryRules.textInset),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -AudioLibraryRules.textInset),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        textField = field
    }

    required init?(coder: NSCoder) { nil }

}

private final class AudioLibraryStatusCell: AudioLibraryDataCell {
    private let icon = NSImageView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        showsLeadingRule = true
        setAccessibilityElement(true)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.imageScaling = .scaleProportionallyDown
        addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func configure(isInNote: Bool, name: String) {
        icon.image = isInNote
            ? NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
            : nil
        icon.contentTintColor = .secondaryLabelColor
        setAccessibilityLabel(isInNote ? "\(name), in a note" : "\(name), not in a note")
    }
}

private final class AudioLibraryActionsCell: AudioLibraryDataCell {
    private let button = NSButton()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        showsLeadingRule = true
        button.translatesAutoresizingMaskIntoConstraints = false
        button.isBordered = false
        button.title = "⋮"
        button.font = .systemFont(ofSize: 18, weight: .medium)
        button.contentTintColor = .secondaryLabelColor
        addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: centerXAnchor),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
            button.widthAnchor.constraint(equalToConstant: 30),
            button.heightAnchor.constraint(equalToConstant: 30),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func configure(name: String, target: AnyObject, action: Selector, row: Int) {
        button.target = target
        button.action = action
        button.tag = row
        button.setAccessibilityLabel("More actions for \(name)")
    }
}

private enum AudioLibraryRules {
    static let textInset: CGFloat = 10

    static func draw(in rect: NSRect, flipped: Bool, leading: Bool, bottom: Bool) {
        // Fill the intersection only once so it has the same contrast as the rules.
        let line: CGFloat = 1
        let path = NSBezierPath()
        if leading {
            path.appendRect(NSRect(x: rect.minX, y: rect.minY, width: line, height: rect.height))
        }
        if bottom {
            let inset = leading ? line : 0
            path.appendRect(NSRect(x: rect.minX + inset, y: flipped ? rect.maxY - line : rect.minY,
                                   width: max(0, rect.width - inset), height: line))
        }
        NSColor.labelColor.withAlphaComponent(0.18).setFill()
        path.fill()
    }
}

/// Draw the column cells without AppKit's contrasting header-strip background.
private final class AudioLibraryHeaderView: NSTableHeaderView {
    override func draw(_ dirtyRect: NSRect) {
        guard let tableView else { return }
        for (index, column) in tableView.tableColumns.enumerated() where !column.isHidden {
            let rect = headerRect(ofColumn: index)
            if rect.intersects(dirtyRect) {
                column.headerCell.draw(withFrame: rect, in: self)
            }
        }
    }
}

private enum AudioLibrarySortDirection {
    case ascending
    case descending
}

private final class AudioLibraryHeaderCell: NSTableHeaderCell {
    private let headerAlignment: NSTextAlignment
    var sortDirection: AudioLibrarySortDirection?

    init(title: String, alignment: NSTextAlignment) {
        self.headerAlignment = alignment
        super.init(textCell: title)
    }

    required init(coder: NSCoder) {
        headerAlignment = .left
        super.init(coder: coder)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        guard !stringValue.isEmpty else { return }
        let arrow = switch sortDirection {
        case .ascending: " ↑"
        case .descending: " ↓"
        case nil: ""
        }
        let label = stringValue + arrow
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NoteTypography.audioLibraryHeader,
            .foregroundColor: NSColor.labelColor,
        ]
        let bounds = cellFrame.insetBy(dx: AudioLibraryRules.textInset, dy: 0)
        let height = (label as NSString).size(withAttributes: attributes).height
        // Center the heading itself, so the sort arrow doesn't pull it off the checkmark.
        let titleWidth = (stringValue as NSString).size(withAttributes: attributes).width
        let x = headerAlignment == .center ? max(bounds.minX, bounds.midX - titleWidth / 2) : bounds.minX
        let textRect = NSRect(
            x: x,
            y: cellFrame.midY - height / 2,
            width: max(0, cellFrame.maxX - x),
            height: height
        )
        (label as NSString).draw(in: textRect, withAttributes: attributes)
    }
}

private extension AudioLibraryMenuAction {
    var title: String {
        switch self {
        case .convertToMP3: "Convert to MP3"
        case .convertToM4A: "Convert to M4A"
        case .convertToWAV: "Convert to WAV"
        case .rename: "Rename"
        case .delete: "Delete"
        }
    }

    var symbol: String {
        switch self {
        case .convertToMP3, .convertToM4A, .convertToWAV: "arrow.triangle.2.circlepath"
        case .rename: "pencil"
        case .delete: "trash"
        }
    }
}
