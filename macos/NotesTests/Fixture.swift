import Foundation
import SQLite3

enum Fixture {
    static let baseSQL = LibraryFixtureSchema.baseSQL

    static func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("notes-swift-\(UUID().uuidString).sqlite")
    }

    static func importedLibrary() throws -> (URL, LibraryDatabase) {
        let url = temporaryURL()
        try write(url, baseSQL)
        return (url, try LibraryDatabase.open(file: url))
    }

    static func write(_ url: URL, _ sql: String) throws {
        try LibraryFixtureSchema.write(sql, to: url)
    }

    static func tableNames(_ url: URL) throws -> [String] {
        var connection: OpaquePointer?
        guard sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let connection else {
            if let connection { sqlite3_close(connection) }
            throw LibraryError.message("The fixture database did not open.")
        }
        defer { sqlite3_close(connection) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            connection,
            "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name",
            -1,
            &statement,
            nil
        ) == SQLITE_OK else {
            throw LibraryError.message("The fixture database did not list tables.")
        }
        defer { sqlite3_finalize(statement) }
        var names: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let value = sqlite3_column_text(statement, 0) {
                names.append(String(cString: value))
            }
        }
        return names
    }
}
