import Foundation

/// A transport-independent review of two manifests and their last acknowledged records.
enum SyncReview {
    enum Device: String, Codable, CaseIterable, Identifiable {
        case mac = "Mac", phone = "iPhone"

        var id: Self { self }
        var other: Self { self == .mac ? .phone : .mac }
        var direction: String { "\(rawValue) → \(other.rawValue)" }
    }

    enum Kind: String, Codable, CaseIterable, Identifiable {
        case folder = "Folders", note = "Notes", recording = "Audio"

        var id: Self { self }

        var displayOrder: Int {
            switch self {
            case .folder: 0
            case .note: 1
            case .recording: 2
            }
        }
    }

    struct Key: Hashable, Codable {
        let kind: Kind
        let id: String
    }

    struct Folder: Equatable, Codable {
        let name: String
        let parentID: String?
        let position: Int
    }

    struct Note: Equatable, Codable {
        var title: String
        let folderID: String?
        let bodyHTML: String
    }

    /// A recording can link an immutable asset to a note. Replacing the file changes the asset ID.
    struct Recording: Equatable, Codable {
        let name: String
        let noteID: String?
        let asset: Asset
        var isInRecentlyDeleted: Bool? = nil
    }

    struct Asset: Equatable, Codable {
        let id: String
        let digest: String
        let duration: TimeInterval
        let byteCount: Int64
    }

    enum Content: Equatable, Codable {
        case folder(Folder)
        case note(Note)
        case recording(Recording)

        var title: String {
            switch self {
            case .folder(let folder): folder.name
            case .note(let note): note.title
            case .recording(let recording): recording.name
            }
        }

        var kind: Kind {
            switch self {
            case .folder: .folder
            case .note: .note
            case .recording: .recording
            }
        }

        var folderID: String? {
            switch self {
            case .folder(let folder): folder.parentID
            case .note(let note): note.folderID
            case .recording: nil
            }
        }

    }

    struct Record: Equatable, Codable {
        let revision: String
        let parents: [String]
        let updated: Date
        let content: Content
        var isRemoved: Bool = false

        /// Encoded manifest bytes. The binary asset is counted separately.
        var metadataBytes: Int64 { Int64((try? JSONEncoder().encode(self).count) ?? 0) }

        func revised(content: Content? = nil, removed: Bool, parents: [String], at date: Date) -> Self {
            Self(revision: UUID().uuidString, parents: parents, updated: date,
                 content: content ?? self.content, isRemoved: removed)
        }
    }

    struct Library: Equatable, Codable {
        var records: [Key: Record] = [:]
        var verifiedAssets: [String: Asset] = [:]
        var freeBytes: Int64
        var spaceReview: Set<String> = []
        var evictedAssets: Set<String> = []

        var isEmpty: Bool { records.isEmpty && verifiedAssets.isEmpty }

        func folderPath(to id: String?) -> [String]? {
            var id = id
            var visited = Set<String>()
            var names = [String]()
            while let current = id {
                guard visited.insert(current).inserted,
                      let record = records[Key(kind: .folder, id: current)], !record.isRemoved,
                      case .folder(let folder) = record.content else { return nil }
                names.append(folder.name)
                id = folder.parentID
            }
            return names.reversed()
        }

        func noteTitle(for id: String) -> String? {
            records[Key(kind: .note, id: id)]?.content.title
        }

        /// Walking the active hierarchy rejects cycles and deletion of a folder with live contents.
        var hasValidHierarchy: Bool {
            records.allSatisfy { key, record in
                guard !record.isRemoved else { return true }
                switch key.kind {
                case .folder: return folderPath(to: key.id) != nil
                case .note: return folderPath(to: record.content.folderID) != nil
                case .recording:
                    guard case .recording(let recording) = record.content else { return false }
                    // A note in Recently Deleted can still have recoverable recordings.
                    return recording.noteID.map { noteTitle(for: $0) != nil } ?? true
                }
            }
        }
    }

    struct State: Equatable, Codable {
        var mac: Library
        var phone: Library
        var shared: [Key: Record] = [:]
        var history: [Key: [Record]] = [:]
        var receipts: [Receipt] = []

