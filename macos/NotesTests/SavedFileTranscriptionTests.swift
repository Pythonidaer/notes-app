#if NOTES_DEV_TESTS
import AppKit
import AVFoundation
import SwiftUI
import XCTest

final class SavedFileTranscriptionTests: XCTestCase {
    func testTimedWordsRequireCompleteUnambiguousIntervals() throws {
        let text = "  👋 Don’t, cafe\u{301}! two words split.  "
        func span(_ substring: String, start: Double, duration: Double) -> TranscriptTimedSpan {
            let range = (text as NSString).range(of: substring)
            return TranscriptTimedSpan(textOffset: range.location, textLength: range.length,
                                       start: start, duration: duration)
        }
        let result = FinalizedSpeechPassages.Passage(
            start: 0, duration: 7, text: text, isFinal: true,
            timedSpans: [
                span("  👋 ", start: 0, duration: 0.1),
                span("Don’t,", start: 0.2, duration: 0.08),
                span("cafe\u{301}!", start: 1, duration: 1),
                span("two words", start: 1.5, duration: 2),
                span("spl", start: 4, duration: 1),
                span("it.  ", start: 5, duration: 1)
            ]
        )
        let passage = try XCTUnwrap(result.segment())
        XCTAssertEqual(passage.text, "👋 Don’t, cafe\u{301}! two words split.")
        XCTAssertEqual(passage.timedSpans?.first?.textOffset, 0)
        XCTAssertNil(TranscriptTimedSpan(textOffset: 1, textLength: 1, start: 0, duration: 1)
            .textRange(in: passage.text))
        let timing = TranscriptWordTiming(segments: [passage], locale: Locale(identifier: "en_US"))
        func word(at time: TimeInterval) -> String? {
            timing.word(at: time).map { (passage.text as NSString).substring(with: $0.range) }
        }
        XCTAssertNil(word(at: 0.19))
        XCTAssertEqual(word(at: 0.21), "Don’t")
        XCTAssertNil(word(at: 0.29))
        XCTAssertEqual(word(at: 1.1), "cafe\u{301}")
        XCTAssertNil(word(at: 1.6))
        XCTAssertNil(word(at: 2.2))
        XCTAssertNil(word(at: 4.2))
        XCTAssertNil(word(at: 5.2))
        XCTAssertNil(word(at: 7))
    }

