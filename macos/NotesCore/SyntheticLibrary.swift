#if NOTES_DEV || NOTES_DEV_TESTS
import AVFoundation
import Foundation

extension DevelopmentLibrary {
    /// Installs a fresh fixture atomically. The caller holds the exclusive fixture lock.
    func seed(speechSource: URL, replacingExisting: Bool = false) throws {
        let exists = try fixtureExists()
        if exists {
            guard replacingExisting else {
                throw Self.error("Notes Dev already has a library. Use npm run dev:reset to replace it.")
            }
            try validateFixture()
        }
        let files = FileManager.default
        let stageContainer = directory.appendingPathComponent(".seed-\(UUID().uuidString)", isDirectory: true)
        let stage = DevelopmentLibrary(directory: stageContainer)
        try files.createDirectory(at: stageContainer, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: stageContainer) }
        try stage.populate(speechSource: speechSource)
        _ = try stage.validatedStorage()

        let retired = directory.appendingPathComponent(".retired-\(UUID().uuidString)", isDirectory: true)
        if exists { try files.moveItem(at: root, to: retired) }
        do {
            try files.moveItem(at: stage.root, to: root)
        } catch {
            if exists {
                do { try files.moveItem(at: retired, to: root) } catch {
                    throw Self.error("Notes Dev could not restore the previous fixture. Its files are in \(retired.lastPathComponent).")
                }
            }
            throw error
        }
        if exists { try files.removeItem(at: retired) }
    }

    private func populate(speechSource: URL) throws {
        let files = FileManager.default
        let managed = storage.managedAudio
        let legacy = storage.audioRoots[1]
        try files.createDirectory(at: managed.appendingPathComponent("transcripts"), withIntermediateDirectories: true)
        try files.createDirectory(at: legacy, withIntermediateDirectories: false)
        try Self.marker.write(to: root.appendingPathComponent(Self.markerName), options: .withoutOverwriting)

        let speech = managed.appendingPathComponent("synthetic-speech.wav")
        let unattached = managed.appendingPathComponent("unattached-audio.wav")
        let tone = legacy.appendingPathComponent("synthetic-tone.wav")
        try Self.writeSpeechWAV(from: speechSource, to: speech)
        try files.copyItem(at: speech, to: unattached)
        try Self.writeTone(to: tone)
        let speechBytes = try Data(contentsOf: speech)
        let speechPath = speech.lastPathComponent
        let date = Date()
        try LibraryFixtureSchema.write(LibraryFixtureSchema.baseSQL, to: storage.database)
        let database = try LibraryDatabase.open(file: storage.database)
        let workshop = try database.createFolder(name: "Fixture Workshop")
        let rehearsal = try database.createFolder(name: "Rehearsal", parentID: workshop.id)

        func addNote(_ title: String, html: String, folderID: String) throws {
            let note = try database.createNote(folderID: folderID)
            _ = try database.saveNote(id: note.id, title: title, bodyHTML: html,
                                      createdAtSource: note.createdAtSource)
        }
        try addNote("Formatting and search", html: """
        <p>A <strong>bold setup</strong>, an <em>italic callback</em>, an <u>underlined cue</u>,
        and a <mark data-color="mint">highlighted punchline</mark>. Search for <strong>lighthouse</strong>.</p>
        <h2>Rehearsal checklist</h2>
        <ul data-type="taskList"><li data-type="taskItem" data-checked="true"><p>Write setup</p></li>
        <li data-type="taskItem" data-checked="false"><p>Check timing</p></li></ul>
        <table><tbody><tr><th><p>Bit</p></th><th><p>Time</p></th></tr>
        <tr><td><p>Opener</p></td><td><p>30 seconds</p></td></tr></tbody></table>
        """, folderID: workshop.id)

        func figure(path: String, name: String, bytes: Int) -> String {
            RecordedAudio(storagePath: path, fileName: name, mimeType: "audio/wav",
                          sizeBytes: bytes, uploadedAt: date).figureHTML
        }

        try addNote("Synthetic speech and transcript", html: figure(
            path: speechPath, name: "Synthetic speech.wav", bytes: speechBytes.count
        ), folderID: rehearsal.id)
        try addNote("Legacy tone and missing clip", html: figure(
            path: "fixture/export/\(tone.lastPathComponent)", name: "Legacy tone.wav", bytes: try Data(contentsOf: tone).count
        ) + figure(path: "fixture/export/missing.wav", name: "Missing audio.wav", bytes: 0), folderID: rehearsal.id)
        try addNote("", html: "<p></p>", folderID: LibraryDatabase.comedyFolderID)
        try installSpeechFixtures(knownSpeech: speechBytes, database: database, folderID: rehearsal.id)
        try installReviewNotes(in: database, referenceDate: date)
    }

    /// Adds the note-list review cases once without replacing an existing note.
    func prepareReviewNotes(referenceDate: Date = Date()) throws {
        let database = try LibraryDatabase.open(file: validatedStorage().database)
        try installReviewNotes(in: database, referenceDate: referenceDate)
    }

    private func installReviewNotes(in database: LibraryDatabase, referenceDate: Date) throws {
        try database.transaction {
            if try !database.query("SELECT value FROM app_meta WHERE key = 'synthetic_list_review_v1'").isEmpty {
                return
            }

            let titles = [
                "Lighthouse opening", "Market rehearsal", "Train station callback", "A deliberately long title for checking note-list truncation at narrow widths",
                "Late bus", "Quiet audience", "Second pass", "Rainy afternoon", "New closing", "Dress rehearsal",
                "Studio notes", "Weekend review", "Evening rehearsal", "Sound check", "First draft"
            ]
            let snapshot = try database.loadLibrarySnapshot()
            guard snapshot.notes.count + titles.count + 1 <= 24 else {
                throw Self.error("These review cases would exceed 24 notes. Seed a fresh named Dev fixture to preserve this library.")
            }

            let calendar = Calendar.current
            for (title, age) in titles.map({ ($0, -7) }) + [("Archive singleton", -400)] {
                let date = calendar.date(byAdding: .day, value: age, to: referenceDate) ?? referenceDate
                let timestamp = LibraryDatabase.timestamp(date, timeZone: calendar.timeZone)
                let note = try database.createNote(folderID: LibraryDatabase.comedyFolderID)
                _ = try database.saveNote(
                    id: note.id, title: title, bodyHTML: "<p>Synthetic note-list review sample.</p>",
                    createdAtSource: timestamp
                )
                _ = try database.execute(
                    "UPDATE notes SET modified_at_source = ?1 WHERE id = ?2",
                    [.text(timestamp), .text(note.id)]
                )
            }
            _ = try database.execute("INSERT INTO app_meta (key, value) VALUES ('synthetic_list_review_v1', '1')")
        }
    }

    /// Updates only the bundled speech fixtures. The caller holds the exclusive fixture lock.
    func updateSpeechFixtures(speechSource: URL) throws {
        let storage = try validatedStorage()
        let database = try LibraryDatabase.open(file: storage.database)
        let staged = directory.appendingPathComponent(".speech-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: staged) }
        try Self.writeSpeechWAV(from: speechSource, to: staged)
        let folder = try database.folders().first { $0.name == "Rehearsal" }
        try installSpeechFixtures(knownSpeech: Data(contentsOf: staged), database: database, folderID: folder?.id)
    }

    private func hasSpeechFixtureUpdate(in database: LibraryDatabase) throws -> Bool {
        try !database.query("SELECT value FROM app_meta WHERE key = 'synthetic_speech_reference_v2'").isEmpty
    }

    private func installSpeechFixtures(knownSpeech: Data, database: LibraryDatabase, folderID: String?) throws {
        let managed = storage.managedAudio
        let speechPath = "synthetic-speech.wav"
        let referenceURL = managed.appendingPathComponent(speechPath)
        let existingReference = try? Data(contentsOf: referenceURL)
        let referenceHash = existingReference.map(AudioTranscript.sourceHash(of:))
        let files = FileManager.default
        guard let sidecar = TranscriptStorage.url(forStoragePath: speechPath, in: managed) else {
            throw Self.error("The synthetic transcript destination is invalid.")
        }
        let previous = referenceHash.flatMap {
            TranscriptStorage.transcript(forStoragePath: speechPath, sourceHash: $0, in: managed)
        }
        let isSeededSample = previous?.engine == "Synthetic fixture"
            && previous?.segments == Self.originalSpeechSample
        if let referenceHash,
           isSeededSample || (existingReference == knownSpeech && !files.fileExists(atPath: sidecar.path)) {
            let transcript = AudioTranscript(
                storagePath: speechPath, sourceHash: referenceHash, localeIdentifier: "en-US",
                engine: "Synthetic fixture", createdAt: Date(), segments: Self.referenceSpeech
            )
            try TranscriptStorage.save(transcript, in: managed)
        }

        guard try !hasSpeechFixtureUpdate(in: database) else { return }

        let uncachedPath = "synthetic-speech-uncached.wav"
        let uncachedURL = managed.appendingPathComponent(uncachedPath)
        if files.fileExists(atPath: uncachedURL.path) {
            guard try Data(contentsOf: uncachedURL) == knownSpeech else {
                throw Self.error("Notes Dev refused to overwrite an existing uncached audio file.")
            }
        } else {
            let staged = directory.appendingPathComponent(".uncached-\(UUID().uuidString).wav")
            defer { try? files.removeItem(at: staged) }
            try knownSpeech.write(to: staged, options: .withoutOverwriting)
            try files.moveItem(at: staged, to: uncachedURL)
        }

        let attachment = RecordedAudio(
            storagePath: uncachedPath, fileName: "Synthetic speech (no transcript).wav", mimeType: "audio/wav",
            sizeBytes: knownSpeech.count, uploadedAt: Date()
        )
        try database.transaction {
            let note = try database.createNote(folderID: folderID)
            _ = try database.saveNote(id: note.id, title: "Synthetic speech without transcript",
                                      bodyHTML: attachment.figureHTML, createdAtSource: note.createdAtSource)
            _ = try database.execute("INSERT INTO app_meta (key, value) VALUES ('synthetic_speech_reference_v2', '1')")
        }
    }

    private static let originalSpeechSample = [
        TranscriptSegment(start: 0, duration: 3, text: "This is a synthetic recording for Notes Dev."),
        TranscriptSegment(start: 3, duration: 4, text: "The contents are invented and contain no personal information."),
    ]

    /// The original synthesis script aligned to sentence pauses in the bundled audio.
    static let referenceSpeech: [TranscriptSegment] = [
        TranscriptSegment(start: 0, duration: 2.49, text: "This is a synthetic recording for Notes Dev."),
        TranscriptSegment(start: 2.79, duration: 3.56, text: "The contents are invented and contain no personal information."),
        TranscriptSegment(start: 6.62, duration: 6.23, text: "The microphone check begins with a short story about a comic who orders a cup of coffee before an open mic."),
        TranscriptSegment(start: 13.14, duration: 2.78, text: "The barista asks whether the coffee should be strong."),
        TranscriptSegment(start: 16.20, duration: 4.37, text: "The comic says, only if it can carry the first three minutes of my set."),
        TranscriptSegment(start: 20.85, duration: 1.71, text: "The room is quiet for a moment."),
        TranscriptSegment(start: 22.84, duration: 2.41, text: "Then someone at the back asks for a refill."),
        TranscriptSegment(start: 25.52, duration: 2.03, text: "That is the end of the first example."),
        TranscriptSegment(start: 27.82, duration: 5.28, text: "The second example is a plain sentence for checking speech recognition and time ranges."),
        TranscriptSegment(start: 33.39, duration: 2.32, text: "Three blue chairs sit beside a green door."),
        TranscriptSegment(start: 35.98, duration: 2.49, text: "The last word in this recording is lighthouse."),
    ]

    private static func writeSpeechWAV(from source: URL, to destination: URL) throws {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: 16,
        ]
        let output = try AVAudioFile(forWriting: destination, settings: settings,
                                     commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        guard input.length > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else {
            throw error("The bundled synthetic speech fixture is empty or unreadable.")
        }
        while input.framePosition < input.length {
            try input.read(into: buffer)
            if buffer.frameLength == 0 { break }
            try output.write(from: buffer)
        }
    }

    private static func writeTone(to destination: URL) throws {
        let sampleRate = 16_000.0
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000),
              let samples = buffer.floatChannelData?[0] else {
            throw error("Cannot create a synthetic audio buffer.")
        }
        let output = try AVAudioFile(forWriting: destination, settings: format.settings)
        buffer.frameLength = buffer.frameCapacity
        for second in 0..<18 {
            let frequency: Float = second.isMultiple(of: 2) ? 440 : 660
            for frame in 0..<Int(buffer.frameLength) {
                let envelope = min(1, Float(frame) / 400, Float(Int(buffer.frameLength) - frame) / 400)
                samples[frame] = envelope * 0.12 * sin(2 * .pi * frequency * Float(frame) / Float(sampleRate))
            }
            try output.write(from: buffer)
        }
    }
}
#endif