        subscript(_ device: Device) -> Library {
            get { device == .mac ? mac : phone }
            set {
                if device == .mac { mac = newValue } else { phone = newValue }
            }
        }
    }

    struct Version: Equatable {
        let record: Record
        let path: [String]
        let recordings: [Key: Record]
        let directContents: [String]

        var pathLabel: String { path.isEmpty ? "Unfiled" : path.joined(separator: " / ") }
    }

    enum Action: Equatable {
        case copy(Device)
        case resolve
        case remove(Device)
        case copyFile(Device)
        case freeSpace(Device)

        var source: Device? {
            switch self {
            case .copy(let device), .remove(let device), .copyFile(let device), .freeSpace(let device): device
            case .resolve: nil
            }
        }
    }

    enum Decision: String, CaseIterable, Identifiable {
        case apply
        case keepMac = "Keep Mac Version"
        case keepPhone = "Keep iPhone Version"
        case keepBoth = "Keep Both"
        case moveToRecentlyDeleted = "Move to Recently Deleted on Both Devices"
        case keepNote = "Keep Note on Both Devices"
        case removeFromNote = "Remove from Note"
        case keepRecording = "Keep Recording in Note"
        case moveRecordingToRecentlyDeleted = "Move Recording to Recently Deleted on Both Devices"
        case keepLibraryRecording = "Keep Recording on Both Devices"
        case removeFolder = "Remove Empty Folder on Both Devices"
        case keepFolder = "Keep Folder on Both Devices"

        var id: Self { self }
    }

    struct Row: Identifiable, Equatable {
        struct ID: Hashable {
            let key: Key
            var fileOnly = false
            var spaceDevice: Device?
        }

        let id: ID
        let action: Action
        let mac: Version?
        let phone: Version?
        let shared: Version?
        let assetDevices: Set<Device>
        var previousSnapshot: Version? = nil

        var key: Key { id.key }
        var sourceVersion: Version? { action.source.flatMap { self[$0] } }
        var otherVersion: Version? { action.source.flatMap { self[$0.other] } }
        var displayVersion: Version? { sourceVersion ?? mac ?? phone ?? shared }
        var title: String { displayVersion?.record.content.title ?? "Untitled" }
        var isAddition: Bool {
            if case .copy = action { return otherVersion == nil }
            return false
        }

        var decisions: [Decision] {
            switch (action, key.kind) {
            case (.remove, .note): [.moveToRecentlyDeleted, .keepNote]
            case (.remove, .folder): [.removeFolder, .keepFolder]
            case (.remove, .recording):
                if case .recording(let recording) = sourceVersion?.record.content,
                   recording.isInRecentlyDeleted == true {
                    [.moveRecordingToRecentlyDeleted, .keepLibraryRecording]
                } else {
                    [.removeFromNote, .keepRecording]
                }
            case (.resolve, .note): [.keepMac, .keepPhone, .keepBoth]
            case (.resolve, _): [.keepMac, .keepPhone]
            default: []
            }
        }

        subscript(_ device: Device) -> Version? { device == .mac ? mac : phone }
    }

    struct Receipt: Equatable, Codable, Identifiable {
        var id = UUID()
        let title: String
        let result: String
    }

    struct ApplyResult {
        let state: State
        let applied: Set<Row.ID>
        let pending: [Row.ID: String]
    }

    private static func version(_ record: Record?, for key: Key, in library: Library) -> Version? {
        guard let record else { return nil }
        let path: [String]
        var recordings: [Key: Record] = [:]
        var directContents: [String] = []
        switch record.content {
        case .folder(let folder):
            path = (library.folderPath(to: folder.parentID) ?? []) + [folder.name]
            directContents = library.records.values.compactMap {
                guard !$0.isRemoved, $0.content.folderID == key.id else { return nil }
                return $0.content.title
            }.sorted()
        case .note:
            path = library.folderPath(to: record.content.folderID) ?? []
            recordings = library.records.filter { _, record in
                guard !record.isRemoved, case .recording(let recording) = record.content else { return false }
                return recording.noteID == key.id
            }
        case .recording(let recording):
            let note = recording.noteID.flatMap { library.records[Key(kind: .note, id: $0)] }
            path = note.map { (library.folderPath(to: $0.content.folderID) ?? []) + [$0.content.title] } ?? []
        }
        return Version(record: record, path: path, recordings: recordings, directContents: directContents)
    }

