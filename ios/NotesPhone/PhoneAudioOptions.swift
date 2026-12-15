import SwiftUI

enum PhoneAudioSortField: String, Equatable, CaseIterable {
    case dateEdited
    case dateCreated
    case title
    case inNote
    case length
    case type

    var title: String {
        switch self {
        case .dateEdited: "Default (Date Edited)"
        case .dateCreated: "Date Created"
        case .title: "Title"
        case .inNote: "In Note"
        case .length: "Length"
        case .type: "Type"
        }
    }
}

struct PhoneAudioArrangement: Equatable {
    var field: PhoneAudioSortField = .dateEdited
    var direction: NoteSortDirection = .newestFirst
    var grouping: NoteDateGrouping = .onByDefault

    func groups(
        from items: [AudioLibraryItem],
        editedAt: [String: Date],
        now: Date = .now
    ) -> [PhoneAudioGroup] {
        if !grouping.showsGroups {
            let ordered = sorted(items, editedAt: editedAt)
            return ordered.isEmpty ? [] : [PhoneAudioGroup(key: "all", label: "", items: ordered)]
        }
        var buckets: [String: (label: String, items: [AudioLibraryItem])] = [:]
        for item in items {
            let section = NoteCalendar.section(for: date(for: item, editedAt: editedAt), now: now)
            var bucket = buckets[section.key] ?? (section.label, [])
            bucket.items.append(item)
            buckets[section.key] = bucket
        }
        return buckets.keys.sorted { sectionRank($0) < sectionRank($1) }.compactMap { key in
            guard let bucket = buckets[key] else { return nil }
            return PhoneAudioGroup(key: key, label: bucket.label, items: sorted(bucket.items, editedAt: editedAt))
        }
    }

    private func date(for item: AudioLibraryItem, editedAt: [String: Date]) -> Date? {
        switch field {
        case .dateCreated:
            return item.createdAt
        case .dateEdited, .title, .inNote, .length, .type:
            return editedAt[item.storagePath] ?? item.createdAt
        }
    }

    private func sorted(_ items: [AudioLibraryItem], editedAt: [String: Date]) -> [AudioLibraryItem] {
        let newest = direction == .newestFirst
        return items.sorted { left, right in
            precedes(left, right, newest: newest, editedAt: editedAt)
        }
    }

    private func precedes(
        _ left: AudioLibraryItem,
        _ right: AudioLibraryItem,
        newest: Bool,
        editedAt: [String: Date]
    ) -> Bool {
        switch field {
        case .dateEdited, .dateCreated:
            return ordered(date(for: left, editedAt: editedAt), date(for: right, editedAt: editedAt), newest: newest) {
                tie(left, right)
            }
        case .title:
            return ordered(left.displayName, right.displayName, newest: newest) { tie(left, right) }
        case .type:
            return ordered(left.fileType, right.fileType, newest: newest) { tie(left, right) }
        case .length:
            return ordered(left.duration, right.duration, newest: newest) { tie(left, right) }
        case .inNote:
            if left.isInNote != right.isInNote {
                return newest ? left.isInNote : right.isInNote
            }
            return tie(left, right)
        }
    }

    private func ordered(_ left: Date?, _ right: Date?, newest: Bool, tie: () -> Bool) -> Bool {
        switch (left, right) {
        case (nil, nil):
            return tie()
        case (nil, _):
            return false
        case (_, nil):
            return true
        case let (left?, right?):
            if left == right { return tie() }
            return newest ? left > right : left < right
        }
    }

    private func ordered(_ left: String, _ right: String, newest: Bool, tie: () -> Bool) -> Bool {
        let order = left.localizedStandardCompare(right)
        if order == .orderedSame { return tie() }
        return newest ? order == .orderedAscending : order == .orderedDescending
    }

    private func ordered(_ left: TimeInterval?, _ right: TimeInterval?, newest: Bool, tie: () -> Bool) -> Bool {
        switch (left, right) {
        case (nil, nil):
            return tie()
        case (nil, _):
            return false
        case (_, nil):
            return true
        case let (left?, right?):
            if left == right { return tie() }
            return newest ? left > right : left < right
        }
    }

    private func tie(_ left: AudioLibraryItem, _ right: AudioLibraryItem) -> Bool {
        let nameOrder = left.displayName.localizedStandardCompare(right.displayName)
        if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
        return left.id < right.id
    }

    private func sectionRank(_ key: String) -> Int {
        switch key {
        case "today": return 0
        case "yesterday": return 1
        case "previous7": return 2
        case "previous30": return 3
        case "unknown": return 10_000
        default:
            if key.hasPrefix("month-"), let month = Int(key.dropFirst(6)) { return 100 + month }
            if key.hasPrefix("year-"), let year = Int(key.dropFirst(5)) { return 5_000 - year }
            return 9_000
        }
    }
}

struct PhoneAudioGroup: Identifiable, Equatable {
    var key: String
    var label: String
    var items: [AudioLibraryItem]
    var id: String { key }
}

struct PhoneAudioOptionsPresentation {
    let anchor: CGRect
    let arrangement: Binding<PhoneAudioArrangement>
    let newRecording: () -> Void
    let selectFiles: () -> Void
    let transcribeMissing: () -> Void
}

struct PhoneAudioOptions: View {
    @Binding var arrangement: PhoneAudioArrangement
    let topInset: CGFloat
    let trailingInset: CGFloat
    let newRecording: () -> Void
    let selectFiles: () -> Void
    let transcribeMissing: () -> Void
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
            let offset = min(anchor, max(0, geometry.size.height - topInset - 420))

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
                .coordinateSpace(name: "audio-options")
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
            menuButton("New Recording", symbol: "mic", action: newRecording)
                .accessibilityIdentifier("audio-new-recording")
            menuButton("Transcribe Missing Audio", symbol: "quote.bubble", action: transcribeMissing)
                .accessibilityIdentifier("transcribe-missing-audio")
            menuDivider
            menuButton("Select Files", symbol: "checkmark.circle", action: selectFiles)
            menuButton("Sort By", symbol: "arrow.up.arrow.down", detail: arrangement.field.title,
                       chevron: "chevron.right") {
                show(.sort)
            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("audio-options")).minY } action: {
                sortAnchor = $0
            }
            menuButton("Group By Date", symbol: "calendar", detail: groupingName(arrangement.grouping),
                       chevron: "chevron.right") {
                show(.grouping)
            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("audio-options")).minY } action: {
                groupingAnchor = $0
            }
        }
    }

    private func choices(for submenu: Submenu) -> some View {
        panel {
            if submenu == .sort {
                menuButton("Sort By", symbol: "arrow.up.arrow.down", detail: arrangement.field.title,
                           chevron: "chevron.down", action: goBack)
                menuDivider
                ForEach(PhoneAudioSortField.allCases, id: \.self) { field in
                    choice(field.title, value: field, selection: $arrangement.field)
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
