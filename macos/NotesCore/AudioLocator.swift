import Foundation

enum AudioLocator {
    #if !NOTES_DEV && !NOTES_DEV_TESTS
    static let audioRoot = URL(
        fileURLWithPath: "/Users/johnnyhammond/Documents/notesnursery/notes-export/note-audio",
        isDirectory: true
    )

    /// Copies made by Duplicate Note. The imported export folder is left unchanged.
    static var copyRoot: URL {
        LibraryDatabase.libraryURL
            .deletingLastPathComponent()
            .appendingPathComponent("note-audio", isDirectory: true)
    }

    #endif

    /// The first root that contains the clip. A duplicate is found before the imported original.
    static func fileURL(storagePath: String, roots: [URL]) throws -> URL {
        for root in roots {
            do {
                return try fileURL(storagePath: storagePath, root: root)
            } catch AudioPathError.missing {
                continue
            }
        }
        throw AudioPathError.missing
    }

    /// Copies the clip into `copyRoot` and returns the new storage path.
    static func duplicateClip(storagePath: String, from roots: [URL], into copyRoot: URL) throws -> String {
        let source = try fileURL(storagePath: storagePath, roots: roots)
        let ext = source.pathExtension
        let name = ext.isEmpty
            ? UUID().uuidString.lowercased()
            : "\(UUID().uuidString.lowercased()).\(ext)"
        try FileManager.default.createDirectory(at: copyRoot, withIntermediateDirectories: true)
        let destination = copyRoot.appendingPathComponent(name, isDirectory: false)
        try FileManager.default.copyItem(at: source, to: destination)
        return name
    }

    static func fileURL(storagePath: String, root: URL) throws -> URL {
        let unescaped = unescape(storagePath.trimmingCharacters(in: .whitespacesAndNewlines))
        let segment = unescaped.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        guard isFileName(segment) else {
            throw AudioPathError.invalid
        }
        let rootURL = root.standardizedFileURL.resolvingSymlinksInPath()
        var rootIsDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: rootURL.path, isDirectory: &rootIsDirectory),
              rootIsDirectory.boolValue
        else {
            throw AudioPathError.missing
        }
        let candidate = rootURL.appendingPathComponent(segment, isDirectory: false)
        guard FileManager.default.fileExists(atPath: candidate.path) else {
            throw AudioPathError.missing
        }
        let file = candidate.resolvingSymlinksInPath()
        let rootPrefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
        guard file.path == rootURL.path || file.path.hasPrefix(rootPrefix) else {
            throw AudioPathError.escapes
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory),
              !isDirectory.boolValue
        else {
            throw AudioPathError.missing
        }
        return file
    }

    static func isFileName(_ name: String) -> Bool {
        !name.isEmpty
            && name != "."
            && name != ".."
            && !name.contains("/")
            && !name.contains("\\")
            && !name.contains("\0")
    }

    static func unescape(_ input: String) -> String {
        var output = ""
        var rest = Substring(input)
        while let start = rest.firstIndex(of: "&") {
            output.append(contentsOf: rest[..<start])
            let after = rest[rest.index(after: start)...]
            if let end = after.firstIndex(of: ";"),
               let decoded = decodeEntity(String(after[..<end])) {
                output.append(decoded)
                rest = after[after.index(after: end)...]
                continue
            }
            output.append("&")
            rest = after
        }
        output.append(contentsOf: rest)
        return output
    }

    private static func decodeEntity(_ entity: String) -> String? {
        switch entity {
        case "amp":
            return "&"
        case "lt":
            return "<"
        case "gt":
            return ">"
        case "quot":
            return "\""
        case "apos":
            return "'"
        case "nbsp":
            return "\u{00a0}"
        default:
            return decodeNumeric(entity)
        }
    }

    private static func decodeNumeric(_ entity: String) -> String? {
        let code: UInt32?
        if entity.lowercased().hasPrefix("#x") {
            code = UInt32(entity.dropFirst(2), radix: 16)
        } else if entity.hasPrefix("#") {
            code = UInt32(entity.dropFirst())
        } else {
            code = nil
        }
        guard let code, let scalar = Unicode.Scalar(code) else {
            return nil
        }
        return String(Character(scalar))
    }
}

