import AppKit
import SwiftUI

struct FolderSourceList: NSViewRepresentable {
    @ObservedObject var store: LibraryStore

    func makeCoordinator() -> FolderOutlineCoordinator {
        FolderOutlineCoordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = FolderOutlineView()
        outline.headerView = nil
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.allowsColumnResizing = false
        outline.allowsMultipleSelection = false
        outline.allowsEmptySelection = false
        outline.selectionHighlightStyle = .none
        outline.style = .plain
        outline.rowSizeStyle = .custom
        outline.rowHeight = 32
        outline.backgroundColor = .clear
        outline.indentationPerLevel = 16
        outline.floatsGroupRows = false
        outline.usesAlternatingRowBackgroundColors = false
        outline.autoresizesOutlineColumn = true
        outline.focusRingType = .none
        let column = NSTableColumn(identifier: FolderOutlineCoordinator.columnID)
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator
        outline.target = context.coordinator
        outline.doubleAction = #selector(FolderOutlineCoordinator.beginRename(_:))
        outline.registerForDraggedTypes([.string, LibraryDrag.pasteboardType])
        outline.setDraggingSourceOperationMask(.move, forLocal: true)
        let menu = NSMenu()
        menu.delegate = context.coordinator
        outline.menu = menu
        context.coordinator.outline = outline
        context.coordinator.startTrackingSidebarClicks()

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.contentView.drawsBackground = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.connect(store)
        context.coordinator.apply(
            folders: store.folders,
            notes: store.notes,
            folderID: store.folderID,
            workspaceSelection: store.workspaceSelection,
            audioCount: store.audioLibraryItems.count
        )
    }

}

final class OutlineItem: NSObject {
    enum Kind {
        case allNotes
        case audio
        case folder(Folder)
    }

    var kind: Kind
    var count: Int
    var children: [OutlineItem]

    init(kind: Kind, count: Int, children: [OutlineItem]) {
        self.kind = kind
        self.count = count
        self.children = children
    }

    static let allNotes = OutlineItem(kind: .allNotes, count: 0, children: [])
}

final class FolderOutlineView: NSOutlineView {
    /// Places the icon slightly into the outline column's reserved leading space.
    static let iconInset: CGFloat = -2

    /// A click outside the sidebar draws the selected folder in the quiet gray style.
    var sidebarSelectionIsQuiet = false
    private var keyObservers: [NSObjectProtocol] = []

    /// Accent fill while the sidebar is the active column. Quiet gray after a click elsewhere.
    var showsAccentSelection: Bool {
        guard let window, window.isKeyWindow else { return false }
        return !sidebarSelectionIsQuiet
    }

    private var usesDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    var selectionFill: NSColor {
        if showsAccentSelection {
            return usesDarkAppearance
                ? Self.color(188, 87, 186)
                : Self.color(158, 50, 151)
        }
        if window?.isKeyWindow == true {
            return usesDarkAppearance
                ? Self.color(36, 40, 44)
                : Self.color(239, 237, 239)
        }
        return usesDarkAppearance
            ? Self.color(49, 54, 57)
            : Self.color(237, 237, 237)
    }

    var selectedLabelColor: NSColor {
        if showsAccentSelection { return .white }
        if window?.isKeyWindow == true {
            return usesDarkAppearance
                ? Self.color(196, 94, 194)
                : Self.color(153, 43, 146)
        }
        return usesDarkAppearance
            ? Self.color(127, 78, 129)
            : Self.color(197, 142, 192)
    }

    func countColor(isSelected: Bool) -> NSColor {
        if isSelected && showsAccentSelection { return .white }
        if window?.isKeyWindow != true {
            return usesDarkAppearance ? Self.color(100, 104, 106) : Self.color(176, 176, 176)
        }
        if isSelected {
            return usesDarkAppearance ? Self.color(92, 94, 97) : Self.color(179, 175, 178)
        }
        return usesDarkAppearance ? Self.color(86, 91, 94) : Self.color(184, 184, 184)
    }

    private static func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> NSColor {
        NSColor(srgbRed: red / 255, green: green / 255, blue: blue / 255, alpha: 1)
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

    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        let cell = frameOfCell(atColumn: 0, row: row)
        guard cell.width > 1, cell.height > 1 else {
            return super.frameOfOutlineCell(atRow: row)
        }
        // The system slot is as wide as the indent, and the triangle is drawn at its
        // left edge. Size the slot to the triangle so it sits against the folder icon.
        let side: CGFloat = 11
        let gap: CGFloat = 1
        return NSRect(
            x: cell.minX + Self.iconInset - gap - side,
            y: cell.midY - side / 2,
            width: side,
            height: side
        )
    }
}

final class FolderCell: NSTableCellView {
    private static let iconSize: CGFloat = 21
    private static let rootIconConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
    private static let childIconConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
    let countField = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.imageScaling = .scaleProportionallyDown
        let title = NSTextField(labelWithString: "")
        title.translatesAutoresizingMaskIntoConstraints = false
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        title.cell?.truncatesLastVisibleLine = true
        title.isEditable = false
        title.isSelectable = false
        title.refusesFirstResponder = true
        title.focusRingType = .none
        title.font = NoteTypography.folderName
        countField.translatesAutoresizingMaskIntoConstraints = false
        countField.alignment = .right
        countField.isEditable = false
        countField.isSelectable = false
        countField.refusesFirstResponder = true
        countField.font = NoteTypography.folderCount
        imageView = icon
        textField = title
        addSubview(icon)
        addSubview(title)
        addSubview(countField)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        countField.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: FolderOutlineView.iconInset),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: Self.iconSize),
            icon.heightAnchor.constraint(equalToConstant: Self.iconSize),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 4),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            countField.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 8),
            countField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            countField.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        nil
    }

    func configure(symbol: String, title: String, count: Int, folderID: String?, isNested: Bool = false) {
        let configuration = isNested ? Self.childIconConfiguration : Self.rootIconConfiguration
        imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        textField?.stringValue = title
        textField?.identifier = folderID.map { NSUserInterfaceItemIdentifier($0) }
        countField.stringValue = "\(count)"
        applyColors()
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyColors() }
    }

    private func applyColors() {
        let selected = notesRowIsSelected(self)
        let outline = enclosingFolderOutline(of: self)
        countField.textColor = outline?.countColor(isSelected: selected) ?? .secondaryLabelColor
        if selected, let outline {
            textField?.textColor = outline.selectedLabelColor
            imageView?.contentTintColor = outline.selectedLabelColor
        } else {
            textField?.textColor = .labelColor
            imageView?.contentTintColor = .secondaryLabelColor
        }
    }
}
