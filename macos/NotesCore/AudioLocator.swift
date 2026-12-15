import Foundation

enum AudioLocator {
    #if os(macOS) && !NOTES_DEV && !NOTES_DEV_TESTS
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

    /// The file name playback and the Audio Library use. Directory prefixes are ignored.
    ///
    /// Returns nil when the path is empty, points at a directory, or would escape a root.
    static func storageFileName(in storagePath: String) -> String? {
        let unescaped = unescape(storagePath.trimmingCharacters(in: .whitespacesAndNewlines))
        let segment = unescaped.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        guard isFileName(segment) else { return nil }
        return segment
    }

    /// Case-insensitive file identity shared by inventory roots and note references.
    static func foldedName(_ name: String) -> String {
        name.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    static func fileURL(storagePath: String, root: URL) throws -> URL {
        guard let segment = storageFileName(in: storagePath) else {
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

    /// The same file after its note attachments are removed. The recording stays in the library.
    func detachedFromNotes() -> AudioLibraryItem {
        AudioLibraryItem(
            id: id,
            storagePath: storagePath,
            displayName: displayName,
            fileURL: fileURL,
            createdAt: createdAt,
            referenceCount: 0,
            referencedNotes: [],
            isManaged: isManaged,
            referenceStoragePaths: [],
            duration: duration
        )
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

enum AudioLibraryMenuAction: Hashable {
    case convertToMP3
    case convertToM4A
    case convertToWAV
    case rename
    case delete
}

/// One Convert submenu entry. The file's current format stays listed and disabled.
struct AudioLibraryConversionChoice: Equatable {
    var action: AudioLibraryMenuAction
    var isEnabled: Bool
}

extension AudioLibraryMenuAction {
    /// Convert to MP3, then WAV, then M4A. The on-disk format stays visible and disabled.
    static func conversionChoices(for fileURL: URL) -> [AudioLibraryConversionChoice] {
        let current = fileURL.pathExtension.lowercased()
        return [
            AudioLibraryConversionChoice(action: .convertToMP3, isEnabled: current != "mp3"),
            AudioLibraryConversionChoice(action: .convertToWAV, isEnabled: current != "wav"),
            AudioLibraryConversionChoice(action: .convertToM4A, isEnabled: current != "m4a"),
        ]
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

/// Places the Audio Library column titles above the rows.
///
/// The header keeps the horizontal position chosen for sideways scrolling. The clip view keeps its
/// bottom edge, including a horizontal scroller, and stops at the header so titles cannot cover rows.
enum AudioLibraryHeaderBand {
    static func pinAboveRows(
        bounds: CGRect,
        header: CGRect,
        clip: CGRect,
        headerHeight: CGFloat,
        flipped: Bool
    ) -> (header: CGRect, clip: CGRect) {
        let height = max(headerHeight, 1)
        var pinnedHeader = header
        pinnedHeader.size.height = height
        if pinnedHeader.width < 1 {
            pinnedHeader.origin.x = bounds.minX
            pinnedHeader.size.width = bounds.width
        }
        var rowClip = clip
        if flipped {
            pinnedHeader.origin.y = bounds.minY
            let headerBottom = bounds.minY + height
            if rowClip.minY < headerBottom {
                let overlap = headerBottom - rowClip.minY
                rowClip.origin.y += overlap
                rowClip.size.height = max(0, rowClip.height - overlap)
            }
        } else {
            pinnedHeader.origin.y = bounds.maxY - height
            if rowClip.maxY > pinnedHeader.minY {
                rowClip.size.height = max(0, rowClip.height - (rowClip.maxY - pinnedHeader.minY))
            }
        }
        return (pinnedHeader, rowClip)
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
        managedAudio: URL,
        audioRoots: [URL],
        files: FileManager = .default
    ) throws -> [AudioLibraryItem] {
        try items(
            notes: noteBodies.map {
                AudioLibrarySourceNote(id: "", title: "", folderID: nil, bodyHTML: $0)
            },
            displayNames: displayNames,
            managedAudio: managedAudio,
            audioRoots: audioRoots,
            files: files
        )
    }

    static func items(
        notes: [AudioLibrarySourceNote],
        displayNames: [String: String] = [:],
        managedAudio: URL,
        audioRoots: [URL],
        files: FileManager = .default
    ) throws -> [AudioLibraryItem] {
        let present = try presentFiles(in: audioRoots, files: files)
        var referencesByFile: [String: [Reference]] = [:]
        for note in notes {
            for clip in ReadingHTML.audioLibraryClips(in: note.bodyHTML) {
                guard let fileName = AudioLocator.storageFileName(in: clip.storagePath),
                      present[AudioLocator.foldedName(fileName)] != nil
                else { continue }
                referencesByFile[AudioLocator.foldedName(fileName), default: []].append(
                    Reference(
                        note: note.id.isEmpty ? nil : note,
                        storagePath: clip.storagePath,
                        fileName: clip.fileName,
                        uploadedAt: audioLibraryDate(from: clip.uploadedAt)
                    )
                )
            }
        }

        let managedRoot = managedAudio.standardizedFileURL.resolvingSymlinksInPath()
        let managedPrefix = managedRoot.path.hasSuffix("/") ? managedRoot.path : managedRoot.path + "/"
        let result = present.values.map { listed -> AudioLibraryItem in
            let fileReferences = referencesByFile[listed.identity] ?? []
            let storedDisplayName = fileReferences.lazy.compactMap {
                displayNames[$0.storagePath]?.trimmingCharacters(in: .whitespacesAndNewlines)
            }.first { !$0.isEmpty }
                ?? displayNames[listed.name]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let attachmentName = fileReferences.lazy.map(\.fileName)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            let uploadedAt = fileReferences.compactMap(\.uploadedAt).min()
            let isManaged = listed.fileURL.path == managedRoot.path
                || listed.fileURL.path.hasPrefix(managedPrefix)
            return AudioLibraryItem(
                id: listed.fileURL.path,
                storagePath: listed.name,
                displayName: storedDisplayName.flatMap { $0.isEmpty ? nil : $0 } ?? attachmentName ?? listed.name,
                fileURL: listed.fileURL,
                createdAt: uploadedAt ?? listed.createdAt ?? listed.modifiedAt,
                referenceCount: fileReferences.count,
                referencedNotes: distinctNotes(in: fileReferences),
                isManaged: isManaged,
                referenceStoragePaths: Array(Set(fileReferences.map(\.storagePath))).sorted(),
                duration: nil
            )
        }
        return result.sorted(by: audioLibraryOrder)
    }

    private struct ListedFile {
        var identity: String
        var name: String
        var fileURL: URL
        var createdAt: Date?
        var modifiedAt: Date?
    }

    /// Present audio files in root order. The first root that contains a file name wins.
    private static func presentFiles(in audioRoots: [URL], files: FileManager) throws -> [String: ListedFile] {
        var present: [String: ListedFile] = [:]
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .creationDateKey, .contentModificationDateKey
        ]
        for root in audioRoots {
            guard files.fileExists(atPath: root.path) else { continue }
            let rootURL = root.standardizedFileURL.resolvingSymlinksInPath()
            let rootPrefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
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
                      !name.hasPrefix(".audio-clip-"),
                      AudioLocator.isFileName(name)
                else { continue }
                let identity = AudioLocator.foldedName(name)
                guard present[identity] == nil else { continue }
                let resolved = rootURL.appendingPathComponent(name, isDirectory: false).resolvingSymlinksInPath()
                guard resolved.path == rootURL.path || resolved.path.hasPrefix(rootPrefix) else { continue }
                present[identity] = ListedFile(
                    identity: identity,
                    name: name,
                    fileURL: resolved,
                    createdAt: values.creationDate,
                    modifiedAt: values.contentModificationDate
                )
            }
        }
        return present
    }

    private static func distinctNotes(in references: [Reference]) -> [AudioLibraryNoteReference] {
        var seen = Set<String>()
        var notes: [AudioLibraryNoteReference] = []
        for reference in references {
            guard let note = reference.note, seen.insert(note.id).inserted else { continue }
            notes.append(AudioLibraryNoteReference(id: note.id, title: note.title, folderID: note.folderID))
        }
        return notes.sorted {
            let titleOrder = NoteCalendar.listTitle($0.title)
                .localizedStandardCompare(NoteCalendar.listTitle($1.title))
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