    private static func row(for key: Key, in state: State, sharedLibrary: Library) -> Row? {
        let mac = state.mac.records[key]
        let phone = state.phone.records[key]
        let shared = state.shared[key]
        let action: Action
        switch (mac, phone) {
        case (nil, nil): return nil
        case (let record?, nil):
            guard !record.isRemoved else { return nil }
            action = .copy(.mac)
        case (nil, let record?):
            guard !record.isRemoved else { return nil }
            action = .copy(.phone)
        case (let mac?, let phone?):
            if mac.revision == phone.revision || (mac.isRemoved && phone.isRemoved) { return nil }
            if let shared, shared.isRemoved {
                if mac.revision == shared.revision { action = .copy(.phone) }
                else if phone.revision == shared.revision { action = .copy(.mac) }
                else { action = .remove(mac.isRemoved ? .mac : .phone) }
                break
            }
            if mac.isRemoved || phone.isRemoved {
                action = .remove(mac.isRemoved ? .mac : .phone)
            } else if phone.revision == shared?.revision || mac.parents.contains(phone.revision) {
                action = isDetachingRecording(mac, from: phone) ? .remove(.mac) : .copy(.mac)
            } else if mac.revision == shared?.revision || phone.parents.contains(mac.revision) {
                action = isDetachingRecording(phone, from: mac) ? .remove(.phone) : .copy(.phone)
            } else {
                action = .resolve
            }
        }

        let source = action.source == .phone ? phone : mac
        let assets = verifiedDevices(for: source, in: state)
        return Row(id: Row.ID(key: key), action: action,
                   mac: version(mac, for: key, in: state.mac), phone: version(phone, for: key, in: state.phone),
                   shared: version(shared, for: key, in: sharedLibrary), assetDevices: assets)
    }

    private static func isDetachingRecording(_ next: Record, from previous: Record) -> Bool {
        guard case .recording(let newRecording) = next.content,
              case .recording(let oldRecording) = previous.content else { return false }
        return newRecording.noteID == nil && oldRecording.noteID != nil && newRecording.asset == oldRecording.asset
    }

    private static func verifiedDevices(for record: Record?, in state: State) -> Set<Device> {
        guard case .recording(let recording) = record?.content else { return [] }
        return Set(Device.allCases.filter { state[$0].verifiedAssets[recording.asset.id] == recording.asset })
    }

    static func rows(in state: State) -> [Row] {
        let sharedLibrary = Library(records: state.shared, freeBytes: 0)
        let keys = Set(state.mac.records.keys).union(state.phone.records.keys)
        return keys.flatMap { key -> [Row] in
            if let row = row(for: key, in: state, sharedLibrary: sharedLibrary) { return [row] }
            guard let record = state.mac.records[key], !record.isRemoved,
                  record == state.phone.records[key], case .recording(let recording) = record.content else { return [] }
            let devices = verifiedDevices(for: record, in: state)
            let mac = version(record, for: key, in: state.mac)
            let phone = version(record, for: key, in: state.phone)
            if let source = devices.first, devices.count == 1,
               !state[source.other].evictedAssets.contains(recording.asset.id) {
                return [Row(id: Row.ID(key: key, fileOnly: true), action: .copyFile(source),
                            mac: mac, phone: phone, shared: nil, assetDevices: devices)]
            }
            guard devices.count == 2 else { return [] }
            return Device.allCases.compactMap { device in
                guard state[device].spaceReview.contains(recording.asset.id) else { return nil }
                return Row(id: Row.ID(key: key, spaceDevice: device), action: .freeSpace(device),
                           mac: mac, phone: phone, shared: nil, assetDevices: devices)
            }
        }.sorted { left, right in
            if left.key.kind != right.key.kind {
                return left.key.kind.displayOrder < right.key.kind.displayOrder
            }
            if left.key.kind == .folder, right.key.kind == .folder {
                let leftOrder = folderOrder(for: left, in: state)
                let rightOrder = folderOrder(for: right, in: state)
                if leftOrder != rightOrder {
                    return leftOrder.lexicographicallyPrecedes(rightOrder) { lhs, rhs in
                        lhs.position == rhs.position ? lhs.id < rhs.id : lhs.position < rhs.position
                    }
                }
            }
            let leftDate = left.displayVersion?.record.updated ?? .distantPast
            let rightDate = right.displayVersion?.record.updated ?? .distantPast
            if leftDate != rightDate { return leftDate > rightDate }
            if left.title != right.title { return left.title.localizedStandardCompare(right.title) == .orderedAscending }
            if left.key.id != right.key.id { return left.key.id < right.key.id }
            return (left.id.spaceDevice?.rawValue ?? "") < (right.id.spaceDevice?.rawValue ?? "")
        }
    }

