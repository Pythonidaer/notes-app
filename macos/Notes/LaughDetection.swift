import Accelerate
import AVFoundation
import CoreML
import Foundation

@_silgen_name("laugh_resample_soxr")
private func laughResampleSoxr(_ input: UnsafePointer<Float>?, _ inputCount: Int, _ inputRate: Double,
                               _ output: UnsafeMutablePointer<Float>?, _ outputCapacity: Int, _ outputRate: Double) -> Int

/// One detected laugh on a recording's timeline, in seconds.
struct LaughSpan: Equatable, Identifiable, Sendable {
    var start: Double
    var end: Double
    var id: Double { start }
    var duration: Double { end - start }
}

/// Laugh count and rates over an interval of `D` seconds.
struct LaughRates: Equatable, Sendable {
    var laughCount: Int
    var laughsPerMinute: Double?
    var laughterSeconds: Double
    var laughterSecondsPerMinute: Double?
}

enum LaughMetrics {
    /// Rates for `spans` over `duration` seconds. A duration of zero has no rate.
    static func rates(spans: [LaughSpan], duration: Double) -> LaughRates {
        let laughter = unionSeconds(spans)
        guard duration > 0 else {
            return LaughRates(laughCount: spans.count, laughsPerMinute: nil,
                              laughterSeconds: laughter, laughterSecondsPerMinute: nil)
        }
        let minutes = duration / 60
        return LaughRates(laughCount: spans.count,
                          laughsPerMinute: Double(spans.count) / minutes,
                          laughterSeconds: laughter,
                          laughterSecondsPerMinute: laughter / minutes)
    }

    /// Duration covered by the spans, counting an overlap once.
    static func unionSeconds(_ spans: [LaughSpan]) -> Double {
        let ordered = spans.sorted { $0.start < $1.start }
        guard var current = ordered.first else { return 0 }
        var total = 0.0
        for span in ordered.dropFirst() {
            if span.start <= current.end {
                current = LaughSpan(start: current.start, end: max(current.end, span.end))
            } else {
                total += current.duration
                current = span
            }
        }
        return total + current.duration
    }
}

enum LaughSegmenter {
    static let threshold = 0.5
    static let minimumLength = 0.2

    /// Turns per-window probabilities into laugh spans.
    ///
    /// Frame rate is the window count divided by the whole-file duration. A span's end is the
    /// last window above the threshold, and a span shorter than `minimumLength` is dropped.
    static func spans(probabilities: [Float], fileDuration: Double) -> [LaughSpan] {
        guard fileDuration > 0, !probabilities.isEmpty else { return [] }
        var runs: [[Int]] = []
        var current: [Int] = []
        for (index, probability) in probabilities.enumerated() {
            if probability > Float(threshold) {
                current.append(index)
            } else if !current.isEmpty {
                runs.append(current)
                current = []
            }
        }
        if !current.isEmpty { runs.append(current) }
        let framesPerSecond = Double(probabilities.count) / fileDuration
        return runs.compactMap { frames in
            guard let first = frames.first, let last = frames.last else { return nil }
            let span = LaughSpan(start: Double(first) / framesPerSecond, end: Double(last) / framesPerSecond)
            return span.duration > minimumLength ? span : nil
        }
    }
}

/// The order-2 Butterworth smoother used by the Gillick segmenter.
enum LaughLowpass {
    private struct Coefficients: Decodable {
        var b: [Double]
        var a: [Double]
        var zi: [Double]
    }

    /// Forward-backward filter. `samples` must be longer than the filter padding.
    static func smooth(_ samples: [Double], resources: Bundle) throws -> [Double] {
        let coefficients = try load(from: resources)
        let edge = 9
        guard samples.count > edge, coefficients.b.count == 3, coefficients.a.count == 3,
              coefficients.zi.count == 2 else {
            throw LibraryError.message("This recording is too short to detect laughs.")
        }
        let extended = oddExtension(samples, edge: edge)
        var forward = filter(extended, coefficients: coefficients, initial: extended[0])
        let tail = forward[forward.count - 1]
        forward = filter(forward.reversed(), coefficients: coefficients, initial: tail)
        forward.reverse()
        return Array(forward[edge..<(forward.count - edge)])
    }

