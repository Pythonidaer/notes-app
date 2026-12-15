import XCTest

final class AudioLocatorTests: XCTestCase {
    func testAudioLibraryConvertMenuKeepsEveryFormatAndDisablesTheCurrentOne() {
        let wav = AudioLibraryMenuAction.conversionChoices(for: URL(fileURLWithPath: "/audio/sample.wav"))
        XCTAssertEqual(wav.map(\.action), [.convertToMP3, .convertToWAV, .convertToM4A])
        XCTAssertEqual(wav.map(\.isEnabled), [true, false, true])
        let mp3 = AudioLibraryMenuAction.conversionChoices(for: URL(fileURLWithPath: "/audio/sample.MP3"))
        XCTAssertEqual(mp3.map(\.action), [.convertToMP3, .convertToWAV, .convertToM4A])
        XCTAssertEqual(mp3.map(\.isEnabled), [false, true, true])
        let m4a = AudioLibraryMenuAction.conversionChoices(for: URL(fileURLWithPath: "/audio/sample.m4a"))
        XCTAssertEqual(m4a.map(\.isEnabled), [true, true, false])
    }

    func testAudioLibraryHeaderBandStaysAboveTheRows() {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 400)
        let header = CGRect(x: -40, y: 0, width: 960, height: 16)
        let clip = CGRect(x: 0, y: 15, width: 800, height: 385)
        let pinned = AudioLibraryHeaderBand.pinAboveRows(
            bounds: bounds, header: header, clip: clip, headerHeight: 28, flipped: false
        )
        XCTAssertEqual(pinned.header, CGRect(x: -40, y: 372, width: 960, height: 28))
        XCTAssertEqual(pinned.clip.maxY, pinned.header.minY, accuracy: 0.001)
        XCTAssertEqual(pinned.clip.minY, 15, accuracy: 0.001)
        XCTAssertFalse(pinned.header.intersects(pinned.clip))
        let again = AudioLibraryHeaderBand.pinAboveRows(
            bounds: bounds, header: pinned.header, clip: pinned.clip, headerHeight: 28, flipped: false
        )
        XCTAssertEqual(again.header, pinned.header)
        XCTAssertEqual(again.clip, pinned.clip)

