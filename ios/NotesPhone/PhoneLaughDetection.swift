import AVFoundation
import SwiftUI

enum PhoneLaughPhase: Equatable {
    case running
    case ready
    case failed(String)
}

/// Finds laughs in a saved recording with the on-device detector. Nothing is written.
@MainActor
final class PhoneLaughDetection: ObservableObject {
    let sourceName: String
    @Published private(set) var levels: [LevelSample]
    @Published private(set) var phase: PhoneLaughPhase = .running
    @Published private(set) var progress = 0.0
    @Published private(set) var analysis: LaughAnalysis?
    @Published private(set) var selected: LaughSpan?
    @Published private(set) var playing = false
    @Published private(set) var message: String?

    private let sourceURL: URL
    private var sourceDuration = CMTime.zero
    private var analysisTask: Task<Void, Never>?
    private var playbackGeneration = 0
    private var player: AVPlayer?
    private var playbackEnd: NSObjectProtocol?
    private var pausedAt: Double?

    init(sourceURL: URL, sourceName: String, levels: [LevelSample]) {
        self.sourceURL = sourceURL
        self.sourceName = sourceName
        self.levels = levels
    }

    func start() {
        guard analysisTask == nil else { return }
        let url = sourceURL
        analysisTask = Task { [weak self] in
            await self?.loadLevelsIfNeeded(fileAt: url)
            do {
                let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                let duration = try await asset.load(.duration)
                let seconds = duration.seconds
                guard seconds.isFinite, seconds > 0 else {
                    throw LibraryError.message("This recording has no audio.")
                }
                let analysis = try await LaughDetector.analyze(fileAt: url, duration: seconds, resources: .main) { fraction in
                    Task { @MainActor in self?.progress = fraction }
                }
                guard let self, !Task.isCancelled else { return }
                sourceDuration = duration
                self.analysis = analysis
                phase = .ready
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                message = error.localizedDescription
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func choose(_ span: LaughSpan) {
        if selected == span {
            selected = nil
            pausedAt = nil
        } else {
            selected = span
            pausedAt = span.start
        }
        stopPlayback()
    }

    func isPlaying(_ span: LaughSpan) -> Bool {
        playing && selected == span
    }

    /// Playhead on the recording, or nil when no span is selected.
    func displayedPlayhead() -> Double? {
        guard let selected else { return nil }
        guard playing, let item = player?.currentItem else { return pausedAt ?? selected.start }
        let elapsed = item.currentTime().seconds
        guard elapsed.isFinite, elapsed >= 0 else { return selected.start }
        return min(selected.end, selected.start + elapsed)
    }

    func togglePlayback(of span: LaughSpan) {
        if selected == span, player != nil {
            if playing {
                pausedAt = displayedPlayhead()
                player?.pause()
                playing = false
            } else {
                player?.play()
                playing = true
            }
            return
        }
        selected = span
        pausedAt = span.start
        stopPlayback()
        guard let range = selectionRange(for: span) else { return }
        playbackGeneration += 1
        let generation = playbackGeneration
        message = nil
        Task { [weak self, sourceURL] in
            do {
                let composition = try await AudioClipExport.composition(from: sourceURL, range: range)
                guard let self, generation == playbackGeneration else { return }
                try activatePlayback()
                let item = AVPlayerItem(asset: composition)
                let next = AVPlayer(playerItem: item)
                observeEnd(of: item, span: span, generation: generation)
                player = next
                next.play()
                playing = true
            } catch is CancellationError {
            } catch {
                guard let self, generation == playbackGeneration else { return }
                playing = false
                message = error.localizedDescription
            }
        }
    }

    func cancel() {
        analysisTask?.cancel()
        playbackGeneration += 1
        stopPlayback()
    }

    private func loadLevelsIfNeeded(fileAt url: URL) async {
        guard levels.isEmpty else { return }
        let samples = await Task.detached(priority: .userInitiated) {
            (try? AudioSegments.levels(fileAt: url, samplesPerSecond: 30)) ?? []
        }.value
        guard !Task.isCancelled, !samples.isEmpty else { return }
        levels = samples
    }

    private func selectionRange(for span: LaughSpan) -> AudioClipRange? {
        let end = min(span.end, sourceDuration.seconds)
        guard end > span.start else { return nil }
        return try? AudioClipRange(start: span.start, end: end, sourceDuration: sourceDuration)
    }

    private func activatePlayback() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setActive(true)
    }

    private func observeEnd(of item: AVPlayerItem, span: LaughSpan, generation: Int) {
        if let playbackEnd { NotificationCenter.default.removeObserver(playbackEnd) }
        playbackEnd = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, generation == self.playbackGeneration else { return }
                self.pausedAt = span.start
                self.player?.seek(to: .zero)
                self.playing = false
            }
        }
    }