    private static func load(from resources: Bundle) throws -> Coefficients {
        guard let url = resources.url(forResource: "LaughLowpass", withExtension: "json") else {
            throw LibraryError.message("Laugh detection is not available in this build.")
        }
        return try JSONDecoder().decode(Coefficients.self, from: Data(contentsOf: url))
    }

    private static func oddExtension(_ samples: [Double], edge: Int) -> [Double] {
        var extended: [Double] = []
        extended.reserveCapacity(samples.count + edge * 2)
        let first = samples[0]
        let last = samples[samples.count - 1]
        for index in stride(from: edge, through: 1, by: -1) {
            extended.append(2 * first - samples[index])
        }
        extended.append(contentsOf: samples)
        for index in stride(from: samples.count - 2, through: samples.count - 1 - edge, by: -1) {
            extended.append(2 * last - samples[index])
        }
        return extended
    }

    /// Transposed direct form II, matching SciPy's `lfilter` initial conditions.
    private static func filter(_ samples: [Double], coefficients: Coefficients, initial: Double) -> [Double] {
        let b = coefficients.b
        let a = coefficients.a
        var z0 = coefficients.zi[0] * initial
        var z1 = coefficients.zi[1] * initial
        var output = [Double]()
        output.reserveCapacity(samples.count)
        for sample in samples {
            let value = b[0] * sample + z0
            z0 = b[1] * sample - a[1] * value + z1
            z1 = b[2] * sample - a[2] * value
            output.append(value)
        }
        return output
    }
}

enum LaughFeatures {
    static let sampleRate = 8_000.0
    static let fftLength = 2_048
    static let hopLength = 186
    static let melCount = 128
    static let windowFrames = 44
    static let frequencyBins = 1_025

    /// Log-mel frames shaped `(frame, mel)`, matching `featurize_melspec` at librosa 0.11.
    static func melDecibels(_ samples: [Float], resources: Bundle) throws -> [Float] {
        let basis = try melBasis(from: resources)
        let fourier = LaughFourier()
        let frameCount = 1 + samples.count / hopLength
        var hann = [Float](repeating: 0, count: fftLength)
        for index in 0..<fftLength {
            hann[index] = 0.5 - 0.5 * cos(2 * .pi * Float(index) / Float(fftLength))
        }
        var linear = [Float]()
        linear.reserveCapacity(frameCount * melCount)
        var window = [Float](repeating: 0, count: fftLength)
        basis.withUnsafeBufferPointer { basisPointer in
            guard let bands = basisPointer.baseAddress else { return }
            for frame in 0..<frameCount {
                let origin = frame * hopLength - fftLength / 2
                for index in 0..<fftLength {
                    let source = origin + index
                    let sample = source >= 0 && source < samples.count ? samples[source] : 0
                    window[index] = sample * hann[index]
                }
                let power = fourier.power(window)
                power.withUnsafeBufferPointer { powerPointer in
                    guard let bins = powerPointer.baseAddress else { return }
                    for band in 0..<melCount {
                        var sum: Float = 0
                        vDSP_dotpr(bands + band * frequencyBins, 1, bins, 1, &sum, vDSP_Length(frequencyBins))
                        linear.append(sum)
                    }
                }
            }
        }
        return decibels(linear)
    }

    /// `librosa.amplitude_to_db(S, ref=np.max)` applied to a power mel spectrogram.
    static func decibels(_ values: [Float]) -> [Float] {
        guard let peak = values.map(abs).max(), peak > 0 else {
            return Array(repeating: -80, count: values.count)
        }
        let reference = 10 * log10(max(1e-10, Double(peak) * Double(peak)))
        var converted = values.map { value -> Float in
            let power = Double(value) * Double(value)
            return Float(10 * log10(max(1e-10, power)) - reference)
        }
        let crest = converted.max() ?? 0
        for index in converted.indices {
            converted[index] = max(converted[index], crest - 80)
        }
        return converted
    }