/// A note that embeds a recording shown in the Audio Library.
struct AudioLibraryNoteReference: Identifiable, Equatable {
    let id: String
    let title: String
    let folderID: String?
}

/// One playable file shown by the Audio Library.
struct AudioLibraryItem: Identifiable, Equatable {
    let id: String
    let storagePath: String
    let displayName: String
    let fileURL: URL
    var createdAt: Date?
    let referenceCount: Int
    /// Distinct notes that embed this file, in title order.
    let referencedNotes: [AudioLibraryNoteReference]
    /// True when the playable file lives in managed audio storage.
    let isManaged: Bool
    /// Storage paths from note HTML that resolve to this file.
    let referenceStoragePaths: [String]
    var duration: TimeInterval?

    var isInNote: Bool { referenceCount > 0 }

    /// The on-disk container, independent of the displayed name.
    var fileType: String {
        fileURL.pathExtension.uppercased()
    }
}

/// One saved note body used while building the Audio Library inventory.
struct AudioLibrarySourceNote: Equatable {
    let id: String
    let title: String
    let folderID: String?
    let bodyHTML: String
}

enum AudioLibrarySortColumn: String, Equatable {
    case name
    case length
    case created
    case type
    case inNote
}

enum AudioLibraryMenuAction: Equatable {
    case convertToMP3
    case convertToM4A
    case convertToWAV
    case rename
    case delete

    /// Matches the on-disk format, even when the displayed name has a different extension.
    static func options(for fileURL: URL) -> [Self] {
        let format = fileURL.pathExtension.lowercased()
        return (format == "mp3" ? [] : [.convertToMP3])
            + (format == "m4a" ? [] : [.convertToM4A])
            + (format == "wav" ? [] : [.convertToWAV])
            + [.rename, .delete]
    }
}

enum AudioLibraryFormat: String, Equatable {
    case mp3
    case m4a
    case wav

    var pathExtension: String { rawValue }

    var mimeType: String {
        switch self {
        case .mp3: "audio/mpeg"
        case .m4a: "audio/mp4"
        case .wav: "audio/wav"
        }
    }

    var menuAction: AudioLibraryMenuAction {
        switch self {
        case .mp3: .convertToMP3
        case .m4a: .convertToM4A
        case .wav: .convertToWAV
        }
    }

    init?(menuAction: AudioLibraryMenuAction) {
        switch menuAction {
        case .convertToMP3: self = .mp3
        case .convertToM4A: self = .m4a
        case .convertToWAV: self = .wav
        case .rename, .delete: return nil
        }
    }
}

struct AudioLibrarySort: Equatable {
    var column: AudioLibrarySortColumn = .created
    var ascending = false

    mutating func select(_ column: AudioLibrarySortColumn) {
        if self.column == column {
            ascending.toggle()
        } else {
            self.column = column
            ascending = column != .created
        }
    }
}

/// Builds the Audio Library from present files and saved note attachment references.
enum AudioLibraryInventory {
    private struct Reference {
        let note: AudioLibrarySourceNote?
        let storagePath: String
        let fileName: String
        let uploadedAt: Date?
    }

    private static let supportedExtensions: Set<String> = ["m4a", "mp3", "wav"]

    static func items(
        noteBodies: [String],
        displayNames: [String: String] = [:],
        storage: LibraryStorage,
        files: FileManager = .default
    ) throws -> [AudioLibraryItem] {
        try items(
            notes: noteBodies.map {
                AudioLibrarySourceNote(id: "", title: "", folderID: nil, bodyHTML: $0)
            },
            displayNames: displayNames,
            storage: storage,
            files: files
        )
    }

