#if NOTES_DEV || NOTES_DEV_TESTS || os(iOS)
import Foundation
import SQLite3
import CryptoKit

/// Reads and commits records in the existing test library. Never moves or replaces its SQLite file.
final class NearbyLibrary {
    let device: SyncReview.Device
    let databaseURL: URL
    let audioRoot: URL
    let audioRoots: [URL]
    let name: String
    private var handle: OpaquePointer?
    private var files: [String: URL] = [:]
    private var received: [String: URL] = [:]
    private var paths: [String: String] = [:]
    private var originalPaths: [String: String] = [:]
    private var isPhone: Bool { device == .phone }

    init(device: SyncReview.Device, databaseURL: URL, audioRoot: URL, audioRoots: [URL], name: String) throws {
        self.device = device
        self.databaseURL = databaseURL
        self.audioRoot = audioRoot
        self.audioRoots = audioRoots
        self.name = name
        guard FileManager.default.fileExists(atPath: databaseURL.path),
              sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            throw LibraryError.message("The test library could not be opened.")
        }
        sqlite3_busy_timeout(handle, 3000)
        try sql("PRAGMA foreign_keys = ON")
        // Only constructed for Notes Dev and the iPhone test sandbox.
        try sql("CREATE TABLE IF NOT EXISTS nearby_state (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
        try sql("CREATE TABLE IF NOT EXISTS nearby_history (id INTEGER PRIMARY KEY, saved_at TEXT NOT NULL, state TEXT NOT NULL)")
    }

    deinit { sqlite3_close(handle) }

    func checkpoint() throws -> [SyncReview.Key: SyncReview.Record] {
        guard let json = try query("SELECT value FROM nearby_state WHERE key = 'shared'").first?.first ?? nil else { return [:] }
        return try JSONDecoder().decode([SyncReview.Key: SyncReview.Record].self, from: Data(json.utf8))
    }

    private func persistedRecords() throws -> [SyncReview.Key: SyncReview.Record] {
        guard let json = try query("SELECT value FROM nearby_state WHERE key = 'local'").first?.first ?? nil else { return [:] }
        return try JSONDecoder().decode([SyncReview.Key: SyncReview.Record].self, from: Data(json.utf8))
    }