    static func powerSpectrum(_ window: [Float]) -> [Float] {
        LaughFourier().power(window)
    }

    private static func melBasis(from resources: Bundle) throws -> [Float] {
        guard let url = resources.url(forResource: "MelBasis", withExtension: "bin") else {
            throw LibraryError.message("Laugh detection is not available in this build.")
        }
        let data = try Data(contentsOf: url)
        let count = melCount * frequencyBins
        guard data.count == count * MemoryLayout<Float>.size else {
            throw LibraryError.message("Laugh detection is not available in this build.")
        }
        var basis = [Float](repeating: 0, count: count)
        _ = basis.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return basis
    }
}

private final class LaughFourier {
    private let setup: vDSP_DFT_Setup

    init() {
        guard let setup = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(LaughFeatures.fftLength), .FORWARD) else {
            preconditionFailure("The real Fourier transform is unavailable.")
        }
        self.setup = setup
    }

    deinit { vDSP_DFT_DestroySetup(setup) }

    func power(_ window: [Float]) -> [Float] {
        precondition(window.count == LaughFeatures.fftLength)
        var real = [Float](repeating: 0, count: LaughFeatures.fftLength / 2)
        var imaginary = [Float](repeating: 0, count: LaughFeatures.fftLength / 2)
        for index in 0..<(LaughFeatures.fftLength / 2) {
            real[index] = window[index * 2]
            imaginary[index] = window[index * 2 + 1]
        }
        var outReal = real
        var outImaginary = imaginary
        vDSP_DFT_Execute(setup, &real, &imaginary, &outReal, &outImaginary)
        // vDSP_DFT_zrop is unnormalized and twice the magnitude of numpy.fft.rfft.
        let scale: Float = 0.25
        var power = [Float](repeating: 0, count: LaughFeatures.frequencyBins)
        power[0] = outReal[0] * outReal[0] * scale
        power[LaughFeatures.frequencyBins - 1] = outImaginary[0] * outImaginary[0] * scale
        for bin in 1..<(LaughFeatures.fftLength / 2) {
            power[bin] = (outReal[bin] * outReal[bin] + outImaginary[bin] * outImaginary[bin]) * scale
        }
        return power
    }
}

enum LaughDetector {
    private static let batchSize = 32