    static func items(
        notes: [AudioLibrarySourceNote],
        displayNames: [String: String] = [:],
        storage: LibraryStorage,
        files: FileManager = .default
    ) throws -> [AudioLibraryItem] {
        let references = notes.flatMap { note in
            ReadingHTML.readingBlocks(in: note.bodyHTML).compactMap { block -> Reference? in
                guard case .audio(let storagePath, let fileName, let uploadedAt) = block else { return nil }
                return Reference(
                    note: note.id.isEmpty ? nil : note,
                    storagePath: storagePath,
                    fileName: fileName,
                    uploadedAt: audioLibraryDate(from: uploadedAt)
                )
            }
        }

        var referencesByFile: [String: [Reference]] = [:]
        for reference in references {
            guard let url = try? AudioLocator.fileURL(storagePath: reference.storagePath, roots: storage.audioRoots)
            else { continue }
            referencesByFile[url.standardizedFileURL.resolvingSymlinksInPath().path, default: []].append(reference)
        }

        let managedRoot = storage.managedAudio.standardizedFileURL.resolvingSymlinksInPath()
        let managedPrefix = managedRoot.path.hasSuffix("/") ? managedRoot.path : managedRoot.path + "/"
        var seenNames = Set<String>()
        var result: [AudioLibraryItem] = []
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .creationDateKey, .contentModificationDateKey
        ]
        for root in storage.audioRoots {
            guard files.fileExists(atPath: root.path) else { continue }
            for candidate in try files.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles]
            ) {
                let values = try candidate.resourceValues(forKeys: keys)
                guard values.isRegularFile == true, values.isDirectory != true, values.isSymbolicLink != true else {
                    continue
                }
                let name = candidate.lastPathComponent
                guard supportedExtensions.contains(candidate.pathExtension.lowercased()),
                      !name.hasPrefix(".recording-"),
                      !name.hasPrefix(".audio-import-"),
                      !name.hasPrefix(".audio-clip-")
                else { continue }

                // Playback resolves by final path component and root order. Keep the same identity here.
                let identity = name.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                guard seenNames.insert(identity).inserted,
                      let resolved = try? AudioLocator.fileURL(storagePath: name, roots: storage.audioRoots)
                else { continue }
                let canonical = resolved.standardizedFileURL.resolvingSymlinksInPath()
                let fileReferences = referencesByFile[canonical.path] ?? []
                let storedDisplayName = fileReferences.lazy.compactMap {
                    displayNames[$0.storagePath]?.trimmingCharacters(in: .whitespacesAndNewlines)
                }.first { !$0.isEmpty }
                    ?? displayNames[name]?.trimmingCharacters(in: .whitespacesAndNewlines)
                let attachmentName = fileReferences.lazy.map(\.fileName)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty }
                let uploadedAt = fileReferences.compactMap(\.uploadedAt).min()
                let referencedNotes = distinctNotes(in: fileReferences)
                let referencePaths = Array(Set(fileReferences.map(\.storagePath))).sorted()
                let isManaged = canonical.path == managedRoot.path
                    || canonical.path.hasPrefix(managedPrefix)
                result.append(AudioLibraryItem(
                    id: canonical.path,
                    storagePath: name,
                    displayName: storedDisplayName.flatMap { $0.isEmpty ? nil : $0 } ?? attachmentName ?? name,
                    fileURL: canonical,
                    createdAt: uploadedAt ?? values.creationDate ?? values.contentModificationDate,
                    referenceCount: fileReferences.count,
                    referencedNotes: referencedNotes,
                    isManaged: isManaged,
                    referenceStoragePaths: referencePaths,
                    duration: nil
                ))
            }
        }
        return result.sorted(by: audioLibraryOrder)
    }

    private static func distinctNotes(in references: [Reference]) -> [AudioLibraryNoteReference] {
        var seen = Set<String>()
        var notes: [AudioLibraryNoteReference] = []
        for reference in references {
            guard let note = reference.note, seen.insert(note.id).inserted else { continue }
            notes.append(AudioLibraryNoteReference(id: note.id, title: note.title, folderID: note.folderID))
        }
        return notes.sorted {
            let titleOrder = OpenNoteWindows.title(for: $0.title)
                .localizedStandardCompare(OpenNoteWindows.title(for: $1.title))
            if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
            return $0.id < $1.id
        }
    }

    static func matching(
        _ items: [AudioLibraryItem],
        query: String,
        sort: AudioLibrarySort = AudioLibrarySort()
    ) -> [AudioLibraryItem] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let matches = words.isEmpty ? items : items.filter { item in
            let searchable = "\(item.displayName) \(item.storagePath)"
            return words.allSatisfy { searchable.localizedCaseInsensitiveContains($0) }
        }
        return matches.sorted { left, right in
            audioLibraryPrecedes(left, right, sort: sort)
        }
    }

    private static func audioLibraryOrder(_ left: AudioLibraryItem, _ right: AudioLibraryItem) -> Bool {
        audioLibraryPrecedes(left, right, sort: AudioLibrarySort())
    }

    private static func audioLibraryPrecedes(
        _ left: AudioLibraryItem,
        _ right: AudioLibraryItem,
        sort: AudioLibrarySort
    ) -> Bool {
        if sort.column == .length, (left.duration == nil) != (right.duration == nil) {
            return left.duration != nil
        }
        if sort.column == .created, (left.createdAt == nil) != (right.createdAt == nil) {
            return left.createdAt != nil
        }
        let order: ComparisonResult
        switch sort.column {
        case .name:
            order = left.displayName.localizedStandardCompare(right.displayName)
        case .length:
            order = compareOptional(left.duration, right.duration)
        case .created:
            order = compareOptional(left.createdAt, right.createdAt)
        case .type:
            order = left.fileType.localizedStandardCompare(right.fileType)
        case .inNote:
            order = left.isInNote == right.isInNote ? .orderedSame
                : (left.isInNote ? .orderedDescending : .orderedAscending)
        }
        if order == .orderedSame {
            let nameOrder = left.displayName.localizedStandardCompare(right.displayName)
            return nameOrder == .orderedSame ? left.id < right.id : nameOrder == .orderedAscending
        }
        return sort.ascending ? order == .orderedAscending : order == .orderedDescending
    }

    private static func compareOptional<Value: Comparable>(_ left: Value?, _ right: Value?) -> ComparisonResult {
        switch (left, right) {
        case let (left?, right?):
            if left == right { return .orderedSame }
            return left < right ? .orderedAscending : .orderedDescending
        case (_?, nil), (nil, _?):
            return .orderedSame
        case (nil, nil):
            return .orderedSame
        }
    }

    private static func audioLibraryDate(from value: String) -> Date? {
        guard !value.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
}

