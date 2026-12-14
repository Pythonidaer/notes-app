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
    private static let inboxID = "inbox"

    var isReady: Bool { database != nil }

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
        folder(id: id)?.name ?? "All Notes"
    }

    func folder(id: String?) -> Folder? {
        folders.first { $0.id == id }
    }

    func childFolders(in parentID: String?) -> [Folder] {
        folders.filter { $0.parentID == parentID }
    }

    func folderPath(id: String?) -> String {
        let names = folderAncestry(through: id).map(\.name)
        return names.isEmpty ? "All Notes" : names.joined(separator: " / ")
    }

    func folderIDs(through id: String?) -> [String] {
        folderAncestry(through: id).map(\.id)
    }

    private func folderAncestry(through id: String?) -> [Folder] {
        var ancestors: [Folder] = []
        var nextID = id
        while let folder = folder(id: nextID) {
            ancestors.append(folder)
            nextID = folder.parentID
        }
        return ancestors.reversed()
    }

    struct FolderRow: Identifiable {
        let folder: Folder
        let depth: Int
        var id: String { folder.id }
    }

    /// Lists the hierarchy in sibling order. Visits every folder.
    func folderRows() -> [FolderRow] {
        let children = Dictionary(grouping: folders, by: \.parentID)
        var rows: [FolderRow] = []
        func appendRows(in parentID: String?, depth: Int) {
            for folder in children[parentID] ?? [] {
                rows.append(FolderRow(folder: folder, depth: depth))
                appendRows(in: folder.id, depth: depth + 1)
            }
        }
        appendRows(in: nil, depth: 0)
        return rows
    }

    func notes(in folderID: String?) -> [NoteSummary] {
        guard let folderID else { return notes }
        return notes.filter { $0.folderID == folderID }
    }

    func createNote(in folderID: String?) throws -> NoteDetail {
        guard let database else { throw LibraryError.message("The sample library is unavailable.") }
        let destination: Folder
        if let folderID {
            guard let folder = folder(id: folderID) else { throw LibraryError.message("This folder is missing from the sample library.") }
            destination = folder
        } else if let defaultFolder = defaultFolder(excluding: []) {
            destination = defaultFolder
        } else {
            destination = try addFolder(named: "Notes", in: nil)
        }
        let timestamp = PhoneLibraryDatabase.timestamp()
        let note = NoteDetail(id: UUID().uuidString.lowercased(), title: "", bodyHTML: "<p></p>",
                              createdAtSource: timestamp, modifiedAtSource: timestamp,
                              folderID: destination.id)
        try database.insert(note)
        replace(note)
        return note
    }

    @discardableResult
    func addFolder(named name: String, in parentID: String?) throws -> Folder {
        guard let database else { throw LibraryError.message("The sample library is unavailable.") }
        if let parentID, folder(id: parentID) == nil { throw LibraryError.message("This folder is missing from the sample library.") }
        let newFolder = try makeFolder(named: name, in: parentID)
        try database.insert(newFolder)
        folders.append(newFolder)
        return newFolder
    }

    func renameFolder(id: String, to name: String) throws {
        guard let database else { throw LibraryError.message("The sample library is unavailable.") }
        guard let index = folders.firstIndex(where: { $0.id == id }) else { throw LibraryError.message("This folder is missing from the sample library.") }
        let name = try folderNameForSave(name)
        try database.renameFolder(id: id, to: name)
        folders[index].name = name
    }

    func siblingAfter(_ folder: Folder) -> Folder? {
        let siblings = childFolders(in: folder.parentID)
        guard let index = siblings.firstIndex(where: { $0.id == folder.id }) else { return nil }
        return siblings.dropFirst(index + 1).first
    }

    func canMoveFolder(_ id: String, into parentID: String?) -> Bool {
        guard folder(id: id) != nil else { return false }
        var ancestorID = parentID
        while let candidateID = ancestorID {
            guard candidateID != id, let ancestor = folder(id: candidateID) else { return false }
            ancestorID = ancestor.parentID
        }
        return true
    }

    /// Moves a folder and its subtree. A missing sibling places the folder at the end of its destination.
    func moveFolder(_ id: String, into parentID: String?, before siblingID: String? = nil) throws {
        guard let database else { throw LibraryError.message("The sample library is unavailable.") }
        guard var movedFolder = folder(id: id) else { throw LibraryError.message("This folder is missing from the sample library.") }
        guard siblingID != id else { return }
        guard canMoveFolder(id, into: parentID) else {
            throw LibraryError.message("A folder can’t go inside itself or one of its subfolders.")
        }

        var siblings = childFolders(in: parentID).filter { $0.id != id }
        movedFolder.parentID = parentID
        let index = siblings.firstIndex { $0.id == siblingID } ?? siblings.endIndex
        siblings.insert(movedFolder, at: index)
        for index in siblings.indices { siblings[index].position = Int64(index) }
        try database.saveFolderOrder(siblings)

        let changes = Dictionary(uniqueKeysWithValues: siblings.map { ($0.id, $0) })
        folders = folders.map { changes[$0.id] ?? $0 }.sorted { ($0.position, $0.id) < ($1.position, $1.id) }
    }

    func deleteFolder(id: String) throws {
        guard let database else { throw LibraryError.message("The sample library is unavailable.") }
        guard folder(id: id) != nil else { throw LibraryError.message("This folder is missing from the sample library.") }
        func deletionOrder(in folderID: String) -> [String] {
            childFolders(in: folderID).flatMap { deletionOrder(in: $0.id) } + [folderID]
        }
        let ids = deletionOrder(in: id)
        let deleted = Set(ids)
        let fallbackFolder = defaultFolder(excluding: deleted)
        let destination = try fallbackFolder ?? makeFolder(named: "Notes", in: nil)
        let movedNotes = Set(notes.filter { $0.folderID.map(deleted.contains) == true }.map(\.id))
        try database.deleteFolders(ids, keepingNotesIn: destination, createDestination: fallbackFolder == nil)
        folders.removeAll { deleted.contains($0.id) }
        if fallbackFolder == nil { folders.append(destination) }
        updateNoteLocations(movedNotes, to: destination.id)
        for id in ids { UserDefaults.standard.removeObject(forKey: arrangementKey(for: id)) }
    }

    func moveNotes(_ ids: Set<String>, to folderID: String) throws {
        guard let database else { throw LibraryError.message("The sample library is unavailable.") }
        guard folder(id: folderID) != nil else { throw LibraryError.message("This folder is missing from the sample library.") }
        try database.moveNotes(ids, to: folderID)
        updateNoteLocations(ids, to: folderID)
    }

    func arrangement(in folderID: String?) -> NoteListArrangement {
        let preferences = UserDefaults.standard.dictionary(forKey: arrangementKey(for: folderID))
        return NoteListArrangement(
            field: NoteSortField(rawValue: preferences?["field"] as? String ?? "") ?? .dateEditedDefault,
            direction: NoteSortDirection(rawValue: preferences?["direction"] as? String ?? "") ?? .newestFirst,
            grouping: NoteDateGrouping(rawValue: preferences?["grouping"] as? String ?? "") ?? .onByDefault
        )
    }

    func saveArrangement(_ arrangement: NoteListArrangement, in folderID: String?) {
        UserDefaults.standard.set([
            "field": arrangement.field.rawValue,
            "direction": arrangement.direction.rawValue,
            "grouping": arrangement.grouping.rawValue
        ], forKey: arrangementKey(for: folderID))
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

    func deleteNote(id: String) throws {
        guard let database else { throw LibraryError.message("The sample library is unavailable.") }
        try database.deleteNote(id: id)
        pendingIDs.remove(id)
        details.removeValue(forKey: id)
        notes.removeAll { $0.id == id }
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

    private func updateNoteLocations(_ ids: Set<String>, to folderID: String) {
        for id in ids {
            guard var note = details[id] else { continue }
            note.folderID = folderID
            replace(note)
        }
    }

    private func defaultFolder(excluding excluded: Set<String>) -> Folder? {
        let remaining = folders.filter { !excluded.contains($0.id) }
        return remaining.first { $0.id == Self.inboxID } ?? remaining.first { $0.parentID == nil }
    }

    private func makeFolder(named name: String, in parentID: String?) throws -> Folder {
        let position = (childFolders(in: parentID).last?.position ?? -1) + 1
        return Folder(id: UUID().uuidString.lowercased(), name: try folderNameForSave(name), parentID: parentID,
                      position: position, createdAt: PhoneLibraryDatabase.timestamp())
    }

    private func folderNameForSave(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LibraryError.message("Enter a folder name.") }
        return trimmed
    }

    private func arrangementKey(for folderID: String?) -> String {
        "phone.noteArrangement." + (folderID ?? "all")
    }

    private static func makeSummary(_ note: NoteDetail) -> NoteSummary {
        let text = ReadingHTML.plainText(in: note.bodyHTML)
        return NoteSummary(id: note.id, title: note.title, createdAtSource: note.createdAtSource,
                           modifiedAtSource: note.modifiedAtSource, folderID: note.folderID,
                           opening: String(text.prefix(280)), searchText: ReadingHTML.searchText(in: note.bodyHTML, displayNames: [:]))
    }
}

