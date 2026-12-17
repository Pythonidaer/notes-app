import SwiftUI

struct PhoneFoldersScreen: View {
    let library: PhoneLibrary
    let createNote: () -> Void
    let openNote: (String) -> Void
    let onCommand: (PhoneFolderCommand) -> Void
    let reportError: (Error) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isEditing = false
    @State private var isSearching = false
    @State private var rowFrames: [String: CGRect] = [:]
    @GestureState private var isDragging = false
    @State private var drag: FolderDrag?

    private struct FolderDrag {
        let folderID: String
        let translation: CGSize
        let drop: FolderDrop?
    }

    private struct FolderDrop: Equatable {
        enum Placement { case before, inside, after }
        let targetID: String
        let placement: Placement
    }

    var body: some View {
        VStack(spacing: 0) {
            if library.isReady, !isSearching {
                HStack(spacing: 12) {
                    Spacer()
                    PhoneGlassButton(symbol: "folder.badge.plus", title: "New Folder", symbolSize: 18) {
                        onCommand(.add(parentID: nil))
                    }
                    if isEditing {
                        PhoneGlassButton(symbol: "checkmark", title: "Done Editing Folders", fill: PhonePalette.confirmation,
                                         action: toggleEditing)
                            .transition(.opacity)
                    } else {
                        Button(action: toggleEditing) {
                            Text("Edit")
                                .font(.title3.weight(.medium))
                                .foregroundStyle(PhonePalette.ink)
                                .padding(.horizontal, 16)
                                .frame(minHeight: 44)
                                .phoneGlass(in: Capsule(), interactive: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("edit-folders")
                        .transition(.opacity)
                    }
                }
                .padding(.horizontal, PhoneBrowseLayout.inset)
                .padding(.vertical, 1)
            }
            PhoneBrowseScreen(library: library, title: "Folders", createNote: createNote, openNote: openNote,
                              searchEnabled: !isEditing, isSearching: $isSearching) {
                if let error = library.loadError {
                    ContentUnavailableView {
                        Label("Sample library unavailable", systemImage: "folder.badge.questionmark")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Try Again", action: library.open).buttonStyle(.bordered)
                    }
                } else if library.isReady {
                    VStack(alignment: .leading, spacing: 20) {
                        audioLibrary
                        folderGroup
                        if !isEditing {
                            PhoneGroup {
                                libraryLink("Review Changes", symbol: "arrow.left.arrow.right", to: .reviewChanges,
                                            id: "review-changes")
                                folderDivider(depth: 0)
                                libraryLink("Recently Deleted", symbol: "trash", to: .recentlyDeleted,
                                            id: "recently-deleted")
                            }
                        }
                    }
                }
            }
        }
        .background(PhonePalette.canvas.ignoresSafeArea())
    }

    private func libraryLink(_ title: String, symbol: String, to route: PhoneRoute, id: String) -> some View {
        NavigationLink(value: route) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .foregroundStyle(PhonePalette.accent)
                    .frame(width: 26)
                    .accessibilityHidden(true)
                Text(title)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PhonePalette.chevron)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(PhonePalette.ink)
            .frame(minHeight: 48)
            .padding(.horizontal, 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private var folderGroup: some View {
        let rows = isEditing ? library.folderRows()
            : library.childFolders(in: nil).map { PhoneLibrary.FolderRow(folder: $0, depth: 0) }
        return PhoneGroup {
            if isEditing {
                PhoneFolderLabel(name: "All Notes", muted: true)
                    .accessibilityIdentifier("folder-all-edit")
                    .accessibilityAddTraits(.isButton)
                    .disabled(true)
            } else {
                NavigationLink(value: PhoneRoute.folder(nil)) {
                    PhoneFolderLabel(name: "All Notes", count: library.notes.count)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("folder-all")
            }
            ForEach(rows) { row in
                if isEditing {
                    VStack(spacing: 0) {
                        folderDivider(depth: row.depth)
                        editRow(row)
                    }
                    .overlay(alignment: .trailing) {
                        Rectangle()
                            .fill(PhonePalette.divider)
                            .frame(width: 1)
                            .padding(.trailing, PhoneBrowseLayout.folderHandleInset)
                            .padding(.bottom, row.id == rows.last?.id ? 12 : 0)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .background(drag?.drop?.targetID == row.id && drag?.drop?.placement == .inside
                                ? PhonePalette.accent.opacity(0.16) : .clear)
                    .opacity(drag?.folderID == row.id ? 0 : 1)
                    .offset(y: reorderOffset(for: row.id))
                    .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: drag?.drop)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("folder-reordering")) } action: {
                        rowFrames[row.id] = $0
                    }
                } else {
                    folderDivider(depth: row.depth)
                    PhoneFolderLink(folder: row.folder, library: library)
                }
            }
        }
        .coordinateSpace(name: "folder-reordering")
        .overlay(alignment: .topLeading) {
            if let drag, let row = rows.first(where: { $0.id == drag.folderID }),
               let frame = rowFrames[drag.folderID] {
                editRow(row)
                    .frame(width: frame.width, height: frame.height)
                    .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 10))
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                    .compositingGroup()
                    .opacity(drag.drop?.placement == .inside ? 0.35 : 0.60)
                    .offset(x: frame.minX + min(12, max(-12, drag.translation.width)),
                            y: frame.minY + drag.translation.height)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onChange(of: Set(rows.map(\.id))) { _, visibleIDs in
            rowFrames = rowFrames.filter { visibleIDs.contains($0.key) }
        }
        .onChange(of: isDragging) { _, dragging in
            if !dragging { clearDrag() }
        }
    }

    private var audioLibrary: some View {
        PhoneGroup {
            NavigationLink(value: PhoneRoute.audio) {
                HStack(spacing: 14) {
                    Image(systemName: "waveform")
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(PhonePalette.accent)
                        .frame(width: 26)
                        .accessibilityHidden(true)
                    Text("Audio")
                        .font(.body)
                        .foregroundStyle(PhonePalette.ink)
                    Spacer(minLength: 4)
                    HStack(spacing: 9) {
                        Text(library.audioFileCount, format: .number)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(PhonePalette.secondaryInk)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(PhonePalette.chevron)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.leading, 20)
                .padding(.trailing, 20)
                .padding(.vertical, 10)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Audio, \(library.audioFileCount) recordings")
            .accessibilityIdentifier("audio-library")
            .accessibilityAddTraits(.isButton)
        }
    }

    private func editRow(_ row: PhoneLibrary.FolderRow) -> some View {
        PhoneFolderEditRow(row: row, library: library, onCommand: onCommand, move: moveFolder,
                           drag: dragGesture(for: row.id))
    }

    private func folderDivider(depth: Int) -> some View {
        PhoneRowDivider(leading: PhoneBrowseLayout.folderLabelInset + CGFloat(min(depth, 6)) * 16)
    }

    private func dragGesture(for id: String) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("folder-reordering"))
            .updating($isDragging) { _, dragging, _ in dragging = true }
            .onChanged { value in
                drag = FolderDrag(folderID: id, translation: value.translation,
                                  drop: dropTarget(at: value.location, dragging: id,
                                                   horizontalTravel: value.translation.width))
            }
            .onEnded { value in
                defer { clearDrag() }
                guard let drop = dropTarget(at: value.location, dragging: id,
                                            horizontalTravel: value.translation.width),
                      let target = library.folder(id: drop.targetID) else { return }
                switch drop.placement {
                case .before: _ = moveFolder(id, into: target.parentID, before: target.id)
                case .inside: _ = moveFolder(id, into: target.id, before: nil)
                case .after: _ = moveFolder(id, into: target.parentID, before: library.siblingAfter(target)?.id)
                }
            }
    }

    private func dropTarget(at location: CGPoint, dragging id: String, horizontalTravel: CGFloat) -> FolderDrop? {
        guard let (targetID, bounds) = rowFrames.first(where: { $0.value.contains(location) }),
              targetID != id, let target = library.folder(id: targetID) else { return nil }
        let edge = min(13, bounds.height / 3)
        let placement: FolderDrop.Placement
        if location.y < bounds.minY + edge {
            placement = .before
        } else if location.y > bounds.maxY - edge {
            placement = .after
        } else if location.x >= bounds.maxX - PhoneBrowseLayout.folderHandleInset || horizontalTravel > -44 {
            guard let source = rowFrames[id] else { return nil }
            placement = source.midY > bounds.midY ? .before : .after
        } else {
            placement = .inside
        }
        let parentID = placement == .inside ? target.id : target.parentID
        guard library.canMoveFolder(id, into: parentID) else { return nil }
        return FolderDrop(targetID: targetID, placement: placement)
    }

    private func reorderOffset(for id: String) -> CGFloat {
        guard let drag, let drop = drag.drop, drop.placement != .inside,
              let source = rowFrames[drag.folderID], let target = rowFrames[drop.targetID],
              let row = rowFrames[id], id != drag.folderID else { return 0 }
        let insertionY = drop.placement == .before ? target.minY : target.maxY
        if source.midY < row.midY, row.midY < insertionY { return -source.height }
        if insertionY < row.midY, row.midY < source.midY { return source.height }
        return 0
    }

    private func clearDrag() {
        drag = nil
    }

    private func toggleEditing() {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.28)) { isEditing.toggle() }
    }

