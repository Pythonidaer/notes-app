import AVFoundation
import CryptoKit
import Foundation

/// Review decisions use disposable manifests. The offline practice scene reads saved iPhone edits
/// from its own sandbox directory and compares them with a simulated Mac.
@MainActor
struct PhoneReviewRepository {
    enum Scenario: String, CaseIterable, Identifiable {
        case testLibraries = "Test Libraries"
        case bothDevices = "Changes on Both Devices"
        case firstCopy = "Empty iPhone"
        case offlineEdits = "Offline iPhone Edits"

        var id: Self { self }
    }

    private struct OfflineReview: Codable {
        var state: SyncReview.State
        var observedPhone: SyncReview.Library
    }

    private let database: PhoneLibraryDatabase?
    private let hasUnsavedEdits: () -> Bool
    private var directory: URL {
        PhoneLibraryLocation.directory.appending(path: "Review Changes", directoryHint: .isDirectory)
    }
    private var offlineFile: URL { directory.appending(path: "offline-review-v1.json") }

    init(database: PhoneLibraryDatabase?, hasUnsavedEdits: @escaping () -> Bool) {
        self.database = database
        self.hasUnsavedEdits = hasUnsavedEdits
    }

    var scenarios: [Scenario] {
        PhoneLibraryLocation.isReviewPractice ? Scenario.allCases : [.testLibraries, .bothDevices, .firstCopy]
    }

    var exchange: SyncReviewExchange { .init(directory: directory.appending(path: "Test Libraries"), device: .phone) }

    func testLibrarySnapshot() throws -> SyncReviewSnapshot {
        guard let database else { throw LibraryError.message("The iPhone library is unavailable.") }
        return try SyncReviewSnapshot(device: .phone, library: snapshot(of: database, forTestLibraries: true))
    }

    func prepareOfflineBaseline() throws {
        guard PhoneLibraryLocation.isReviewPractice, let database,
              !FileManager.default.fileExists(atPath: offlineFile.path) else { return }
        let initial = try snapshot(of: database)
        let state = SyncReview.State(mac: initial, phone: initial, shared: initial.records)
        try save(OfflineReview(state: state, observedPhone: initial))
    }

    func load(_ scenario: Scenario) throws -> SyncReview.State {
        if scenario == .testLibraries {
            return try exchange.state(local: testLibrarySnapshot(), peer: exchange.peerSnapshot())
        }
        if scenario == .offlineEdits { return try currentOfflineReview().state }
        // Keep the phone's practice decisions separate from the Mac review.
        let fixture = SyncReviewFixture(directory: directory)
        let fixtureScenario = fixtureScenario(for: scenario)
        var state = try fixture.load(fixtureScenario)
        if scenario == .bothDevices, state.receipts.isEmpty {
            state.phone.spaceReview.formUnion(state.mac.spaceReview)
            state.mac.spaceReview.removeAll()
        }
        return state
    }

    func apply(_ selections: [SyncReview.Row.ID: SyncReview.Decision], reviewed: [SyncReview.Row],
               in scenario: Scenario) throws -> SyncReview.ApplyResult {
        guard scenario != .testLibraries else { throw LibraryError.message("Test Libraries is a read-only preview.") }
        if scenario == .offlineEdits {
            guard !hasUnsavedEdits() else {
                throw LibraryError.message("Save the iPhone edits before applying this review.")
            }
            var review = try currentOfflineReview()
            let result = SyncReview.apply(selections, reviewed: reviewed, to: review.state)
            if !result.applied.isEmpty {
                review.state = result.state
                try save(review)
            }
            return result
        }
        let result = SyncReview.apply(selections, reviewed: reviewed, to: try load(scenario))
        if !result.applied.isEmpty {
            try SyncReviewFixture(directory: directory).save(result.state, for: fixtureScenario(for: scenario))
        }
        return result
    }

    private func fixtureScenario(for scenario: Scenario) -> SyncReviewFixture.Scenario {
        scenario == .firstCopy ? .firstCopy : .bothDevices
    }

