import AVFoundation
import Foundation
import Observation

/// Where Move to puts a recording. New Note chooses the folder, including Unfiled.
enum PhoneAudioMoveDestination: Equatable {
    case existing(String)
    case newNote(folderID: String?)
}

@MainActor
@Observable
final class PhoneLibrary {
    private(set) var folders: [Folder] = []
    private(set) var notes: [NoteSummary] = []
    private(set) var loadError: String?
    private(set) var saveError: String?
    private(set) var audioItems: [AudioLibraryItem] = []
    /// When a recording was last renamed or converted, keyed by storage path.
    private(set) var audioEditedAt: [String: Date] = [:]
    private(set) var audioAlert: String?
    private(set) var playingAudioID: String?
    private(set) var deletedNotes: [NoteDetail] = []
    private(set) var deletedFolders: [Folder] = []
    private(set) var deletedRecordings: [PhoneLibraryDatabase.RetiredRecording] = []

    private var details: [String: NoteDetail] = [:]
    private var pendingIDs: Set<String> = []
    /// Storage paths that just left a note. An open editor can still send the old card; those saves drop it.
    private var audioLeftNotes: [String: Set<String>] = [:]
    private var database: PhoneLibraryDatabase?
    private static let inboxID = "inbox"

    var isReady: Bool { database != nil }
    func makeNearbyReview() throws -> NearbyReviewSession {
        guard database != nil else { throw LibraryError.message("Open the library before connecting.") }
        let repository = try NearbyLibrary(device: .phone,
            databaseURL: PhoneLibraryLocation.directory.appending(path: "Sample Notes.sqlite"),
            audioRoot: PhoneAudioSamples.managedRoot, audioRoots: PhoneAudioSamples.roots, name: "Swift Notes")
        return NearbyReviewSession(repository: repository, beforeAccess: { [weak self] in
            self?.retrySaves()
            guard self?.saveError == nil else { throw LibraryError.message("Save your edits before syncing.") }
        }, didApply: { [weak self] in try self?.reloadAfterNearbySync() })
    }

    private func reloadAfterNearbySync() throws {
        guard let database else { return }
        folders = try database.folders()
        let saved = try database.notes()
        details = Dictionary(uniqueKeysWithValues: saved.map { ($0.id, $0) })
        notes = saved.map(Self.makeSummary)
        refreshAudio()
        try loadRecentlyDeleted()
    }

