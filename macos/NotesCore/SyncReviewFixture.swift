#if NOTES_DEV || NOTES_DEV_TESTS || os(iOS)
import Foundation
import AVFoundation
import CryptoKit

/// A read-only export of the saved items shown in one test app.
struct SyncReviewSnapshot: Codable {
    private let version: Int
    let device: SyncReview.Device
    let capturedAt: Date
    let library: SyncReview.Library

    init(device: SyncReview.Device, library: SyncReview.Library) {
        self.version = 1
        self.device = device
        self.capturedAt = .now
        self.library = library
    }

    static func read(from url: URL, expecting device: SyncReview.Device) throws -> Self {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        guard let bytes = values.fileSize, bytes <= 32 * 1024 * 1024 else {
            throw LibraryError.message("This review snapshot is too large.")
        }
        let snapshot = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard snapshot.version == 1, snapshot.device == device, snapshot.library.hasValidHierarchy,
              snapshot.library.records.allSatisfy({ $0.key.kind == $0.value.content.kind }) else {
            throw LibraryError.message("Choose a valid \(device.rawValue) review snapshot.")
        }
        return snapshot
    }

    /// Each test library owns its IDs until a sync establishes shared identity.
    func independentLibrary() -> SyncReview.Library {
        func qualified(_ id: String) -> String { "\(device.rawValue)/\(id)" }
        let records = library.records.map { key, record in
            let content: SyncReview.Content
            switch record.content {
            case .folder(let folder):
                content = .folder(.init(name: folder.name, parentID: folder.parentID.map(qualified),
                                       position: folder.position))
            case .note(let note):
                content = .note(.init(title: note.title, folderID: note.folderID.map(qualified), bodyHTML: note.bodyHTML))
            case .recording(let recording):
                content = .recording(.init(name: recording.name, noteID: recording.noteID.map(qualified),
                                           asset: recording.asset, isInRecentlyDeleted: recording.isInRecentlyDeleted))
            }
            return (SyncReview.Key(kind: key.kind, id: qualified(key.id)),
                    SyncReview.Record(revision: record.revision, parents: record.parents, updated: record.updated,
                                      content: content, isRemoved: record.isRemoved))
        }
        return .init(records: Dictionary(uniqueKeysWithValues: records), verifiedAssets: library.verifiedAssets,
                     freeBytes: library.freeBytes)
    }

    static func asset(for item: AudioLibraryItem) throws -> SyncReview.Asset {
        let file = try FileHandle(forReadingFrom: item.fileURL)
        defer { try? file.close() }
        var hash = SHA256()
        var count: Int64 = 0
        while let data = try file.read(upToCount: 256 * 1024), !data.isEmpty {
            hash.update(data: data)
            count += Int64(data.count)
        }
        let digest = hexDigest(hash.finalize())
        let duration = (try? AVAudioPlayer(contentsOf: item.fileURL))?.duration ?? 0
        return .init(id: digest, digest: digest, duration: duration, byteCount: count)
    }