    private func save(_ review: OfflineReview) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(review).write(to: offlineFile, options: .atomic)
    }

    private func currentOfflineReview() throws -> OfflineReview {
        guard let database else { throw LibraryError.message("Open the offline practice library to review its edits.") }
        var review = try JSONDecoder().decode(OfflineReview.self, from: Data(contentsOf: offlineFile))
        let phone = try snapshot(of: database, previous: review.observedPhone.records)
        for (key, record) in phone.records where record != review.observedPhone.records[key] {
            let prior = review.state.phone.records[key]
            if let prior, !review.state.history[key, default: []].contains(where: { $0.revision == prior.revision }) {
                review.state.history[key, default: []].append(prior)
            }
            review.state.phone.records[key] = SyncReview.Record(
                revision: record.revision, parents: prior.map { [$0.revision] } ?? [],
                updated: record.updated, content: record.content, isRemoved: record.isRemoved
            )
        }
        // Keep any simulated copies while reflecting the practice library's verified original files.
        for id in review.observedPhone.verifiedAssets.keys where phone.verifiedAssets[id] == nil {
            review.state.phone.verifiedAssets.removeValue(forKey: id)
        }
        for (id, asset) in phone.verifiedAssets where phone.verifiedAssets[id] != review.observedPhone.verifiedAssets[id] {
            review.state.phone.verifiedAssets[id] = asset
        }
        review.observedPhone = phone
        return review
    }

    private func snapshot(of database: PhoneLibraryDatabase,
                          previous: [SyncReview.Key: SyncReview.Record] = [:],
                          forTestLibraries: Bool = false) throws -> SyncReview.Library {
        let folderRows = try database.folderRows()
        let noteRows = try database.noteRows()
        let revisionIDs = try database.latestOfflineRevisions()
        let dateParser = ISO8601DateFormatter()
        dateParser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let capacity = try? PhoneLibraryLocation.directory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        let freeBytes = forTestLibraries ? Int64(capacity?.volumeAvailableCapacity ?? 0) : 64_000_000_000
        var result = SyncReview.Library(freeBytes: freeBytes)

        func record(_ key: SyncReview.Key, content: SyncReview.Content, removed: Bool = false,
                    date: String?, changes: [String]) throws {
            if let original = previous[key], original.content == content, original.isRemoved == removed {
                result.records[key] = original
                return
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            var bytes = try encoder.encode(content)
            bytes.append(contentsOf: "\(key.id)\(removed)\(changes.joined(separator: ":"))".utf8)
            let revision = Self.hexDigest(SHA256.hash(data: bytes))
            let updated = date.flatMap(dateParser.date) ?? .distantPast
            result.records[key] = .init(revision: revision, parents: previous[key].map { [$0.revision] } ?? [],
                                        updated: updated, content: content, isRemoved: removed)
        }

        var siblingCounts: [String?: Int] = [:]
        for (folder, deletedAt) in folderRows {
            let revision = revisionIDs["folders"]?[folder.id]
            let key = SyncReview.Key(kind: .folder, id: folder.id)
            let position = siblingCounts[folder.parentID, default: 0]
            if deletedAt == nil { siblingCounts[folder.parentID] = position + 1 }
            try record(key, content: .folder(.init(name: folder.name, parentID: folder.parentID,
                                                   position: deletedAt == nil ? position : Int(folder.position))),
                       removed: deletedAt != nil, date: deletedAt ?? revision?.changedAt ?? folder.createdAt,
                       changes: [revision?.id ?? ""])
        }

        for (note, deletedAt) in noteRows {
            let revision = revisionIDs["notes"]?[note.id]
            let key = SyncReview.Key(kind: .note, id: note.id)
            try record(key, content: .note(.init(title: note.title, folderID: note.folderID, bodyHTML: note.bodyHTML)),
                       removed: deletedAt != nil,
                       date: deletedAt ?? (previous[key] == nil ? note.modifiedAtSource : revision?.changedAt) ?? note.modifiedAtSource,
                       changes: [revision?.id ?? ""])
        }

        let sourceNotes = noteRows.filter { !forTestLibraries || $0.deletedAt == nil }.map { note, _ in
            AudioLibrarySourceNote(id: note.id, title: note.title, folderID: note.folderID, bodyHTML: note.bodyHTML)
        }
        let retired = Dictionary(uniqueKeysWithValues: try database.retiredRecordings().map { ($0.id, $0) })
        let audio = try AudioLibraryInventory.items(notes: sourceNotes, displayNames: database.audioDisplayNames(),
                                                    managedAudio: PhoneAudioSamples.managedRoot,
                                                    audioRoots: PhoneAudioSamples.roots)
        for item in audio {
            let path = item.storagePath
            let asset = try forTestLibraries ? SyncReviewSnapshot.asset(for: item) : Self.makeAsset(for: item)
            let retirement = retired[path]
            let prior = previous.filter { _, value in
                guard case .recording(let recording) = value.content else { return false }
                return recording.asset.id == path
            }
            let noteIDs = item.referencedNotes.map(\.id).sorted()
            let primaryKey = SyncReview.Key(kind: .recording, id: path)
            let primaryNoteID: String?
            if case .recording(let original) = previous[primaryKey]?.content,
               let noteID = original.noteID, noteIDs.contains(noteID) {
                primaryNoteID = noteID
            } else {
                primaryNoteID = noteIDs.first
            }
            var links: [SyncReview.Key: String?] = [primaryKey: primaryNoteID]
            for id in noteIDs where id != primaryNoteID {
                links[.init(kind: .recording, id: "\(path)/\(id)")] = id
            }
            for (key, noteID) in links {
                let revisions = [revisionIDs["retired_audio"]?[path], revisionIDs["audio_display_names"]?[path],
                                 noteID.flatMap { revisionIDs["notes"]?[$0] }].compactMap { $0 }
                let updated = retirement?.date ?? revisions.map(\.changedAt).max()
                    ?? item.createdAt.map(PhoneLibraryDatabase.timestamp)
                try record(key, content: .recording(.init(name: item.displayName, noteID: noteID, asset: asset,
                                                           isInRecentlyDeleted: retirement?.isDeleted)),
                           removed: retirement != nil, date: updated, changes: revisions.map(\.id))
            }
            for (key, old) in prior where key != primaryKey && links[key] == nil {
                let timestamp = revisionIDs["notes"]?.values.map(\.changedAt).max()
                try record(key, content: old.content, removed: true, date: retirement?.date ?? timestamp,
                           changes: [retirement?.date ?? timestamp ?? ""])
            }
            result.verifiedAssets[asset.id] = asset
        }
        return result
    }

    private static func makeAsset(for item: AudioLibraryItem) throws -> SyncReview.Asset {
        let file = try FileHandle(forReadingFrom: item.fileURL)
        defer { try? file.close() }
        var hash = SHA256()
        var byteCount: Int64 = 0
        while let data = try file.read(upToCount: 256 * 1024), !data.isEmpty {
            hash.update(data: data)
            byteCount += Int64(data.count)
        }
        let duration = (try? AVAudioPlayer(contentsOf: item.fileURL))?.duration ?? 0
        return .init(id: item.storagePath, digest: hexDigest(hash.finalize()), duration: duration, byteCount: byteCount)
    }

    private static func hexDigest(_ digest: SHA256Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