    private func stopPlayback() {
        playbackGeneration += 1
        player?.pause()
        player = nil
        playing = false
        if let playbackEnd { NotificationCenter.default.removeObserver(playbackEnd) }
        playbackEnd = nil
    }
}

struct PhoneLaughScreen: View {
    @ObservedObject var detection: PhoneLaughDetection
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            if detection.phase == .running {
                running
            } else {
                ScrollView {
                    results
                        .padding(.bottom, 28)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laugh-screen")
        .onAppear(perform: detection.start)
        .onDisappear(perform: detection.cancel)
    }

    private var header: some View {
        ZStack {
            Text("Laugh Detection")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
            HStack {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .phoneGlass(in: Circle(), interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                Spacer()
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var running: some View {
        VStack(spacing: 0) {
            recordingName
                .padding(.top, 28)
            Spacer(minLength: 0)
            ProgressView(value: min(max(detection.progress, 0), 1))
                .progressViewStyle(.linear)
                .tint(PhonePalette.confirmation)
                .padding(.horizontal, 28)
                .accessibilityIdentifier("laugh-progress")
            Text("Detecting laughs…")
                .font(.system(size: 15))
                .foregroundStyle(Color(white: 0.62))
                .padding(.top, 14)
                .accessibilityIdentifier("detecting-laughs")
            Spacer(minLength: 0)
        }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 18) {
            recordingName
                .padding(.top, 20)
            if let analysis = detection.analysis {
                PhoneLaughWaveform(detection: detection, analysis: analysis)
                    .frame(height: 168)
                rates
                if let message = detection.message {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(Color(white: 0.7))
                }
                laughTable(analysis)
            } else if let message = detection.message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(Color(white: 0.7))
                    .padding(.horizontal, 24)
            }
        }
    }

    private var recordingName: some View {
        Text(detection.sourceName)
            .font(.system(size: 20, weight: .bold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .accessibilityIdentifier("laugh-recording-name")
    }

    @ViewBuilder
    private var rates: some View {
        let rates = displayedRates
        VStack(alignment: .leading, spacing: 8) {
            rateLine("Laughs", "\(rates.laughCount)", identifier: "laugh-count")
            rateLine("Laughs per minute", Self.decimal(rates.laughsPerMinute), identifier: "laughs-per-minute")
            rateLine("Laughter seconds", Self.decimal(rates.laughterSeconds), identifier: "laughter-seconds")
            rateLine("Laughter seconds per minute", Self.decimal(rates.laughterSecondsPerMinute),
                     identifier: "laughter-seconds-per-minute")
        }
        .padding(.horizontal, 24)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(detection.selected == nil ? "laugh-rates-whole" : "laugh-rates-span")
    }

    private var displayedRates: LaughRates {
        if let span = detection.selected {
            return LaughMetrics.rates(spans: [span], duration: span.duration)
        }
        let analysis = detection.analysis
        return LaughMetrics.rates(spans: analysis?.spans ?? [], duration: analysis?.duration ?? 0)
    }

    private func rateLine(_ title: String, _ value: String, identifier: String) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 12)
            Text(value)
                .monospacedDigit()
                .accessibilityIdentifier(identifier)
        }
        .font(.system(size: 15))
        .foregroundStyle(Color(white: 0.78))
    }

    private func laughTable(_ analysis: LaughAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Processing")
                Spacer(minLength: 12)
                Text(String(format: "%.2f seconds", analysis.processingSeconds))
                    .monospacedDigit()
                    .accessibilityIdentifier("laugh-processing")
            }
            .font(.system(size: 15))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            Divider().overlay(Color.white.opacity(0.16))
            HStack(spacing: 0) {
                Color.clear.frame(width: 44, height: 1)
                Text("Start").frame(maxWidth: .infinity, alignment: .leading)
                Text("End").frame(maxWidth: .infinity, alignment: .leading)
                Text("Duration").frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color(white: 0.62))
            .padding(.vertical, 8)
            .padding(.trailing, 12)
            ForEach(Array(analysis.spans.enumerated()), id: \.element.id) { index, span in
                laughRow(span, index: index)
            }
        }
        .padding(.vertical, 4)
        .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.16)))
        .padding(.horizontal, 16)
    }

    private func laughRow(_ span: LaughSpan, index: Int) -> some View {
        let playingSpan = detection.isPlaying(span)
        return HStack(spacing: 0) {
            Button {
                detection.togglePlayback(of: span)
            } label: {
                Image(systemName: playingSpan ? "pause.fill" : "play.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playingSpan ? "Pause" : "Play")
            .accessibilityIdentifier("laugh-play-\(index)")
            Button {
                detection.choose(span)
            } label: {
                HStack(spacing: 0) {
                    Text(AudioTimeFormat.clock(span.start)).frame(maxWidth: .infinity, alignment: .leading)
                    Text(AudioTimeFormat.clock(span.end)).frame(maxWidth: .infinity, alignment: .leading)
                    Text(AudioTimeFormat.clock(span.duration)).frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 15, design: .monospaced))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Laugh")
            .accessibilityValue("\(AudioTimeFormat.clock(span.start)) to \(AudioTimeFormat.clock(span.end))")
            .accessibilityIdentifier("laugh-row-\(index)")
            .accessibilityAddTraits(detection.selected == span ? .isSelected : [])
        }
        .padding(.trailing, 12)
        .background(detection.selected == span ? PhonePalette.confirmation.opacity(0.45) : Color.clear)
    }

    private static func decimal(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.3f", value)
    }
}

private struct PhoneLaughWaveform: View {
    @ObservedObject var detection: PhoneLaughDetection
    let analysis: LaughAnalysis

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !detection.playing)) { _ in
            GeometryReader { geometry in
                let width = max(1, geometry.size.width)
                let playhead = detection.displayedPlayhead()
                ZStack(alignment: .topLeading) {
                    Canvas { context, size in
                        draw(in: &context, size: size, width: width, playhead: playhead)
                    }
                    ForEach(analysis.spans) { span in
                        spanButton(span, width: width, height: geometry.size.height)
                    }
                }
            }
        }
        .background(Color(white: 0.16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laugh-waveform")
        .accessibilityLabel("Waveform")
    }

    private func spanButton(_ span: LaughSpan, width: CGFloat, height: CGFloat) -> some View {
        let duration = max(analysis.duration, 0.001)
        let band = max(2, width * span.duration / duration)
        let hit = max(band, 36)
        let x = width * span.start / duration + band / 2 - hit / 2
        return Button {
            detection.choose(span)
        } label: {
            Color.clear
                .frame(width: hit, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: x)
        .accessibilityLabel("Laugh")
        .accessibilityValue("\(AudioTimeFormat.clock(span.start)) to \(AudioTimeFormat.clock(span.end))")
        .accessibilityAddTraits(detection.selected == span ? .isSelected : [])
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, width: CGFloat, playhead: Double?) {
        let duration = analysis.duration
        guard duration > 0 else { return }
        for span in analysis.spans {
            let x = width * span.start / duration
            let band = max(2, width * span.duration / duration)
            let rect = CGRect(x: x, y: 6, width: band, height: size.height - 12)
            let selected = detection.selected == span
            context.fill(
                Path(roundedRect: rect, cornerRadius: 3),
                with: .color(PhonePalette.confirmation.opacity(selected ? 0.55 : 0.28))
            )
            context.stroke(
                Path(roundedRect: rect, cornerRadius: 3),
                with: .color(PhonePalette.confirmation),
                lineWidth: selected ? 2 : 1.5
            )
        }
        let columns = max(1, Int(width / 3))
        var peaks = [Float](repeating: 0, count: columns)
        for sample in detection.levels {
            let column = min(columns - 1, max(0, Int(sample.time / duration * Double(columns))))
            peaks[column] = max(peaks[column], sample.level)
        }
        let midY = size.height / 2
        for (index, peak) in peaks.enumerated() {
            let fraction = (Double(index) + 0.5) / Double(columns)
            let height = max(2, CGFloat(peak) * size.height * 0.78)
            let rect = CGRect(x: width * fraction - 1, y: midY - height / 2, width: 2, height: height)
            context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(Color(white: 0.92)))
        }
        if let playhead {
            let x = width * playhead / duration
            var line = Path()
            line.move(to: CGPoint(x: x, y: 8))
            line.addLine(to: CGPoint(x: x, y: size.height - 8))
            context.stroke(line, with: .color(PhonePalette.confirmation), lineWidth: 1.5)
            for y in [CGFloat(8), size.height - 8] {
                context.fill(Path(ellipseIn: CGRect(x: x - 4, y: y - 4, width: 8, height: 8)),
                             with: .color(PhonePalette.confirmation))
            }
        }
    }
}