struct PhoneSearchAttachment: Identifiable {
    let id: String
    let noteID: String
    let fileName: String
    let symbol: String
    let metadata: String

    static let samples: [Self] = [
        .init(id: "park-ambience", noteID: "field-notes", fileName: "Park ambience.m4a",
              symbol: "waveform", metadata: "Sample audio · 0:24"),
        .init(id: "field-guide", noteID: "weekend", fileName: "Pocket field guide.pdf",
              symbol: "doc", metadata: "Sample PDF · 2 pages")
    ]
}

extension PhoneLibrary {
    /// Searches filenames and metadata from the sample catalog and saved audio embeds.
    func searchAttachments(matching query: String) -> [PhoneSearchAttachment] {
        let samples = PhoneSearchAttachment.samples.filter { details[$0.noteID] != nil }
        let embedded = details.values.flatMap { note in
            ReadingHTML.embeddedAudio(in: note.bodyHTML).enumerated().map { index, clip in
                PhoneSearchAttachment(id: "\(note.id)-\(index)", noteID: note.id, fileName: clip.fileName,
                                      symbol: "waveform", metadata: "Audio")
            }
        }
        return (samples + embedded)
            .filter { NoteSearch.matches(title: $0.fileName, text: $0.metadata, query: query) }
            .sorted {
                let order = $0.fileName.localizedStandardCompare($1.fileName)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
    }
}
