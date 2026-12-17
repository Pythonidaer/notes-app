import Foundation
import SQLite3

enum PhoneLibraryLocation {
    static let isReviewPractice = ProcessInfo.processInfo.arguments.contains("-PhoneReviewPractice")

    static var directory: URL {
        let support = URL.applicationSupportDirectory
        return isReviewPractice ? support.appending(path: "Review Practice", directoryHint: .isDirectory) : support
    }
}

/// Owns the phone's Application Support database and creates the sample library on first open.
final class PhoneLibraryDatabase {
    private let connection: OpaquePointer
    private static let schemaVersion = 3
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static func openSampleLibrary() throws -> PhoneLibraryDatabase {
        let directory = PhoneLibraryLocation.directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try PhoneLibraryDatabase(url: directory.appending(path: "Sample Notes.sqlite"))
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ResetNearbyTrialLibrary") {
            try database.clearApprovedTrialLibrary()
        }
        #endif
        return database
    }

    private init(url: URL) throws {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let handle else {
            if let handle { sqlite3_close(handle) }
            throw LibraryError.message("The sample library could not be opened.")
        }
        connection = handle
        try execute("PRAGMA foreign_keys = ON")
        try prepareSchema()
    }

    deinit {
        sqlite3_close(connection)
    }

    func folders() throws -> [Folder] {
        try folderRows(includingDeleted: false).map(\.folder)
    }

    func folderRows(includingDeleted: Bool = true) throws -> [(folder: Folder, deletedAt: String?)] {
        let predicate = includingDeleted ? "1" : "deleted_at IS NULL"
        return try rows("SELECT id, name, parent_id, position, created_at, deleted_at FROM folders WHERE \(predicate) ORDER BY position, id") { row in
            (Folder(id: text(row, 0), name: text(row, 1), parentID: optionalText(row, 2),
                    position: sqlite3_column_int64(row, 3), createdAt: text(row, 4)), optionalText(row, 5))
        }
    }

    func notes() throws -> [NoteDetail] {
        try noteRows(includingDeleted: false).map(\.note)
    }

    func noteRows(includingDeleted: Bool = true) throws -> [(note: NoteDetail, deletedAt: String?)] {
        let predicate = includingDeleted ? "1" : "deleted_at IS NULL"
        return try rows("SELECT id, title, body_html, created_at_source, modified_at_source, folder_id, deleted_at FROM notes WHERE \(predicate)") { row in
            (NoteDetail(id: text(row, 0), title: text(row, 1), bodyHTML: text(row, 2),
                        createdAtSource: text(row, 3), modifiedAtSource: text(row, 4), folderID: optionalText(row, 5)),
             optionalText(row, 6))
        }
    }

    func insert(_ note: NoteDetail) throws {
        try execute("""
            INSERT INTO notes (id, title, body_html, created_at_source, modified_at_source, folder_id)
            VALUES (?, ?, ?, ?, ?, ?)
            """, [note.id, note.title, note.bodyHTML, note.createdAtSource, note.modifiedAtSource, note.folderID])
    }

    func save(_ note: NoteDetail) throws {
        try execute("""
            UPDATE notes SET title = ?, body_html = ?, modified_at_source = ? WHERE id = ? AND deleted_at IS NULL
            """, [note.title, note.bodyHTML, note.modifiedAtSource, note.id])
        guard sqlite3_changes(connection) == 1 else {
            throw LibraryError.message("This note is missing from the sample library.")
        }
    }

    func deleteNote(id: String) throws {
        try execute("UPDATE notes SET deleted_at = ? WHERE id = ? AND deleted_at IS NULL", [Self.timestamp(), id])
        guard sqlite3_changes(connection) == 1 else {
            throw LibraryError.message("This note is missing from the sample library.")
        }
    }

    func restoreNote(id: String, to folderID: String?) throws {
        try execute("""
            UPDATE notes SET deleted_at = NULL, folder_id = ? WHERE id = ? AND deleted_at IS NOT NULL
            """, [folderID, id])
        guard sqlite3_changes(connection) == 1 else {
            throw LibraryError.message("This note is missing from Recently Deleted.")
        }
    }

    func insert(_ folder: Folder) throws {
        try execute("INSERT INTO folders (id, name, parent_id, position, created_at) VALUES (?, ?, ?, ?, ?)",
                    [folder.id, folder.name, folder.parentID, String(folder.position), folder.createdAt])
    }

    func renameFolder(id: String, to name: String) throws {
        try execute("UPDATE folders SET name = ? WHERE id = ?", [name, id])
    }

    func saveFolderOrder(_ folders: [Folder]) throws {
        try transaction {
            for folder in folders {
                try execute("UPDATE folders SET parent_id = ?, position = ? WHERE id = ?",
                            [folder.parentID, String(folder.position), folder.id])
            }
        }
    }

    func deleteFolders(_ ids: [String], keepingNotesIn destination: Folder?, createDestination: Bool) throws {
        try transaction {
            if createDestination, let destination { try insert(destination) }
            let deletedAt = Self.timestamp()
            for id in ids {
                try execute("UPDATE notes SET folder_id = ? WHERE folder_id = ? AND deleted_at IS NULL",
                            [destination?.id, id])
                try execute("UPDATE folders SET deleted_at = ? WHERE id = ? AND deleted_at IS NULL", [deletedAt, id])
            }
        }
    }

    func restoreFolder(_ folder: Folder, into parentID: String?, restoring descendants: [Folder]) throws {
        try transaction {
            try execute("UPDATE folders SET deleted_at = NULL, parent_id = ? WHERE id = ? AND deleted_at IS NOT NULL",
                        [parentID, folder.id])
            for descendant in descendants {
                try execute("UPDATE folders SET deleted_at = NULL WHERE id = ? AND deleted_at IS NOT NULL",
                            [descendant.id])
            }
        }
    }

    func moveNotes(_ ids: Set<String>, to folderID: String) throws {
        try transaction {
            for id in ids {
                try execute("UPDATE notes SET folder_id = ? WHERE id = ? AND deleted_at IS NULL", [folderID, id])
            }
        }
    }

    #if DEBUG
    /// One approved reset, in place; a normal reopen never clears the library.
    private func clearApprovedTrialLibrary() throws {
        try execute("CREATE TABLE IF NOT EXISTS nearby_reset (id TEXT PRIMARY KEY)")
        guard try rows("SELECT id FROM nearby_reset WHERE id = 'johnny-20261217'", read: { text($0, 0) }).isEmpty else { return }
        try transaction {
            try execute("PRAGMA defer_foreign_keys = ON")
            try execute("DELETE FROM notes")
            try execute("DELETE FROM folders")
            try execute("DELETE FROM audio_display_names")
            try execute("DELETE FROM retired_audio")
            try execute("DELETE FROM offline_revisions")
            for table in ["nearby_state", "nearby_history"] {
                if try !rows("SELECT name FROM sqlite_master WHERE type = 'table' AND name = '\(table)'", read: { text($0, 0) }).isEmpty {
                    try execute("DELETE FROM \(table)")
                }
            }
            try execute("INSERT INTO nearby_reset VALUES('johnny-20261217')")
        }
        for directory in [PhoneAudioSamples.managedRoot, PhoneAudioSamples.legacyRoot,
                          PhoneLibraryLocation.directory.appending(path: "Review Changes"),
                          PhoneLibraryLocation.directory.appending(path: "Review Practice/Review Changes")] {
            if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
        }
        let report = "Nearby trial reset complete: 0 folders, 0 notes, 0 recordings; SQLite retained at \(PhoneLibraryLocation.directory.appending(path: "Sample Notes.sqlite").path)\n"
        FileHandle.standardOutput.write(Data(report.utf8))
    }
    #endif

    private func prepareSchema() throws {
        try transaction {
            let version = try rows("PRAGMA user_version") { Int(sqlite3_column_int($0, 0)) }.first
            switch version {
            case 0:
                try createSchema()
                try addRecoveryStorage()
                if PhoneLibraryLocation.isReviewPractice || ProcessInfo.processInfo.arguments.contains("-PhoneScrollTranscriptFixture") {
                    try insertSamples()
                    try installAudioSamples()
                }
                try execute("PRAGMA user_version = \(Self.schemaVersion)")
            case 1:
                try createAudioDisplayNames()
                try addRecoveryStorage()
                try installAudioSamples()
                try execute("PRAGMA user_version = \(Self.schemaVersion)")
            case 2:
                try addRecoveryStorage()
                try execute("PRAGMA user_version = \(Self.schemaVersion)")
            case Self.schemaVersion:
                break
            default:
                throw LibraryError.message("This sample library requires a newer version of Swift Notes.")
            }
        }
    }

    func transaction(_ changes: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try changes()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func createSchema() throws {
        try execute("""
            CREATE TABLE folders (
                id TEXT PRIMARY KEY NOT NULL,
                name TEXT NOT NULL,
                parent_id TEXT REFERENCES folders(id),
                position INTEGER NOT NULL,
                created_at TEXT NOT NULL
            )
            """)
        try execute("""
            CREATE TABLE notes (
                id TEXT PRIMARY KEY NOT NULL,
                title TEXT NOT NULL,
                body_html TEXT NOT NULL,
                created_at_source TEXT NOT NULL,
                modified_at_source TEXT NOT NULL,
                folder_id TEXT REFERENCES folders(id)
            )
            """)
        try createAudioDisplayNames()
    }

    private func createAudioDisplayNames() throws {
        try execute("""
            CREATE TABLE audio_display_names (
                storage_path TEXT PRIMARY KEY,
                display_name TEXT NOT NULL,
                updated_at TEXT NOT NULL
            )
            """)
    }

    /// Keeps prior snapshots and tombstones in the same transaction as the offline edit.
    private func addRecoveryStorage() throws {
        try execute("ALTER TABLE folders ADD COLUMN deleted_at TEXT")
        try execute("ALTER TABLE notes ADD COLUMN deleted_at TEXT")
        try execute("""
            CREATE TABLE offline_revisions (
                sequence INTEGER PRIMARY KEY,
                entity TEXT NOT NULL,
                entity_id TEXT NOT NULL,
                revision TEXT NOT NULL DEFAULT (lower(hex(randomblob(16)))),
                changed_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
                previous TEXT
            )
            """)
        try execute("CREATE INDEX offline_entity_revisions ON offline_revisions (entity, entity_id, sequence)")
        try execute("""
            CREATE TABLE retired_audio (
                storage_path TEXT PRIMARY KEY,
                display_name TEXT NOT NULL,
                retired_at TEXT NOT NULL,
                is_deleted INTEGER NOT NULL
            )
            """)
        try trackRevisions(in: "notes", id: "id", columns: [
            "title", "body_html", "created_at_source", "modified_at_source", "folder_id", "deleted_at"
        ])
        try trackRevisions(in: "folders", id: "id", columns: [
            "name", "parent_id", "position", "created_at", "deleted_at"
        ])
        try trackRevisions(in: "audio_display_names", id: "storage_path", columns: ["display_name", "updated_at"])
        try trackRevisions(in: "retired_audio", id: "storage_path", columns: ["display_name", "retired_at", "is_deleted"])
    }

    private func trackRevisions(in table: String, id: String, columns: [String]) throws {
        for change in ["INSERT", "UPDATE", "DELETE"] {
            let row = change == "DELETE" ? "old" : "new"
            let previous = columns.map { "'\($0)', old.\($0)" }.joined(separator: ", ")
            let snapshot = change == "INSERT" ? "NULL" : "json_object(\(previous))"
            let condition = change == "UPDATE"
                ? "WHEN " + columns.map { "old.\($0) IS NOT new.\($0)" }.joined(separator: " OR ")
                : ""
            try execute("""
                CREATE TRIGGER track_\(table)_\(change) AFTER \(change) ON \(table)
                \(condition) BEGIN
                    INSERT INTO offline_revisions (entity, entity_id, previous)
                    VALUES ('\(table)', \(row).\(id), \(snapshot));
                END
                """)
        }
    }

    func latestOfflineRevisions() throws -> [String: [String: (id: String, changedAt: String)]] {
        try rows("""
            SELECT entity, entity_id, revision, changed_at FROM offline_revisions
            WHERE sequence IN (SELECT max(sequence) FROM offline_revisions GROUP BY entity, entity_id)
            """) { row in
                (text(row, 0), text(row, 1), text(row, 2), text(row, 3))
            }.reduce(into: [:]) { revisions, row in
                revisions[row.0, default: [:]][row.1] = (row.2, row.3)
            }
    }

    struct RetiredRecording: Identifiable {
        let id: String
        let name: String
        let date: String
        let isDeleted: Bool
    }

    func retiredRecordings() throws -> [RetiredRecording] {
        try rows("SELECT storage_path, display_name, retired_at, is_deleted FROM retired_audio ORDER BY retired_at DESC") {
            RetiredRecording(id: text($0, 0), name: text($0, 1), date: text($0, 2),
                             isDeleted: sqlite3_column_int($0, 3) == 1)
        }
    }

    func retireRecording(at storagePath: String, named name: String, isDeleted: Bool) throws {
        try execute("""
            INSERT INTO retired_audio VALUES (?, ?, ?, ?)
            ON CONFLICT(storage_path) DO UPDATE SET
                display_name = excluded.display_name, retired_at = excluded.retired_at,
                is_deleted = excluded.is_deleted
            """, [storagePath, name, Self.timestamp(), isDeleted ? "1" : "0"])
    }

    func restoreRecording(at storagePath: String) throws {
        try execute("DELETE FROM retired_audio WHERE storage_path = ? AND is_deleted = 1", [storagePath])
    }

    /// Copies any missing sample recordings and attaches them to sample notes that do not already reference them.
    private func installAudioSamples() throws {
        let samples = try PhoneAudioSamples.installMissingFiles()
        for sample in samples {
            try execute("""
                INSERT OR IGNORE INTO audio_display_names (storage_path, display_name, updated_at)
                VALUES (?, ?, ?)
                """, [sample.storageName, sample.displayName, Self.timestamp(sample.createdAt)])
            let figure = try sample.figureHTML()
            for noteID in sample.noteIDs {
                guard var note = try notes().first(where: { $0.id == noteID }),
                      !ReadingHTML.containsAudio(at: sample.storageName, in: note.bodyHTML) else { continue }
                note.bodyHTML += figure
                try save(note)
            }
        }
    }

    func audioEditedDates() throws -> [String: Date] {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return try rows("SELECT storage_path, updated_at FROM audio_display_names") { row in
            (text(row, 0), parser.date(from: text(row, 1)))
        }.reduce(into: [:]) { dates, row in
            if let date = row.1 { dates[row.0] = date }
        }
    }

    func audioDisplayNames() throws -> [String: String] {
        try rows("SELECT storage_path, display_name FROM audio_display_names") { row in
            (text(row, 0), text(row, 1))
        }.reduce(into: [:]) { names, row in
            guard !row.1.isEmpty else { return }
            names[row.0] = row.1
        }
    }

    func setAudioDisplayName(_ displayName: String, storagePath: String) throws {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try removeAudioDisplayName(storagePath: storagePath)
            return
        }
        try execute("""
            INSERT INTO audio_display_names (storage_path, display_name, updated_at)
            VALUES (?, ?, ?)
            ON CONFLICT(storage_path) DO UPDATE SET
                display_name = excluded.display_name,
                updated_at = excluded.updated_at
            """, [storagePath, trimmed, Self.timestamp()])
    }

    /// Keeps the figure's name available after its last note link is removed.
    func preserveAudioDisplayName(_ displayName: String, storagePath: String) throws {
        guard !displayName.isEmpty else { return }
        try execute("""
            INSERT OR IGNORE INTO audio_display_names (storage_path, display_name, updated_at)
            VALUES (?, ?, ?)
            """, [storagePath, displayName, Self.timestamp()])
    }

    func removeAudioDisplayName(storagePath: String) throws {
        try execute("DELETE FROM audio_display_names WHERE storage_path = ?", [storagePath])
    }

    func moveAudioDisplayName(from oldPath: String, to newPath: String) throws {
        guard oldPath != newPath else { return }
        let existing = try audioDisplayNames()[oldPath]
        try removeAudioDisplayName(storagePath: oldPath)
        if let existing, !existing.isEmpty {
            try setAudioDisplayName(existing, storagePath: newPath)
        }
    }

    private func insertSamples() throws {
        let now = Date()
        for (position, folder) in PhoneLibrarySamples.folders.enumerated() {
            try insert(Folder(id: folder.id, name: folder.name, parentID: folder.parentID,
                              position: Int64(position), createdAt: Self.timestamp(now)))
        }
        for sample in PhoneLibrarySamples.notes {
            let date = Calendar.current.date(byAdding: .day, value: -sample.daysAgo, to: now) ?? now
            let timestamp = Self.timestamp(date)
            try insert(NoteDetail(id: sample.id, title: sample.title, bodyHTML: sample.html,
                                  createdAtSource: timestamp, modifiedAtSource: timestamp, folderID: sample.folderID))
        }
    }

    static func timestamp(_ date: Date = .now) -> String {
        date.ISO8601Format(.iso8601(timeZone: .gmt).time(includingFractionalSeconds: true).timeZone(separator: .omitted))
    }

    private func execute(_ sql: String, _ values: [String?] = []) throws {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            if let value, let count = Int32(exactly: value.utf8.count) {
                result = sqlite3_bind_text(statement, index, value, count, Self.transient)
            } else if value == nil {
                result = sqlite3_bind_null(statement, index)
            } else {
                throw LibraryError.message("The note is too large to save.")
            }
            guard result == SQLITE_OK else { throw databaseError }
        }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw databaseError }
    }

    private func rows<Value>(_ sql: String, read: (OpaquePointer) -> Value) throws -> [Value] {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        var values: [Value] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            values.append(read(statement))
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw databaseError }
        return values
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw databaseError
        }
        return statement
    }

    private func optionalText(_ row: OpaquePointer, _ column: Int32) -> String? {
        guard let bytes = sqlite3_column_text(row, column) else { return nil }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(row, column))), as: UTF8.self)
    }

    private func text(_ row: OpaquePointer, _ column: Int32) -> String {
        optionalText(row, column) ?? ""
    }

    private var databaseError: LibraryError {
        .message(String(cString: sqlite3_errmsg(connection)))
    }
}

