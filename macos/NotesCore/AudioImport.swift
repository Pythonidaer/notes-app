import AVFoundation
import AudioToolbox
import Darwin
import Foundation

enum AudioImport {
    struct Failure: Identifiable, Sendable {
        let id = UUID()
        let fileName: String
        let reason: String
    }

    struct Result: Sendable {
        var importedCount = 0
        var failures: [Failure] = []
        var saveError: String?
    }

    /// Copies and validates one source at a time, then saves the ordered figures as a single note update.
    @MainActor
    static func run(
        sources: [URL],
        into noteID: String,
        managedAudio: URL,
        save: (String, String) throws -> Void
    ) async throws -> Result {
        let worker = Task.detached(priority: .userInitiated) {
            try prepare(sources, in: managedAudio)
        }
        let prepared = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
        do {
            try Task.checkCancellation()
            if !prepared.audio.isEmpty {
                try save(prepared.audio.map(\.figureHTML).joined(), noteID)
            }
            return Result(importedCount: prepared.audio.count, failures: prepared.failures)
        } catch {
            let cleanup = Task.detached(priority: .utility) { remove(prepared.audio, from: managedAudio) }
            await cleanup.value
            if error is CancellationError { throw error }
            return Result(failures: prepared.failures, saveError: "Couldn’t save the import. \(error.localizedDescription)")
        }
    }

    private static func prepare(
        _ sources: [URL], in root: URL
    ) throws -> (audio: [RecordedAudio], failures: [Failure]) {
        try Task.checkCancellation()
        let staging = root.appendingPathComponent(".audio-import-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: staging) }
        var audio: [RecordedAudio] = []
        var failures: [Failure] = []
        do {
            for source in sources {
                try Task.checkCancellation()
                do {
                    audio.append(try importFile(at: source, staging: staging, destination: root))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    failures.append(Failure(fileName: source.lastPathComponent, reason: error.localizedDescription))
                }
            }
            try Task.checkCancellation()
            return (audio, failures)
        } catch {
            remove(audio, from: root)
            throw error
        }
    }

    private static func importFile(at source: URL, staging: URL, destination: URL) throws -> RecordedAudio {
        let copy = staging.appendingPathComponent("source")
        defer { try? FileManager.default.removeItem(at: copy) }
        let bytes = try copyAudio(from: source, to: copy)

        let format = try formatOfAudio(at: copy)
        let name = "\(UUID().uuidString.lowercased()).\(format.fileExtension)"
        let playableCopy = staging.appendingPathComponent(name)
        try FileManager.default.moveItem(at: copy, to: playableCopy)
        defer { try? FileManager.default.removeItem(at: playableCopy) }
        try validateDecoding(at: playableCopy)
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: playableCopy, to: destination.appendingPathComponent(name))
        return RecordedAudio(
            storagePath: name, fileName: source.lastPathComponent, mimeType: format.mimeType,
            sizeBytes: bytes, uploadedAt: Date()
        )
    }

    private static func copyAudio(from source: URL, to destination: URL) throws -> Int {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let descriptor = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            let reason = POSIXErrorCode(rawValue: errno).map { POSIXError($0).localizedDescription }
            throw LibraryError.message("Couldn’t open the source file. \(reason ?? "Read failed.")")
        }
        let input = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else {
            throw LibraryError.message("Choose a nonempty regular audio file.")
        }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw LibraryError.message("Couldn’t create a copy in managed audio storage.")
        }
        let output = try FileHandle(forWritingTo: destination)
        var bytes = 0
        while true {
            try Task.checkCancellation()
            guard let chunk = try input.read(upToCount: 1_048_576), !chunk.isEmpty else { break }
            try output.write(contentsOf: chunk)
            bytes += chunk.count
        }
        try output.close()
        guard bytes == info.st_size else {
            throw LibraryError.message("The source size changed during copying.")
        }
        return bytes
    }

    private static func formatOfAudio(at url: URL) throws -> (fileExtension: String, mimeType: String) {
        var file: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &file) == noErr, let file else {
            throw LibraryError.message("Couldn’t read this as audio. Supported formats are M4A, WAV, and MP3.")
        }
        defer { AudioFileClose(file) }
        var type: AudioFileTypeID = 0
        var size = UInt32(MemoryLayout<AudioFileTypeID>.size)
        guard AudioFileGetProperty(file, kAudioFilePropertyFileFormat, &size, &type) == noErr else {
            throw LibraryError.message("Couldn’t identify the audio format.")
        }
        switch type {
        case kAudioFileM4AType, kAudioFileMPEG4Type: return ("m4a", "audio/mp4")
        case kAudioFileWAVEType, kAudioFileRF64Type: return ("wav", "audio/wav")
        case kAudioFileMP3Type: return ("mp3", "audio/mpeg")
        default: throw LibraryError.message("Unsupported audio format. Choose M4A, WAV, or MP3.")
        }
    }

    private static func validateDecoding(at url: URL) throws {
        do {
            let audio = try AVAudioFile(forReading: url)
            guard audio.length > 0,
                  let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 8_192)
            else { throw LibraryError.message("The file contains no decodable audio.") }
            while audio.framePosition < audio.length {
                try Task.checkCancellation()
                try audio.read(into: buffer)
                guard buffer.frameLength > 0 else {
                    throw LibraryError.message("The audio ended before the expected duration.")
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LibraryError.message("Couldn’t decode the audio. \(error.localizedDescription)")
        }
    }

    private static func remove(_ audio: [RecordedAudio], from root: URL) {
        for attachment in audio {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(attachment.storagePath))
        }
    }
}