        let flippedClip = CGRect(x: 0, y: 0, width: 800, height: 400)
        let flipped = AudioLibraryHeaderBand.pinAboveRows(
            bounds: bounds, header: header, clip: flippedClip, headerHeight: 28, flipped: true
        )
        XCTAssertEqual(flipped.header.minY, 0, accuracy: 0.001)
        XCTAssertEqual(flipped.clip.minY, 28, accuracy: 0.001)
        XCTAssertEqual(flipped.clip.maxY, 400, accuracy: 0.001)
        XCTAssertFalse(flipped.header.intersects(flipped.clip))
    }

    func testLastSegmentStaysInsideTheAudioFolder() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let file = root.appendingPathComponent("clip.mp3")
        try Data("clip".utf8).write(to: file)
        let resolved = try AudioLocator.fileURL(
            storagePath: "user/scope/clip.mp3",
            root: root
        )
        XCTAssertEqual(resolved.standardizedFileURL.resolvingSymlinksInPath().path, file.resolvingSymlinksInPath().path)
        let sameFile = try AudioLocator.fileURL(storagePath: "../clip.mp3", root: root)
        XCTAssertEqual(sameFile.resolvingSymlinksInPath().path, file.resolvingSymlinksInPath().path)
        XCTAssertThrowsError(try AudioLocator.fileURL(storagePath: "missing.mp3", root: root)) { error in
            XCTAssertEqual(error as? AudioPathError, .missing)
        }
        XCTAssertThrowsError(try AudioLocator.fileURL(storagePath: ".", root: root))
    }

    func testSymlinkOutsideTheAudioFolderIsRejected() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("notes-audio-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let outside = directory.appendingPathComponent("outside.mp3")
        try Data("outside".utf8).write(to: outside)
        let root = directory.appendingPathComponent("root", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("link.mp3"),
            withDestinationURL: outside
        )
        XCTAssertThrowsError(try AudioLocator.fileURL(storagePath: "link.mp3", root: root)) { error in
            XCTAssertEqual(error as? AudioPathError, .escapes)
        }
    }

    func testReadingHTMLKeepsTheAudioFigureAndAddsPlayback() {
        let html = [
            #"<figure data-nn-storage-path="user/scope/clip.mp3""#,
            #" data-nn-file-name="clip.mp3" class="nn-audio-embed">"#,
            "<figcaption>clip.mp3</figcaption></figure>"
        ].joined()
        let clips = ReadingHTML.embeddedAudio(in: html)
        XCTAssertEqual(clips.map(\.storagePath), ["user/scope/clip.mp3"])
        XCTAssertEqual(clips.map(\.fileName), ["clip.mp3"])
        let document = ReadingHTML.document(body: html, colorScheme: "dark")
        XCTAssertTrue(document.contains("notes-audio://clip?path="))
        XCTAssertTrue(document.contains(#"data-nn-storage-path="user/scope/clip.mp3""#))
        XCTAssertTrue(document.contains("<audio controls"))
        XCTAssertFalse(document.contains("<figcaption"))
        XCTAssertTrue(document.contains("clip.mp3"))
        XCTAssertTrue(document.contains("color-scheme: dark"))
    }

    func testNativeReaderKeepsTextAndAudioInOrder() {
        let html = """
        <p>A <strong>rich</strong> opening.</p>
        <figure class="nn-audio-embed" data-nn-storage-path="fixture/tone&amp;test.wav"
        data-nn-file-name="Tone &amp; test.wav" data-nn-uploaded-at="2026-11-29T12:00:00Z"><figcaption>Tone</figcaption></figure>
        <p>Closing line.</p><script>hidden script</script>
        """
        XCTAssertEqual(ReadingHTML.readingBlocks(in: html), [
            .text("A rich opening."),
            .audio(storagePath: "fixture/tone&amp;test.wav", fileName: "Tone & test.wav",
                   uploadedAt: "2026-11-29T12:00:00Z"),
            .text("Closing line."),
        ])
        let renamed = ReadingHTML.editingAudio(.rename("New & title"), at: "fixture/tone&test.wav", in: html)
        XCTAssertTrue(renamed?.contains("data-nn-file-name=\"New &amp; title\"") == true)
        let withTranscript = ReadingHTML.editingAudio(.insertTranscript(["Words <here>"]),
                                                       at: "fixture/tone&test.wav", in: renamed ?? "")
        XCTAssertTrue(withTranscript?.contains("</figure><p data-nn-transcript-for=\"fixture/tone&amp;test.wav\">Words &lt;here&gt;</p>") == true)
        let removed = ReadingHTML.editingAudio(.remove, at: "fixture/tone&test.wav", in: html)
        XCTAssertEqual(ReadingHTML.readingBlocks(in: removed ?? ""), [.text("A rich opening."), .text("Closing line.")])
        XCTAssertNil(ReadingHTML.editingAudio(.remove, at: "unrelated.wav", in: html))
    }

    func testSearchFindsAttachmentNamesThatAreNotTheTitle() {
        let path = "user/scope/a3037e83_Confidence.mp3"
        let html = """
        <figure data-nn-storage-path="\(path)" data-nn-file-name="Confidence.mp3" \
        class="nn-audio-embed"></figure><p>Hello there</p>
        """
        let note = NoteSummary(
            id: "confidence",
            title: "Set list",
            createdAtSource: "",
            modifiedAtSource: "",
            searchText: ReadingHTML.searchText(in: html, displayNames: [path: "Stage whisper"])
        )
        XCTAssertTrue(note.matchesSearch("Confidence.mp3"))
        XCTAssertTrue(note.matchesSearch("stage whisper"))
        XCTAssertTrue(note.matchesSearch("Hello there"))
        XCTAssertFalse(note.matchesSearch("Shared Notes"))
        XCTAssertTrue(note.matchesSearch("  "))
    }

    func testAudioByteRangeReadsASlice() {
        let data = Data([0, 1, 2, 3, 4, 5, 6, 7, 8, 9])
        let first = AudioByteRange.parse(header: "bytes=0-1", total: data.count)
        XCTAssertEqual(first?.status, 206)
        XCTAssertEqual(first?.body(from: data), Data([0, 1]))
        XCTAssertEqual(first?.contentRange, "bytes 0-1/10")
        let rest = AudioByteRange.parse(header: "bytes=4-", total: data.count)
        XCTAssertEqual(rest?.body(from: data), Data([4, 5, 6, 7, 8, 9]))
        let suffix = AudioByteRange.parse(header: "bytes=-3", total: data.count)
        XCTAssertEqual(suffix?.body(from: data), Data([7, 8, 9]))
        XCTAssertEqual(AudioByteRange.parse(header: "bytes=20-30", total: data.count)?.status, 416)
        XCTAssertNil(AudioByteRange.parse(header: nil, total: data.count))
    }

    func testAudioLibraryInventoriesAttachedAndUnattachedFiles() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("notes-audio-library-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let managed = directory.appendingPathComponent("managed", isDirectory: true)
        let legacy = directory.appendingPathComponent("legacy", isDirectory: true)
        try FileManager.default.createDirectory(at: managed.appendingPathComponent("transcripts"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Data([1]).write(to: managed.appendingPathComponent("attached.wav"))
        try Data([2]).write(to: managed.appendingPathComponent("orphan.m4a"))
        try Data([3]).write(to: legacy.appendingPathComponent("legacy.mp3"))
        try Data([4]).write(to: managed.appendingPathComponent("notes.txt"))
        try Data([5]).write(to: managed.appendingPathComponent("transcripts/attached.wav.transcript.json"))
        try Data([6]).write(to: managed.appendingPathComponent(".recording-abandoned.wav"))
        let storage = LibraryStorage(
            database: directory.appendingPathComponent("notes.sqlite"),
            managedAudio: managed,
            audioRoots: [managed, legacy]
        )
        let attached = RecordedAudio(
            storagePath: "folder/attached.wav", fileName: "Attached display name",
            mimeType: "audio/wav", sizeBytes: 1, uploadedAt: Date(timeIntervalSince1970: 100)
        ).figureHTML
        let duplicateReference = RecordedAudio(
            storagePath: "attached.wav", fileName: "Other name",
            mimeType: "audio/wav", sizeBytes: 1, uploadedAt: Date(timeIntervalSince1970: 200)
        ).figureHTML

        let items = try AudioLibraryInventory.items(
            noteBodies: [attached, duplicateReference],
            managedAudio: storage.managedAudio,
            audioRoots: storage.audioRoots
        )

        XCTAssertEqual(Set(items.map(\.storagePath)), ["attached.wav", "orphan.m4a", "legacy.mp3"])
        let referenced = try XCTUnwrap(items.first { $0.storagePath == "attached.wav" })
        XCTAssertEqual(referenced.displayName, "Attached display name")
        XCTAssertEqual(referenced.referenceCount, 2)
        XCTAssertTrue(referenced.isInNote)
        XCTAssertEqual(items.first { $0.storagePath == "orphan.m4a" }?.isInNote, false)
        XCTAssertEqual(
            AudioLibraryInventory.matching(items, query: "orphan").map(\.storagePath),
            ["orphan.m4a"]
        )

        var nameSort = AudioLibrarySort(column: .name, ascending: true)
        XCTAssertEqual(
            AudioLibraryInventory.matching(items, query: "", sort: nameSort).map(\.storagePath),
            ["attached.wav", "legacy.mp3", "orphan.m4a"]
        )
        nameSort.select(.name)
        XCTAssertEqual(
            AudioLibraryInventory.matching(items, query: "", sort: nameSort).map(\.storagePath),
            ["orphan.m4a", "legacy.mp3", "attached.wav"]
        )

        var withDurations = items
        for index in withDurations.indices {
            withDurations[index].duration = Double(index + 1)
        }
        let lengthSort = AudioLibrarySort(column: .length, ascending: true)
        XCTAssertEqual(
            AudioLibraryInventory.matching(withDurations, query: "", sort: lengthSort).map(\.duration),
            [1, 2, 3]
        )
        let inNoteSort = AudioLibrarySort(column: .inNote, ascending: false)
        XCTAssertTrue(
            AudioLibraryInventory.matching(items, query: "", sort: inNoteSort).first?.isInNote == true
        )
    }

    func testAudioLibraryFileTypeUsesOnDiskExtension() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("notes-audio-type-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let managed = directory.appendingPathComponent("managed", isDirectory: true)
        try FileManager.default.createDirectory(at: managed, withIntermediateDirectories: true)
        try Data([1]).write(to: managed.appendingPathComponent("uuid-name.m4a"))
        try Data([2]).write(to: managed.appendingPathComponent("tone.wav"))
        let storage = LibraryStorage(
            database: directory.appendingPathComponent("notes.sqlite"),
            managedAudio: managed,
            audioRoots: [managed]
        )
        let renamed = RecordedAudio(
            storagePath: "uuid-name.m4a", fileName: "Shared callback",
            mimeType: "audio/mp4", sizeBytes: 1, uploadedAt: Date()
        ).figureHTML
        let items = try AudioLibraryInventory.items(
            notes: [AudioLibrarySourceNote(id: "1", title: "Host", folderID: nil, bodyHTML: renamed)],
            managedAudio: storage.managedAudio,
            audioRoots: storage.audioRoots
        )
        let shared = try XCTUnwrap(items.first { $0.storagePath == "uuid-name.m4a" })
        XCTAssertEqual(shared.displayName, "Shared callback")
        XCTAssertEqual(shared.fileType, "M4A")
        XCTAssertEqual(items.first { $0.storagePath == "tone.wav" }?.fileType, "WAV")

        let typeSort = AudioLibrarySort(column: .type, ascending: true)
        XCTAssertEqual(
            AudioLibraryInventory.matching(items, query: "", sort: typeSort).map(\.fileType),
            ["M4A", "WAV"]
        )
    }

    func testAudioLibraryListsDistinctNotesForInNotesMenu() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("notes-audio-notes-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let managed = directory.appendingPathComponent("managed", isDirectory: true)
        try FileManager.default.createDirectory(at: managed, withIntermediateDirectories: true)
        try Data([1]).write(to: managed.appendingPathComponent("shared.wav"))
        let storage = LibraryStorage(
            database: directory.appendingPathComponent("notes.sqlite"),
            managedAudio: managed,
            audioRoots: [managed]
        )
        let figure = RecordedAudio(
            storagePath: "shared.wav", fileName: "Shared",
            mimeType: "audio/wav", sizeBytes: 1, uploadedAt: Date()
        ).figureHTML
        let notes = [
            AudioLibrarySourceNote(id: "b", title: "Beta", folderID: "comedy", bodyHTML: figure + figure),
            AudioLibrarySourceNote(id: "a", title: "Alpha", folderID: nil, bodyHTML: figure),
        ]
        let items = try AudioLibraryInventory.items(notes: notes, managedAudio: storage.managedAudio,
            audioRoots: storage.audioRoots)
        let shared = try XCTUnwrap(items.first { $0.storagePath == "shared.wav" })
        XCTAssertEqual(shared.referenceCount, 3)
        XCTAssertEqual(shared.referencedNotes.map(\.id), ["a", "b"])
        XCTAssertEqual(shared.referencedNotes.map(\.title), ["Alpha", "Beta"])
        XCTAssertTrue(shared.isManaged)
    }

    func testEditingAudioReplacesStoragePathAndTranscriptKey() throws {
        let html = #"<figure class="nn-audio-embed" data-nn-storage-path="old.wav" data-nn-file-name="Old" data-nn-mime-type="audio/wav" data-nn-size-bytes="12"></figure><p data-nn-transcript-for="old.wav">Words</p>"#
        let replaced = try XCTUnwrap(ReadingHTML.editingAudio(
            .replace(storagePath: "new.m4a", mimeType: "audio/mp4", sizeBytes: 20),
            at: "old.wav",
            in: html
        ))
        XCTAssertTrue(replaced.contains(#"data-nn-storage-path="new.m4a""#))
        XCTAssertTrue(replaced.contains(#"data-nn-mime-type="audio/mp4""#))
        XCTAssertTrue(replaced.contains(#"data-nn-size-bytes="20""#))
        XCTAssertTrue(replaced.contains(#"data-nn-transcript-for="new.m4a""#))
        XCTAssertFalse(replaced.contains("old.wav"))
    }

    func testAudioLibraryUsesPlaybackRootOrderAndDropsDeletedFiles() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("notes-audio-library-roots-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let managed = directory.appendingPathComponent("managed", isDirectory: true)
        let legacy = directory.appendingPathComponent("legacy", isDirectory: true)
        try FileManager.default.createDirectory(at: managed, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        let preferred = managed.appendingPathComponent("same.wav")
        try Data([1]).write(to: preferred)
        try Data([2]).write(to: legacy.appendingPathComponent("same.wav"))
        let storage = LibraryStorage(
            database: directory.appendingPathComponent("notes.sqlite"),
            managedAudio: managed,
            audioRoots: [managed, legacy]
        )

        let initial = try AudioLibraryInventory.items(noteBodies: [], managedAudio: storage.managedAudio,
            audioRoots: storage.audioRoots)
        XCTAssertEqual(initial.count, 1)
        XCTAssertEqual(initial.first?.fileURL.path, preferred.path)

        try FileManager.default.removeItem(at: preferred)
        let refreshed = try AudioLibraryInventory.items(noteBodies: [], managedAudio: storage.managedAudio,
            audioRoots: storage.audioRoots)
        XCTAssertEqual(refreshed.count, 1)
        XCTAssertEqual(refreshed.first?.fileURL.path, legacy.appendingPathComponent("same.wav").path)
    }

    func testOpeningTextIsTheStartOfTheNote() {
        let html = "<p>One nice <b>thing</b> about living</p><p>More &amp; more</p>"
        XCTAssertEqual(ReadingHTML.opening(in: html), "One nice thing about living More & more")
        XCTAssertEqual(ReadingHTML.opening(in: "<p></p>"), "")
        XCTAssertEqual(ReadingHTML.opening(in: "<p>Tom &#39; Jerry</p>"), "Tom ' Jerry")
        let titled = ReadingHTML.document(
            body: "<p>Sing the song</p>",
            colorScheme: "dark",
            title: "Thursday <Off>",
            dateHeading: "July 31, 2025 at 7:09 PM"
        )
        XCTAssertTrue(titled.contains("data-note-title"))
        XCTAssertTrue(titled.contains("Thursday &lt;Off&gt;"))
        XCTAssertTrue(titled.contains("Sing the song"))
        XCTAssertTrue(titled.contains("note-date"))
        XCTAssertTrue(titled.contains("margin: 0.45rem 0"))
        let date = titled.range(of: "note-date")
        let title = titled.range(of: "data-note-title")
        XCTAssertNotNil(date)
        XCTAssertNotNil(title)
        if let date, let title {
            XCTAssertLessThan(date.lowerBound, title.lowerBound)
        }
    }


    func testAudioMoveMenuListsOtherNotesAndFolderOrder() {
        let folders = [
            Folder(id: "ideas", name: "Ideas", parentID: nil, position: 1, createdAt: ""),
            Folder(id: "bits", name: "Bits", parentID: "ideas", position: 0, createdAt: ""),
            Folder(id: "comedy", name: "Comedy", parentID: nil, position: 0, createdAt: ""),
        ]
        let entries = audioMoveFolderEntries(folders)
        XCTAssertEqual(entries.map(\.name), ["Unfiled", "Comedy", "Ideas", "Bits"])
        XCTAssertEqual(entries.map(\.depth), [0, 0, 0, 1])
        XCTAssertEqual(entries.map(\.id), [nil, "comedy", "ideas", "bits"])

        let notes = [
            NoteSummary(id: "source", title: "Source", createdAtSource: "2026-01-01T00:00:00Z",
                        modifiedAtSource: "", folderID: "comedy"),
            NoteSummary(id: "a", title: "Same", createdAtSource: "2026-01-02T00:00:00Z",
                        modifiedAtSource: "", folderID: "comedy", opening: "First line"),
            NoteSummary(id: "b", title: "Same", createdAtSource: "2026-01-03T00:00:00Z",
                        modifiedAtSource: "", folderID: "comedy"),
            NoteSummary(id: "kept", title: "Kept", createdAtSource: "2026-01-04T00:00:00Z",
                        modifiedAtSource: "", folderID: "comedy"),
            NoteSummary(id: "loose", title: "Loose", createdAtSource: "2026-01-05T00:00:00Z",
                        modifiedAtSource: "", folderID: nil),
        ]
        let comedy = audioMoveNoteEntries(notes, folderID: "comedy", excluding: ["source", "kept"])
        XCTAssertEqual(comedy.map(\.id), ["a", "b"])
        XCTAssertEqual(comedy.map(\.label), [
            "Same — First line (1)",
            "Same — \(NoteCalendar.heading("2026-01-03T00:00:00Z")) (2)",
        ])
        XCTAssertEqual(audioMoveNoteEntries(notes, folderID: nil, excluding: []).map(\.label), ["Loose"])
        XCTAssertTrue(audioMoveNoteEntries(notes, folderID: "bits", excluding: []).isEmpty)
        XCTAssertEqual(
            audioMoveNoteEntries(notes, folderID: "comedy", excluding: "source").map(\.id),
            ["kept", "a", "b"]
        )
    }

    private func makeRoot() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("notes-audio-\(UUID().uuidString)", isDirectory: true)
        let root = directory.appendingPathComponent("root", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