    /// Shows saved items and changes since an earlier capture of the same device.
    static func testLibraryRows(in state: State, previous: [Device: Library]) -> [Row] {
        var result = rows(in: state).map { row in
            var row = row
            if let source = row.action.source, let baseline = previous[source],
               let prior = version(baseline.records[row.key], for: row.key, in: baseline),
               let current = row[source],
               prior.record.content != current.record.content || prior.path != current.path {
                row.previousSnapshot = prior
            }
            return row
        }
        for (device, baseline) in previous {
            for (key, original) in baseline.records where !original.isRemoved && state[device].records[key]?.isRemoved != false {
                guard let prior = version(original, for: key, in: baseline) else { continue }
                var removed = original
                removed.isRemoved = true
                let current = Version(record: removed, path: prior.path, recordings: prior.recordings,
                                      directContents: prior.directContents)
                result.append(Row(id: .init(key: key), action: .remove(device), mac: device == .mac ? current : nil,
                                  phone: device == .phone ? current : nil, shared: nil, assetDevices: [],
                                  previousSnapshot: prior))
            }
        }
        return result
    }

    private struct Sibling: Equatable {
        let position: Int
        let id: String
    }

    private static func folderOrder(for row: Row, in state: State) -> [Sibling] {
        let library = state[row.action.source ?? .mac]
        var id: String? = row.key.id
        var visited = Set<String>()
        var order = [Sibling]()
        while let current = id, visited.insert(current).inserted,
              case .folder(let folder) = library.records[Key(kind: .folder, id: current)]?.content {
            order.append(Sibling(position: folder.position, id: current))
            id = folder.parentID
        }
        return order.reversed()
    }

    /// Estimates selected payload and recording bytes by destination. Shared assets are counted once.
    static func copyBytes(for selections: [Row.ID: Decision], in rows: [Row], state: State,
                          includingMetadata: Bool = true) -> [Device: Int64] {
        var bytes: [Device: Int64] = [:]
        var counted: [Device: Set<String>] = [:]
        for row in rows {
            guard let decision = selections[row.id] else { continue }
            let source: Device
            switch (decision, row.action) {
            case (.apply, .copy(let device)), (.apply, .copyFile(let device)): source = device
            case (.keepMac, _): source = .mac
            case (.keepPhone, _): source = .phone
            case (.keepBoth, _):
                guard includingMetadata else { continue }
                for device in Device.allCases {
                    for record in [row[device], row[device.other]].compactMap({ $0?.record }) {
                        bytes[device] = adding(record.metadataBytes, to: bytes[device, default: 0])
                    }
                }
                continue
            case (.keepNote, .remove(let device)), (.keepFolder, .remove(let device)),
                 (.keepRecording, .remove(let device)), (.keepLibraryRecording, .remove(let device)):
                source = device.other
            default: continue
            }
            guard let record = row[source]?.record else { continue }
            let target = source.other
            if includingMetadata && !row.id.fileOnly {
                bytes[target] = adding(record.metadataBytes, to: bytes[target, default: 0])
            }
            if case .recording(let recording) = record.content,
               state[target].verifiedAssets[recording.asset.id] != recording.asset,
               counted[target, default: []].insert(recording.asset.id).inserted {
                bytes[target] = adding(recording.asset.byteCount, to: bytes[target, default: 0])
            }
        }
        return bytes
    }

    private static func adding(_ bytes: Int64, to total: Int64) -> Int64 {
        let (sum, overflow) = total.addingReportingOverflow(max(0, bytes))
        return overflow ? .max : sum
    }