    /// Practice scores beside the sample database, outside note HTML and the SQLite file.
    /// Keeps the container URL the database already uses. Resolving it exposes linked ancestors.
    nonisolated static var practiceResultsDirectory: URL {
        PhoneLibraryLocation.directory
            .appending(path: "practice", directoryHint: .isDirectory)
    }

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
            PhoneScrollTranscriptFixture.installIfRequested()
            refreshAudio()
            try loadRecentlyDeleted()
            loadError = nil
        } catch {
            database = nil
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
        let index: Int
        if let siblingID {
            guard let siblingIndex = siblings.firstIndex(where: { $0.id == siblingID }) else {
                throw LibraryError.message("The destination folder order changed.")
            }
            index = siblingIndex
        } else {
            index = siblings.endIndex
        }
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
        let movedNotes = Set(notes.filter { $0.folderID.map(deleted.contains) == true }.map(\.id))
        let fallbackFolder = defaultFolder(excluding: deleted)
        let needsDestination = !movedNotes.isEmpty && fallbackFolder == nil
        let destination = needsDestination ? try makeFolder(named: "Notes", in: nil) : fallbackFolder
        try database.deleteFolders(ids, keepingNotesIn: destination, createDestination: needsDestination)
        folders.removeAll { deleted.contains($0.id) }
        if let destination {
            if needsDestination { folders.append(destination) }
            updateNoteLocations(movedNotes, to: destination.id)
        }
        for id in ids { UserDefaults.standard.removeObject(forKey: arrangementKey(for: id)) }
        try loadRecentlyDeleted()
    }

    func restoreFolder(id: String) throws {
        guard let database, let root = deletedFolders.first(where: { $0.id == id }) else {
            throw LibraryError.message("This folder is missing from Recently Deleted.")
        }
        let deleted = try database.folderRows().filter { $0.deletedAt != nil }
        let batchDate = deleted.first { $0.folder.id == id }?.deletedAt
        let children = Dictionary(grouping: deleted.filter { $0.deletedAt == batchDate }.map(\.folder), by: \.parentID)
        func descendants(of folderID: String) -> [Folder] {
            (children[folderID] ?? []).flatMap { [$0] + descendants(of: $0.id) }
        }
        try database.restoreFolder(root, into: folder(id: root.parentID)?.id, restoring: descendants(of: id))
        folders = try database.folders()
        try loadRecentlyDeleted()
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
        let html = htmlKeepingAudioThatLeft(html, noteID: id)
        guard var note = details[id], title != note.title || html != note.bodyHTML else { return }
        note.title = title
        note.bodyHTML = html
        note.modifiedAtSource = PhoneLibraryDatabase.timestamp()
        replace(note)
        pendingIDs.insert(id)
        retrySaves()
    }

    func deleteNote(id: String) throws {
        guard let database, let note = details[id] else {
            throw LibraryError.message("This note is missing from the sample library.")
        }
        try database.transaction {
            if pendingIDs.contains(id) { try database.save(note) }
            try database.deleteNote(id: id)
        }
        pendingIDs.remove(id)
        details.removeValue(forKey: id)
        notes.removeAll { $0.id == id }
        deletedNotes.insert(note, at: 0)
        refreshAudio()
        retrySaves()
    }

    func restoreNote(id: String) throws {
        guard let database, let index = deletedNotes.firstIndex(where: { $0.id == id }) else {
            throw LibraryError.message("This note is missing from Recently Deleted.")
        }
        var note = deletedNotes[index]
        if let folderID = note.folderID, folder(id: folderID) == nil {
            note.folderID = defaultFolder(excluding: [])?.id
        }
        try database.restoreNote(id: id, to: note.folderID)
        deletedNotes.remove(at: index)
        replace(note)
        refreshAudio()
    }

    private func loadRecentlyDeleted() throws {
        guard let database else { return }
        deletedNotes = try database.noteRows().compactMap { row -> (NoteDetail, String)? in
            row.deletedAt.map { (row.note, $0) }
        }.sorted { $0.1 > $1.1 }.map(\.0)
        let removed = try database.folderRows().filter { $0.deletedAt != nil }
        let deletionDates = Dictionary(uniqueKeysWithValues: removed.compactMap { row in
            row.deletedAt.map { (row.folder.id, $0) }
        })
        deletedFolders = removed.filter { row in
            row.folder.parentID.flatMap { deletionDates[$0] } != row.deletedAt
        }.map(\.folder)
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
        let prefix = PhoneLibraryLocation.isReviewPractice ? "phone.reviewPractice.noteArrangement." : "phone.noteArrangement."
        return prefix + (folderID ?? "all")
    }

    private static func makeSummary(_ note: NoteDetail) -> NoteSummary {
        let text = ReadingHTML.plainText(in: note.bodyHTML)
        return NoteSummary(id: note.id, title: note.title, createdAtSource: note.createdAtSource,
                           modifiedAtSource: note.modifiedAtSource, folderID: note.folderID,
                           opening: String(text.prefix(280)), searchText: ReadingHTML.searchText(in: note.bodyHTML, displayNames: [:]))
    }

    var audioFileCount: Int { audioItems.count }

    func isPlayingAudio(_ item: AudioLibraryItem) -> Bool {
        playingAudioID == item.id
    }

    func clearAudioAlert() {
        audioAlert = nil
    }

    /// Asks with the desktop confirmation before a recording is removed.
    static func deleteAudioConfirmation(for item: AudioLibraryItem) -> String {
        let noteCount = item.referencedNotes.count
        if item.isManaged || noteCount == 0 {
            if noteCount == 0 {
                return "Delete this recording? It isn’t in any note."
            } else if noteCount == 1 {
                return "Delete this recording? It will be removed from 1 note. The note stays."
            } else {
                return "Delete this recording? It will be removed from \(noteCount) notes. The notes stay."
            }
        } else if noteCount == 1 {
            return "Remove this recording from 1 note? The legacy original stays on disk."
        } else {
            return "Remove this recording from \(noteCount) notes? The legacy original stays on disk."
        }
    }

    func refreshAudio() {
        guard let database else { return }
        do {
            let notes = details.values.map {
                AudioLibrarySourceNote(id: $0.id, title: $0.title, folderID: $0.folderID, bodyHTML: $0.bodyHTML)
            }
            var items = try AudioLibraryInventory.items(
                notes: notes,
                displayNames: try database.audioDisplayNames(),
                managedAudio: PhoneAudioSamples.managedRoot,
                audioRoots: PhoneAudioSamples.roots
            )
            let retired = try database.retiredRecordings()
            let retiredPaths = Set(retired.map { AudioLocator.foldedName($0.id) })
            items.removeAll { retiredPaths.contains(AudioLocator.foldedName($0.storagePath)) }
            deletedRecordings = retired.filter(\.isDeleted)
            for index in items.indices {
                items[index].duration = audioDurations[items[index].storagePath]
            }
            audioEditedAt = try database.audioEditedDates()
            audioItems = items
            loadMissingDurations(in: items)
        } catch {
            audioAlert = error.localizedDescription
        }
    }

    func toggleAudio(_ item: AudioLibraryItem) {
        guard FileManager.default.fileExists(atPath: item.fileURL.path) else {
            refreshAudio()
            return
        }
        if playingAudioID == item.id {
            pauseAudio()
            return
        }
        if pausedURL == item.fileURL {
            activatePlaybackSession()
            player?.play()
            playingAudioID = item.id
            return
        }
        replacePlayer(with: item)
    }

    func pauseAudio() {
        player?.pause()
        playingAudioID = nil
    }

    /// Removes only this note's link and retains the playable recording and transcript.
    func removeRecording(at storagePath: String, from noteID: String) throws {
        guard let database, var note = details[noteID] else {
            throw LibraryError.message("This note is missing from the sample library.")
        }
        let edited = try removingAudio([storagePath], from: note.bodyHTML)
        guard edited != note.bodyHTML else { return }
        let clip = ReadingHTML.audioLibraryClips(in: note.bodyHTML).first { $0.storagePath == storagePath }
        note.bodyHTML = edited
        note.modifiedAtSource = PhoneLibraryDatabase.timestamp()
        try database.transaction {
            if let clip, let fileName = AudioLocator.storageFileName(in: clip.storagePath) {
                try database.preserveAudioDisplayName(clip.fileName, storagePath: fileName)
            }
            try database.save(note)
        }
        pendingIDs.remove(noteID)
        audioLeftNotes[noteID, default: []].insert(storagePath)
        replace(note)
        retrySaves()
        refreshAudio()
    }

    func restoreRecording(at storagePath: String) throws {
        guard let database else { throw LibraryError.message("The sample library is unavailable.") }
        _ = try AudioLocator.fileURL(storagePath: storagePath, roots: PhoneAudioSamples.roots)
        try database.restoreRecording(at: storagePath)
        refreshAudio()
    }

    /// Saves an exported clip as its own note. The source file and its note stay as they are.
    func createClipNote(
        audio: RecordedAudio, from sourceNoteID: String, storagePath: String, in folderID: String?
    ) throws -> NoteDetail {
        guard let database else { throw LibraryError.message("The sample library is unavailable.") }
        let timestamp = PhoneLibraryDatabase.timestamp()
        let note = NoteDetail(
            id: UUID().uuidString.lowercased(),
            title: audio.fileName,
            bodyHTML: audio.figureHTML + "<p></p>",
            createdAtSource: timestamp,
            modifiedAtSource: timestamp,
            folderID: folderID
        )
        try database.transaction {
            guard let source = try database.notes().first(where: { $0.id == sourceNoteID }),
                  ReadingHTML.containsAudio(at: storagePath, in: source.bodyHTML) else {
                throw LibraryError.message("The source attachment is no longer in its note.")
            }
            if let folderID, try !database.folders().contains(where: { $0.id == folderID }) {
                throw LibraryError.message("The destination folder no longer exists.")
            }
            try database.insert(note)
            try database.setAudioDisplayName(audio.fileName, storagePath: audio.storagePath)
        }
        replace(note)
        refreshAudio()
        return note
    }

    /// Remembers the name of a recording that was just written into the sandbox audio folder.
    func rememberRecording(named name: String, storagePath: String) throws {
        guard let database else { throw LibraryError.message("The sample library is unavailable.") }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try database.setAudioDisplayName(trimmed.isEmpty ? RecordedAudio.defaultName : trimmed, storagePath: storagePath)
        refreshAudio()
    }

    /// Moves a recording into a note. The audio file and its transcript stay where they are.
    ///
    /// A recording already embedded leaves every note that has it. A recording that is not in a note
    /// gains one card. An existing destination gets that card appended. New Note creates an untitled
    /// note in the chosen folder, including Unfiled.
    @discardableResult
    func moveAudio(_ item: AudioLibraryItem, to destination: PhoneAudioMoveDestination) throws -> NoteDetail {
        guard let database else { throw LibraryError.message("The sample library is unavailable.") }
        let source = try AudioLocator.fileURL(storagePath: item.storagePath, roots: PhoneAudioSamples.roots)
        guard source.standardizedFileURL.resolvingSymlinksInPath()
                == item.fileURL.standardizedFileURL.resolvingSymlinksInPath()
        else {
            throw LibraryError.message("That recording changed. Refresh Audio and try again.")
        }
        let paths = audioReferencePaths(for: item)
        let hosts = details.values.filter { note in
            paths.contains { ReadingHTML.containsAudio(at: $0, in: note.bodyHTML) }
        }.sorted { $0.id < $1.id }
        let destinationID: String
        let folderID: String?
        switch destination {
        case .existing(let id):
            guard details[id] != nil else { throw LibraryError.message("That note is not in the library.") }
            destinationID = id
            folderID = nil
        case .newNote(let chosenFolderID):
            if let chosenFolderID, folder(id: chosenFolderID) == nil {
                throw LibraryError.message("That folder is not in the library.")
            }
            destinationID = UUID().uuidString.lowercased()
            folderID = chosenFolderID
        }
        if case .existing = destination, hosts.count == 1, hosts[0].id == destinationID {
            return hosts[0]
        }
        let figure = try figureHTML(for: item, paths: paths, hosts: hosts)
        let timestamp = PhoneLibraryDatabase.timestamp()
        var edited: [NoteDetail] = []
        for var note in hosts where note.id != destinationID {
            let removed = try removingAudio(paths, from: note.bodyHTML)
            guard removed != note.bodyHTML else { continue }
            note.bodyHTML = removed
            note.modifiedAtSource = timestamp
            edited.append(note)
        }
        var created: NoteDetail?
        if case .newNote = destination {
            created = NoteDetail(
                id: destinationID,
                title: "",
                bodyHTML: figure + "<p></p>",
                createdAtSource: timestamp,
                modifiedAtSource: timestamp,
                folderID: folderID
            )
        } else if var note = details[destinationID],
                  !paths.contains(where: { ReadingHTML.containsAudio(at: $0, in: note.bodyHTML) }) {
            note.bodyHTML += figure
            note.modifiedAtSource = timestamp
            edited.append(note)
        }
        let savedDestination = created ?? edited.first { $0.id == destinationID } ?? details[destinationID]
        guard let savedDestination else { throw LibraryError.message("That note is not in the library.") }
        try database.transaction {
            for note in edited { try database.save(note) }
            if let created { try database.insert(created) }
        }
        edited.forEach(replace)
        if let created { replace(created) }
        let left = Set(paths)
        for note in hosts where note.id != destinationID {
            audioLeftNotes[note.id, default: []].formUnion(left)
        }
        audioLeftNotes[destinationID]?.subtract(left)
        if audioLeftNotes[destinationID]?.isEmpty == true { audioLeftNotes[destinationID] = nil }
        refreshAudio()
        return details[destinationID] ?? savedDestination
    }

    func showAudioFailure(_ error: Error) {
        audioAlert = error.localizedDescription
    }

    /// Adds a recording figure when the open editor did not take the insert.
    func appendRecording(_ audio: RecordedAudio, toNote noteID: String) {
        guard let note = details[noteID],
              !note.bodyHTML.contains("data-nn-storage-path=\"\(audio.storagePath)\"") else { return }
        saveNote(id: noteID, title: note.title, html: note.bodyHTML + audio.figureHTML)
    }

    func renameAudio(_ item: AudioLibraryItem, to name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let database else { return }
        let paths = audioReferencePaths(for: item)
        let edited = editedNotes(paths: paths, edit: .rename(trimmed))
        try database.transaction {
            for path in paths {
                try database.setAudioDisplayName(trimmed, storagePath: path)
            }
            for note in edited {
                try database.save(note)
            }
        }
        edited.forEach(replace)
        refreshAudio()
    }

    func convertAudio(_ item: AudioLibraryItem, to format: AudioLibraryFormat) {
        guard item.fileURL.pathExtension.lowercased() != format.pathExtension else { return }
        if format == .mp3 {
            audioAlert = "MP3 encoding is not available on iPhone."
            return
        }
        stopAudio(at: item.fileURL)
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.performAudioConversion(item, to: format)
            } catch {
                self.audioAlert = error.localizedDescription
            }
        }
    }

    func deleteAudio(_ item: AudioLibraryItem) {
        guard let database else { return }
        stopAudio(at: item.fileURL)
        do {
            let paths = audioReferencePaths(for: item)
            let edited = editedNotes(paths: paths, edit: .remove)
            let source = try AudioLocator.fileURL(storagePath: item.storagePath, roots: PhoneAudioSamples.roots)
            guard source.standardizedFileURL.resolvingSymlinksInPath()
                    == item.fileURL.standardizedFileURL.resolvingSymlinksInPath()
            else {
                throw LibraryError.message("That recording changed. Refresh Audio and try again.")
            }
            try database.transaction {
                if item.isManaged || item.referencedNotes.isEmpty {
                    try database.setAudioDisplayName(item.displayName, storagePath: item.storagePath)
                    try database.retireRecording(at: item.storagePath, named: item.displayName, isDeleted: true)
                } else {
                    for path in paths {
                        try database.removeAudioDisplayName(storagePath: path)
                    }
                }
                for note in edited {
                    try database.save(note)
                }
            }
            for note in edited {
                audioLeftNotes[note.id, default: []].formUnion(paths)
                pendingIDs.remove(note.id)
                replace(note)
            }
            retrySaves()
            refreshAudio()
        } catch {
            audioAlert = error.localizedDescription
            refreshAudio()
        }
    }

    private var player: AVPlayer?
    private var pausedURL: URL?
    private var audioEndObserver: NSObjectProtocol?
    private var audioDurations: [String: TimeInterval] = [:]
    private var durationTask: Task<Void, Never>?

    private func performAudioConversion(_ item: AudioLibraryItem, to format: AudioLibraryFormat) async throws {
        guard let database else { throw LibraryError.message("The sample library is unavailable.") }
        let source = try AudioLocator.fileURL(storagePath: item.storagePath, roots: PhoneAudioSamples.roots)
        guard source.standardizedFileURL.resolvingSymlinksInPath()
                == item.fileURL.standardizedFileURL.resolvingSymlinksInPath()
        else {
            throw LibraryError.message("That recording changed. Refresh Audio and try again.")
        }
        let managed = PhoneAudioSamples.managedRoot
        try FileManager.default.createDirectory(at: managed, withIntermediateDirectories: true)
        let staging = managed.appendingPathComponent(
            ".audio-convert-\(UUID().uuidString.lowercased())",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appendingPathComponent("converted.\(format.pathExtension)")
        try await AudioFormatConversion.convert(from: source, to: format, output: staged)
        let values = try staged.resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize, size > 0 else {
            throw LibraryError.message("The converted file is empty.")
        }
        let nextPath = "\(UUID().uuidString.lowercased()).\(format.pathExtension)"
        let destination = managed.appendingPathComponent(nextPath, isDirectory: false)
        try FileManager.default.moveItem(at: staged, to: destination)
        if let createdAt = item.createdAt {
            try? FileManager.default.setAttributes([.creationDate: createdAt], ofItemAtPath: destination.path)
        }
        let paths = audioReferencePaths(for: item)
        let edited = editedNotes(
            paths: paths,
            edit: .replace(storagePath: nextPath, mimeType: format.mimeType, sizeBytes: size)
        )
        do {
            try database.transaction {
                for path in paths {
                    try database.moveAudioDisplayName(from: path, to: nextPath)
                }
                if paths.isEmpty {
                    try database.moveAudioDisplayName(from: item.storagePath, to: nextPath)
                }
                for note in edited {
                    try database.save(note)
                }
                if item.isManaged {
                    try database.retireRecording(at: item.storagePath, named: item.displayName, isDeleted: false)
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        edited.forEach(replace)
        if let duration = item.duration {
            audioDurations[nextPath] = duration
        }
        refreshAudio()
    }

    private func editedNotes(paths: [String], edit: ReadingHTML.AudioEdit) -> [NoteDetail] {
        var pending = details
        var changed: [String: NoteDetail] = [:]
        for path in paths {
            for id in pending.keys {
                guard var note = pending[id],
                      let html = ReadingHTML.editingAudio(edit, at: path, in: note.bodyHTML),
                      html != note.bodyHTML else { continue }
                note.bodyHTML = html
                note.modifiedAtSource = PhoneLibraryDatabase.timestamp()
                pending[id] = note
                changed[id] = note
            }
        }
        return changed.values.sorted { $0.id < $1.id }
    }

    /// Drops a card the editor still has after Move to, until the editor itself sends HTML without it.
    private func htmlKeepingAudioThatLeft(_ html: String, noteID: String) -> String {
        guard let paths = audioLeftNotes[noteID], !paths.isEmpty else { return html }
        if !paths.contains(where: { ReadingHTML.containsAudio(at: $0, in: html) }) {
            audioLeftNotes[noteID] = nil
            return html
        }
        var result = html
        for path in paths {
            if let edited = ReadingHTML.editingAudio(.remove, at: path, in: result) {
                result = edited
            }
        }
        return result
    }

    /// The figure already saved in a note, or a new card for a file that is not in a note.
    /// Reading the file size does not copy the recording or its transcript.
    private func figureHTML(for item: AudioLibraryItem, paths: [String], hosts: [NoteDetail]) throws -> String {
        let folded = Set(paths.map { AudioLocator.foldedName(AudioLocator.storageFileName(in: $0) ?? $0) })
        for note in hosts {
            guard let figures = ReadingHTML.audioFigures(in: note.bodyHTML) else { continue }
            if let figure = figures.first(where: { figure in
                let name = AudioLocator.storageFileName(in: figure.path) ?? figure.path
                return folded.contains(AudioLocator.foldedName(name))
            }) {
                return figure.html
            }
        }
        let values = try item.fileURL.resourceValues(forKeys: [.fileSizeKey])
        let size = values.fileSize ?? 0
        guard size > 0 else { throw LibraryError.message("That recording is empty.") }
        guard let format = AudioLibraryFormat(rawValue: item.fileURL.pathExtension.lowercased()) else {
            throw LibraryError.message("That recording can’t be moved.")
        }
        return PhoneAudioSamples.figureHTML(
            storagePath: item.storagePath,
            fileName: item.displayName,
            mimeType: format.mimeType,
            sizeBytes: size,
            uploadedAt: item.createdAt ?? .now
        )
    }

    private func removingAudio(_ paths: [String], from html: String) throws -> String {
        var result = html
        for path in paths {
            guard ReadingHTML.containsAudio(at: path, in: result) else { continue }
            guard let edited = ReadingHTML.editingAudio(.remove, at: path, in: result) else {
                throw LibraryError.message("The selected audio card changed. Reopen its actions and try again.")
            }
            result = edited
        }
        return result
    }

    private func audioReferencePaths(for item: AudioLibraryItem) -> [String] {
        var paths = Set(item.referenceStoragePaths)
        paths.insert(item.storagePath)
        for note in details.values {
            for clip in ReadingHTML.audioLibraryClips(in: note.bodyHTML) {
                guard let fileName = AudioLocator.storageFileName(in: clip.storagePath),
                      AudioLocator.foldedName(fileName) == AudioLocator.foldedName(item.storagePath)
                else { continue }
                paths.insert(clip.storagePath)
            }
        }
        return paths.sorted()
    }

    private func loadMissingDurations(in items: [AudioLibraryItem]) {
        let missing = items.compactMap { item -> (id: String, storagePath: String, url: URL)? in
            guard item.duration == nil else { return nil }
            return (item.id, item.storagePath, item.fileURL)
        }
        durationTask?.cancel()
        guard !missing.isEmpty else {
            durationTask = nil
            return
        }
        durationTask = Task { [weak self] in
            var loaded: [String: (storagePath: String, seconds: TimeInterval)] = [:]
            for file in missing {
                if Task.isCancelled { return }
                let duration = try? await AVURLAsset(url: file.url).load(.duration)
                guard let seconds = duration?.seconds, seconds.isFinite, seconds > 0 else { continue }
                loaded[file.id] = (file.storagePath, seconds)
            }
            guard let self, !Task.isCancelled else { return }
            for (id, value) in loaded {
                self.audioDurations[value.storagePath] = value.seconds
                guard let index = self.audioItems.firstIndex(where: { $0.id == id }),
                      self.audioItems[index].duration == nil else { continue }
                self.audioItems[index].duration = value.seconds
            }
        }
    }

    private func replacePlayer(with item: AudioLibraryItem) {
        removeAudioObserver()
        let next = AVPlayer(url: item.fileURL)
        player = next
        pausedURL = item.fileURL
        playingAudioID = item.id
        audioEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: next.currentItem,
            queue: .main
        ) { [weak self] _ in
            self?.finishAudio()
        }
        activatePlaybackSession()
        next.play()
    }

    private func finishAudio() {
        player?.pause()
        player?.seek(to: .zero)
        playingAudioID = nil
        pausedURL = nil
    }

    private func stopAudio(at url: URL) {
        guard pausedURL == url else { return }
        player?.pause()
        playingAudioID = nil
        pausedURL = nil
        player?.replaceCurrentItem(with: nil)
        removeAudioObserver()
    }

    private func removeAudioObserver() {
        if let audioEndObserver {
            NotificationCenter.default.removeObserver(audioEndObserver)
        }
        audioEndObserver = nil
    }

    private func activatePlaybackSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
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