/// A byte range from an HTTP `Range` header, for audio playback.
struct AudioByteRange: Equatable {
    var status: Int
    var start: Int
    var end: Int
    var total: Int

    var contentRange: String? {
        switch status {
        case 206:
            "bytes \(start)-\(end)/\(total)"
        case 416:
            "bytes */\(total)"
        default:
            nil
        }
    }

    func body(from data: Data) -> Data {
        guard status == 206, start >= 0, end >= start, end < data.count else { return Data() }
        return data.subdata(in: start..<(end + 1))
    }

    /// Parses one `bytes=` range. Returns nil when the request has no range header.
    static func parse(header: String?, total: Int) -> AudioByteRange? {
        guard total > 0, let header else { return nil }
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("bytes=") else { return nil }
        let spec = trimmed.dropFirst("bytes=".count)
        let first = spec.split(separator: ",", maxSplits: 1).first.map(String.init) ?? ""
        let parts = first.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            return AudioByteRange(status: 416, start: 0, end: 0, total: total)
        }
        let startText = String(parts[0]).trimmingCharacters(in: .whitespaces)
        let endText = String(parts[1]).trimmingCharacters(in: .whitespaces)
        if startText.isEmpty {
            guard let suffix = Int(endText), suffix > 0 else {
                return AudioByteRange(status: 416, start: 0, end: 0, total: total)
            }
            let length = min(suffix, total)
            return AudioByteRange(status: 206, start: total - length, end: total - 1, total: total)
        }
        guard let parsedStart = Int(startText), parsedStart >= 0, parsedStart < total else {
            return AudioByteRange(status: 416, start: 0, end: 0, total: total)
        }
        let end: Int
        if endText.isEmpty {
            end = total - 1
        } else if let parsedEnd = Int(endText), parsedEnd >= parsedStart {
            end = min(parsedEnd, total - 1)
        } else {
            return AudioByteRange(status: 416, start: 0, end: 0, total: total)
        }
        return AudioByteRange(status: 206, start: parsedStart, end: end, total: total)
    }
}