    static func apply(_ selections: [Row.ID: Decision], reviewed: [Row], to current: State,
                      at date: Date = .now) -> ApplyResult {
        let latest = Dictionary(uniqueKeysWithValues: rows(in: current).map { ($0.id, $0) })
        let forkedNotes = Set(reviewed.filter { selections[$0.id] == .keepBoth && latest[$0.id] == $0 }.map(\.key.id))
        var state = current
        var applied = Set<Row.ID>()
        var pending = [Row.ID: String]()
        var candidates = reviewed.filter { selections[$0.id] != nil }
        while !candidates.isEmpty {
            let appliedBefore = applied.count
            candidates = candidates.filter { row in
                guard latest[row.id] == row, let decision = selections[row.id] else {
                    pending[row.id] = "Changed since review. Review the updated row."
                    return false
                }
                if row.key.kind == .recording,
                   [row.mac, row.phone].compactMap({ $0?.record.content }).contains(where: { content in
                       guard case .recording(let recording) = content, let noteID = recording.noteID else { return false }
                       return forkedNotes.contains(noteID)
                   }) {
                    pending[row.id] = "Review this recording again after keeping both note versions."
                    return false
                }
                do {
                    let result = try applying(decision, to: row, in: &state, at: date)
                    state.receipts.append(Receipt(title: row.title, result: result))
                    applied.insert(row.id)
                    pending.removeValue(forKey: row.id)
                    return false
                } catch {
                    pending[row.id] = error.localizedDescription
                    return true
                }
            }
            if appliedBefore == applied.count { break }
        }
        return ApplyResult(state: state, applied: applied, pending: pending)
    }

    private enum Pending: String, LocalizedError {
        case decision = "Choose an action for this row."
        case hierarchy = "Select the required folder or placement change and review this row again."
        case audio = "A verified copy of this recording is required."
        case space = "The receiving device needs more free space."

        var errorDescription: String? { rawValue }
    }

    private static func applying(_ decision: Decision, to row: Row, in state: inout State,
                                 at date: Date) throws -> String {
        var next = state
        let key = row.key
        let result: String
        switch (row.action, decision) {
        case (.freeSpace(let device), .apply):
            guard case .recording(let recording) = row.displayVersion?.record.content,
                  next[device.other].verifiedAssets[recording.asset.id] == recording.asset,
                  next[device].verifiedAssets[recording.asset.id] == recording.asset else { throw Pending.audio }
            next[device].verifiedAssets.removeValue(forKey: recording.asset.id)
            next[device].spaceReview.remove(recording.asset.id)
            next[device].evictedAssets.insert(recording.asset.id)
            next[device].freeBytes = adding(recording.asset.byteCount, to: next[device].freeBytes)
            result = "Freed space on \(device.rawValue) · verified copy on \(device.other.rawValue)"
        case (.copyFile(let source), .apply):
            guard let record = row[source]?.record else { throw Pending.decision }
            try copyAudio(for: record, from: source, to: &next)
            result = "Verified on \(source.other.rawValue)"
        case (.copy(let source), .apply):
            guard let record = row[source]?.record else { throw Pending.decision }
            try copyAudio(for: record, from: source, to: &next)
            next[source.other].records[key] = record
            next.shared[key] = record
            result = key.kind == .recording ? "Verified on \(source.other.rawValue)" : "Applied · \(source.direction)"
        case (.resolve, .keepBoth):
            try keepBoth(row, in: &next, at: date)
            result = "Kept both versions on both devices"
        default:
            guard row.decisions.contains(decision) else { throw Pending.decision }
            let source: Device
            switch decision {
            case .keepMac: source = .mac
            case .keepPhone: source = .phone
            case .moveToRecentlyDeleted, .removeFromNote, .removeFolder, .moveRecordingToRecentlyDeleted:
                guard let device = row.action.source else { throw Pending.decision }
                source = device
            case .keepNote, .keepFolder, .keepRecording, .keepLibraryRecording:
                guard let device = row.action.source else { throw Pending.decision }
                source = device.other
            default: throw Pending.decision
            }
            guard let chosen = row[source]?.record else { throw Pending.decision }
            if !chosen.isRemoved, decision != .removeFromNote {
                try copyAudio(for: chosen, from: source, to: &next)
            }
            let record = chosen.revised(removed: chosen.isRemoved, parents: parents(of: row), at: date)
            for device in Device.allCases { next[device].records[key] = record }
            next.shared[key] = record
            if chosen.isRemoved {
                switch key.kind {
                case .note: result = "Moved to Recently Deleted on both devices"
                case .folder: result = "Removed empty folder · previous version retained"
                case .recording:
                    result = decision == .moveRecordingToRecentlyDeleted
                        ? "Moved recording to Recently Deleted on both devices" : "Removed from note · recording retained"
                }
            } else if decision == .removeFromNote {
                result = "Removed from note · recording retained"
            } else {
                result = "Kept \(source.rawValue) version on both devices"
            }
        }
        guard next.mac.hasValidHierarchy, next.phone.hasValidHierarchy else { throw Pending.hierarchy }
        let needed = copyBytes(for: [row.id: decision], in: [row], state: state)
        for (device, bytes) in needed {
            guard bytes <= state[device].freeBytes else { throw Pending.space }
            // The estimate includes audio already charged by copyAudio.
            next[device].freeBytes = state[device].freeBytes - bytes
        }
        if !row.id.fileOnly && row.id.spaceDevice == nil {
            for record in [row.mac?.record, row.phone?.record, row.shared?.record].compactMap({ $0 }) {
                if !next.history[key, default: []].contains(where: { $0.revision == record.revision }) {
                    next.history[key, default: []].append(record)
                }
            }
        }
        state = next
        return result
    }