    private func moveFolder(_ id: String, into parentID: String?, before siblingID: String?) -> Bool {
        guard library.canMoveFolder(id, into: parentID) else { return false }
        do {
            try withAnimation(reduceMotion ? nil : .smooth(duration: 0.28)) {
                try library.moveFolder(id, into: parentID, before: siblingID)
            }
            return true
        } catch {
            reportError(error)
            return false
        }
    }
}

private struct PhoneFolderEditRow<Drag: Gesture>: View {
    let row: PhoneLibrary.FolderRow
    let library: PhoneLibrary
    let onCommand: (PhoneFolderCommand) -> Void
    let move: (String, String?, String?) -> Bool

    let drag: Drag

    private var folder: Folder { row.folder }

    var body: some View {
        HStack(spacing: 2) {
            PhoneFolderLabel(name: folder.name, depth: row.depth)
            Menu {
                Button { onCommand(.add(parentID: folder.id)) } label: {
                    Label("Add Folder", systemImage: "folder.badge.plus")
                }
                Button { onCommand(.rename(folder)) } label: {
                    Label("Rename", systemImage: "pencil")
                }
                Button(role: .destructive) { onCommand(.delete(folder)) } label: {
                    Label("Delete", systemImage: "trash")
                }
                .tint(.red)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 17))
                    .foregroundStyle(PhonePalette.accent)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .tint(PhonePalette.ink)
            .accessibilityLabel("Actions for \(folder.name)")
            .accessibilityIdentifier("folder-actions-\(folder.id)")

            Image(systemName: "line.3.horizontal")
                .font(.title3.weight(.regular))
                .foregroundStyle(PhonePalette.secondaryInk)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .highPriorityGesture(drag)
                .accessibilityLabel("Reorder \(folder.name)")
                .accessibilityIdentifier("folder-reorder-\(folder.id)")
                .accessibilityAdjustableAction(adjustOrder)
                .accessibilityAction(named: Text("Move Out One Level"), moveOut)
                .accessibilityAction(named: Text("Choose Destination")) { onCommand(.moveFolder(folder)) }
        }
        .padding(.trailing, 7)
        .contentShape(Rectangle())
    }

    private func adjustOrder(_ direction: AccessibilityAdjustmentDirection) {
        let siblings = library.childFolders(in: folder.parentID)
        guard let index = siblings.firstIndex(where: { $0.id == folder.id }) else { return }
        switch direction {
        case .decrement where index > siblings.startIndex:
            _ = move(folder.id, folder.parentID, siblings[index - 1].id)
        case .increment where index + 1 < siblings.endIndex:
            _ = move(folder.id, folder.parentID, library.siblingAfter(siblings[index + 1])?.id)
        default: break
        }
    }

    private func moveOut() {
        guard let parent = library.folder(id: folder.parentID) else { return }
        _ = move(folder.id, parent.parentID, library.siblingAfter(parent)?.id)
    }
}
