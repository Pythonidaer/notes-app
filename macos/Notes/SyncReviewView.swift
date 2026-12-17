#if NOTES_DEV
import SwiftUI
import UniformTypeIdentifiers

struct SyncReviewView: View {
    private typealias Row = SyncReview.Row
    private typealias Decision = SyncReview.Decision
    private typealias Device = SyncReview.Device
    let windowID: String
    let closeWindow: (() -> Void)? = nil
    @State private var review: NearbyReviewSession
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var decisions: [Row.ID: Decision] = [:]
    @State private var expanded: Set<Row.ID> = []
    private var state: SyncReview.State? { review.state }
    private var rows: [Row] { review.rows }
    private var selected: [Row.ID: Decision] { review.selected }
    private var pending: [Row.ID: String] { review.pending }
    private var errorMessage: String? { review.error }
    private var isReadOnly: Bool { review.isReadOnly }

    init(review: NearbyReviewSession, windowID: String) {
        _review = State(initialValue: review)
        self.windowID = windowID
    }

    private static let canvas = Color(hex: 0x19171A)
    private static let surface = Color(hex: 0x232124)
    private static let inset = Color(hex: 0x2D2A2E)
    private static let checkedSurface = Color(hex: 0x412739)
    private static let ink = Color(hex: 0xF8F7F8)
    private static let secondary = Color(hex: 0xBFB9C0)
    private static let separator = Color(hex: 0x3E393F)
    private static let accent = Color(hex: 0xF28CBA)
    private static let confirm = Color(hex: 0xA22662)