    func testOptionalTimingPreservesPassageAndRoundTrips() throws {
        let oldJSON = Data(#"{"start":0,"duration":2,"text":"Hello!"}"#.utf8)
        let malformedJSON = Data(#"{"start":0,"duration":2,"text":"Hello!","timedSpans":"broken"}"#.utf8)
        let decoder = JSONDecoder()
        let old = try decoder.decode(TranscriptSegment.self, from: oldJSON)
        XCTAssertEqual(try decoder.decode(TranscriptSegment.self, from: malformedJSON), old)
        XCTAssertTrue(old.isUsable)
        XCTAssertNil(TranscriptWordTiming(segments: [old], locale: .current).word(at: 1))

        var new = old
        new.timedSpans = [
            .init(textOffset: 0, textLength: 6, start: 0.5, duration: 0.25),
            .init(textOffset: Int.max, textLength: 2, start: 0.5, duration: 1),
            .init(textOffset: 0, textLength: 5, start: 0.25, duration: 3)
        ]
        let reopened = try decoder.decode(TranscriptSegment.self, from: JSONEncoder().encode(new))
        XCTAssertEqual(reopened, new)
        let timing = TranscriptWordTiming(segments: [reopened], locale: Locale(identifier: "en_US"))
        XCTAssertEqual(timing.word(at: 0.5)?.range, NSRange(location: 0, length: 5))
        XCTAssertNil(timing.word(at: 0.75))
    }

    func testSharedPolicySelectsModernWithResolvedLocale() async throws {
        let resolvedLocale = Locale(identifier: "en_US")
        let engine = try await FileTranscriptionEngine.selected(
            isModernAvailable: { true }, resolveModernLocale: { resolvedLocale }
        )
        XCTAssertEqual(engine, .modern(resolvedLocale))
    }

    func testCanceledSelectionStopsBeforeCheckingCapabilities() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await FileTranscriptionEngine.selected(
                isModernAvailable: {
                    XCTFail("A canceled selection should skip the capability check")
                    return true
                },
                resolveModernLocale: {
                    XCTFail("A canceled selection should skip locale resolution")
                    return nil
                }
            )
        }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testUnavailableModernDeviceSkipsLocaleResolution() async throws {
        let selected = try await FileTranscriptionEngine.selected(
            isModernAvailable: { false },
            resolveModernLocale: {
                XCTFail("An unavailable device should skip locale resolution")
                return nil
            }
        )
        XCTAssertEqual(selected, .legacy)
    }

    func testUnsupportedModernLocaleSelectsLegacy() async throws {
        let selected = try await FileTranscriptionEngine.selected(
            isModernAvailable: { true }, resolveModernLocale: { nil }
        )
        XCTAssertEqual(selected, .legacy)
    }

    func testModelInstallationAndReadinessAreChecked() async throws {
        var state = ModernSpeechAssets.Readiness.needsInstallation
        var installations = 0
        try await ModernSpeechAssets.prepare {
            state
        } install: {
            installations += 1
            state = .installed
        }
        try await ModernSpeechAssets.prepare {
            state
        } install: {
            XCTFail("An installed model should be reused")
        }
        XCTAssertEqual(installations, 1)

        for state in [ModernSpeechAssets.Readiness.unavailable, .needsInstallation] {
            do {
                try await ModernSpeechAssets.prepare {
                    state
                } install: {
                    XCTAssertEqual(state, .needsInstallation)
                }
                XCTFail("An unavailable model should stop file recognition")
            } catch SavedFileTranscription.Failure.modelUnavailable {}
        }
    }

    func testCollectDrainsStreamAndMapsFinalizedPassagesByTime() async throws {
        typealias Passage = FinalizedSpeechPassages.Passage
        let (results, writer) = AsyncThrowingStream<Passage, any Error>.makeStream()
        writer.yield(.init(start: 3, duration: 1, text: "later", isFinal: true))
        writer.yield(.init(start: 0, duration: 2, text: "provisional", isFinal: false))
        writer.yield(.init(start: 0, duration: 2, text: "final", isFinal: true))
        writer.yield(.init(start: 3, duration: 1, text: "later", isFinal: true))
        writer.yield(.init(start: 4, duration: 1, text: " \n", isFinal: true))

        let segments = try await FinalizedSpeechPassages.collect(
            from: results, passage: { $0 },
            analyzeAndFinish: {
                writer.yield(.init(start: 5, duration: 0, text: "ending", isFinal: true))
                writer.finish()
            },
            cancel: { writer.finish(throwing: CancellationError()) }
        )
        XCTAssertEqual(segments.map(\.text), ["final", "later", "ending"])
        XCTAssertEqual(segments.map(\.start), [0, 3, 5])
        XCTAssertEqual(segments.map(\.duration), [2, 1, 0])
    }

    func testCancellingAnalysisCancelsStreamWithoutPublishingPassages() async throws {
        typealias Passage = FinalizedSpeechPassages.Passage
        let (results, writer) = AsyncThrowingStream<Passage, any Error>.makeStream()
        let (started, start) = AsyncStream<Void>.makeStream()
        let (cancelled, cancel) = AsyncStream<Void>.makeStream()
        writer.yield(.init(start: 0, duration: 2, text: "already finalized", isFinal: true))
        let task = Task {
            try await FinalizedSpeechPassages.collect(
                from: results, passage: { $0 },
                analyzeAndFinish: {
                    start.yield(())
                    start.finish()
                    try await Task.sleep(for: .seconds(30))
                },
                cancel: {
                    cancel.yield(())
                    cancel.finish()
                    writer.finish(throwing: CancellationError())
                }
            )
        }
        var startIterator = started.makeAsyncIterator()
        _ = await startIterator.next()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancellation should discard the accumulated results")
        } catch is CancellationError {}
        var cancelIterator = cancelled.makeAsyncIterator()
        let cancellation: Void? = await cancelIterator.next()
        XCTAssertNotNil(cancellation)
    }