    static func hexDigest(_ digest: SHA256Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

struct SyncReviewExchange {
    let directory: URL
    let device: SyncReview.Device

    func peerSnapshot() throws -> SyncReviewSnapshot? {
        guard FileManager.default.fileExists(atPath: file(for: device.other).path) else { return nil }
        return try SyncReviewSnapshot.read(from: file(for: device.other), expecting: device.other)
    }

    func importPeerSnapshot(from url: URL) throws {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let snapshot = try SyncReviewSnapshot.read(from: url, expecting: device.other)
        try save(snapshot)
    }

    /// Creates a shareable snapshot file only after an explicit export.
    @discardableResult
    func export(_ snapshot: SyncReviewSnapshot) throws -> URL {
        try save(snapshot)
        return file(for: snapshot.device)
    }

    func state(local: SyncReviewSnapshot, peer: SyncReviewSnapshot?) -> SyncReview.State {
        var state = SyncReview.State(mac: .init(freeBytes: 0), phone: .init(freeBytes: 0))
        state[device] = local.independentLibrary()
        if let peer { state[device.other] = peer.independentLibrary() }
        return state
    }

    func previousLibraries() throws -> [SyncReview.Device: SyncReview.Library] {
        var previous: [SyncReview.Device: SyncReview.Library] = [:]
        for source in SyncReview.Device.allCases {
            let latestExport = file(for: source)
            let earlierImport = previousFile(for: source)
            let url = source == device ? latestExport : earlierImport
            if FileManager.default.fileExists(atPath: url.path) {
                previous[source] = try SyncReviewSnapshot.read(from: url, expecting: source).independentLibrary()
            }
        }
        return previous
    }

    private func file(for device: SyncReview.Device) -> URL {
        directory.appendingPathComponent("\(device.rawValue)-Review-Snapshot.json")
    }

    private func previousFile(for device: SyncReview.Device) -> URL {
        directory.appendingPathComponent("\(device.rawValue)-Previous-Review-Snapshot.json")
    }

    private func save(_ snapshot: SyncReviewSnapshot) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if snapshot.device != device, let prior = try peerSnapshot() {
            guard prior.capturedAt != snapshot.capturedAt else { return }
            guard prior.capturedAt < snapshot.capturedAt else {
                throw LibraryError.message("Choose a snapshot newer than the one already imported.")
            }
            try JSONEncoder().encode(prior).write(to: previousFile(for: snapshot.device), options: .atomic)
        }
        try JSONEncoder().encode(snapshot).write(to: file(for: snapshot.device), options: .atomic)
    }
}

#if NOTES_DEV
struct MacReviewLibraries {
    let storage: LibraryStorage

    var exchange: SyncReviewExchange {
        .init(directory: storage.database.deletingLastPathComponent()
            .appendingPathComponent("review-snapshots", isDirectory: true), device: .mac)
    }

    func snapshot() throws -> SyncReviewSnapshot {
        let database = try LibraryDatabase.open(file: storage.database, readOnly: true)
        _ = try database.execute("BEGIN")
        defer { _ = try? database.execute("ROLLBACK") }
        let folders = try database.folders()
        let notes = try database.audioLibrarySourceNotes()
        let noteDates = try Dictionary(uniqueKeysWithValues: notes.map { note in
            (note.id, try database.note(id: note.id).modifiedAtSource)
        })
        let displayNames = try database.audioDisplayNames()
        _ = try database.execute("COMMIT")
        let audio = try AudioLibraryInventory.items(notes: notes, displayNames: displayNames,
                                                    managedAudio: storage.managedAudio, audioRoots: storage.audioRoots)
        let available = try? storage.database.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        var library = SyncReview.Library(freeBytes: Int64(available ?? 0))
        let dateParser = ISO8601DateFormatter()
        dateParser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fallbackDateParser = ISO8601DateFormatter()

        func date(_ value: String) -> Date {
            dateParser.date(from: value) ?? fallbackDateParser.date(from: value) ?? .distantPast
        }

        func add(_ id: String, content: SyncReview.Content, updated: Date) {
            library.records[.init(kind: content.kind, id: id)] =
                .init(revision: id, parents: [], updated: updated, content: content)
        }

        var siblingCounts: [String?: Int] = [:]
        for folder in folders {
            let position = siblingCounts[folder.parentID, default: 0]
            siblingCounts[folder.parentID] = position + 1
            add(folder.id, content: .folder(.init(name: folder.name, parentID: folder.parentID, position: position)),
                updated: date(folder.createdAt))
        }
        for note in notes {
            add(note.id, content: .note(.init(title: note.title, folderID: note.folderID, bodyHTML: note.bodyHTML)),
                updated: date(noteDates[note.id] ?? ""))
        }
        for item in audio {
            let asset = try SyncReviewSnapshot.asset(for: item)
            let refs = item.referencedNotes.map(\.id).sorted()
            for (index, noteID) in (refs.isEmpty ? [String?.none] : refs.map(Optional.some)).enumerated() {
                let id = index == 0 ? item.storagePath : "\(item.storagePath)/\(noteID ?? "")"
                add(id, content: .recording(.init(name: item.displayName, noteID: noteID, asset: asset)),
                    updated: item.createdAt ?? .distantPast)
            }
            library.verifiedAssets[asset.id] = asset
        }
        return .init(device: .mac, library: library)
    }
}
#endif

/// Two offline scenarios stored beside the validated Notes Dev library as a separate review fixture.
struct SyncReviewFixture {
    enum Scenario: String, CaseIterable, Identifiable {
        case firstCopy = "Empty iPhone"
        case bothDevices = "Changes on Both Devices"