    private static func parents(of row: Row) -> [String] {
        [row.mac?.record.revision, row.phone?.record.revision].compactMap { $0 }
    }

    private static func copyAudio(for record: Record, from source: Device, to state: inout State) throws {
        guard case .recording(let recording) = record.content else { return }
        let asset = recording.asset
        let target = source.other
        if state[target].verifiedAssets[asset.id] == asset { return }
        guard state[source].verifiedAssets[asset.id] == asset, asset.byteCount >= 0,
              state[target].verifiedAssets[asset.id] == nil else { throw Pending.audio }
        guard asset.byteCount <= state[target].freeBytes else { throw Pending.space }
        // The disposable repository models verified delivery. A live adapter must verify the bytes first.
        state[target].verifiedAssets[asset.id] = asset
        state[target].evictedAssets.remove(asset.id)
        state[target].freeBytes -= asset.byteCount
    }

    private static func keepBoth(_ row: Row, in state: inout State, at date: Date) throws {
        guard let mac = row.mac?.record, let phone = row.phone?.record,
              case .note(var phoneNote) = phone.content else { throw Pending.decision }
        let macLinks = row.mac?.recordings ?? [:]
        let phoneLinks = row.phone?.recordings ?? [:]

        let newKey = Key(kind: .note, id: UUID().uuidString)
        phoneNote.title += " (iPhone Version)"
        let newNote = phone.revised(content: .note(phoneNote), removed: false, parents: [phone.revision], at: date)
        let kept = mac.revised(removed: false, parents: parents(of: row), at: date)
        for device in Device.allCases {
            state[device].records[row.key] = kept
            state[device].records[newKey] = newNote
        }
        state.shared[row.key] = kept
        state.shared[newKey] = newNote
        for (key, record) in phoneLinks {
            guard case .recording(let recording) = record.content else { continue }
            let cloneKey = Key(kind: .recording, id: UUID().uuidString)
            let link = Recording(name: recording.name, noteID: newKey.id, asset: recording.asset)
            let clone = record.revised(content: .recording(link), removed: false, parents: [record.revision], at: date)
            for device in Device.allCases { state[device].records[cloneKey] = clone }
            state.shared[cloneKey] = clone

            // Keep the original note's Mac links. The iPhone links survive on the cloned note.
            guard macLinks[key] == nil else { continue }
            let removed = record.revised(removed: true, parents: [record.revision], at: date)
            for device in Device.allCases { state[device].records[key] = removed }
            state.shared[key] = removed
            state.history[key, default: []].append(record)
        }
        for (key, record) in macLinks where state.phone.records[key] != record {
            if let earlier = state.phone.records[key] { state.history[key, default: []].append(earlier) }
            state.phone.records[key] = record
            state.shared[key] = record
        }
        // Availability stays local. Any missing bytes are presented as independent review rows.
    }
}
