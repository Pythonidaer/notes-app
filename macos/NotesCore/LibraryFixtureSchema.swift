import Foundation
import SQLite3

/// Minimal imported-library schema shared by development seeding and automated fixtures.
enum LibraryFixtureSchema {
    static let baseSQL = """
    CREATE TABLE profile (
      id TEXT PRIMARY KEY,
      username TEXT NOT NULL,
      color_scheme TEXT NOT NULL,
      default_folder_id TEXT NOT NULL
    );
    CREATE TABLE notes (
      id TEXT PRIMARY KEY,
      title TEXT NOT NULL,
      body_html TEXT NOT NULL,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      created_at_source TEXT NOT NULL,
      modified_at_source TEXT NOT NULL,
      folder_id TEXT
    );
    CREATE TABLE folders (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      parent_id TEXT,
      position INTEGER NOT NULL,
      created_at TEXT NOT NULL
    );
    CREATE TABLE audio_display_names (
      storage_path TEXT PRIMARY KEY,
      display_name TEXT NOT NULL,
      updated_at TEXT NOT NULL
    );
    CREATE TABLE app_meta (
      key TEXT PRIMARY KEY,
      value TEXT NOT NULL
    );
    INSERT INTO profile (id, username, color_scheme, default_folder_id)
    VALUES ('profile', 'Synthetic Fixture', 'dark', '\(LibraryDatabase.comedyFolderID)');
    INSERT INTO folders (id, name, parent_id, position, created_at)
    VALUES ('\(LibraryDatabase.comedyFolderID)', 'Comedy', NULL, 0, '2020-01-01T00:00:00Z');
    INSERT INTO app_meta (key, value) VALUES ('imported', 'profile');
    """

    static func write(_ sql: String, to url: URL) throws {
        var connection: OpaquePointer?
        guard sqlite3_open(url.path, &connection) == SQLITE_OK, let connection else {
            throw LibraryError.message("The fixture database did not open.")
        }
        defer { sqlite3_close(connection) }
        var error: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(connection, sql, nil, nil, &error)
        guard result == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? "The fixture SQL failed."
            sqlite3_free(error)
            throw LibraryError.message(message)
        }
    }
}