        var id: Self { self }
    }

    let directory: URL

    private func file(for scenario: Scenario) -> URL {
        directory.appendingPathComponent(scenario == .firstCopy ? "first-copy-v1.json" : "two-devices-v1.json")
    }

    func load(_ scenario: Scenario) throws -> SyncReview.State {
        do {
            return try JSONDecoder().decode(SyncReview.State.self, from: Data(contentsOf: file(for: scenario)))
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
                                          error.code == NSFileReadNoSuchFileError {
            return Self.makeState(for: scenario)
        }
    }

    func save(_ state: SyncReview.State, for scenario: Scenario) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: file(for: scenario), options: .atomic)
    }

    /// Builds independent Mac and iPhone snapshots using invented notes and recording metadata.
    static func makeState(for scenario: Scenario) -> SyncReview.State {
        typealias Key = SyncReview.Key
        typealias Record = SyncReview.Record
        let baseline = Date(timeIntervalSince1970: 1_797_368_700)
        let update = baseline.addingTimeInterval(420)
        let archive = Key(kind: .folder, id: "archive")
        let talks = Key(kind: .folder, id: "talks")
        let rehearsal = Key(kind: .folder, id: "rehearsal")
        let studio = Key(kind: .folder, id: "studio")
        let first = Key(kind: .note, id: "first-outline")
        let setList = Key(kind: .note, id: "set-list")
        let mic = Key(kind: .note, id: "open-mic")
        let old = Key(kind: .note, id: "old-draft")
        let travel = Key(kind: .note, id: "travel-notes")

        func record(_ revision: String, _ content: SyncReview.Content, from parent: Record? = nil,
                    updated: Date? = nil, removed: Bool = false) -> Record {
            Record(revision: revision, parents: parent.map { [$0.revision] } ?? [],
                   updated: updated ?? baseline, content: content, isRemoved: removed)
        }

        func folder(_ revision: String, _ name: String, under parent: Key? = nil, position: Int,
                    from previous: Record? = nil) -> Record {
            record(revision, .folder(.init(name: name, parentID: parent?.id, position: position)), from: previous)
        }

        func note(_ revision: String, _ title: String, in folder: Key? = nil, _ body: String,
                  from parent: Record? = nil, updated: Date? = nil, removed: Bool = false) -> Record {
            record(revision, .note(.init(title: title, folderID: folder?.id, bodyHTML: "<p>\(body)</p>")),
                   from: parent, updated: updated, removed: removed)
        }

        func asset(_ id: String, duration: TimeInterval, bytes: Int64) -> SyncReview.Asset {
            .init(id: id, digest: "fixture-\(id)", duration: duration, byteCount: bytes)
        }

        func recording(_ revision: String, _ name: String, in note: Key, asset: SyncReview.Asset,
                       from previous: Record? = nil, removed: Bool = false) -> Record {
            record(revision, .recording(.init(name: name, noteID: note.id, asset: asset)),
                   from: previous, removed: removed)
        }

        let outlineAudio = Key(kind: .recording, id: "outline-audio")
        let roomAudio = Key(kind: .recording, id: "room-audio")
        let callbackAudio = Key(kind: .recording, id: "callback-audio")
        let phoneAudio = Key(kind: .recording, id: "phone-audio")
        let draftAudio = Key(kind: .recording, id: "draft-audio")
        let positive = asset("affirmations", duration: 51, bytes: 8_400_000)
        let room = asset("room", duration: 3, bytes: 240_000)
        let callback = asset("callback", duration: 5, bytes: 480_000)
        let field = asset("field", duration: 23, bytes: 1_400_000)
        let alternateRoom = asset("room-retake", duration: 6, bytes: 460_000)
        let closer = asset("closer", duration: 12, bytes: 310_000)

        var shared: [Key: Record] = [
            archive: folder("archive-1", "Archive", position: 0),
            talks: folder("talks-1", "Talks", position: 1),
            rehearsal: folder("rehearsal-1", "Rehearsal", under: archive, position: 0),
            first: note("outline-1", "First outline", in: archive, "Try the affirmations bit in the middle."),
            setList: note("set-1", "Set list", in: talks, "Open with the train station. Close on affirmations."),
            mic: note("mic-1", "Open mic notes", in: rehearsal, "Check the room sound before the first set."),
            old: note("old-1", "Old draft", "Save the original closer for later."),
            roomAudio: recording("room-1", "Studio room.m4a", in: mic, asset: room),
            callbackAudio: recording("callback-1", "Shared callback.wav", in: first, asset: callback)
        ]

        var mac = SyncReview.Library(records: shared, verifiedAssets: [room.id: room, callback.id: callback],
                                     freeBytes: 128_000_000_000)
        mac.records[talks] = folder("talks-2", "Talks", under: archive, position: 0, from: shared[talks])
        mac.records[rehearsal] = folder("rehearsal-2", "Rehearsal", under: archive, position: 1, from: shared[rehearsal])
        mac.records[first] = note("outline-2", "First outline", in: archive,
                                 "Open with affirmations. Keep the second paragraph short.",
                                 from: shared[first], updated: update)
        mac.records[setList] = note("set-mac", "Set list", in: talks,
                                   "Open with affirmations. Close on Instacart.", from: shared[setList], updated: update.addingTimeInterval(-60))
        mac.records[outlineAudio] = recording("outline-audio-1", "PositiveArbymations.wav", in: first, asset: positive)
        mac.verifiedAssets[positive.id] = positive

        var phone = SyncReview.Library(freeBytes: 64_000_000_000)
        guard scenario == .bothDevices else { return SyncReview.State(mac: mac, phone: phone) }

        let originalDraft = recording("draft-audio-1", "Original closer.m4a", in: old, asset: closer)
        shared[draftAudio] = originalDraft
        mac.records[draftAudio] = originalDraft
        mac.verifiedAssets[closer.id] = closer
        mac.records[studio] = folder("studio-1", "Studio", position: 2)
        mac.records[roomAudio] = recording("room-2", "Studio room retake.m4a", in: mic,
                                            asset: alternateRoom, from: shared[roomAudio])
        mac.verifiedAssets[alternateRoom.id] = alternateRoom
        mac.spaceReview.insert(callback.id)

        phone.records = shared
        phone.verifiedAssets = [room.id: room, callback.id: callback, closer.id: closer]
        phone.records[draftAudio] = recording("draft-audio-2", "Original closer.m4a", in: old, asset: closer,
                                            from: originalDraft, removed: true)
        phone.records[rehearsal] = folder("rehearsal-phone", "Read-throughs", under: archive, position: 0,
                                          from: shared[rehearsal])
        phone.records[setList] = note("set-phone", "Set list", in: talks,
                                     "Open with crowd work. Close on affirmations.",
                                     from: shared[setList], updated: update.addingTimeInterval(-180))
        phone.records[old] = note("old-phone", "Old draft", "Save the original closer for later.",
                                  from: shared[old], updated: baseline, removed: true)
        mac.records[old] = note("old-mac", "Old draft", "Try the original closer at the next open mic.",
                               from: shared[old], updated: baseline)
        phone.records[travel] = note("road-1", "Notes from the road", in: rehearsal,
                                     "Try the callback in a smaller room.", updated: baseline)
        phone.records[phoneAudio] = recording("field-1", "Field notes.m4a", in: travel, asset: field)
        phone.verifiedAssets[field.id] = field

        return SyncReview.State(mac: mac, phone: phone, shared: shared)
    }
}
#endif