private enum PhoneLibrarySamples {
    static let folders: [(id: String, name: String, parentID: String?)] = [
        ("inbox", "Notes", nil),
        ("writing", "Writing Ideas", nil),
        ("observations", "Observations", "writing"),
        ("studio", "Studio", nil),
        ("archive", "Archive", nil)
    ]

    static let notes: [(id: String, title: String, html: String, folderID: String, daysAgo: Int)] = [
        ("field-notes", "Evening field notes",
         """
         <p>The park was quiet just after the rain. A few things worth keeping for later:</p>
         <ul><li><p>The sound of bikes on the wet path.</p></li><li><p>Last light in the windows across the street.</p></li></ul>
         <p>Start with <em>one good detail</em> and see where it leads.</p>
         """, "inbox", 0),
        ("weekend", "For the weekend", "<p>Borrow the field guide. Walk down to the river before lunch.</p>", "inbox", 2),
        ("opening-lines", "Opening lines", "<p>Begin with something ordinary that takes a surprising turn.</p>", "writing", 0),
        ("bus-stop", "At the bus stop", "<p>Someone left a crossword filled in with three different pens.</p>", "observations", 4),
        ("studio-check", "Before the next session", "<p>Print the draft and leave space between paragraphs for pencil marks.</p>", "studio", 1),
        ("studio-long", "Ideas for the first warm evening when the courtyard is open again",
         """
         <p>Bring a folding chair out before dusk and sit where the lamps from the windows reach the brick. The first draft should begin with a sound the reader can place.</p>
         <p>Keep the door open while the air is cool. Someone upstairs has a radio tuned to a baseball game, and the announcer keeps saying the name of a town I’ve never visited.</p>
         <p>At the far end of the courtyard, the old bench leaves a rectangle of dry pavement after every rain. Try describing that patch before naming the object that made it.</p>
         <p>When I get to the conversation, start with the second line. Let the reader work out what they were asked by how they answer.</p>
         <p>The version with the woman returning her neighbor’s bowl feels closest. Keep the bowl unremarkable. Put one folded paper napkin underneath it.</p>
         <p>Write a second ending while everything is still fresh. Read both aloud the next morning and listen for the moment the scene starts explaining itself.</p>
         """, "studio", 0),
        ("studio-light", "Window light", "<p>Put the lamp on the shelf and read the first page from the doorway.</p>", "studio", 0),
        ("studio-pages", "Three loose pages", "<p>Find the earlier paragraph about the key and move it to the middle page.</p>", "studio", 3),
        ("studio-table", "At the long table", "<p>Leave the empty chair in the scene until the last sentence.</p>", "studio", 7),
        ("studio-pencil", "Pencil sketch", "<p>The drawing looks more like a map when turned sideways.</p>", "studio", 12),
        ("studio-voices", "Two voices", "<p>Read each line without its dialogue tag and listen for where the voices overlap.</p>", "studio", 16),
        ("studio-cut", "Cut from the opening", "<p>The description of the river can move to the second arrival.</p>", "studio", 18),
        ("studio-layout", "A different layout", "<p>Put the small photos on one spread with room for captions.</p>", "studio", 24),
        ("studio-address", "Return address", "<p>Check the street number on the folded envelope.</p>", "studio", 36),
        ("studio-edition", "Earlier edition", "<p>The first printing has a darker cover and a different last page.</p>", "studio", 105),
        ("old-outline", "First outline", "<p>A walk, a missed turn, and a familiar street seen from the other end.</p>", "archive", 25)
    ]
}
