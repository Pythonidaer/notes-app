import Foundation
import Observation

@MainActor
@Observable
final class PhoneLibrary {
    private(set) var folders: [Folder] = []
    private(set) var notes: [NoteSummary] = []
    private(set) var loadError: String?
    private(set) var saveError: String?

    private var details: [String: NoteDetail] = [:]
    private var pendingIDs: Set<String> = []
    private var database: PhoneLibraryDatabase?
    static let defaultFolderID = "inbox"

    func open() {
        guard database == nil else { return }
        do {
            let openedDatabase = try PhoneLibraryDatabase.openSampleLibrary()
            let loadedFolders = try openedDatabase.folders()
            let loadedNotes = try openedDatabase.notes()
            folders = loadedFolders
            details = Dictionary(uniqueKeysWithValues: loadedNotes.map { ($0.id, $0) })
            notes = loadedNotes.map(Self.makeSummary)
            database = openedDatabase
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    func note(id: String) -> NoteDetail? {
        details[id]
    }

    func folderName(id: String?) -> String {
        folders.first { $0.id == id }?.name ?? "All Notes"
    }

    func notes(in folderID: String?) -> [NoteSummary] {
        guard let folderID else { return notes }
        return notes.filter { $0.folderID == folderID }
    }

    func createNote(in folderID: String?) throws -> NoteDetail {
        guard let database else { throw LibraryError.missingDatabase }
        let timestamp = PhoneLibraryDatabase.timestamp()
        let note = NoteDetail(id: UUID().uuidString.lowercased(), title: "", bodyHTML: "<p></p>",
                              createdAtSource: timestamp, modifiedAtSource: timestamp,
                              folderID: folderID ?? Self.defaultFolderID)
        try database.insert(note)
        replace(note)
        return note
    }

    /// Records every editor change immediately. If a write fails, keeps the draft in memory for retry.
    func saveNote(id: String, title: String, html: String) {
        guard var note = details[id], title != note.title || html != note.bodyHTML else { return }
        note.title = title
        note.bodyHTML = html
        note.modifiedAtSource = PhoneLibraryDatabase.timestamp()
        replace(note)
        pendingIDs.insert(id)
        retrySaves()
    }

    func retrySaves() {
        guard let database else { return }
        for id in pendingIDs {
            guard let note = details[id] else { continue }
            do {
                try database.save(note)
                pendingIDs.remove(id)
            } catch {
                saveError = "Some edits couldn’t be saved. Keep Swift Notes open and try again."
                return
            }
        }
        saveError = nil
    }

    private func replace(_ note: NoteDetail) {
        details[note.id] = note
        let summary = Self.makeSummary(note)
        if let index = notes.firstIndex(where: { $0.id == note.id }) {
            notes[index] = summary
        } else {
            notes.append(summary)
        }
    }

    private static func makeSummary(_ note: NoteDetail) -> NoteSummary {
        let text = ReadingHTML.plainText(in: note.bodyHTML)
        return NoteSummary(id: note.id, title: note.title, createdAtSource: note.createdAtSource,
                           modifiedAtSource: note.modifiedAtSource, folderID: note.folderID,
                           opening: String(text.prefix(280)), searchText: text)
    }
}