    var body: some View {
        VStack(spacing: 0) {
            if closeWindow != nil {
                HStack {
                    windowTitle
                    Spacer()
                    Text("Notes Dev ↔ Swift Notes")
                }
                .padding(.leading, 93)
                .padding(.trailing, 24)
                .frame(height: 45)
            }
            connectionControls
            if let state {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        summary(for: state)
                        if rows.isEmpty {
                            ContentUnavailableView("You’re up to date", systemImage: "checkmark.circle",
                                                   description: Text("There are no changes to review."))
                                .frame(maxWidth: .infinity, minHeight: 200)
                        }
                        ForEach(SyncReview.Kind.allCases) { kind in
                            section(kind, rows: rows.filter { $0.key.kind == kind })
                        }
                        if !state.receipts.isEmpty { completed(state.receipts) }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 17)
                }
                footer(for: state)
            } else {
                ContentUnavailableView("Review Changes", systemImage: "arrow.left.arrow.right",
                                       description: Text(errorMessage ?? "Connect both apps to compare their saved libraries."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                footerButtons.padding(20)
            }
        }
        .frame(minWidth: 730, minHeight: 540)
        .background(Self.canvas)
        .foregroundStyle(Self.ink)
        .tint(Self.accent)
        .preferredColorScheme(.dark)
        .ignoresSafeArea(.container, edges: closeWindow == nil ? [] : .top)
        .toolbar {
            if closeWindow == nil {
                if #available(macOS 26, *) {
                    ToolbarItem(placement: .navigation) { windowTitle }
                        .sharedBackgroundVisibility(.hidden)
                    ToolbarSpacer(.flexible, placement: .primaryAction)
                } else {
                    ToolbarItem(placement: .navigation) { windowTitle }
                }
                ToolbarItem(placement: .primaryAction) { Text("Test Libraries") }
            }
        }
        .onDisappear { review.stop() }
    }

    private var connectionControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(review.libraryName) ↔ Swift Notes").font(.headline)
            Text(review.status).font(.subheadline)
            if let code = review.code {
                Text(code).font(.system(size: 32, weight: .bold, design: .monospaced))
                HStack {
                    Button(review.localConfirmed ? "Waiting for iPhone confirmation…" : "Codes Match", action: review.confirmCode)
                        .disabled(review.localConfirmed)
                    Button("Cancel Pairing", action: review.stop)
                }
            } else {
                HStack {
                    Button(review.isConnected ? "Reconnect" : "Connect", action: review.start).disabled(review.isBusy)
                    Button("Refresh", action: review.refresh).disabled(!review.isConnected || review.isBusy)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
    }

    private var windowTitle: some View {
        Text("Review Changes").font(.system(size: 19, weight: .semibold))
    }

    private func summary(for state: SyncReview.State) -> some View {
        let directions = Set(rows.compactMap(direction))
        let decisionCount = rows.count(where: { !$0.decisions.isEmpty && decisions[$0.id] == nil })
        let firstCopy = SyncReview.copyBytes(for: Dictionary(uniqueKeysWithValues: rows.filter {
            $0.action == .copy(.mac)
        }.map { ($0.id, Decision.apply) }), in: rows, state: state)
        return HStack(alignment: .bottom, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                if state.phone.isEmpty {
                    Text("This iPhone is empty.").font(.title3.bold()).foregroundStyle(Self.ink)
                    Text("All Mac items need about \(bytes(firstCopy[.phone, default: 0])), including audio. \(libraryCounts)")
                    Text("Select the folders, notes and recordings to copy. Unselected items stay on their source device.")
                } else {
                    Text("Changes from Mac and iPhone").font(.title3.bold()).foregroundStyle(Self.ink)
                    Text("\(rows.count - decisionCount) ready · \(decisionCount) need a decision")
                }
                Text("Real libraries · copies and edits · removals stay pending").font(.caption)
            }
            .foregroundStyle(Self.secondary)
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 6) {
                ForEach(Device.allCases.filter { !isReadOnly && directions.contains($0) }, id: \.self) {
                    directionLabel($0)
                }
            }
        }
    }

    private var libraryCounts: String {
        let folders = rows.count(where: { $0.key.kind == .folder })
        let notes = rows.count(where: { $0.key.kind == .note })
        let recordings = rows.count(where: { $0.key.kind == .recording })
        return [quantity(folders, "folder"), quantity(notes, "note"), quantity(recordings, "recording")]
            .joined(separator: " · ")
    }

    private func quantity(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }

    private func directionLabel(_ source: Device) -> some View {
        HStack(spacing: 6) {
            Image(systemName: source == .mac ? "desktopcomputer" : "iphone")
            Text(source.direction)
            Image(systemName: source == .mac ? "iphone" : "desktopcomputer")
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Self.accent)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(source.direction)
    }

    @ViewBuilder
    private func section(_ kind: SyncReview.Kind, rows items: [Row]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(kind.rawValue)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Self.secondary)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.leading, 13)
                VStack(spacing: 0) {
                    ForEach(items) { row in
                        if row.id != items.first?.id { divider }
                        reviewRow(row)
                    }
                }
                .background(Self.surface, in: RoundedRectangle(cornerRadius: 13))
                .clipShape(RoundedRectangle(cornerRadius: 13))
            }
        }
    }

    private func reviewRow(_ row: Row) -> some View {
        let checked = selected[row.id] != nil
        let isExpanded = expanded.contains(row.id)
        let depth = row.key.kind == .folder ? min(10, max(0, (row.displayVersion?.path.count ?? 1) - 1)) : 0
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 13) {
                if !isReadOnly {
                    Button {
                        toggleSelection(for: row)
                    } label: {
                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(checked ? Self.accent : Self.secondary)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 28, height: 29)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Select \(row.title)")
                    .accessibilityAddTraits(checked ? .isSelected : [])
                    .help(row.decisions.isEmpty ? "Include this change in Apply Selected" : "Review this change and choose an action")
                }

                Button {
                    toggleExpansion(for: row.id)
                } label: {
                    HStack(spacing: 13) {
                        Image(systemName: symbol(for: row.key.kind))
                            .foregroundStyle(Self.secondary)
                            .frame(width: 18)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.title).font(.system(size: 15, weight: .medium)).foregroundStyle(Self.ink)
                            Text(subtitle(for: row))
                                .font(.subheadline).foregroundStyle(Self.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 12)
                        rowStatus(row, checked: checked)
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Self.secondary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("review-detail-\(row.key.id)")
                .accessibilityHint(isExpanded ? "Hide details" : "Show details")
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 13)
            .padding(.leading, CGFloat(depth) * 21)
            if isExpanded {
                details(for: row)
                    .padding(.leading, 54 + CGFloat(depth) * 21)
                    .padding(.trailing, 14)
                    .padding(.bottom, 12)
            }
            if let warning = pending[row.id] {
                Label(warning, systemImage: "exclamationmark.circle")
                    .font(.subheadline)
                    .foregroundStyle(Self.accent)
                    .padding(.leading, 54)
                    .padding(.bottom, 10)
            }
        }
        .background(checked ? Self.checkedSurface : Color.clear)
    }

    @ViewBuilder
    private func rowStatus(_ row: Row, checked: Bool) -> some View {
        if isReadOnly, let device = row.action.source {
            let status = row.action == .remove(device) ? "Removed on" : row.previousSnapshot == nil ? "On" : "Changed on"
            Text("\(status) \(device.rawValue)").font(.subheadline.weight(.semibold)).foregroundStyle(Self.accent)
        } else if let decision = decisions[row.id], checked {
            Text(decision.rawValue)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Self.accent)
        } else if !row.decisions.isEmpty {
            Text("Needs a decision").font(.subheadline.weight(.semibold))
        } else if let source = direction(row) {
            if row.key.kind == .recording && !checked {
                Text("Leave on \(source.rawValue)")
                    .font(.subheadline)
                    .foregroundStyle(Self.secondary)
            }
            Text(source.direction)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Self.accent)
        } else if case .freeSpace(let device) = row.action {
            Text(checked ? "Free space on \(device.rawValue)" : "Keep local copy")
                .font(.subheadline)
                .foregroundStyle(checked ? Self.accent : Self.secondary)
        }
    }

    @ViewBuilder
    private func details(for row: Row) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let previous = row.previousSnapshot { comparison("Previous Snapshot", version: previous) }
            if row.shared != nil || (row.mac != nil && row.phone != nil) {
                if !row.decisions.isEmpty, let shared = row.shared {
                    comparison("Last Shared Version", version: shared)
                }
                HStack(alignment: .top, spacing: 8) {
                    comparison("Mac", version: row.mac)
                    comparison("iPhone", version: row.phone)
                }
            } else if let source = row.action.source {
                comparison(source.rawValue, version: row[source])
            }
            if !isReadOnly, case .remove = row.action, row.key.kind == .note {
                Text("Notes moved to Recently Deleted remain recoverable. Permanent deletion is a separate action.")
                    .font(.subheadline).foregroundStyle(Self.secondary)
            }
            if case .freeSpace(let device) = row.action {
                Text("Free Space on This Device leaves the note and its audio reference in place. \(device.other.rawValue) has a verified copy.")
                    .foregroundStyle(Self.secondary)
                    .font(.subheadline)
            } else if row.key.kind == .recording, !row.assetDevices.isEmpty {
                Label("Verified copy on \(Device.allCases.filter { row.assetDevices.contains($0) }.map(\.rawValue).joined(separator: " and ")).", systemImage: "checkmark.circle")
                    .foregroundStyle(Self.secondary)
                    .font(.subheadline)
            }
            if !isReadOnly, !row.decisions.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 7) {
                        ForEach(row.decisions) { decisionButton($0, for: row, fillsWidth: false) }
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(row.decisions) { decisionButton($0, for: row, fillsWidth: true) }
                    }
                }
            }
        }
    }

    private func comparison(_ title: String, version: SyncReview.Version?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Self.secondary)
            if let version {
                Text(version.record.updated.formatted(date: .complete, time: .shortened))
                    .font(.caption).foregroundStyle(Self.secondary)
                Text(version.pathLabel).font(.subheadline).foregroundStyle(Self.secondary)
                if version.record.isRemoved {
                    Text("Removed").font(.subheadline.weight(.semibold)).foregroundStyle(Self.accent)
                }
                switch version.record.content {
                case .note(let note):
                    Text(note.title).font(.subheadline.weight(.semibold))
                    Text(ReadingHTML.plainText(in: note.bodyHTML))
                    let recordings = version.recordings.values.compactMap { record -> String? in
                        guard case .recording(let recording) = record.content else { return nil }
                        return "\(recording.name) · \(recordingSize(recording))"
                    }.sorted()
                    ForEach(Array(recordings.enumerated()), id: \.offset) { _, details in
                        Label(details, systemImage: "waveform").font(.caption).foregroundStyle(Self.secondary)
                    }
                case .folder(let folder):
                    Text("Sibling position \(folder.position + 1)")
                    if !version.directContents.isEmpty {
                        Text("Contains \(version.directContents.joined(separator: ", "))")
                            .foregroundStyle(Self.secondary)
                    }
                case .recording(let recording):
                    Text(recording.name)
                    Text(recordingSize(recording)).foregroundStyle(Self.secondary)
                    Text("\(recording.asset.byteCount) bytes · SHA-256 \(recording.asset.digest)").font(.caption.monospaced()).textSelection(.enabled)
                }
            } else {
                Text("Absent").foregroundStyle(Self.secondary)
            }
        }
        .font(.subheadline)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Self.inset, in: RoundedRectangle(cornerRadius: 9))
    }

    private func decisionButton(_ decision: Decision, for row: Row, fillsWidth: Bool) -> some View {
        let active = selected[row.id] == decision
        return Button {
            decisions[row.id] = decision
            review.select(decision, for: row)
        } label: {
            Text(decision.rawValue)
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: !fillsWidth, vertical: true)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(ReviewButtonStyle(prominent: active))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func completed(_ receipts: [SyncReview.Receipt]) -> some View {
        DisclosureGroup("Completed · \(receipts.count)") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(receipts.reversed()) { receipt in
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle").foregroundStyle(Self.accent)
                        Text(receipt.title)
                        Spacer()
                        Text(receipt.result).foregroundStyle(Self.secondary)
                    }
                }
            }
            .padding(.top, 10)
        }
        .font(.subheadline.weight(.medium))
        .padding(13)
        .background(Self.surface, in: RoundedRectangle(cornerRadius: 13))
    }

    private func footer(for state: SyncReview.State) -> some View {
        let transfer = SyncReview.copyBytes(for: selected, in: rows, state: state)
        let destinations = Device.allCases.filter { transfer[$0, default: 0] > 0 }
        return VStack(spacing: 0) {
            divider
            HStack(alignment: .center, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    if let errorMessage {
                        Text(errorMessage).foregroundStyle(Self.accent)
                    } else if isReadOnly {
                        Text("\(rows.count) items in preview").font(.subheadline.weight(.semibold))
                    } else {
                        Text("\(quantity(selected.count, "change")) selected · \(rows.count) pending")
                            .font(.subheadline.weight(.semibold))
                    }
                    if isReadOnly {
                        EmptyView()
                    } else if destinations.isEmpty {
                        Text("\(bytes(state.phone.freeBytes)) free on iPhone")
                    } else {
                        ForEach(destinations) { device in
                            Text("About \(bytes(transfer[device, default: 0])) to \(device.rawValue) · \(bytes(state[device].freeBytes)) free")
                        }
                    }
                }
                .foregroundStyle(Self.secondary)
                .font(.subheadline)
                Spacer(minLength: 0)
                footerButtons
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .background(Self.surface)
    }

    private var footerButtons: some View {
        HStack(spacing: 10) {
            Button(isReadOnly ? "Done" : "Later") {
                if let closeWindow { closeWindow() } else { dismissWindow(id: windowID) }
            }
                .buttonStyle(ReviewButtonStyle())
                .keyboardShortcut(.cancelAction)
                .disabled(review.isBusy)
            if !isReadOnly {
                Button("Apply Selected", action: applySelected)
                    .buttonStyle(ReviewButtonStyle(prominent: true))
                    .disabled(selected.isEmpty || review.isBusy)
            }
        }
    }

    private struct ReviewButtonStyle: ButtonStyle {
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        var prominent = false

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .fontWeight(.semibold)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .foregroundStyle(SyncReviewView.ink)
                .background(prominent ? SyncReviewView.confirm : SyncReviewView.inset,
                            in: RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(focused ? SyncReviewView.accent : SyncReviewView.separator, lineWidth: 1)
                }
                .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.75 : 1)
        }
    }

    private var divider: some View { Rectangle().fill(Self.separator).frame(height: 1) }

    private func symbol(for kind: SyncReview.Kind) -> String {
        switch kind {
        case .folder: "folder"
        case .note: "doc.text"
        case .recording: "waveform"
        }
    }

    private func direction(_ row: Row) -> Device? {
        switch row.action {
        case .copy(let source), .copyFile(let source), .remove(let source): source
        case .freeSpace, .resolve: nil
        }
    }

    private func subtitle(for row: Row) -> String {
        guard let version = row.displayVersion else { return "" }
        switch version.record.content {
        case .folder(let folder):
            let old = row.previousSnapshot ?? row.otherVersion ?? row.shared
            if let old, old.path != version.path { return "\(old.pathLabel) → \(version.pathLabel)" }
            if let old, case .folder(let prior) = old.record.content, prior.position != folder.position {
                return "\(version.pathLabel) · Sibling position \(prior.position + 1) → \(folder.position + 1)"
            }
            return "\(version.pathLabel) · Sibling position \(folder.position + 1)"
        case .note:
            let date = version.record.updated.formatted(date: .abbreviated, time: .shortened)
            if isReadOnly {
                let priorPath = row.previousSnapshot.flatMap { $0.path != version.path ? "\($0.pathLabel) → " : nil } ?? ""
                return "\(priorPath)\(version.pathLabel) · \(date)"
            }
            if let source = direction(row) {
                if case .remove = row.action { return "Removed on \(source.rawValue) · \(date) · \(version.pathLabel)" }
                let action = row.isAddition ? "Added on" : "Updated on"
                let path = row.otherVersion.flatMap { $0.path != version.path ? "\($0.pathLabel) → " : nil } ?? ""
                return "\(action) \(source.rawValue) · \(date) · \(path)\(version.pathLabel)"
            }
            return version.pathLabel
        case .recording(let recording):
            let action: String
            if case .remove = row.action { action = " · Removed from note" }
            else if case .freeSpace = row.action { action = " · Free Space on This Device" }
            else if let previous = row.otherVersion, previous.record.content != version.record.content { action = " · Replacement" }
            else { action = "" }
            return "\(version.pathLabel) · \(recordingSize(recording))\(action)"
        }
    }

    private func recordingSize(_ recording: SyncReview.Recording) -> String {
        "\(AudioTimeFormat.short(recording.asset.duration)) · \(bytes(recording.asset.byteCount))"
    }

    private func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    private func toggleExpansion(for id: Row.ID) {
        if expanded.remove(id) == nil { expanded.insert(id) }
    }

    private func toggleSelection(for row: Row) {
        review.toggleSelection(for: row)
        if !row.decisions.isEmpty { expanded.insert(row.id) }
    }

    private func applySelected() { review.applySelected() }

}

private extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }
}
#endif
