import SwiftUI
import UniformTypeIdentifiers

struct PhoneReviewScreen: View {
    private typealias Row = SyncReview.Row
    private typealias Device = SyncReview.Device
    private typealias Decision = SyncReview.Decision

    @Environment(\.dismiss) private var dismiss
    @State private var review: PhoneReviewSession
    @State private var showsImporter = false
    @State private var exportedSnapshot: URL?
    let setupError: String?

    init(repository: PhoneReviewRepository, setupError: String?) {
        _review = State(initialValue: PhoneReviewSession(repository: repository))
        self.setupError = setupError
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                summary
                if review.state != nil, review.rows.isEmpty {
                    ContentUnavailableView("You’re Up to Date", systemImage: "checkmark.circle",
                                           description: Text("There are no changes to review."))
                }
                ForEach(SyncReview.Kind.allCases) { kind in
                    section(kind, rows: review.rows.filter { $0.key.kind == kind })
                }
                if let receipts = review.state?.receipts, !receipts.isEmpty {
                    completed(receipts)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 18)
        }
        .defaultScrollAnchor(.top)
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .background(PhonePalette.canvas.ignoresSafeArea())
        .foregroundStyle(PhonePalette.ink)
        .tint(PhonePalette.accent)
        .preferredColorScheme(.dark)
        .navigationTitle("Review Changes")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if review.state == nil { review.open(review.scenario) }
        }
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.json]) { result in
            if case .success(let url) = result { review.importSnapshot(from: url) }
        }
        .sheet(isPresented: Binding(get: { exportedSnapshot != nil }, set: { if !$0 { exportedSnapshot = nil } })) {
            if let exportedSnapshot {
                ShareLink("Share iPhone Review Snapshot", item: exportedSnapshot)
                    .padding(24)
                    .presentationDetents([.medium])
            }
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 9) {
            Menu {
                ForEach(review.scenarios) { scenario in
                    Button {
                        review.open(scenario)
                    } label: {
                        if scenario == review.scenario {
                            Label(scenario.rawValue, systemImage: "checkmark")
                        } else {
                            Text(scenario.rawValue)
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(review.scenario.rawValue).font(.headline)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(PhonePalette.accent)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Review Scenario")
            .accessibilityValue(review.scenario.rawValue)
            .accessibilityIdentifier("review-scenario")

            if let estimate = review.firstCopyBytes {
                Text("This iPhone is empty.").fontWeight(.semibold)
                Text("Copy from Mac needs about \(size(estimate)), including recordings.")
                    .accessibilityIdentifier("review-first-copy-estimate")
            }
            if review.isReadOnly {
                if let capturedAt = review.peerCapturedAt {
                    Text("Mac snapshot from \(capturedAt.formatted(date: .abbreviated, time: .shortened))")
                    let audio = review.proposedAudioBytes
                    ForEach(Device.allCases) { target in
                        if let bytes = audio[target], bytes > 0 {
                            Label("\(target.other.direction) · \(size(bytes)) of audio", systemImage: "waveform")
                        }
                    }
                } else {
                    Text("Import a Notes Dev snapshot to see both libraries.")
                }
                ViewThatFits(in: .horizontal) {
                    HStack { snapshotActions }
                    VStack(alignment: .leading) { snapshotActions }
                }
                Text("Read-only preview of saved test library items.").font(.caption)
            } else if review.state != nil {
                Text("\(review.rows.count - review.decisionCount) ready · \(review.decisionCount) need a decision")
                    .accessibilityIdentifier("review-change-count")
                ForEach(Device.allCases) { target in
                    if let bytes = review.proposedAudioBytes[target], bytes > 0 {
                        Label("\(target.other.direction) · \(size(bytes)) of audio", systemImage: "waveform")
                    }
                }
            }
            if let setupError { Text(setupError).foregroundStyle(PhonePalette.accent) }
            if !review.isReadOnly {
                Text(review.scenario == .offlineEdits
                     ? "Saved practice edits and a simulated Mac library."
                     : "Practice libraries with simulated audio delivery.")
                    .font(.caption)
            }
        }
        .font(.subheadline)
        .foregroundStyle(PhonePalette.secondaryInk)
        .padding(.horizontal, 14)
        .padding(.bottom, 13)
        .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    private var snapshotActions: some View {
        Group {
            Button("Import Mac Snapshot") { showsImporter = true }
            Button("Export iPhone Snapshot") { exportedSnapshot = review.exportSnapshot() }
            Button("Refresh", systemImage: "arrow.clockwise") { review.open(.testLibraries) }
                .labelStyle(.iconOnly)
        }
        .buttonStyle(.bordered)
    }

    @ViewBuilder
    private func section(_ kind: SyncReview.Kind, rows: [Row]) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(kind.rawValue)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.leading, 3)
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        if row.id != rows.first?.id { Divider().overlay(PhonePalette.divider) }
                        changeRow(row)
                    }
                }
                .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 14))
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private func changeRow(_ row: Row) -> some View {
        let checked = review.selected[row.id] != nil
        let expanded = review.expanded.contains(row.id)
        let depth = row.key.kind == .folder ? min(3, max(0, (row.displayVersion?.path.count ?? 1) - 1)) : 0
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 1) {
                if !review.isReadOnly {
                    Button {
                        review.toggleSelection(for: row)
                    } label: {
                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                            .font(.title3.weight(.medium))
                            .foregroundStyle(checked ? PhonePalette.accent : PhonePalette.secondaryInk)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Select \(title(of: row))")
                    .accessibilityAddTraits(checked ? .isSelected : [])
                    .accessibilityIdentifier("review-select-\(row.key.id)")
                }

                Button {
                    review.toggleDetails(for: row)
                } label: {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: symbol(for: row.key.kind))
                            .foregroundStyle(PhonePalette.secondaryInk)
                            .frame(width: 19)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title(of: row)).font(.body.weight(.semibold))
                            Text(subtitle(for: row))
                                .font(.footnote)
                                .foregroundStyle(PhonePalette.secondaryInk)
                            Text(status(for: row))
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(PhonePalette.accent)
                        }
                        Spacer(minLength: 2)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(PhonePalette.secondaryInk)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 9)
                    .padding(.leading, review.isReadOnly ? 12 : 0)
                    .padding(.trailing, 12)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("review-detail-\(row.key.id)")
                .accessibilityHint(expanded ? "Hide change details" : "Show change details")
            }
            .padding(.leading, CGFloat(depth) * 10)
            if expanded { details(for: row).padding(.horizontal, 12).padding(.bottom, 12) }
            if let warning = review.pending[row.id] {
                Label(warning, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(PhonePalette.accent)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            }
        }
        .background(checked ? PhonePalette.accentSurface : .clear)
        .accessibilityElement(children: .contain)
    }

    private func details(for row: Row) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let previous = row.previousSnapshot { version("Previous Snapshot", previous) }
            if let shared = row.shared, !row.decisions.isEmpty {
                version("Last Shared Version", shared)
            }
            ForEach(Device.allCases) { device in
                if let snapshot = row[device] { version(device.rawValue + " Version", snapshot) }
            }
            if case .freeSpace(let device) = row.action {
                Text("\(device.other.rawValue) has a verified copy. The note keeps its recording link.")
                    .font(.footnote)
            }
            if !review.isReadOnly, case .remove = row.action, row.key.kind == .note {
                Text("Recently Deleted keeps this note available to restore.")
                    .font(.footnote)
            }
            ForEach(review.isReadOnly ? [] : row.decisions) { decision in
                let active = review.selected[row.id] == decision
                Button {
                    review.select(decision, for: row)
                } label: {
                    Text(decision.rawValue)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(active ? PhonePalette.accent : PhonePalette.secondaryInk)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }

    private func version(_ heading: String, _ snapshot: SyncReview.Version) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(heading).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(snapshot.record.updated.formatted(date: .complete, time: .shortened))
                .foregroundStyle(PhonePalette.secondaryInk)
            Text(snapshot.pathLabel).foregroundStyle(PhonePalette.secondaryInk)
            if snapshot.record.isRemoved {
                Text("Removed").fontWeight(.semibold).foregroundStyle(PhonePalette.accent)
            }
            switch snapshot.record.content {
            case .folder(let folder):
                Text("Sibling position \(folder.position + 1)")
                if !snapshot.directContents.isEmpty {
                    Text("Contains \(snapshot.directContents.joined(separator: ", "))")
                }
            case .note(let note):
                if !note.title.isEmpty { Text(note.title).fontWeight(.semibold) }
                Text(ReadingHTML.plainText(in: note.bodyHTML))
                ForEach(snapshot.recordings.values.sorted(by: { ($0.content.title, $0.revision) < ($1.content.title, $1.revision) }),
                        id: \.revision) { record in
                    if case .recording(let recording) = record.content {
                        Label("\(recording.name) · \(audioDetails(recording))", systemImage: "waveform")
                            .foregroundStyle(PhonePalette.secondaryInk)
                    }
                }
            case .recording(let recording):
                Text(recording.name).fontWeight(.semibold)
                Text(audioDetails(recording))
                let verified = Device.allCases.filter {
                    review.state?[$0].verifiedAssets[recording.asset.id] == recording.asset
                }
                if !verified.isEmpty {
                    Label("Verified on \(verified.map(\.rawValue).joined(separator: " and "))", systemImage: "checkmark.circle")
                        .foregroundStyle(PhonePalette.secondaryInk)
                }
            }
        }
        .font(.footnote)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(PhonePalette.field, in: RoundedRectangle(cornerRadius: 9))
    }

    private func completed(_ receipts: [SyncReview.Receipt]) -> some View {
        DisclosureGroup("Completed · \(receipts.count)") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(receipts.reversed()) { receipt in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(receipt.title).fontWeight(.semibold)
                        Text(receipt.result).foregroundStyle(PhonePalette.secondaryInk)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)
        }
        .font(.subheadline)
        .padding(14)
        .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityIdentifier("review-completed")
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = review.error {
                Text(error).font(.footnote).foregroundStyle(PhonePalette.accent)
            }
            Text(review.isReadOnly ? "\(review.rows.count) items in preview"
                 : "\(review.selected.count) selected · \(review.rows.count) pending")
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("review-selection-count")
            let estimates = review.selectedBytes
            ForEach(Device.allCases) { target in
                if let bytes = estimates[target], bytes > 0 {
                    Text("\(target.other.direction) · About \(size(bytes))")
                        .font(.footnote)
                        .foregroundStyle(PhonePalette.secondaryInk)
                }
            }
            HStack(spacing: 10) {
                Button(review.isReadOnly ? "Done" : "Later") { dismiss() }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .tint(PhonePalette.secondaryInk)
                Spacer(minLength: 0)
                if !review.isReadOnly {
                    Button("Apply Selected", action: review.applySelected)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .tint(PhonePalette.confirmation)
                        .foregroundStyle(.white)
                        .disabled(review.selected.isEmpty)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(alignment: .top) {
            PhonePalette.surface
                .overlay(alignment: .top) { Divider().overlay(PhonePalette.divider) }
                .ignoresSafeArea(edges: .bottom)
        }
    }

    private func title(of row: Row) -> String { row.title.isEmpty ? "Untitled Note" : row.title }

    private func status(for row: Row) -> String {
        if review.isReadOnly, let source = row.action.source {
            if case .remove = row.action { return "Removed on \(source.rawValue)" }
            if row.previousSnapshot != nil { return "Changed on \(source.rawValue)" }
            return "On \(source.rawValue)"
        }
        if let decision = review.selected[row.id], decision != .apply { return decision.rawValue }
        switch row.action {
        case .copy(let source), .copyFile(let source):
            if row.key.kind == .recording {
                return review.selected[row.id] == nil ? "Leave on \(source.rawValue) · \(source.direction)"
                    : "Copy · \(source.direction)"
            }
            return row.isAddition ? "Add · \(source.direction)" : source.direction
        case .resolve: return "Needs a decision"
        case .remove(let source): return "Removal · \(source.direction)"
        case .freeSpace: return "Free Space on This Device"
        }
    }

    private func subtitle(for row: Row) -> String {
        guard let current = row.displayVersion else { return "" }
        let previous = row.previousSnapshot ?? row.otherVersion ?? row.shared
        let path = previous.flatMap { $0.path != current.path ? "\($0.pathLabel) → " : nil } ?? ""
        switch current.record.content {
        case .folder(let folder):
            let order: String
            if case .folder(let oldFolder) = previous?.record.content, oldFolder.position != folder.position {
                order = "\(oldFolder.position + 1) → \(folder.position + 1)"
            } else {
                order = "\(folder.position + 1)"
            }
            return "\(path)\(current.pathLabel) · Position \(order)"
        case .note:
            let date = current.record.updated.formatted(date: .abbreviated, time: .shortened)
            return "\(path)\(current.pathLabel) · \(date)"
        case .recording(let recording):
            let location = recording.noteID == nil ? "No note link" : current.pathLabel
            return "\(path)\(location) · \(audioDetails(recording))"
        }
    }

    private func audioDetails(_ recording: SyncReview.Recording) -> String {
        "\(AudioTimeFormat.short(recording.asset.duration)) · \(size(recording.asset.byteCount))"
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func symbol(for kind: SyncReview.Kind) -> String {
        switch kind {
        case .folder: "folder"
        case .note: "doc.text"
        case .recording: "waveform"
        }
    }
}