    func testStreamErrorDoesNotReturnAlreadyFinalizedPassages() async throws {
        typealias Passage = FinalizedSpeechPassages.Passage
        let (results, writer) = AsyncThrowingStream<Passage, any Error>.makeStream()
        writer.yield(.init(start: 0, duration: 1, text: "incomplete file", isFinal: true))
        writer.finish(throwing: CocoaError(.fileReadCorruptFile))
        do {
            _ = try await FinalizedSpeechPassages.collect(
                from: results, passage: { $0 }, analyzeAndFinish: {}, cancel: {}
            )
            XCTFail("A stream error should prevent a completed transcript")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileReadCorruptFile)
        }
    }

    func testAudioInputFlushesLastFramesAtEndOfFile() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Modern analyzer input requires macOS 26.") }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let sourceFormat = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1))
        let sourceFrames: AVAudioFrameCount = 22_050
        do {
            let writer = try AVAudioFile(forWriting: url, settings: sourceFormat.settings)
            let samples = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: sourceFrames))
            samples.frameLength = sourceFrames
            let channel = try XCTUnwrap(samples.floatChannelData?[0])
            for i in 0..<Int(sourceFrames) { channel[i] = Float(sin(Double(i) * 0.1)) }
            try writer.write(from: samples)
        }
        let convertedFormat = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                                          channels: 1, interleaved: true))
        for (format, expectedFrames) in [(sourceFormat, 22_050), (convertedFormat, 16_000)] {
            let input = try AnalysisAudioInput(file: AVAudioFile(forReading: url), format: format)
            var frames = 0
            while let chunk = try await input.next() {
                XCTAssertEqual(chunk.buffer.format, format)
                frames += Int(chunk.buffer.frameLength)
            }
            XCTAssertEqual(frames, expectedFrames)
            let exhausted = try await input.next()
            XCTAssertNil(exhausted)
        }
    }

    func testPrematureZeroFrameReadFailsWithoutCompletingTranscript() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Modern analyzer input requires macOS 26.") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("fixture.wav")
        let sourceFormat = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1))
        let convertedFormat = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                                         channels: 1, interleaved: true))
        do {
            let file = try AVAudioFile(forWriting: url, settings: sourceFormat.settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: 22_050))
            buffer.frameLength = 22_050
            let samples = try XCTUnwrap(buffer.floatChannelData?[0])
            for index in 0..<22_050 { samples[index] = 0 }
            try file.write(from: buffer)
        }
        let sidecar = try XCTUnwrap(TranscriptStorage.url(forStoragePath: url.lastPathComponent, in: root))
        for format in [sourceFormat, convertedFormat] {
            let input = try AnalysisAudioInput(file: AVAudioFile(forReading: url), format: format) { file, buffer, count in
                if file.framePosition < 8_192 {
                    try file.read(into: buffer, frameCount: count)
                } else {
                    XCTAssertLessThan(file.framePosition, file.length)
                    buffer.frameLength = 0
                }
            }
            do {
                let transcript = try await SavedFileTranscription.transcript(
                    fileAt: url, storagePath: url.lastPathComponent, cacheRoot: root
                ) { _ in
                    while let _ = try await input.next() {}
                    let fixture = self.fixtureTranscript()
                    return .init(engine: fixture.engine, localeIdentifier: fixture.localeIdentifier, segments: fixture.segments)
                }
                _ = try TranscriptStorage.saveIfNeeded(transcript, in: root)
                XCTFail("A decoder stall must not become a completed transcript")
            } catch let error as CocoaError {
                XCTAssertEqual(error.code, .fileReadCorruptFile)
            }
            let duration = await input.emittedDuration
            XCTAssertGreaterThan(duration, 0)
            XCTAssertFalse(FileManager.default.fileExists(atPath: sidecar.path))
        }
    }

    func testTruncatedWaveFailsEvenWhenDecoderReportsShorterLength() throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Modern analyzer input requires macOS 26.") }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        // A standard PCM header declaring 16 samples, with only eight samples present.
        var wav = Data([
            0x52, 0x49, 0x46, 0x46, 68, 0, 0, 0, 0x57, 0x41, 0x56, 0x45,
            0x66, 0x6d, 0x74, 0x20, 16, 0, 0, 0, 1, 0, 1, 0,
            0x80, 0x3e, 0, 0, 0, 0x7d, 0, 0, 2, 0, 16, 0,
            0x64, 0x61, 0x74, 0x61, 32, 0, 0, 0
        ])
        wav.append(Data(repeating: 0, count: 16))
        try wav.write(to: url)
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.length, 8)
        XCTAssertThrowsError(try AnalysisAudioInput(file: file, format: file.processingFormat)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadCorruptFile)
        }

        // Shortening the outer RIFF size does not repair the truncated inner data chunk.
        wav[4] = 52
        try wav.write(to: url, options: .atomic)
        let shorterContainer = try AVAudioFile(forReading: url)
        XCTAssertThrowsError(try AnalysisAudioInput(file: shorterContainer, format: shorterContainer.processingFormat)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadCorruptFile)
        }
    }

    func testFinalizedPassageBoundsAllowSilenceAndOneSampleOfRounding() throws {
        let sampleRate = 16_000.0
        let trailingSilence = TranscriptSegment(start: 0, duration: 7, text: "trailing silence")
        let roundedEnd = TranscriptSegment(start: 9, duration: 1 + 0.5 / sampleRate, text: "near the end")
        let outOfBounds = TranscriptSegment(start: 9, duration: 1 + 2 / sampleRate, text: "outside the input")
        XCTAssertNoThrow(try FinalizedSpeechPassages.validate([trailingSilence], analyzedDuration: 10, sampleRate: sampleRate))
        XCTAssertNoThrow(try FinalizedSpeechPassages.validate([roundedEnd], analyzedDuration: 10, sampleRate: sampleRate))
        XCTAssertThrowsError(try FinalizedSpeechPassages.validate(
            [trailingSilence, outOfBounds], analyzedDuration: 10, sampleRate: sampleRate
        )) { error in
            guard case SavedFileTranscription.Failure.invalidPassageTiming = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testMalformedFinalizedTimingFailsEvenWithOtherUsableText() async throws {
        typealias Passage = FinalizedSpeechPassages.Passage
        let (results, writer) = AsyncThrowingStream<Passage, any Error>.makeStream()
        writer.yield(.init(start: 0, duration: 1, text: "valid", isFinal: true))
        writer.yield(.init(start: .nan, duration: 1, text: "invalid", isFinal: true))
        writer.finish()
        do {
            _ = try await FinalizedSpeechPassages.collect(
                from: results, passage: { $0 }, analyzeAndFinish: {}, cancel: {}
            )
            XCTFail("Invalid timing cannot silently discard a finalized passage")
        } catch SavedFileTranscription.Failure.invalidPassageTiming {}
    }

    func testDistinctPassagesWithSameStartHaveDistinctSidebarRows() async throws {
        typealias Passage = FinalizedSpeechPassages.Passage
        let (results, writer) = AsyncThrowingStream<Passage, any Error>.makeStream()
        writer.yield(.init(start: 2, duration: 1, text: "first", isFinal: true))
        writer.yield(.init(start: 2, duration: 2, text: "second", isFinal: true))
        writer.finish()
        var transcript = fixtureTranscript()
        transcript.segments = try await FinalizedSpeechPassages.collect(
            from: results, passage: { $0 }, analyzeAndFinish: {}, cancel: {}
        )
        XCTAssertEqual(transcript.sidebarRows.map(\.segment.start), [2, 2])
        XCTAssertEqual(transcript.sidebarRows.map(\.segment.text), ["first", "second"])
        XCTAssertEqual(Set(transcript.sidebarRows.map(\.id)).count, 2)
    }

    func testSourceReplacementDuringRecognitionPreservesPriorSidecarBytes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("fixture.wav")
        let input = Data("source at recognition start".utf8)
        try input.write(to: source)
        var previous = fixtureTranscript()
        previous.sourceHash = AudioTranscript.sourceHash(of: Data("previous source version".utf8))
        try TranscriptStorage.save(previous, in: root)
        let url = try XCTUnwrap(TranscriptStorage.url(forStoragePath: previous.storagePath, in: root))
        let before = try Data(contentsOf: url)
        do {
            let transcript = try await SavedFileTranscription.transcript(
                fileAt: source, storagePath: previous.storagePath, cacheRoot: root
            ) { file in
                XCTAssertEqual(try Data(contentsOf: file), input)
                try Data("replacement while recognition is active".utf8).write(to: file, options: .atomic)
                return .init(engine: previous.engine, localeIdentifier: previous.localeIdentifier, segments: previous.segments)
            }
            _ = try TranscriptStorage.saveIfNeeded(transcript, in: root)
            XCTFail("Recognition output must not be saved after replacing its source")
        } catch SavedFileTranscription.Failure.sourceChanged {}
        XCTAssertEqual(try Data(contentsOf: url), before)
        let replacementHash = AudioTranscript.sourceHash(of: try Data(contentsOf: source))
        XCTAssertNil(TranscriptStorage.transcript(forStoragePath: previous.storagePath, sourceHash: replacementHash, in: root))
    }

    func testOriginalHashAndMatchingSidecarsSurviveBackendChanges() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = Data("original fixture audio".utf8)
        let source = root.appendingPathComponent("speech.wav")
        try original.write(to: source)
        let result = SavedFileTranscription.Recognition(
            engine: "modern fixture", localeIdentifier: "en_US",
            segments: [.init(start: 0, duration: 2, text: "invented words")]
        )
        let transcript = try await SavedFileTranscription.transcript(
            fileAt: source, storagePath: source.lastPathComponent, cacheRoot: root
        ) { input in
            XCTAssertEqual(input, source)
            return result
        }
        XCTAssertEqual(transcript.sourceHash, AudioTranscript.sourceHash(of: original))
        XCTAssertEqual(transcript.engine, result.engine)
        XCTAssertEqual(transcript.localeIdentifier, result.localeIdentifier)
        XCTAssertEqual(try TranscriptStorage.saveIfNeeded(transcript, in: root), transcript)

        let reopened = try await SavedFileTranscription.transcript(
            fileAt: source, storagePath: source.lastPathComponent, cacheRoot: root
        ) { _ in
            XCTFail("A compatible sidecar should bypass engine selection")
            return result
        }
        XCTAssertEqual(reopened.sourceHash, transcript.sourceHash)
        XCTAssertEqual(reopened.segments, transcript.segments)
        var otherEngine = transcript
        otherEngine.engine = "legacy fixture"
        XCTAssertEqual(try TranscriptStorage.saveIfNeeded(otherEngine, in: root), reopened)

        try Data("different bytes".utf8).write(to: source)
        do {
            _ = try await SavedFileTranscription.transcript(
                fileAt: source, storagePath: source.lastPathComponent, cacheRoot: root
            ) { _ in
                .init(engine: result.engine, localeIdentifier: result.localeIdentifier, segments: [])
            }
            XCTFail("An empty final result should fail without overwriting the previous sidecar")
        } catch SavedFileTranscription.Failure.emptyFinalResult {}
        XCTAssertNotNil(TranscriptStorage.transcript(
            forStoragePath: source.lastPathComponent, sourceHash: transcript.sourceHash, in: root
        ))
    }

    @MainActor
    func testOwningWindowCloseCancelsLateBackendWithoutPublishing() async throws {
        let request = SavedFileTranscriptRequest()
        let pending = PendingTranscript()
        let task = request.start {
            await pending.result()
        } completion: { _ in
            XCTFail("Closing the window must prevent publication and persistence")
        }
        await pending.waitUntilStarted()

        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let appeared = expectation(description: "Owner is hosted")
        let tornDown = expectation(description: "Owner invoked cancellation")
        tornDown.assertForOverFulfill = false
        window.contentViewController = NSHostingController(rootView:
            Color.clear.onAppear { appeared.fulfill() }
                .cancelSavedFileTranscription(onClosing: window) {
                    request.cancel()
                    tornDown.fulfill()
                }
        )
        window.orderFront(nil)
        await fulfillment(of: [appeared], timeout: 3)
        window.close()
        await fulfillment(of: [tornDown], timeout: 3)
        XCTAssertTrue(task.isCancelled)
        pending.returnResult(fixtureTranscript())
        await task.value
        window.contentViewController = nil
    }

    @MainActor
    func testSupersededRequestCannotPublishOrClearNewerRequest() async {
        let request = SavedFileTranscriptRequest()
        let first = PendingTranscript()
        let second = PendingTranscript()
        let old = request.start {
            await first.result()
        } completion: { _ in
            XCTFail("A superseded request cannot publish or reset the sidebar")
        }
        await first.waitUntilStarted()
        var delivered: AudioTranscript?
        let new = request.start {
            await second.result()
        } completion: { delivered = try? $0.get() }
        await second.waitUntilStarted()
        let expected = fixtureTranscript()
        first.returnResult(expected)
        await old.value
        XCTAssertNil(delivered)
        second.returnResult(expected)
        await new.value
        XCTAssertEqual(delivered, expected)
    }

    @MainActor
    func testCancellationDuringModelPreparationDiscardsLatePreparationCompletion() async {
        let pending = PendingTranscript()
        let request = SavedFileTranscriptRequest()
        let task = request.start {
            try await ModernSpeechAssets.prepare {
                .needsInstallation
            } install: {
                _ = await pending.result()
            }
            XCTFail("A cancelled installation must not progress to analysis")
            return self.fixtureTranscript()
        } completion: { _ in
            XCTFail("A cancelled request cannot publish")
        }
        await pending.waitUntilStarted()
        request.cancel()
        pending.returnResult(fixtureTranscript())
        await task.value
    }

    func testCancellationDuringFinalizationDiscardsAlreadyFinalizedText() async throws {
        typealias Passage = FinalizedSpeechPassages.Passage
        let (results, writer) = AsyncThrowingStream<Passage, any Error>.makeStream()
        let pending = await PendingTranscript()
        writer.yield(.init(start: 0, duration: 1, text: "already final", isFinal: true))
        let task = Task {
            try await FinalizedSpeechPassages.collect(
                from: results, passage: { $0 },
                analyzeAndFinish: {
                    _ = await pending.result()
                    writer.finish()
                },
                cancel: { writer.finish(throwing: CancellationError()) }
            )
        }
        await pending.waitUntilStarted()
        task.cancel()
        await pending.returnResult(fixtureTranscript())
        do {
            _ = try await task.value
            XCTFail("The buffered final passage is not a completed transcript")
        } catch is CancellationError {}
    }

    func testSaveFailureRetainsCompletedTranscriptForSaveOnlyRetry() {
        let completed = fixtureTranscript()
        let failed = SavedFileTranscriptPersistence(completed) { _ in
            throw CocoaError(.fileWriteOutOfSpace)
        }
        XCTAssertEqual(failed.transcript, completed)
        XCTAssertNotNil(failed.saveError)
        let retry = SavedFileTranscriptPersistence(failed.transcript) { input in
            XCTAssertEqual(input, completed)
            return input
        }
        XCTAssertEqual(retry.transcript, completed)
        XCTAssertNil(retry.saveError)
    }

    func testInvalidMatchingSidecarIsReplacedOnlyByUsableTranscript() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("fixture.wav")
        let bytes = Data("independent fixture bytes".utf8)
        try bytes.write(to: source)
        var valid = fixtureTranscript()
        valid.sourceHash = AudioTranscript.sourceHash(of: bytes)
        let url = try XCTUnwrap(TranscriptStorage.url(forStoragePath: valid.storagePath, in: root))

        for invalidSegments: [TranscriptSegment] in [
            [], [.init(start: 0, duration: 1, text: " \n")],
            [.init(start: -1, duration: 1, text: "invalid start")],
            [.init(start: 0, duration: -1, text: "invalid duration")],
            [.init(start: .greatestFiniteMagnitude, duration: .greatestFiniteMagnitude, text: "overflow")]
        ] {
            var invalid = valid
            invalid.segments = invalidSegments
            try TranscriptStorage.save(invalid, in: root)
            let invalidBytes = try Data(contentsOf: url)
            XCTAssertNil(TranscriptStorage.transcript(forStoragePath: valid.storagePath, sourceHash: valid.sourceHash, in: root))
            XCTAssertThrowsError(try TranscriptStorage.saveIfNeeded(invalid, in: root))
            XCTAssertEqual(try Data(contentsOf: url), invalidBytes)

            let completed = try await SavedFileTranscription.transcript(
                fileAt: source, storagePath: valid.storagePath, cacheRoot: root
            ) { _ in
                .init(engine: valid.engine, localeIdentifier: valid.localeIdentifier, segments: valid.segments)
            }
            XCTAssertEqual(try Data(contentsOf: url), invalidBytes, "Recognition does not write the cache")
            _ = try TranscriptStorage.saveIfNeeded(completed, in: root)
            let replacement = try Data(contentsOf: url)
            XCTAssertNotEqual(replacement, invalidBytes)
            var otherEngine = completed
            otherEngine.engine = "second engine"
            _ = try TranscriptStorage.saveIfNeeded(otherEngine, in: root)
            XCTAssertEqual(try Data(contentsOf: url), replacement)
        }
    }

    private func fixtureTranscript() -> AudioTranscript {
        AudioTranscript(storagePath: "fixture.wav", sourceHash: "fixture hash", localeIdentifier: "en_US",
                        engine: "fixture", createdAt: Date(timeIntervalSince1970: 0),
                        segments: [.init(start: 0, duration: 1, text: "invented")])
    }

    @MainActor
    private final class PendingTranscript {
        private let started = AsyncStream<Void>.makeStream()
        private var completion: CheckedContinuation<AudioTranscript, Never>?

        func result() async -> AudioTranscript {
            await withCheckedContinuation { continuation in
                completion = continuation
                started.continuation.yield(())
                started.continuation.finish()
            }
        }

        func waitUntilStarted() async {
            var iterator = started.stream.makeAsyncIterator()
            _ = await iterator.next()
        }

        func returnResult(_ transcript: AudioTranscript) {
            completion?.resume(returning: transcript)
            completion = nil
        }
    }

}
#endif