    /// Detects laughs in `url` and records how long the pass took, in seconds.
    static func analyze(fileAt url: URL, duration: Double, resources: Bundle,
                        onProgress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> LaughAnalysis {
        let clock = ContinuousClock()
        let started = clock.now
        let (native, sampleRate) = try samples(fileAt: url)
        let resampled = try resample(native, from: sampleRate, to: LaughFeatures.sampleRate)
        let frames = try LaughFeatures.melDecibels(resampled, resources: resources)
        let windowCount = frames.count / LaughFeatures.melCount - LaughFeatures.windowFrames
        guard windowCount > 9 else {
            throw LibraryError.message("This recording is too short to detect laughs.")
        }
        let probabilities = try await probabilities(frames: frames, windowCount: windowCount,
                                                    resources: resources, onProgress: onProgress)
        let smoothed = try LaughLowpass.smooth(probabilities.map(Double.init), resources: resources)
        let spans = LaughSegmenter.spans(probabilities: smoothed.map(Float.init), fileDuration: duration)
        let elapsed = started.duration(to: clock.now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
        return LaughAnalysis(duration: duration, spans: spans, processingSeconds: seconds)
    }

    /// Resamples with libsoxr at the high-quality setting librosa 0.11 calls `soxr_hq`.
    static func resample(_ samples: [Float], from sampleRate: Double, to targetRate: Double) throws -> [Float] {
        guard sampleRate > 0, !samples.isEmpty else {
            throw LibraryError.message("This recording has no audio.")
        }
        if abs(sampleRate - targetRate) < 0.5 { return samples }
        let capacity = Int((Double(samples.count) * targetRate / sampleRate).rounded(.up)) + 8
        var output = [Float](repeating: 0, count: capacity)
        let produced = samples.withUnsafeBufferPointer { input in
            output.withUnsafeMutableBufferPointer { buffer in
                laughResampleSoxr(input.baseAddress, samples.count, sampleRate,
                                    buffer.baseAddress, capacity, targetRate)
            }
        }
        guard produced > 0 else {
            throw LibraryError.message("This recording could not be prepared for laugh detection.")
        }
        return Array(output.prefix(produced))
    }

    private static func samples(fileAt url: URL) throws -> (samples: [Float], sampleRate: Double) {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard file.length > 0, format.sampleRate > 0, format.commonFormat == .pcmFormatFloat32,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw LibraryError.message("This recording has no audio.")
        }
        try file.read(into: buffer)
        let frames = Int(buffer.frameLength)
        guard frames > 0, let channels = buffer.floatChannelData else {
            throw LibraryError.message("This recording has no audio.")
        }
        let channelCount = Int(format.channelCount)
        if channelCount == 1 {
            return (Array(UnsafeBufferPointer(start: channels[0], count: frames)), format.sampleRate)
        }
        var mono = [Float](repeating: 0, count: frames)
        var scale = 1 / Float(channelCount)
        for channel in 0..<channelCount {
            vDSP_vsma(channels[channel], 1, &scale, mono, 1, &mono, 1, vDSP_Length(frames))
        }
        return (mono, format.sampleRate)
    }

    private static func probabilities(frames: [Float], windowCount: Int, resources: Bundle,
                                      onProgress: @Sendable (Double) -> Void) async throws -> [Float] {
        guard let url = resources.url(forResource: "LaughterResNet", withExtension: "mlmodelc") else {
            throw LibraryError.message("Laugh detection is not available in this build.")
        }
        let model = try MLModel(contentsOf: url)
        guard let outputName = model.modelDescription.outputDescriptionsByName.keys.first else {
            throw LibraryError.message("Laugh detection is not available in this build.")
        }
        var probabilities = [Float]()
        probabilities.reserveCapacity(windowCount)
        var start = 0
        while start < windowCount {
            try Task.checkCancellation()
            let count = min(batchSize, windowCount - start)
            let batch = try makeBatch(frames: frames, start: start, count: count)
            let result = try await model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["melWindow": batch]))
            guard let values = result.featureValue(for: outputName)?.multiArrayValue else {
                throw LibraryError.message("Laugh detection did not return probabilities.")
            }
            let pointer = values.dataPointer.bindMemory(to: Float.self, capacity: values.count)
            let stride = values.strides[0].intValue
            for index in 0..<count {
                probabilities.append(pointer[index * stride])
            }
            start += count
            onProgress(Double(start) / Double(windowCount))
        }
        return probabilities
    }

    private static func makeBatch(frames: [Float], start: Int, count: Int) throws -> MLMultiArray {
        let array = try MLMultiArray(shape: [count as NSNumber, 1, 44, 128], dataType: .float32)
        let strides = array.strides.map(\.intValue)
        let pointer = array.dataPointer.bindMemory(to: Float.self, capacity: array.count)
        for item in 0..<count {
            for time in 0..<LaughFeatures.windowFrames {
                let source = (start + item + time) * LaughFeatures.melCount
                for mel in 0..<LaughFeatures.melCount {
                    let destination = item * strides[0] + time * strides[2] + mel * strides[3]
                    pointer[destination] = frames[source + mel]
                }
            }
        }
        return array
    }
}

struct LaughAnalysis: Equatable, Sendable {
    var duration: Double
    var spans: [LaughSpan]
    var processingSeconds: Double
}
