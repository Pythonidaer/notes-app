import AppKit
import AVFoundation
import Combine
import SwiftUI

@MainActor
final class LaughDetectionEditorController: NSWindowController, NSWindowDelegate {
    private let editor: LaughDetectionEditor
    private let onClose: () -> Void

    init(sourceURL: URL, sourceName: String, levels: [LevelSample], colorSchemeName: String,
         onClose: @escaping () -> Void) {
        self.onClose = onClose
        editor = LaughDetectionEditor(sourceURL: sourceURL, sourceName: sourceName, levels: levels)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 520),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Laugh Detection"
        window.appearance = NSAppearance(named: colorSchemeName == "dark" ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        let hosting = NSHostingController(rootView: LaughDetectionEditorView(editor: editor))
        hosting.sizingOptions = [.minSize]
        window.contentViewController = hosting
        window.contentMinSize = NSSize(width: 500, height: 420)
        window.setContentSize(NSSize(width: 760, height: 520))
        window.center()
        window.delegate = self
        editor.dismiss = { [weak window] in window?.close() }
        editor.start()
    }

    required init?(coder: NSCoder) { nil }

    func windowWillClose(_ notification: Notification) {
        editor.cancel()
        onClose()
    }
}

@MainActor
final class LaughDetectionEditor: ObservableObject {
    let sourceName: String
    let levels: [LevelSample]
    let playback = AudioPlaybackCoordinator.shared
    private let sourceURL: URL
    private let previewID = UUID()
    private var analysisTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var sourceDuration = CMTime.zero
    private var previewSource: AudioPlaybackCoordinator.Source { .recordingPreview(previewID) }

    @Published private(set) var phase: LaughDetectionPhase = .running
    @Published private(set) var progress = 0.0
    @Published private(set) var analysis: LaughAnalysis?
    @Published private(set) var selected: LaughSpan?
    @Published private(set) var message: String?
    var dismiss: () -> Void = {}

    init(sourceURL: URL, sourceName: String, levels: [LevelSample]) {
        self.sourceURL = sourceURL
        self.sourceName = sourceName
        self.levels = levels
    }

