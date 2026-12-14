import AVFoundation
import XCTest

final class LaughDetectionTests: XCTestCase {
    private var resources: Bundle { Bundle(for: LaughDetectionTests.self) }

    func testWholeFileRatesMatchTheMeasuredGloveboxTotals() {
        let spans = [
            LaughSpan(start: 10.55, end: 13.825),
            LaughSpan(start: 15.767, end: 16.281),
            LaughSpan(start: 111.7, end: 112.916),
            LaughSpan(start: 136.309, end: 138.648),
            LaughSpan(start: 148.801, end: 150.766),
            LaughSpan(start: 157.105, end: 157.549),
            LaughSpan(start: 163.585, end: 166.251),
        ]
        let rates = LaughMetrics.rates(spans: spans, duration: 167)
        XCTAssertEqual(rates.laughCount, 7)
        XCTAssertEqual(rates.laughterSeconds, spans.reduce(0) { $0 + $1.duration }, accuracy: 0.0001)
        XCTAssertEqual(rates.laughterSeconds, 12.421, accuracy: 0.003)
        XCTAssertEqual(rates.laughsPerMinute ?? 0, 2.515, accuracy: 0.001)
        XCTAssertEqual(rates.laughterSecondsPerMinute ?? 0, rates.laughterSeconds * 60 / 167, accuracy: 0.0001)
        XCTAssertEqual(rates.laughterSecondsPerMinute ?? 0, 4.463, accuracy: 0.003)
    }

    func testSelectedSpanUsesItsOwnDuration() {
        let span = LaughSpan(start: 10.55, end: 13.825)
        let rates = LaughMetrics.rates(spans: [span], duration: span.duration)
        XCTAssertEqual(rates.laughCount, 1)
        XCTAssertEqual(rates.laughterSeconds, span.duration, accuracy: 0.0001)
        XCTAssertEqual(rates.laughsPerMinute ?? 0, 60 / span.duration, accuracy: 0.001)
        XCTAssertEqual(rates.laughterSecondsPerMinute ?? 0, 60, accuracy: 0.001)
    }

    func testZeroDurationHasNoRate() {
        let rates = LaughMetrics.rates(spans: [], duration: 0)
        XCTAssertNil(rates.laughsPerMinute)
        XCTAssertNil(rates.laughterSecondsPerMinute)
    }

    func testSegmenterDropsRunsShorterThanTheMinimum() {
        let probabilities: [Float] = [0, 0.6, 0.7, 0.1, 0.9, 0.8, 0, 0.6, 0, 0]
        let spans = LaughSegmenter.spans(probabilities: probabilities, fileDuration: 10)
        XCTAssertEqual(spans, [LaughSpan(start: 1, end: 2), LaughSpan(start: 4, end: 5)])
    }

    func testLowpassMatchesSciPy() throws {
        let url = try XCTUnwrap(resources.url(forResource: "lowpass", withExtension: "json"))
        let golden = try JSONDecoder().decode(LowpassGolden.self, from: Data(contentsOf: url))
        let smoothed = try LaughLowpass.smooth(golden.input, resources: resources)
        XCTAssertEqual(smoothed.count, golden.output.count)
        for (actual, expected) in zip(smoothed, golden.output) {
            XCTAssertEqual(actual, expected, accuracy: 1e-6)
        }
    }

    func testPowerSpectrumMatchesNumPy() throws {
        let frame = try loadFloats("frame")
        let expected = try loadFloats("power")
        let actual = LaughFeatures.powerSpectrum(frame)
        XCTAssertEqual(actual.count, expected.count)
        for (index, (value, target)) in zip(actual, expected).enumerated() {
            XCTAssertEqual(value, target, accuracy: max(1e-3, abs(target) * 1e-5), "bin \(index)")
        }
    }

    func testMelMatchesLibrosa() throws {
        let samples = try loadFloats("resampled")
        let expected = try loadFloats("mel")
        let actual = try LaughFeatures.melDecibels(samples, resources: resources)
        XCTAssertEqual(actual.count, expected.count)
        var peak = Float(0)
        for (actual, expected) in zip(actual, expected) {
            peak = max(peak, abs(actual - expected))
        }
        XCTAssertLessThan(peak, 0.05)
    }

    func testResampleMatchesLibrosa() throws {
        let source = (0..<16_000).map { sin(2 * .pi * 440 * Float($0) / 16_000) }
        let actual = try LaughDetector.resample(source, from: 16_000, to: 8_000)
        let expected = try loadFloats("resampled")
        XCTAssertEqual(actual.count, expected.count)
        var peak = Float(0)
        for (value, target) in zip(actual, expected) {
            peak = max(peak, abs(value - target))
        }
        XCTAssertLessThan(peak, 0.02)
    }

    func testFixtureSpansMatchTheConfirmedDetections() async throws {
        let cases: [(String, Double, [LaughSpan])] = [
            ("LinkedIn Year-In Review", 20.958, [LaughSpan(start: 18.613, end: 20.933)]),
            ("PositiveArbymations", 51, [
                LaughSpan(start: 39.495, end: 41.512),
                LaughSpan(start: 49.126, end: 50.976),
            ]),
            ("GloveboxMMABoxingBestSet", 167, [
                LaughSpan(start: 10.55, end: 13.825),
                LaughSpan(start: 15.767, end: 16.281),
                LaughSpan(start: 111.7, end: 112.916),
                LaughSpan(start: 136.309, end: 138.648),
                LaughSpan(start: 148.801, end: 150.766),
                LaughSpan(start: 157.105, end: 157.549),
                LaughSpan(start: 163.585, end: 166.251),
            ]),
        ]
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/com.pythonidaer.notes.swift.dev/Data/Library/Application Support/Notes Dev Audio Actions/fixture/note-audio")
        for (name, _, expected) in cases {
            let url = root.appendingPathComponent("\(name).wav")
            try XCTSkipIf(!FileManager.default.fileExists(atPath: url.path), "\(name) is not in the Audio Actions fixture")
            let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let duration = try await asset.load(.duration).seconds
            let analysis = try await LaughDetector.analyze(fileAt: url, duration: duration, resources: resources)
            XCTAssertEqual(analysis.spans.count, expected.count, name)
            for (actual, target) in zip(analysis.spans, expected) {
                XCTAssertEqual(actual.start, target.start, accuracy: 0.05, name)
                XCTAssertEqual(actual.end, target.end, accuracy: 0.05, name)
            }
        }
    }

    private func loadFloats(_ name: String) throws -> [Float] {
        let url = try XCTUnwrap(resources.url(forResource: name, withExtension: "f32"))
        let data = try Data(contentsOf: url)
        var values = [Float](repeating: 0, count: data.count / MemoryLayout<Float>.size)
        _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return values
    }
}

private struct LowpassGolden: Decodable {
    var input: [Double]
    var output: [Double]
}
