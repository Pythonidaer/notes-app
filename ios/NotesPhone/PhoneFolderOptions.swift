import SwiftUI

struct PhoneFolderOptionsPresentation {
    let folder: Folder?
    let anchor: CGRect
    let arrangement: Binding<NoteListArrangement>
    let selectNotes: () -> Void
}

struct PhoneFolderOptions: View {
    let folder: Folder?
    @Binding var arrangement: NoteListArrangement
    let topInset: CGFloat
    let trailingInset: CGFloat
    let onCommand: (PhoneFolderCommand) -> Void
    let selectNotes: () -> Void
    let dismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var submenu: Submenu?
    @State private var sortAnchor: CGFloat = 0
    @State private var groupingAnchor: CGFloat = 0

    private enum Submenu {
        case sort, grouping
    }

    var body: some View {
        GeometryReader { geometry in
            let width = min(264, geometry.size.width - 2 * PhoneBrowseLayout.inset)
            let anchor = submenu == .sort ? sortAnchor : groupingAnchor
            let offset = min(anchor, max(0, geometry.size.height - topInset - 360))

            ZStack(alignment: .topTrailing) {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: dismiss)
                    .accessibilityHidden(true)

                ZStack(alignment: .topTrailing) {
                    parentMenu
                        .frame(width: width)
                        .scaleEffect(submenu == nil || reduceMotion ? 1 : 0.96, anchor: .topTrailing)
                        .opacity(submenu == nil ? 1 : 0.65)
                        .allowsHitTesting(submenu == nil)
                        .accessibilityHidden(submenu != nil)

                    if let submenu {
                        ViewThatFits(in: .vertical) {
                            choices(for: submenu)
                            ScrollView { choices(for: submenu) }
                        }
                        .frame(width: width)
                        .padding(.top, reduceMotion ? 0 : offset)
                        .transition(reduceMotion ? .opacity
                                    : .scale(scale: 0.96, anchor: .topTrailing).combined(with: .opacity))
                    }
                }
                .coordinateSpace(name: "folder-options")
                .padding(.trailing, trailingInset)
                .padding(.top, topInset)
            }
        }
        .accessibilityAction(.escape, goBack)
    }

    private var parentMenu: some View {
        ViewThatFits(in: .vertical) {
            parentPanel
            ScrollView { parentPanel }
        }
    }

    private var parentPanel: some View {
        panel {
            menuButton(folder == nil ? "New Folder" : "Add Folder", symbol: "folder.badge.plus") {
                onCommand(.add(parentID: folder?.id))
            }
            if let folder {
                menuButton("Move This Folder", symbol: "folder") { onCommand(.moveFolder(folder)) }
                menuButton("Rename", symbol: "pencil") { onCommand(.rename(folder)) }
            }
            menuDivider
            menuButton("Select Notes", symbol: "checkmark.circle", action: selectNotes)
            menuButton("Sort By", symbol: "arrow.up.arrow.down", detail: fieldName(arrangement.field),
                       chevron: "chevron.right") {
                show(.sort)
            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("folder-options")).minY } action: {
                sortAnchor = $0
            }
            menuButton("Group By Date", symbol: "calendar", detail: groupingName(arrangement.grouping),
                       chevron: "chevron.right") {
                show(.grouping)
            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("folder-options")).minY } action: {
                groupingAnchor = $0
            }
        }
    }

    private func choices(for submenu: Submenu) -> some View {
        panel {
            if submenu == .sort {
                menuButton("Sort By", symbol: "arrow.up.arrow.down", detail: fieldName(arrangement.field),
                           chevron: "chevron.down", action: goBack)
                menuDivider
                ForEach([NoteSortField.dateEditedDefault, .dateEdited, .dateCreated, .title], id: \.self) { field in
                    choice(fieldName(field), value: field, selection: $arrangement.field)
                }
                menuDivider
                choice("Newest First", value: .newestFirst, selection: $arrangement.direction)
                choice("Oldest First", value: .oldestFirst, selection: $arrangement.direction)
            } else {
                menuButton("Group By Date", symbol: "calendar", detail: groupingName(arrangement.grouping),
                           chevron: "chevron.down", action: goBack)
                menuDivider
                ForEach([NoteDateGrouping.onByDefault, .groupsOn, .groupsOff], id: \.self) { grouping in
                    choice(groupingName(grouping), value: grouping, selection: $arrangement.grouping)
                }
            }
        }
    }

    private func panel<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0, content: content)
            .padding(.vertical, 7)
            .phoneGlass(in: RoundedRectangle(cornerRadius: 24))
    }

    private var menuDivider: some View {
        Divider()
            .padding(.vertical, 3)
            .padding(.horizontal, 14)
            .accessibilityHidden(true)
    }

    private func menuButton(_ name: String, symbol: String, detail: String? = nil,
                            chevron: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.body)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.body)
                    if let detail {
                        Text(detail).font(.footnote).foregroundStyle(PhonePalette.secondaryInk)
                    }
                }
                Spacer(minLength: 0)
                if let chevron {
                    Image(systemName: chevron)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PhonePalette.chevron)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(PhonePalette.ink)
            .padding(.horizontal, 15)
            .padding(.vertical, 6)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityValue(detail ?? "")
    }

    private func choice<Value: Equatable>(_ title: String, value: Value, selection: Binding<Value>) -> some View {
        let isSelected = selection.wrappedValue == value
        return Button {
            selection.wrappedValue = value
            goBack()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "checkmark")
                    .font(.footnote.weight(.semibold))
                    .opacity(isSelected ? 1 : 0)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                Text(title).font(.subheadline)
                Spacer(minLength: 0)
            }
            .foregroundStyle(PhonePalette.ink)
            .padding(.horizontal, 15)
            .padding(.vertical, 5)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func fieldName(_ field: NoteSortField) -> String {
        switch field {
        case .dateEditedDefault: "Default (Date Edited)"
        case .dateEdited: "Date Edited"
        case .dateCreated: "Date Created"
        case .title: "Title"
        }
    }

    private func groupingName(_ grouping: NoteDateGrouping) -> String {
        switch grouping {
        case .onByDefault: "Default (On)"
        case .groupsOn: "On"
        case .groupsOff: "Off"
        }
    }

    private func show(_ submenu: Submenu?) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) { self.submenu = submenu }
    }

    private func goBack() {
        if submenu == nil { dismiss() }
        else { show(nil) }
    }
}