    func snapshot() throws -> SyncReview.Library {
        let prior = try persistedRecords()
        let shared = try checkpoint()
        let capacity = try databaseURL.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        var result = SyncReview.Library(freeBytes: Int64(capacity.volumeAvailableCapacity ?? 0))
        let folderRows = try query("SELECT id, name, parent_id, position, created_at FROM folders" + (isPhone ? " WHERE deleted_at IS NULL" : "") + " ORDER BY position, id")
        let notes = try query("SELECT id, title, body_html, folder_id, modified_at_source FROM notes" + (isPhone ? " WHERE deleted_at IS NULL" : ""))
        let sources = notes.map { AudioLibrarySourceNote(id: $0[0]!, title: $0[1]!, folderID: $0[3], bodyHTML: $0[2]!) }
        let names = try query("SELECT storage_path, display_name FROM audio_display_names").reduce(into: [String: String]()) { $0[$1[0]!] = $1[1]! }
        let inventory = try AudioLibraryInventory.items(notes: sources, displayNames: names, managedAudio: audioRoot, audioRoots: audioRoots)
        files = [:]; paths = [:]; originalPaths = [:]
        var assets: [(AudioLibraryItem, SyncReview.Asset)] = []
        for item in inventory {
            let raw = try SyncReviewSnapshot.asset(for: item)
            let ext = item.fileURL.pathExtension.lowercased()
            guard ["wav", "mp3", "m4a", "aac", "caf", "aiff", "aif"].contains(ext) else { continue }
            let identity = SyncReviewSnapshot.hexDigest(SHA256.hash(data: Data((device.rawValue + ":" + item.storagePath).utf8))).prefix(16)
            let fileName = item.fileURL.lastPathComponent
            let id = fileName.hasPrefix("nearby-") ? String(fileName.dropFirst(7)) : raw.digest + "-" + identity + "." + ext
            let asset = SyncReview.Asset(id: id, digest: raw.digest, duration: raw.duration, byteCount: raw.byteCount)
            let canonical = "nearby-" + id
            for path in item.referenceStoragePaths + [item.storagePath] { paths[path] = canonical }
            originalPaths[canonical] = item.referenceStoragePaths.first ?? item.storagePath
            files[id] = item.fileURL
            assets.append((item, asset))
            result.verifiedAssets[id] = asset
        }
        func add(_ id: String, _ content: SyncReview.Content, _ date: String?) throws {
            let key = SyncReview.Key(kind: content.kind, id: id)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let revision = SyncReviewSnapshot.hexDigest(SHA256.hash(data: try encoder.encode(content)))
            let previous = prior[key] ?? shared[key]
            let parents = previous.map { $0.revision == revision ? $0.parents : [$0.revision] } ?? []
            let parser = ISO8601DateFormatter(); parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            result.records[key] = .init(revision: revision, parents: parents,
                                       updated: date.flatMap { parser.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) } ?? .distantPast,
                                       content: content)
            // Conflict decisions have a new revision even when the chosen content stays identical.
            if let previous, previous.content == content, !previous.isRemoved { result.records[key] = previous }
        }
        for row in folderRows {
            try add(row[0]!, .folder(.init(name: row[1]!, parentID: row[2], position: Int(row[3]!) ?? 0)), row[4])
        }
        for row in notes {
            var body = row[2]!
            for (path, canonical) in paths {
                body = ReadingHTML.editingAudio(.replace(storagePath: canonical, mimeType: nil, sizeBytes: nil), at: path, in: body) ?? body
            }
            try add(row[0]!, .note(.init(title: row[1]!, folderID: row[3], bodyHTML: body)), row[4])
        }
        for (item, asset) in assets {
            for noteID in item.referencedNotes.isEmpty ? [String?.none] : item.referencedNotes.map({ Optional($0.id) }) {
                try add(asset.id + "/" + (noteID ?? "unattached"), .recording(.init(name: item.displayName, noteID: noteID, asset: asset)), nil)
            }
        }
        // Absence on a new phone has no deletion meaning. Only observed local records become tombstones.
        for (key, previous) in prior where result.records[key] == nil {
            result.records[key] = previous.isRemoved ? previous : .init(
                revision: SyncReviewSnapshot.hexDigest(SHA256.hash(data: Data(("removed:" + previous.revision).utf8))),
                parents: [previous.revision], updated: previous.updated, content: previous.content, isRemoved: true)
        }
        guard result.hasValidHierarchy else { throw LibraryError.message("The library hierarchy needs repair before sync.") }
        return result
    }

    func file(for asset: SyncReview.Asset) throws -> URL {
        guard let url = files[asset.id] else { throw LibraryError.message("Recording is no longer available. Refresh the review.") }
        return url
    }

    static func validate(_ asset: SyncReview.Asset) throws {
        let parts = asset.id.split(separator: ".")
        let stem = parts.first?.split(separator: "-") ?? []
        guard parts.count == 2, (stem.count == 1 || stem.count == 2), stem[0].count == 64,
              stem[0].allSatisfy({ $0.isHexDigit }),
              (stem.count == 1 || (stem[1].count == 16 && stem[1].allSatisfy({ $0.isHexDigit }))),
              String(stem[0]) == asset.digest, ["wav", "mp3", "m4a", "aac", "caf", "aiff", "aif"].contains(String(parts[1])),
              asset.byteCount > 0, asset.byteCount <= 8_000_000_000,
              asset.duration.isFinite, asset.duration >= 0 else { throw LibraryError.message("Invalid recording metadata.") }
    }

    func stagingURL(for asset: SyncReview.Asset) throws -> URL {
        try Self.validate(asset)
        let directory = databaseURL.deletingLastPathComponent().appendingPathComponent("nearby-incoming", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(asset.id + ".partial")
    }

    /// Verifies the entire recording before its atomic move into the playable audio directory.
    func publish(_ asset: SyncReview.Asset) throws {
        let temporary = try stagingURL(for: asset)
        let file = try FileHandle(forReadingFrom: temporary); defer { try? file.close() }
        var hash = SHA256(); var count: Int64 = 0
        while let chunk = try file.read(upToCount: 256 * 1024), !chunk.isEmpty { hash.update(data: chunk); count += Int64(chunk.count) }
        guard count == asset.byteCount, SyncReviewSnapshot.hexDigest(hash.finalize()) == asset.digest else {
            try? FileManager.default.removeItem(at: temporary)
            throw LibraryError.message("Recording verification failed. Retry the selected recording.")
        }
        received[asset.id] = temporary
    }

    /// Writes only changed selections, history and the local receipt in one SQLite transaction.
    func commit(_ target: SyncReview.Library, expected: SyncReview.Library, shared: [SyncReview.Key: SyncReview.Record]) throws {
        try sql("BEGIN IMMEDIATE")
        var committed = false
        defer { if !committed { try? sql("ROLLBACK") } }
        let current = try snapshot()
        guard current.records == expected.records else { throw LibraryError.message("The library changed during review. Refresh and select again.") }
        guard target.hasValidHierarchy else { throw LibraryError.message("This selection has an invalid folder hierarchy.") }
        let changed = target.records.filter { expected.records[$0.key] != $0.value }
        // Live removal stays pending in this trial; a missing peer item never deletes local content.
        guard changed.allSatisfy({ !$0.value.isRemoved }) else { throw LibraryError.message("Removal is pending. This trial copies and edits items while retaining originals.") }
        for (key, record) in changed where key.kind == .recording {
            if case .recording(let recording) = record.content {
                if let noteID = recording.noteID {
                    guard case .note(let note) = target.records[.init(kind: .note, id: noteID)]?.content,
                          ReadingHTML.containsAudio(at: "nearby-" + recording.asset.id, in: note.bodyHTML) else {
                        throw LibraryError.message("Select the recording’s note change as well, so its placement can be saved.")
                    }
                }
                guard let url = files[recording.asset.id] ?? received[recording.asset.id], FileManager.default.fileExists(atPath: url.path) else {
                    throw LibraryError.message("Receive and verify the recording before applying it.")
                }
            }
        }
        do {
            try sql("INSERT INTO nearby_history(saved_at, state) VALUES (?, ?)", [Date.now.ISO8601Format(), try encode(expected)])
            try sql("PRAGMA defer_foreign_keys = ON")
            for asset in target.verifiedAssets.values where files[asset.id] == nil {
                guard let source = received[asset.id] else { throw LibraryError.message("Recording has not been verified.") }
                try FileManager.default.createDirectory(at: audioRoot, withIntermediateDirectories: true)
                let destination = audioRoot.appendingPathComponent("nearby-" + asset.id)
                if !FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.copyItem(at: source, to: destination) }
                files[asset.id] = destination
                originalPaths["nearby-" + asset.id] = "nearby-" + asset.id
            }
            for (key, record) in changed.sorted(by: { $0.key.kind.displayOrder < $1.key.kind.displayOrder }) {
                let date = record.updated == .distantPast ? Date.now.ISO8601Format() : record.updated.ISO8601Format()
                switch record.content {
                case .folder(let folder):
                    try sql("INSERT INTO folders(id,name,parent_id,position,created_at) VALUES(?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,parent_id=excluded.parent_id,position=excluded.position", [key.id, folder.name, folder.parentID, String(folder.position), date])
                case .note(let note):
                    var body = note.bodyHTML
                    for (canonical, path) in originalPaths {
                        body = ReadingHTML.editingAudio(.replace(storagePath: path, mimeType: nil, sizeBytes: nil), at: canonical, in: body) ?? body
                    }
                    if isPhone {
                        try sql("INSERT INTO notes(id,title,body_html,created_at_source,modified_at_source,folder_id) VALUES(?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET title=excluded.title,body_html=excluded.body_html,modified_at_source=excluded.modified_at_source,folder_id=excluded.folder_id", [key.id, note.title, body, date, date, note.folderID])
                    } else {
                        try sql("INSERT INTO notes(id,title,body_html,created_at,updated_at,created_at_source,modified_at_source,folder_id) VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET title=excluded.title,body_html=excluded.body_html,updated_at=excluded.updated_at,modified_at_source=excluded.modified_at_source,folder_id=excluded.folder_id", [key.id, note.title, body, date, date, date, date, note.folderID])
                    }
                case .recording(let recording):
                    let path = originalPaths["nearby-" + recording.asset.id] ?? "nearby-" + recording.asset.id
                    try sql("INSERT INTO audio_display_names(storage_path,display_name,updated_at) VALUES(?,?,?) ON CONFLICT(storage_path) DO UPDATE SET display_name=excluded.display_name,updated_at=excluded.updated_at", [path, recording.name, date])
                }
            }
            try sql("INSERT OR REPLACE INTO nearby_state VALUES('local', ?)", [try encode(target.records)])
            // Baseline advances only after both sides acknowledge; this is the durable pending receipt.
            try sql("INSERT OR REPLACE INTO nearby_state VALUES('pending', ?)", [try encode(shared)])
            try sql("COMMIT")
            committed = true
        } catch { try? sql("ROLLBACK"); throw error }
    }

    func acknowledge(_ shared: [SyncReview.Key: SyncReview.Record]) throws {
        try sql("INSERT OR REPLACE INTO nearby_state VALUES('shared', ?)", [try encode(shared)])
    }

    private func encode<T: Encodable>(_ value: T) throws -> String { String(decoding: try JSONEncoder().encode(value), as: UTF8.self) }

    private func sql(_ sql: String, _ values: [String?] = []) throws { _ = try query(sql, values) }
    private func query(_ sql: String, _ values: [String?] = []) throws -> [[String?]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw error }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() {
            let result = value.map { sqlite3_bind_text(statement, Int32(index + 1), $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) } ?? sqlite3_bind_null(statement, Int32(index + 1))
            guard result == SQLITE_OK else { throw error }
        }
        var rows: [[String?]] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return rows }
            guard result == SQLITE_ROW else { throw error }
            rows.append((0..<sqlite3_column_count(statement)).map { index in
                sqlite3_column_text(statement, index).map { String(cString: $0) }
            })
        }
    }
    private var error: LibraryError { .message(String(cString: sqlite3_errmsg(handle))) }
}
#endif
