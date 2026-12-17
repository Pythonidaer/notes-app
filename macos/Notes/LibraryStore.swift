import AVFoundation
import Combine
import Foundation

enum LibraryWorkspaceSelection: Equatable {
    case notes
    case audio
}

@MainActor
final class LibraryStore: ObservableObject {
    struct Confirmation: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let confirmTitle: String
        /// A destructive confirm button is red. Folder delete uses the accent button.
        var isDestructive = true
        let action: () -> Void
    }

    @Published private(set) var snapshot: LibrarySnapshot?
    @Published var folderID: String?
    @Published var selectedNoteID: String?
    @Published var note: NoteDetail?
    @Published var editing = false
    @Published var status = ""
    @Published var loadError: String?
    @Published var confirmation: Confirmation?
    @Published var listArrangement = NoteListArrangement.stored {
        didSet { listArrangement.store() }
    }
    @Published var searchText = ""
    @Published var searchScope: NoteSearchScope?
    @Published private(set) var workspaceSelection: LibraryWorkspaceSelection = .notes
    @Published private(set) var audioLibraryItems: [AudioLibraryItem] = []
    @Published var audioSearchText = ""
    @Published private(set) var audioLibrarySort = AudioLibrarySort()

    let moveEditors = NSHashTable<AnyObject>.weakObjects()
    private var movingAudioIDs = Set<String>()
    private struct EditorDraftRevision: Equatable {
        let generation: Int
        let documentRevision: Int
    }
    private struct EditorDraft {
        let revision: EditorDraftRevision
        let expected: AudioMoveContent
        let content: AudioMoveContent
        let acknowledge: (AudioMoveContent) -> Void
    }
    private struct EditorDraftKey: Hashable {
        let editorID: UUID
        let noteID: String
    }
    private var editorDrafts: [EditorDraftKey: EditorDraft] = [:]
    private var editorSaveTasks: [EditorDraftKey: Task<Void, Never>] = [:]
    private var audioMetadataTask: Task<Void, Never>?
    private var loadingDurationIDs = Set<String>()
    private var audioRefreshTask: Task<Void, Never>?
    private var audioRefreshToken: UUID?
    /// Bumped when a delete or a synchronous refresh should discard an in-flight scan.
    private var audioLibraryGeneration = 0
    private var audioRefreshGeneration = -1
    /// Durations to keep across a refresh when the storage path changes, such as after Convert.
    private var retainedAudioDurations: [String: TimeInterval] = [:]

    private var database: LibraryDatabase?

    #if !NOTES_DEV_TESTS
    weak var noteWindowPresenter: NoteWindowPresenter?
    #endif

    var folders: [Folder] { snapshot?.folders ?? [] }
    var notes: [NoteSummary] { snapshot?.notes ?? [] }
    var colorSchemeName: String { snapshot?.profile.colorScheme ?? "light" }

    var selectedFolder: Folder? {
        guard let folderID else { return nil }
        return folders.first { $0.id == folderID }
    }

    /// The selected note once its detail has loaded, or nil while it is loading or nothing is selected.
    var openNote: NoteDetail? {
        guard let note, note.id == selectedNoteID else { return nil }
        return note
    }

    /// A note is selected but its detail has not loaded yet.
    var isLoadingNote: Bool {
        selectedNoteID != nil && openNote == nil
    }

    func load(file url: URL? = nil) {
        guard snapshot == nil, loadError == nil else { return }
        do {
            #if NOTES_DEV
            let databaseURL = try LibraryStorage.current().database
            guard url == nil || url == databaseURL else {
                throw DevelopmentLibrary.error("Notes Dev refused a database outside its fixture.")
            }
            #else
            let databaseURL = try url ?? LibraryStorage.current().database
            #endif
            let opened = try LibraryDatabase.open(file: databaseURL)
            database = opened
            snapshot = try opened.loadLibrarySnapshot()
            #if !NOTES_DEV_TESTS
            scheduleAudioLibraryRefresh()
            #endif
        } catch {
            loadError = error.localizedDescription
        }
    }

    /// The stored note for `id`, or nil when that note is not in the library.
    ///
    /// Reads the open database. Callers use this for a second window so the main window's
    /// selected note stays where it is.
    func note(id: String) -> NoteDetail? {
        guard notes.contains(where: { $0.id == id }) else { return nil }
        return try? database?.note(id: id)
    }

    func savedNoteBodies() throws -> [String] {
        guard let database else { throw LibraryError.missingDatabase }
        return try database.savedNoteBodies()
    }

    func notesInSelectedFolder() -> [NoteSummary] {
        guard let folderID else { return notes }
        return notes.filter { $0.folderID == folderID }
    }

    var isShowingAudioLibrary: Bool {
        workspaceSelection == .audio
    }

    func audioLibraryItemsMatchingSearch() -> [AudioLibraryItem] {
        AudioLibraryInventory.matching(audioLibraryItems, query: audioSearchText, sort: audioLibrarySort)
    }

    func sortAudioLibrary(by column: AudioLibrarySortColumn) {
        audioLibrarySort.select(column)
    }

    /// Shows Audio immediately with the rows already loaded.
    ///
    /// A directory scan does not run before the view appears. A refresh continues off the main
    /// thread and publishes the finished rows once.
    func selectAudioLibrary() {
        workspaceSelection = .audio
        #if !NOTES_DEV_TESTS
        scheduleAudioLibraryRefresh()
        #endif
    }

    func refreshAudioLibrary(using suppliedStorage: LibraryStorage? = nil) {
        audioLibraryGeneration += 1
        audioRefreshTask?.cancel()
        audioRefreshTask = nil
        audioRefreshToken = nil
        audioRefreshGeneration = audioLibraryGeneration
        guard let database else { return }
        do {
            let storage: LibraryStorage
            if let suppliedStorage {
                storage = suppliedStorage
            } else {
                storage = try LibraryStorage.current()
            }
            var items = try AudioLibraryInventory.items(
                notes: database.audioLibrarySourceNotes(),
                displayNames: database.audioDisplayNames(),
                managedAudio: storage.managedAudio,
                audioRoots: storage.audioRoots
            )
            let durations = durationCache()
            retainedAudioDurations.removeAll()
            for index in items.indices {
                if let duration = durations[items[index].storagePath] {
                    items[index].duration = duration
                }
            }
            publishAudioLibraryItems(items)
            status = ""
        } catch {
            status = error.localizedDescription
        }
    }

    #if !NOTES_DEV_TESTS
    /// Reloads the Audio Library without blocking the view that is already on screen.
    private func scheduleAudioLibraryRefresh() {
        let generation = audioLibraryGeneration
        if audioRefreshGeneration == generation, let audioRefreshTask, !audioRefreshTask.isCancelled {
            return
        }
        let storage: LibraryStorage
        do {
            storage = try LibraryStorage.current()
        } catch {
            status = error.localizedDescription
            return
        }
        let durations = durationCache()
        audioRefreshTask?.cancel()
        let token = UUID()
        audioRefreshToken = token
        audioRefreshGeneration = generation
        audioRefreshTask = Task { [weak self] in
            let loaded: Result<[AudioLibraryItem], Error> = await Task.detached(priority: .userInitiated) {
                do {
                    return .success(try Self.audioLibraryItems(in: storage, durations: durations))
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self, !Task.isCancelled, generation == self.audioLibraryGeneration else { return }
            switch loaded {
            case .success(let items):
                self.publishAudioLibraryItems(items)
                self.status = ""
            case .failure(let error):
                self.status = error.localizedDescription
            }
            if self.audioRefreshToken == token {
                self.audioRefreshTask = nil
                self.audioRefreshToken = nil
            }
        }
    }

    private nonisolated static func audioLibraryItems(
        in storage: LibraryStorage,
        durations: [String: TimeInterval]
    ) throws -> [AudioLibraryItem] {
        let database = try LibraryDatabase.open(file: storage.database, readOnly: true)
        var items = try AudioLibraryInventory.items(
            notes: database.audioLibrarySourceNotes(),
            displayNames: database.audioDisplayNames(),
            managedAudio: storage.managedAudio,
            audioRoots: storage.audioRoots
        )
        for index in items.indices {
            if let duration = durations[items[index].storagePath] {
                items[index].duration = duration
            }
        }
        return items
    }
    #endif

    private func durationCache() -> [String: TimeInterval] {
        var durations = Dictionary(
            audioLibraryItems.compactMap { item in item.duration.map { (item.storagePath, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        for (path, duration) in retainedAudioDurations {
            durations[path] = duration
        }
        return durations
    }

    /// Shows every known field together, then fills any missing lengths in one update.
    private func publishAudioLibraryItems(_ items: [AudioLibraryItem]) {
        let known = Dictionary(
            audioLibraryItems.compactMap { item in item.duration.map { (item.id, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        var merged = items
        for index in merged.indices where merged[index].duration == nil {
            merged[index].duration = known[merged[index].id]
        }
        if audioLibraryItems != merged {
            audioLibraryItems = merged
        }
        loadMissingDurations(for: merged)
    }

    private func loadMissingDurations(for items: [AudioLibraryItem]) {
        let missing = items.compactMap { item -> (id: String, url: URL)? in
            guard item.duration == nil else { return nil }
            return (item.id, item.fileURL)
        }
        let missingIDs = Set(missing.map(\.id))
        if missingIDs == loadingDurationIDs, let audioMetadataTask, !audioMetadataTask.isCancelled {
            return
        }
        loadingDurationIDs = missingIDs
        audioMetadataTask?.cancel()
        guard !missing.isEmpty else {
            audioMetadataTask = nil
            return
        }
        audioMetadataTask = Task { [weak self] in
            let loaded = await Self.readDurations(missing)
            guard let self, !Task.isCancelled else { return }
            self.loadingDurationIDs = []
            self.applyDurations(loaded)
        }
    }

    private func applyDurations(_ durations: [String: TimeInterval]) {
        guard !durations.isEmpty else { return }
        var items = audioLibraryItems
        var changed = false
        for index in items.indices where items[index].duration == nil {
            guard let seconds = durations[items[index].id] else { continue }
            items[index].duration = seconds
            changed = true
        }
        guard changed else { return }
        audioLibraryItems = items
    }

    /// Reads every missing length away from the main thread and returns them together.
    private nonisolated static func readDurations(_ files: [(id: String, url: URL)]) async -> [String: TimeInterval] {
        let limit = 6
        var results: [String: TimeInterval] = [:]
        var cursor = 0
        await withTaskGroup(of: (String, TimeInterval)?.self) { group in
            func enqueue() {
                guard cursor < files.count else { return }
                let file = files[cursor]
                cursor += 1
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    let duration = try? await AVURLAsset(url: file.url).load(.duration)
                    guard let seconds = duration?.seconds, seconds.isFinite, seconds > 0 else { return nil }
                    return (file.id, seconds)
                }
            }
            for _ in 0..<min(limit, files.count) {
                enqueue()
            }
            for await pair in group {
                if let pair {
                    results[pair.0] = pair.1
                }
                enqueue()
            }
        }
        return results
    }

    /// Opens a note that embeds an Audio Library recording and selects its folder.
    func openAudioLibraryNote(id: String) {
        guard let summary = notes.first(where: { $0.id == id }) else {
            status = "That note is not in the library."
            return
        }
        workspaceSelection = .notes
        folderID = summary.folderID
        guard selectNote(id) else { return }
    }

    /// Asks before removing a recording from the Audio Library.
    ///
    /// A file that is not in any note is deleted, including one that still lives in the imported
    /// export folder. A legacy original that a note still uses stays on disk; confirmation only
    /// removes those note attachments and saved display names.
    func askToDeleteAudioLibraryItem(_ item: AudioLibraryItem, using storage: LibraryStorage? = nil) {
        let noteCount = item.referencedNotes.count
        let message: String
        if item.isManaged || noteCount == 0 {
            if noteCount == 0 {
                message = "Delete this recording? It isn’t in any note."
            } else if noteCount == 1 {
                message = "Delete this recording? It will be removed from 1 note. The note stays."
            } else {
                message = "Delete this recording? It will be removed from \(noteCount) notes. The notes stay."
            }
        } else if noteCount == 1 {
            message = "Remove this recording from 1 note? The legacy original stays on disk."
        } else {
            message = "Remove this recording from \(noteCount) notes? The legacy original stays on disk."
        }
        confirmation = Confirmation(
            title: "Delete recording",
            message: message,
            confirmTitle: "Delete"
        ) { [weak self] in
            self?.deleteAudioLibraryItem(item, using: storage)
        }
    }

    func renameAudioLibraryItem(
        _ item: AudioLibraryItem,
        to name: String,
        using suppliedStorage: LibraryStorage? = nil
    ) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        perform { database in
            let storage = try suppliedStorage ?? LibraryStorage.current()
            let paths = try audioReferencePaths(for: item, in: database)
            try database.transaction {
                for path in paths {
                    try database.setAudioDisplayName(trimmed, storagePath: path)
                    _ = try rewriteNotes(
                        referencing: path,
                        in: database,
                        edit: .rename(trimmed)
                    )
                }
            }
            try reload(database, audioStorage: storage)
            refreshOpenNote(from: database)
        }
    }

    func convertAudioLibraryItem(
        _ item: AudioLibraryItem,
        to format: AudioLibraryFormat,
        using suppliedStorage: LibraryStorage? = nil
    ) {
        guard item.fileURL.pathExtension.lowercased() != format.pathExtension else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.performAudioLibraryConversion(item, to: format, using: suppliedStorage)
            } catch {
                self.status = error.localizedDescription
            }
        }
    }

    func deleteAudioLibraryItem(_ item: AudioLibraryItem, using suppliedStorage: LibraryStorage? = nil) {
        audioLibraryGeneration += 1
        perform { database in
            let storage = try suppliedStorage ?? LibraryStorage.current()
            let paths = try audioReferencePaths(for: item, in: database)
            var changedNoteIDs: [String] = []
            try database.transaction {
                for path in paths {
                    changedNoteIDs.append(contentsOf: try rewriteNotes(referencing: path, in: database, edit: .remove))
                    try database.removeAudioDisplayName(storagePath: path)
                }
            }
            let removesFile = item.isManaged || item.referencedNotes.isEmpty
            if removesFile {
                let resolved = try AudioLocator.fileURL(storagePath: item.storagePath, roots: storage.audioRoots)
                guard resolved.standardizedFileURL.resolvingSymlinksInPath()
                    == item.fileURL.standardizedFileURL.resolvingSymlinksInPath()
                else {
                    throw LibraryError.message("That recording changed. Refresh Audio and try again.")
                }
                AudioPlaybackCoordinator.shared.stopPlayback(for: .attachment(resolved))
                try FileManager.default.removeItem(at: resolved)
                if let sidecar = TranscriptStorage.url(forStoragePath: item.storagePath, in: storage.managedAudio) {
                    try? FileManager.default.removeItem(at: sidecar)
                }
                audioLibraryItems.removeAll { $0.id == item.id }
            } else if let index = audioLibraryItems.firstIndex(where: { $0.id == item.id }) {
                audioLibraryItems[index] = audioLibraryItems[index].detachedFromNotes()
            }
            if !changedNoteIDs.isEmpty {
                try replaceSavedNotes(ids: changedNoteIDs, in: database)
            }
            refreshOpenNote(from: database)
            #if !NOTES_DEV_TESTS
            scheduleAudioLibraryRefresh()
            #endif
        }
    }

    private func performAudioLibraryConversion(
        _ item: AudioLibraryItem,
        to format: AudioLibraryFormat,
        using suppliedStorage: LibraryStorage?
    ) async throws {
        guard let database else { throw LibraryError.missingDatabase }
        let storage = try suppliedStorage ?? LibraryStorage.current()
        let source = try AudioLocator.fileURL(storagePath: item.storagePath, roots: storage.audioRoots)
        guard source.standardizedFileURL.resolvingSymlinksInPath()
                == item.fileURL.standardizedFileURL.resolvingSymlinksInPath()
        else {
            throw LibraryError.message("That recording changed. Refresh Audio and try again.")
        }
        let staging = storage.managedAudio.appendingPathComponent(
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
        let destination = storage.managedAudio.appendingPathComponent(nextPath, isDirectory: false)
        try FileManager.default.moveItem(at: staged, to: destination)
        // Keep Created sorting stable; a new UUID file would otherwise jump to the top.
        if let createdAt = item.createdAt {
            try? FileManager.default.setAttributes([.creationDate: createdAt], ofItemAtPath: destination.path)
        }
        do {
            let paths = try audioReferencePaths(for: item, in: database)
            try database.transaction {
                for path in paths {
                    _ = try rewriteNotes(
                        referencing: path,
                        in: database,
                        edit: .replace(storagePath: nextPath, mimeType: format.mimeType, sizeBytes: size)
                    )
                    try database.moveAudioDisplayName(from: path, to: nextPath)
                }
                if paths.isEmpty {
                    try database.moveAudioDisplayName(from: item.storagePath, to: nextPath)
                }
            }
            if item.isManaged {
                AudioPlaybackCoordinator.shared.stopPlayback(for: .attachment(item.fileURL))
                try? FileManager.default.removeItem(at: item.fileURL)
                if let sidecar = TranscriptStorage.url(forStoragePath: item.storagePath, in: storage.managedAudio) {
                    try? FileManager.default.removeItem(at: sidecar)
                }
            }
            if let duration = item.duration {
                retainedAudioDurations[nextPath] = duration
            }
            try reload(database, audioStorage: storage)
            refreshOpenNote(from: database)
            status = ""
        } catch {
            retainedAudioDurations.removeAll()
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    /// Storage paths that refer to this recording, including names saved before the current inventory.
    private func audioReferencePaths(
        for item: AudioLibraryItem,
        in database: LibraryDatabase
    ) throws -> [String] {
        var paths = Set(item.referenceStoragePaths)
        paths.insert(item.storagePath)
        for note in try database.audioLibrarySourceNotes() {
            for clip in ReadingHTML.audioLibraryClips(in: note.bodyHTML) {
                guard let fileName = AudioLocator.storageFileName(in: clip.storagePath),
                      AudioLocator.foldedName(fileName) == AudioLocator.foldedName(item.storagePath)
                else { continue }
                paths.insert(clip.storagePath)
            }
        }
        return paths.sorted()
    }

    /// Rewrites matching notes and returns the ids that changed.
    private func rewriteNotes(
        referencing storagePath: String,
        in database: LibraryDatabase,
        edit: ReadingHTML.AudioEdit
    ) throws -> [String] {
        var changed: [String] = []
        for source in try database.audioLibrarySourceNotes() {
            guard let html = ReadingHTML.editingAudio(edit, at: storagePath, in: source.bodyHTML),
                  html != source.bodyHTML
            else { continue }
            let detail = try database.note(id: source.id)
            _ = try database.saveNote(
                id: source.id,
                title: detail.title,
                bodyHTML: html,
                createdAtSource: detail.createdAtSource
            )
            changed.append(source.id)
        }
        return changed
    }

    /// Refreshes list summaries for notes a recording edit just saved.
    private func replaceSavedNotes(ids: [String], in database: LibraryDatabase) throws {
        guard var refreshed = snapshot else { return }
        var replaced = false
        for id in Set(ids) {
            let summary = try database.noteSummary(id: id)
            guard refreshed.replaceSavedNote(with: summary) else {
                try reload(database)
                return
            }
            replaced = true
        }
        if replaced {
            snapshot = refreshed
        }
    }

    private func refreshOpenNote(from database: LibraryDatabase) {
        guard let selectedNoteID else { return }
        note = try? database.note(id: selectedNoteID)
    }

    /// The note list is showing search results.
    var isSearching: Bool {
        NoteSearch.isActive(query: searchText, scope: searchScope)
    }

    /// Notes in the selected folder that match the search field.
    ///
    /// An empty search returns the whole folder. All notes is the folder when none is selected.
    /// A suggestion keeps notes of that kind. The suggestion title is not a text query.
    func notesMatchingSearch() -> [NoteSummary] {
        notesInSelectedFolder().filter {
            NoteSearch.matches($0, query: searchText, scope: searchScope)
        }
    }

    func count(in folderID: String) -> Int {
        notes.filter { $0.folderID == folderID }.count
    }

    /// Creates a note when the open folder has none, so a click in the blank note column can start typing.
    func startNoteInEmptyFolder() {
        guard !isSearching, selectedNoteID == nil, notesInSelectedFolder().isEmpty else { return }
        createNote()
    }

    /// Shows this folder, or every note when `id` is nil.
    ///
    /// The open note stays when it is in the folder. Otherwise the first note in the list opens.
    /// An empty folder clears the note, so the detail column is blank until it is clicked.
    func selectFolder(_ id: String?) {
        workspaceSelection = .notes
        guard folderID != id else { return }
        folderID = id
        showNoteInCurrentFolder()
    }

    /// Opens the note with `id` and returns whether it opened.
    ///
    /// When the note cannot be read, the open note stays selected and `status` shows the error.
    @discardableResult
    func selectNote(_ id: String) -> Bool {
        guard let database else { return false }
        do {
            let detail = try database.note(id: id)
            selectedNoteID = id
            note = detail
            editing = false
            status = ""
            return true
        } catch {
            status = error.localizedDescription
            return false
        }
    }

    func createNote() {
        perform { database in
            let created = try database.createNote(folderID: folderID)
            try reload(database)
            selectedNoteID = created.id
            note = created
            editing = true
        }
    }

    /// Adds `html` to the end of the stored note `id`. An editor showing that note loads the change.
    func appendHTML(_ html: String, toNoteWithID id: String) {
        guard let stored = note(id: id) else {
            status = "The recording was saved, but its note is gone."
            return
        }
        saveNote(
            id: id,
            title: stored.title,
            bodyHTML: stored.bodyHTML + html,
            createdAtSource: stored.createdAtSource
        )
    }

    func createClipNote(
        audio: RecordedAudio, from sourceNoteID: String, storagePath: String, sourceURL: URL,
        in folderID: String?, using storage: LibraryStorage
    ) throws -> NoteDetail {
        guard let database else { throw LibraryError.missingDatabase }
        let resolved = try AudioLocator.fileURL(storagePath: storagePath, roots: storage.audioRoots)
        guard resolved == sourceURL, !isMovingAudio(in: sourceNoteID),
              draftsContainAudio(at: storagePath, in: sourceNoteID) else {
            throw LibraryError.message("The source attachment changed. Open Trim Clip again.")
        }
        return try database.createClipNote(audio: audio, from: sourceNoteID, storagePath: storagePath, in: folderID)
    }

    func containsSavedAudio(at storagePath: String, in noteID: String) -> Bool {
        guard !isMovingAudio(in: noteID), let stored = note(id: noteID) else { return false }
        return ReadingHTML.containsAudio(at: storagePath, in: stored.bodyHTML)
            && draftsContainAudio(at: storagePath, in: noteID)
    }

    private func draftsContainAudio(at storagePath: String, in noteID: String) -> Bool {
        editorDrafts.allSatisfy { key, draft in
            key.noteID != noteID || ReadingHTML.containsAudio(at: storagePath, in: draft.content.html)
        }
    }

    /// Refreshes the library after commit, without changing any existing window's selection.
    func refreshAfterClipSave(_ noteID: String) throws {
        guard let database else { throw LibraryError.missingDatabase }
        try refreshSavedNote(id: noteID, in: database)
    }

    /// Throws only before an import has committed, so the importer can safely discard its copies.
    func appendImportedAudio(_ html: String, toNoteWithID id: String) throws {
        guard !isMovingAudio(in: id) else { throw LibraryError.message("An audio move is in progress.") }
        guard let database else { throw LibraryError.missingDatabase }
        _ = try LibraryStorage.current()
        try database.appendImportedAudio(html, toNoteWithID: id)
        do {
            if note?.id == id { note = try database.note(id: id) }
            try refreshSavedNote(id: id, in: database)
        } catch {
            status = error.localizedDescription
        }
    }

    /// Edits an attachment when the native reading view is in use.
    func editAudio(_ edit: ReadingHTML.AudioEdit, at storagePath: String, inNoteID id: String) -> Bool {
        guard let stored = note(id: id),
              let html = ReadingHTML.editingAudio(edit, at: storagePath, in: stored.bodyHTML) else { return false }
        saveNote(id: id, title: stored.title, bodyHTML: html, createdAtSource: stored.createdAtSource)
        return status.isEmpty
    }

    func saveNote(id: String, title: String, bodyHTML: String, createdAtSource: String) {
        guard !isMovingAudio(in: id) else {
            status = "An audio move is in progress."
            return
        }
        perform { database in
            let saved = try database.saveNote(
                id: id,
                title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                bodyHTML: bodyHTML,
                createdAtSource: createdAtSource.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            try refreshSavedNote(id: id, in: database)
            if note?.id == id {
                note = saved
            }
        }
    }

    func isMovingAudio(in noteID: String) -> Bool {
        movingAudioIDs.contains(noteID)
    }

    /// Keeps the posted draft until SQLite acknowledges it, including after its window closes.
    func recordEditorDraft(editorID: UUID, noteID: String, generation: Int, documentRevision: Int,
                           expected: AudioMoveContent, content: AudioMoveContent,
                           acknowledge: @escaping (AudioMoveContent) -> Void) {
        let key = EditorDraftKey(editorID: editorID, noteID: noteID)
        let revision = EditorDraftRevision(generation: generation, documentRevision: documentRevision)
        if let pending = editorDrafts[key]?.revision,
           (pending.generation, pending.documentRevision) >= (generation, documentRevision) { return }
        editorSaveTasks.removeValue(forKey: key)?.cancel()
        if content == expected {
            editorDrafts.removeValue(forKey: key)
            return
        }
        editorDrafts[key] = EditorDraft(revision: revision, expected: expected, content: content, acknowledge: acknowledge)
        scheduleEditorSave(key)
    }

    private func scheduleEditorSave(_ key: EditorDraftKey) {
        guard let revision = editorDrafts[key]?.revision else { return }
        editorSaveTasks[key] = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            guard let self, !Task.isCancelled, editorDrafts[key]?.revision == revision else { return }
            editorSaveTasks.removeValue(forKey: key)
            guard !isMovingAudio(in: key.noteID) else { return }
            do { try saveEditorDraft(key) } catch { status = error.localizedDescription }
        }
    }

    func flushEditorDrafts(for noteID: String, editorID: UUID? = nil) throws {
        guard !isMovingAudio(in: noteID) else { throw LibraryError.message("An audio move is in progress.") }
        for key in Array(editorDrafts.keys) where key.noteID == noteID && (editorID == nil || editorID == key.editorID) {
            try saveEditorDraft(key)
        }
    }

    /// Captures edits still in WebKit and flushes all drafts before a normal quit.
    func saveBeforeQuitting() async throws {
        guard movingAudioIDs.isEmpty else { throw LibraryError.message("An audio move is in progress.") }
        let editors = moveEditors.allObjects.compactMap { $0 as? any AudioMoveEditor }
        var locked: [any AudioMoveEditor] = []
        do {
            for editor in editors where editor.isMounted && editor.moveBaseline != nil {
                _ = try await editor.lockForAudioMove()
                locked.append(editor)
            }
            for key in Array(editorDrafts.keys) {
                try saveEditorDraft(key)
            }
        } catch {
            for editor in locked { editor.unlockAudioMove() }
            throw error
        }
    }

    #if NOTES_DEV
    func prepareForNearbyReview() async throws {
        guard movingAudioIDs.isEmpty else { throw LibraryError.message("Finish moving audio before syncing.") }
        var locked: [any AudioMoveEditor] = []
        defer { for editor in locked { editor.unlockAudioMove() } }
        for editor in moveEditors.allObjects.compactMap({ $0 as? any AudioMoveEditor }) where editor.isMounted && editor.moveBaseline != nil {
            _ = try await editor.lockForAudioMove()
            locked.append(editor)
        }
        for key in Array(editorDrafts.keys) { try saveEditorDraft(key) }
    }

    func reloadAfterNearbySync() throws {
        guard let database else { return }
        try reload(database)
        if let selectedNoteID { note = try database.note(id: selectedNoteID) }
    }
    #endif

    private func saveEditorDraft(_ key: EditorDraftKey) throws {
        guard let draft = editorDrafts[key], let database else { return }
        let stored = try database.note(id: key.noteID)
        let current = AudioMoveContent(stored)
        guard current == draft.expected || current == draft.content else {
            throw LibraryError.message("Another window changed this note. The pending edit could not be saved.")
        }
        if current != draft.content {
            _ = try database.saveNote(id: key.noteID, title: draft.content.title,
                                      bodyHTML: draft.content.html, createdAtSource: stored.createdAtSource)
        }
        discardEditorDraft(key)
        draft.acknowledge(draft.content)
        do {
            if note?.id == key.noteID { note = try database.note(id: key.noteID) }
            try refreshSavedNote(id: key.noteID, in: database)
            status = ""
        } catch {
            status = error.localizedDescription
        }
    }

    private func discardEditorDraft(_ key: EditorDraftKey) {
        editorSaveTasks.removeValue(forKey: key)?.cancel()
        editorDrafts.removeValue(forKey: key)
    }

    func moveAudio(_ request: AudioMoveRequest, to destination: AudioMoveDestination) async throws {
        guard let database else { throw LibraryError.missingDatabase }
        guard destination.noteID != request.noteID else { return }
        guard movingAudioIDs.isEmpty else { throw LibraryError.message("Another audio move is in progress.") }
        let ids = [request.noteID, destination.noteID].compactMap { $0 }
        var locked: [any AudioMoveEditor] = []
        defer {
            movingAudioIDs.removeAll()
            locked.forEach { $0.unlockAudioMove() }
            for key in editorDrafts.keys where ids.contains(key.noteID) && editorSaveTasks[key] == nil {
                scheduleEditorSave(key)
            }
        }
        func affectedEditors() -> [any AudioMoveEditor] {
            moveEditors.allObjects.compactMap { $0 as? any AudioMoveEditor }
                .filter { $0.isMounted && ids.contains($0.noteID) }
        }
        let editors = affectedEditors()
        let mountedKeys = Set(editors.map { EditorDraftKey(editorID: $0.editorID, noteID: $0.noteID) })
        for key in Array(editorDrafts.keys) where ids.contains(key.noteID) && !mountedKeys.contains(key) {
            try saveEditorDraft(key)
        }
        let expected = try Dictionary(uniqueKeysWithValues: ids.map { ($0, AudioMoveContent(try database.note(id: $0))) })
        movingAudioIDs = Set(ids)
        let changed = LibraryError.message("A note or the selected card changed. Open Move Audio again.")
        let conflicts = LibraryError.message("Open windows have conflicting edits. Resolve them before moving audio.")
        var captures: [(editor: any AudioMoveEditor, noteID: String, generation: Int,
                        baseline: AudioMoveContent, snapshot: AudioMoveEditorSnapshot)] = []
        for editor in editors {
            guard let baseline = editor.moveBaseline else { throw changed }
            let id = editor.noteID
            let generation = editor.loadGeneration
            let capture = try await editor.lockForAudioMove()
            locked.append(editor)
            captures.append((editor, id, generation, baseline, capture))
        }
        guard Set(affectedEditors().map(\.editorID)) == Set(editors.map(\.editorID)),
              captures.allSatisfy({ $0.editor.noteID == $0.noteID &&
                  $0.editor.loadGeneration == $0.generation && $0.editor.isMounted })
        else { throw changed }

        var drafts: [String: AudioMoveContent] = [:]
        for (_, id, _, baseline, capture) in captures where capture.loaded != capture.current {
            guard let stored = expected[id] else { throw changed }
            // The editor's loaded HTML may be normalized by TipTap. Keep the stored
            // field byte-for-byte when the user only edited the other field.
            let currentTitle = capture.current.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let editedTitle = capture.loaded.title != capture.current.title
            let editedHTML = capture.loaded.html != capture.current.html
            guard !editedTitle || stored.title == baseline.title || stored.title == currentTitle,
                  !editedHTML || stored.html == baseline.html || stored.html == capture.current.html
            else { throw conflicts }
            let draft = AudioMoveContent(title: editedTitle ? currentTitle : stored.title,
                                         html: editedHTML ? capture.current.html : stored.html)
            guard drafts[id] == nil || drafts[id] == draft else { throw conflicts }
            drafts[id] = draft
        }

        let sourceContent = drafts[request.noteID] ?? expected[request.noteID]
        if let editorID = request.editorID {
            guard let (_, id, generation, baseline, capture) = captures.first(where: { $0.editor.editorID == editorID }),
                  id == request.noteID, generation == request.generation,
                  capture.documentRevision == request.selection.documentRevision,
                  capture.current.html == request.selection.content.html,
                  let stored = expected[id], let source = drafts[id] ?? expected[id],
                  source.html == capture.current.html ||
                    (stored.html == baseline.html && source.html == stored.html && capture.loaded.html == capture.current.html)
            else { throw changed }
        } else {
            guard (drafts[request.noteID] ?? expected[request.noteID])?.html == request.selection.content.html else {
                throw changed
            }
        }

        guard let sourceContent,
              let split = ReadingHTML.extractingAudio(at: request.selection.index,
                  matchingPaths: request.selection.paths, in: sourceContent.html) else { throw changed }
        for (editor, id, _, baseline, capture) in captures {
            guard let target = drafts[id] ?? expected[id],
                  let original = ReadingHTML.audioFigures(in: baseline.html),
                  let loaded = ReadingHTML.audioFigures(in: capture.loaded.html),
                  original.map(\.html) == loaded.map(\.html),
                  let raw = ReadingHTML.audioFigures(in: target.html),
                  let live = ReadingHTML.audioFigures(in: capture.current.html),
                  raw.map(\.html) == live.map(\.html),
                  target.html == capture.current.html || (target.html == baseline.html && capture.loaded.html == capture.current.html),
                  target.title == capture.current.title.trimmingCharacters(in: .whitespacesAndNewlines) ||
                    (target.title == baseline.title && capture.loaded.title == capture.current.title)
            else { throw conflicts }
            try await editor.prepareAudioMove(removing: id == request.noteID ? request.selection.index : nil,
                                               paths: raw.map(\.path), figure: split.figure)
        }
        guard Set(affectedEditors().map(\.editorID)) == Set(editors.map(\.editorID)),
              captures.allSatisfy({ $0.editor.noteID == $0.noteID &&
                  $0.editor.loadGeneration == $0.generation && $0.editor.isMounted })
        else { throw changed }
        let capturedDrafts = captures.compactMap { capture -> (EditorDraftKey, EditorDraftRevision)? in
            let key = EditorDraftKey(editorID: capture.editor.editorID, noteID: capture.noteID)
            guard let revision = editorDrafts[key]?.revision, revision.generation == capture.generation,
                  revision.documentRevision <= capture.snapshot.documentRevision else { return nil }
            return (key, revision)
        }
        let moved = try database.moveAudio(at: request.selection.index, matchingPaths: request.selection.paths,
                                           from: request.noteID, to: destination, expected: expected, drafts: drafts)
        // Consume the captured revisions at the commit boundary, before publishing to WebKit.
        for (key, revision) in capturedDrafts where editorDrafts[key]?.revision == revision {
            discardEditorDraft(key)
        }
        var editorUpdateFailed = false
        for (editor, id, generation, _, _) in captures where editor.noteID == id && editor.loadGeneration == generation && editor.isMounted {
            guard let detail = moved.first(where: { $0.detail.id == id })?.detail else { continue }
            do {
                try await editor.finishAudioMove(saved: AudioMoveContent(detail))
            } catch {
                editorUpdateFailed = true
                if editor.noteID == id && editor.loadGeneration == generation && editor.isMounted {
                    editor.invalidateAfterAudioMove()
                }
            }
        }
        var refreshed = snapshot
        for movedNote in moved {
            let id = movedNote.detail.id
            if refreshed?.replaceSavedNote(with: movedNote.summary) == false {
                refreshed?.notes.insert(movedNote.summary, at: 0)
            }
            if note?.id == id { note = movedNote.detail }
        }
        snapshot = refreshed
        status = editorUpdateFailed ? "Audio moved. Reopen the note to resume editing." : ""
    }

    func createFolder(name: String) {
        let parentID = folderID
        perform { database in
            let created = try database.createFolder(name: name, parentID: parentID)
            try reload(database)
            folderID = created.id
            showNoteInCurrentFolder()
        }
    }

    func renameFolder(id: String, name: String) {
        perform { database in
            _ = try database.renameFolder(id: id, name: name)
            try reload(database)
        }
    }

    func askToDeleteFolder() {
        guard let folder = selectedFolder else { return }
        confirmation = Confirmation(
            title: "Are you sure you want to delete this folder?",
            message: "All notes and any subfolders will be deleted.",
            confirmTitle: "Delete",
            isDestructive: false
        ) { [weak self] in
            self?.deleteFolder(id: folder.id)
        }
    }

    func duplicateNote(_ id: String) {
        let keptFolder = folderID
        perform { database in
            let storage = try LibraryStorage.current()
            let copy = try database.duplicateNote(id: id, audioRoots: storage.audioRoots, copyRoot: storage.managedAudio)
            try reload(database)
            folderID = keptFolder
            selectedNoteID = copy.id
            note = copy
            editing = false
        }
    }

    func moveNote(_ id: String, to folderID: String) {
        guard notes.first(where: { $0.id == id })?.folderID != folderID else { return }
        let keptFolder = self.folderID
        perform { database in
            let moved = try database.moveNote(id: id, folderID: folderID)
            try reload(database)
            self.folderID = keptFolder
            if note?.id == id {
                note = moved
            }
            showNoteInCurrentFolder()
        }
    }

    func askToDeleteNote() {
        guard let note else { return }
        confirmation = Confirmation(
            title: "Delete note",
            message: note.deleteConfirmationMessage,
            confirmTitle: "Delete"
        ) { [weak self] in
            self?.deleteNote(id: note.id)
        }
    }

    func receiveDrop(raw: String, on anchor: DropAnchor, zone: DropZone) {
        perform { database in
            try database.performDrop(raw: raw, on: anchor, zone: zone)
            try reload(database)
            showNoteInCurrentFolder()
            if let selectedNoteID, note?.id == selectedNoteID {
                note = try database.note(id: selectedNoteID)
            }
        }
    }

    private func deleteFolder(id: String) {
        let parent = folders.first { $0.id == id }?.parentID
        perform { database in
            try database.deleteFolder(id: id)
            if folderID == id {
                folderID = parent
            }
            try reload(database)
            showNoteInCurrentFolder()
        }
    }

    private func deleteNote(id: String) {
        let keptFolder = folderID
        let successor = NoteCalendar.noteIDAfterDelete(
            notesInSelectedFolder(),
            deletedID: id,
            arrangement: listArrangement
        )
        perform { database in
            try database.deleteNote(id: id)
            try reload(database)
            folderID = keptFolder
            guard selectedNoteID == id else { return }
            editing = false
            selectedNoteID = successor
            if let successor {
                note = try database.note(id: successor)
            } else {
                note = nil
            }
        }
    }

    /// Opens a note that belongs in the current folder, or clears the column when none does.
    private func showNoteInCurrentFolder() {
        var arrangement = listArrangement
        if isSearching {
            arrangement.grouping = .groupsOff
        }
        let nextID = NoteCalendar.noteIDForSelection(
            in: notesMatchingSearch(),
            selectedID: selectedNoteID,
            arrangement: arrangement
        )
        if nextID == selectedNoteID, note?.id == nextID {
            return
        }
        if let nextID {
            selectNote(nextID)
        } else {
            clearOpenNote()
        }
    }

    private func clearOpenNote() {
        selectedNoteID = nil
        note = nil
        editing = false
        status = ""
    }

    private func reload(_ database: LibraryDatabase, audioStorage: LibraryStorage? = nil) throws {
        snapshot = try database.loadLibrarySnapshot()
        if workspaceSelection == .audio {
            refreshAudioLibrary(using: audioStorage)
        }
    }

    /// Updates only the saved note's summary, because a full reload parses every note body.
    ///
    /// Falls back to a full reload when the note is missing from the snapshot.
    private func refreshSavedNote(id: String, in database: LibraryDatabase) throws {
        let summary = try database.noteSummary(id: id)
        guard var refreshed = snapshot, refreshed.replaceSavedNote(with: summary) else {
            try reload(database)
            return
        }
        snapshot = refreshed
        if workspaceSelection == .audio {
            refreshAudioLibrary()
        }
    }

    private func perform(_ work: (LibraryDatabase) throws -> Void) {
        guard let database else { return }
        do {
            #if NOTES_DEV
            _ = try LibraryStorage.current()
            #endif
            try work(database)
            status = ""
        } catch {
            status = error.localizedDescription
        }
    }
}