    func start() {
        analysisTask = Task { [weak self, sourceURL] in
            do {
                let asset = AVURLAsset(url: sourceURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                let duration = try await asset.load(.duration)
                let analysis = try await LaughDetector.analyze(fileAt: sourceURL, duration: duration.seconds,
                                                                resources: .main) { [weak self] fraction in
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
        selected = selected == span ? nil : span
        invalidatePreview()
    }

    func sourcePlayhead(for state: AudioPlaybackCoordinator.State) -> Double {
        guard let selected else { return 0 }
        if state.source == previewSource { return min(selected.end, selected.start + state.elapsed) }
        return selected.start
    }

    func isPlaying(_ span: LaughSpan, _ state: AudioPlaybackCoordinator.State) -> Bool {
        selected == span && state.source == previewSource && state.isPlaying
    }

    func togglePlayback(of span: LaughSpan) {
        guard let range = selectionRange(for: span) else { return }
        if selected == span {
            if playback.state.source == previewSource {
                playback.togglePlayback(for: previewSource)
                return
            }
            if previewTask != nil {
                previewTask?.cancel()
                previewTask = nil
                return
            }
        } else {
            selected = span
            invalidatePreview()
        }
        let version = playback.commandVersion
        message = nil
        previewTask = Task { [weak self, sourceURL] in
            do {
                let composition = try await AudioClipExport.composition(from: sourceURL, range: range)
                guard let self, !Task.isCancelled else { return }
                previewTask = nil
                guard playback.commandVersion == version else { return }
                playback.preparePreview(composition, id: previewID, duration: range.duration)
                playback.togglePlayback(for: previewSource)
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                previewTask = nil
                message = error.localizedDescription
            }
        }
    }

    func cancel() {
        analysisTask?.cancel()
        previewTask?.cancel()
        playback.stopPlayback(for: previewSource)
    }

    private func selectionRange(for span: LaughSpan) -> AudioClipRange? {
        let end = min(span.end, sourceDuration.seconds)
        guard end > span.start else { return nil }
        return try? AudioClipRange(start: span.start, end: end, sourceDuration: sourceDuration)
    }

    private func invalidatePreview() {
        previewTask?.cancel()
        previewTask = nil
        playback.stopPlayback(for: previewSource)
    }
}

enum LaughDetectionPhase: Equatable {
    case running
    case ready
    case failed(String)
}

private struct LaughDetectionEditorView: View {
    @ObservedObject var editor: LaughDetectionEditor
    @ObservedObject private var playback: AudioPlaybackCoordinator
    @Environment(\.colorScheme) private var colorScheme

    init(editor: LaughDetectionEditor) {
        self.editor = editor
        playback = editor.playback
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(editor.sourceName)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
            waveform
                .frame(minHeight: 85, maxHeight: .infinity)
                .background(AudioAppearance.waveformFill(isDark: colorScheme == .dark))
            summary
            if let message = editor.message, editor.phase != .running {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
            if editor.phase == .ready, let analysis = editor.analysis {
                laughTable(analysis)
            }
        }
        .padding(18)
        .frame(minWidth: 500, minHeight: 420)
        .background(AudioAppearance.panelFill(for: colorScheme == .dark ? "dark" : "light"))
        .onExitCommand(perform: editor.dismiss)
    }

    @ViewBuilder
    private var waveform: some View {
        if editor.phase == .running {
            VStack(spacing: 8) {
                ProgressView(value: editor.progress)
                    .progressViewStyle(.linear)
                Text("Detecting laughs…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let analysis = editor.analysis {
            LaughWaveform(editor: editor, analysis: analysis)
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private var summary: some View {
        if editor.analysis != nil, let span = editor.selected {
            let rates = LaughMetrics.rates(spans: [span], duration: span.duration)
            VStack(alignment: .leading, spacing: 4) {
                rateLines(rates)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Selected laugh")
        } else if let analysis = editor.analysis {
            let rates = LaughMetrics.rates(spans: analysis.spans, duration: analysis.duration)
            VStack(alignment: .leading, spacing: 4) {
                rateLines(rates)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Whole recording")
        }
    }

    private func rateLines(_ rates: LaughRates) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            summaryLine("Laughs", "\(rates.laughCount)")
            summaryLine("Laughs per minute", Self.decimal(rates.laughsPerMinute))
            summaryLine("Laughter seconds", Self.decimal(rates.laughterSeconds))
            summaryLine("Laughter seconds per minute", Self.decimal(rates.laughterSecondsPerMinute))
        }
    }

    private func summaryLine(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func laughTable(_ analysis: LaughAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            tableLine("Processing", String(format: "%.2f seconds", analysis.processingSeconds))
                .accessibilityLabel("Processing time")
                .accessibilityValue(String(format: "%.2f seconds", analysis.processingSeconds))
            Divider()
            HStack(spacing: 4) {
                Color.clear.frame(width: playbackColumnWidth, height: 1)
                Text("Start").frame(maxWidth: .infinity, alignment: .leading)
                Text("End").frame(maxWidth: .infinity, alignment: .leading)
                Text("Duration").frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(analysis.spans) { span in
                        HStack(spacing: 4) {
                            playbackButton(span, isPlaying: editor.isPlaying(span, playback.state))
                            Button {
                                editor.choose(span)
                            } label: {
                                HStack {
                                    Text(AudioTimeFormat.clock(span.start)).frame(maxWidth: .infinity, alignment: .leading)
                                    Text(AudioTimeFormat.clock(span.end)).frame(maxWidth: .infinity, alignment: .leading)
                                    Text(AudioTimeFormat.clock(span.duration)).frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .font(.caption.monospacedDigit())
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Laugh")
                            .accessibilityValue("\(AudioTimeFormat.clock(span.start)) to \(AudioTimeFormat.clock(span.end))")
                            .accessibilityAddTraits(editor.selected == span ? .isSelected : [])
                        }
                        .padding(.vertical, 2)
                        .padding(.horizontal, 6)
                        .background(editor.selected == span ? Color.accentColor.opacity(0.18) : Color.clear)
                    }
                }
            }
            .frame(maxHeight: 160)
        }
        .padding(8)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
    }

    private var playbackColumnWidth: CGFloat { 22 }

    private func playbackButton(_ span: LaughSpan, isPlaying playing: Bool) -> some View {
        let title = playing ? "Pause" : "Play"
        return Button {
            editor.togglePlayback(of: span)
        } label: {
            Image(systemName: playing ? "pause.fill" : "play.fill")
                .font(.system(size: 11))
                .frame(width: playbackColumnWidth, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
    }

    private func tableLine(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.caption)
        .padding(.vertical, 4)
    }

    private static func decimal(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.3f", value)
    }
}

private struct LaughWaveform: View {
    @ObservedObject var editor: LaughDetectionEditor
    @ObservedObject private var playback: AudioPlaybackCoordinator
    let analysis: LaughAnalysis
    private let inset: CGFloat = 9

    init(editor: LaughDetectionEditor, analysis: LaughAnalysis) {
        self.editor = editor
        self.analysis = analysis
        playback = editor.playback
    }

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width - 2 * inset)
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    draw(in: &context, size: size, width: width)
                }
                ForEach(analysis.spans) { span in
                    spanButton(span, width: width, height: geometry.size.height)
                }
            }
        }
    }

    private func spanButton(_ span: LaughSpan, width: CGFloat, height: CGFloat) -> some View {
        let duration = max(analysis.duration, 0.001)
        let x = inset + width * span.start / duration
        let band = max(4, width * span.duration / duration)
        return Button {
            editor.choose(span)
        } label: {
            Color.clear
                .frame(width: max(band, 8), height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: x)
        .accessibilityLabel("Laugh")
        .accessibilityValue("\(AudioTimeFormat.clock(span.start)) to \(AudioTimeFormat.clock(span.end))")
        .accessibilityAddTraits(editor.selected == span ? .isSelected : [])
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, width: CGFloat) {
        let duration = analysis.duration
        guard duration > 0 else { return }
        for span in analysis.spans {
            let x = inset + width * span.start / duration
            let band = max(1, width * span.duration / duration)
            let rect = CGRect(x: x, y: 2, width: band, height: size.height - 4)
            let selected = editor.selected == span
            context.fill(Path(roundedRect: rect, cornerRadius: 2),
                         with: .color(Color.accentColor.opacity(selected ? 0.28 : 0.14)))
            if selected {
                context.stroke(Path(roundedRect: rect, cornerRadius: 2), with: .color(Color.accentColor), lineWidth: 1.5)
            }
        }
        let playhead = editor.sourcePlayhead(for: playback.state)
        let columns = max(1, Int(width / 3))
        var peaks = [Float](repeating: 0, count: columns)
        for sample in editor.levels {
            let column = min(columns - 1, max(0, Int(sample.time / duration * Double(columns))))
            peaks[column] = max(peaks[column], sample.level)
        }
        for (index, peak) in peaks.enumerated() {
            let fraction = (Double(index) + 0.5) / Double(columns)
            AudioWaveformStyle.drawBar(in: &context, x: inset + width * fraction - AudioWaveformStyle.barWidth / 2,
                                      height: size.height, level: peak, played: false)
        }
        if editor.selected != nil {
            AudioWaveformStyle.drawPlayhead(in: &context, x: inset + width * playhead / duration, height: size.height - 4)
        }
    }
}
