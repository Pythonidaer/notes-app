import Foundation

enum FolderSplitLayout {
    static let folderMinimumWidth: CGFloat = 200
    static let folderMaximumWidth: CGFloat = 320
    static let folderLeadingSpace: CGFloat = 8
    static let fileListMinimumWidth: CGFloat = 200
    static let editorMinimumWidth: CGFloat = 300

    static let minimumWorkspaceWidth = fileListMinimumWidth + 1 + editorMinimumWidth

    static func folderWidth(for windowWidth: CGFloat, preferredWidth: CGFloat) -> CGFloat {
        let available = windowWidth - folderLeadingSpace - minimumWorkspaceWidth
        // Allow the native split's edge inset as it approaches the saved sidebar width.
        let edgeAllowance = min(folderLeadingSpace, max(0, available - preferredWidth + 2 * folderLeadingSpace))
        return max(folderMinimumWidth, min(preferredWidth, available - edgeAllowance))
    }

    /// Fits a saved folder width in a settled window without carrying over live-resize edge allowance.
    static func restoredWidths(
        in windowWidth: CGFloat, preferredFolderWidth: CGFloat, preferredFilesWidth: CGFloat
    ) -> (folders: CGFloat, files: CGFloat) {
        let available = windowWidth - folderLeadingSpace - minimumWorkspaceWidth
        let folders = max(folderMinimumWidth, min(preferredFolderWidth, available))
        let workspace = windowWidth - folders - folderLeadingSpace
        return (folders, filesWidth(in: workspace, preferredWidth: preferredFilesWidth))
    }

    static func filesWidth(in workspaceWidth: CGFloat, preferredWidth: CGFloat) -> CGFloat {
        max(fileListMinimumWidth, min(preferredWidth, workspaceWidth - 1 - editorMinimumWidth))
    }

    static func filesWidth(in workspaceWidth: CGFloat, holdingEditorWidth editorWidth: CGFloat) -> CGFloat {
        max(fileListMinimumWidth, workspaceWidth - 1 - editorWidth)
    }

    /// Reserve workspace from the column minimums instead of the changing files width.
    static func minimumOpenWidth(folderWidth: CGFloat) -> CGFloat {
        folderWidth + folderLeadingSpace + minimumWorkspaceWidth
    }

}

/// Separates manual hiding from the automatic width thresholds for the folder split.
enum FolderSidebarVisibility {
    case shown
    case collapsedForWidth
    case hidden
    case explicitlyShown(CGFloat)

    var isOpen: Bool {
        switch self {
        case .shown, .explicitlyShown: true
        case .collapsedForWidth, .hidden: false
        }
    }

    mutating func hide() {
        self = .hidden
    }

    /// Holds the width reached by Show Sidebar while the split and list settle.
    mutating func show(at width: CGFloat) {
        self = .explicitlyShown(width)
    }

    mutating func update(for width: CGFloat, minimumOpenWidth: CGFloat, automaticReopenWidth: CGFloat? = nil) {
        guard width > 0 else { return }
        switch self {
        case .shown where width < minimumOpenWidth:
            self = .collapsedForWidth
        case .explicitlyShown(let floor) where width < min(floor, minimumOpenWidth) - 1:
            self = .collapsedForWidth
        case .explicitlyShown(let floor) where width > floor + 1 && width >= minimumOpenWidth:
            self = .shown
        case .collapsedForWidth where width >= (automaticReopenWidth ?? minimumOpenWidth + 60):
            self = .shown
        default:
            break
        }
    }
}
