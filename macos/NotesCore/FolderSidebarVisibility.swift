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

    struct Columns: Equatable {
        var folders: CGFloat
        var files: CGFloat
        var editor: CGFloat

        /// Places the folder controls at the pane's trailing edge if they fit beside the window controls.
        func folderHeaderLeadingSpace(toolbarOrigin: CGFloat, controlsWidth: CGFloat) -> CGFloat? {
            let remaining = folders - toolbarOrigin - controlsWidth
            return remaining >= 0 ? remaining : nil
        }
    }

    /// Allocates all three columns from the same width, including during a reversed opening.
    static func columns(
        in width: CGFloat, folderPreference: CGFloat, filesPreference: CGFloat, reveal: CGFloat
    ) -> Columns {
        let folderTarget = folderWidth(for: width, preferredWidth: folderPreference) + folderLeadingSpace
        let folderBudget = max(0, width - minimumWorkspaceWidth)
        let folders = min(folderTarget * min(1, max(0, reveal)), folderBudget)
        let workspace = max(0, width - folders)
        let files = min(workspace, filesWidth(in: workspace, preferredWidth: filesPreference))
        return Columns(folders: folders, files: files, editor: max(0, workspace - files - 1))
    }

    /// Imports a valid folder width from the former AppKit split's autosave record.
    static func savedFolderPreference(from splitFrames: [String]?) -> CGFloat? {
        guard let field = splitFrames?.first?.split(separator: ",").dropFirst(2).first,
              let width = Double(field.trimmingCharacters(in: .whitespaces))
        else { return nil }
        let preference = CGFloat(width) - folderLeadingSpace
        return (folderMinimumWidth...folderMaximumWidth).contains(preference) ? preference : nil
    }

    static func folderPreference(after translation: CGFloat, from width: CGFloat) -> CGFloat {
        min(folderMaximumWidth, max(folderMinimumWidth, width + translation))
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
