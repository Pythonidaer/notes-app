import AppKit
import SwiftUI

/// The recorder beside the note, laid out like the Notes audio panel.
struct VoiceRecorderPanel: View {
    @ObservedObject var recorder: VoiceRecorderCoordinator
    var colorSchemeName: String

    @State private var renameShown = false
    @State private var pendingName = ""

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 8)
            Group {
                if recorder.showsTranscript {
                    TranscriptPane(recorder: recorder)
                } else {
                    AudioWaveformView(recorder: recorder)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let message = statusMessage {
                statusView(message)
            }
            Text(AudioTimeFormat.clock(recorder.elapsed))
                .font(.system(size: 26, weight: .semibold).monospacedDigit())
                .padding(.top, 14)
                .accessibilityLabel("Elapsed time")
            playbackControls
                .padding(.top, 8)
            bottomControls
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 14)
        }
        .frame(width: 300)
        .frame(maxHeight: .infinity)
        .background(NoteChrome.noteFill(for: colorSchemeName))
        .overlay(alignment: .leading) {
            Divider()
        }
        .alert("Rename Recording", isPresented: $renameShown) {
            TextField("Name", text: $pendingName)
            Button("Rename") {
                Task { await recorder.rename(to: pendingName) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(recorder.displayName)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Text(Self.recordedText(recorder.recordedAt))
                    Text(AudioTimeFormat.short(recorder.isNewRecording ? recorder.elapsed : recorder.duration))
                        .monospacedDigit()
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            moreMenu
            CircleIconButton(symbol: "xmark", help: "Close") {
                Task { await recorder.finish() }
            }
        }
    }

    private var moreMenu: some View {
        Menu {
            Button {
                pendingName = recorder.displayName
                renameShown = true
            } label: {
                Label("Rename…", systemImage: "pencil")
            }
            Divider()
            Button {
                recorder.saveCopy()
            } label: {
                Label("Save Attachment…", systemImage: "folder")
            }
            .disabled(!recorder.canPlay)
            Button {
                recorder.copyTranscript()
            } label: {
                Label("Copy Transcript", systemImage: "doc.on.doc")
            }
            .disabled(recorder.transcript == nil)
            Divider()
            Button(role: .destructive) {
                Task { await recorder.delete() }
            } label: {
                Label(recorder.isNewRecording ? "Delete" : "Remove from Note", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.primary.opacity(0.12)))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
        .accessibilityLabel("More")
    }

    private var playbackControls: some View {
        HStack(spacing: 28) {
            Button {
                recorder.skip(by: -15)
            } label: {
                Image(systemName: "gobackward.15")
                    .font(.system(size: 19))
            }
            .help("Back 15 Seconds")
            Button(action: recorder.togglePlayback) {
                Image(systemName: recorder.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 22))
                    .frame(width: 28)
            }
            .help(recorder.isPlaying ? "Pause" : "Play")
            Button {
                recorder.skip(by: 15)
            } label: {
                Image(systemName: "goforward.15")
                    .font(.system(size: 19))
            }
            .help("Forward 15 Seconds")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .disabled(!recorder.canPlay)
    }

    private var bottomControls: some View {
        HStack {
            CircleIconButton(
                symbol: "quote.bubble",
                help: recorder.showsTranscript ? "Hide Transcript" : "Show Transcript",
                size: 40,
                selected: recorder.showsTranscript
            ) {
                recorder.showsTranscript.toggle()
            }
            Spacer()
            RecordButton(phase: recorder.phase, enabled: recorder.canToggleRecording) {
                recorder.toggleRecording()
            }
            Spacer()
            CircleIconButton(symbol: "checkmark", help: "Done", size: 40) {
                Task { await recorder.finish() }
            }
            .disabled(recorder.phase == .finalizing || recorder.phase == .requestingPermission)
        }
    }

    private var statusMessage: String? {
        if case .failed(let failure) = recorder.phase {
            return failure.message
        }
        return recorder.errorMessage
    }

    private func statusView(_ message: String) -> some View {
        VStack(spacing: 6) {
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if recorder.phase == .failed(.permissionDenied) {
                Button("Open System Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
    }

    /// "Today, 5:33 PM", or the date for an older clip.
    static func recordedText(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(date) {
            return "Today, \(time)"
        }
        if Calendar.current.isDateInYesterday(date) {
            return "Yesterday, \(time)"
        }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}

/// Live input levels while recording; the whole clip with a playhead while playing.
private struct AudioWaveformView: View {
    @ObservedObject var recorder: VoiceRecorderCoordinator

    /// Live samples arrive 30 times a second, three points apart.
    private let liveStep: CGFloat = 3
    private let liveRate: CGFloat = 30
    private let tickAreaHeight: CGFloat = 26

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            Canvas { context, canvasSize in
                draw(in: &context, size: canvasSize)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { value in
                    guard !recorder.isNewRecording, recorder.duration > 0, size.width > 0 else { return }
                    let fraction = min(max(0, value.location.x / size.width), 1)
                    recorder.seek(to: Double(fraction) * recorder.duration)
                }
            )
        }
        .accessibilityElement()
        .accessibilityLabel("Waveform")
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let waveHeight = max(0, size.height - tickAreaHeight)
        let midY = waveHeight / 2
        let playheadX: CGFloat
        if recorder.isNewRecording {
            playheadX = size.width / 2
            drawLiveLevels(in: &context, playheadX: playheadX, midY: midY, height: waveHeight)
            drawTicks(in: &context, size: size, playheadX: playheadX, waveHeight: waveHeight)
        } else {
            let progress = recorder.duration > 0 ? recorder.elapsed / recorder.duration : 0
            playheadX = size.width * CGFloat(progress)
            drawClipLevels(in: &context, width: size.width, playheadX: playheadX, midY: midY, height: waveHeight)
        }
        drawPlayhead(in: &context, x: playheadX, height: waveHeight)
    }

    private func drawLiveLevels(in context: inout GraphicsContext, playheadX: CGFloat, midY: CGFloat, height: CGFloat) {
        var x = playheadX - liveStep
        for level in recorder.levels.reversed() {
            guard x > -liveStep else { break }
            bar(in: &context, x: x, level: level, midY: midY, height: height, color: .primary.opacity(0.75))
            x -= liveStep
        }
    }

    private func drawClipLevels(
        in context: inout GraphicsContext,
        width: CGFloat,
        playheadX: CGFloat,
        midY: CGFloat,
        height: CGFloat
    ) {
        let levels = recorder.levels
        guard !levels.isEmpty else { return }
        let step = width / CGFloat(levels.count)
        for (index, level) in levels.enumerated() {
            let x = CGFloat(index) * step
            let color: Color = x < playheadX ? .primary.opacity(0.8) : .secondary.opacity(0.45)
            bar(in: &context, x: x, level: level, midY: midY, height: height, color: color)
        }
    }

    private func bar(
        in context: inout GraphicsContext,
        x: CGFloat,
        level: Float,
        midY: CGFloat,
        height: CGFloat,
        color: Color
    ) {
        let barHeight = max(2, CGFloat(level) * height * 0.8)
        let rect = CGRect(x: x, y: midY - barHeight / 2, width: 2, height: barHeight)
        context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(color))
    }

    /// Second marks that scroll with the recording, labeled every second like the Notes timeline.
    private func drawTicks(in context: inout GraphicsContext, size: CGSize, playheadX: CGFloat, waveHeight: CGFloat) {
        let pointsPerSecond = liveStep * liveRate
        let elapsed = CGFloat(recorder.elapsed)
        let first = Int(((elapsed * pointsPerSecond - playheadX) / pointsPerSecond).rounded(.down))
        let last = Int(((elapsed * pointsPerSecond + size.width - playheadX) / pointsPerSecond).rounded(.up))
        context.stroke(
            Path { path in
                path.move(to: CGPoint(x: 0, y: waveHeight))
                path.addLine(to: CGPoint(x: size.width, y: waveHeight))
            },
            with: .color(.secondary.opacity(0.3)),
            lineWidth: 0.5
        )
        for second in max(0, first)...max(0, last) {
            let x = playheadX + (CGFloat(second) - elapsed) * pointsPerSecond
            guard x >= -20, x <= size.width + 20 else { continue }
            context.stroke(
                Path { path in
                    path.move(to: CGPoint(x: x, y: waveHeight))
                    path.addLine(to: CGPoint(x: x, y: waveHeight - 6))
                },
                with: .color(.secondary.opacity(0.5)),
                lineWidth: 0.5
            )
            context.draw(
                Text(AudioTimeFormat.short(TimeInterval(second)))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary),
                at: CGPoint(x: x, y: waveHeight + 12)
            )
        }
    }

    private func drawPlayhead(in context: inout GraphicsContext, x: CGFloat, height: CGFloat) {
        let accent = Color.accentColor
        context.stroke(
            Path { path in
                path.move(to: CGPoint(x: x, y: 4))
                path.addLine(to: CGPoint(x: x, y: height - 4))
            },
            with: .color(accent),
            lineWidth: 1.5
        )
        for y in [CGFloat(4), height - 4] {
            context.fill(Path(ellipseIn: CGRect(x: x - 3.5, y: y - 3.5, width: 7, height: 7)), with: .color(accent))
        }
    }
}

/// Timestamped transcript, with actions to start transcription or copy it into the note.
private struct TranscriptPane: View {
    @ObservedObject var recorder: VoiceRecorderCoordinator

    var body: some View {
        Group {
            if recorder.isNewRecording {
                placeholder("Finish the recording, then open it from the note to transcribe it.")
            } else if let transcript = recorder.transcript {
                transcriptList(transcript)
            } else {
                switch recorder.transcription {
                case .idle:
                    VStack(spacing: 10) {
                        placeholder("Transcription runs on this Mac. Audio is not sent anywhere.")
                        Button("Transcribe", action: recorder.transcribe)
                    }
                case .running:
                    VStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        placeholder("Transcribing…")
                        Button("Cancel", action: recorder.cancelTranscription)
                            .controlSize(.small)
                    }
                case .failed(let message):
                    VStack(spacing: 10) {
                        placeholder(message)
                        Button("Try Again", action: recorder.transcribe)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }

    private func transcriptList(_ transcript: AudioTranscript) -> some View {
        VStack(spacing: 8) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(transcript.segments) { segment in
                        Button {
                            recorder.seek(to: segment.start)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(AudioTimeFormat.short(segment.start))
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Text(segment.text)
                                    .font(.system(size: 13))
                                    .foregroundStyle(isCurrent(segment) ? Color.accentColor : .primary)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }
            Button("Add Transcript to Note") {
                Task { await recorder.addTranscriptToNote() }
            }
            .controlSize(.small)
        }
    }

    private func isCurrent(_ segment: TranscriptSegment) -> Bool {
        recorder.isPlaying
            && recorder.elapsed >= segment.start
            && recorder.elapsed < segment.start + max(segment.duration, 0.5)
    }
}

/// Red circle to record; a red rounded square while recording, which pauses.
private struct RecordButton: View {
    var phase: VoiceRecorderPhase
    var enabled: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .strokeBorder(Color.primary.opacity(0.25), lineWidth: 2)
                    .frame(width: 48, height: 48)
                if phase == .recording {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.red)
                        .frame(width: 18, height: 18)
                } else {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 38, height: 38)
                }
            }
            .opacity(enabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(label)
        .accessibilityLabel(label)
    }

    private var label: String {
        switch phase {
        case .recording: "Pause Recording"
        case .paused: "Resume Recording"
        default: "Record"
        }
    }
}

private struct CircleIconButton: View {
    var symbol: String
    var help: String
    var size: CGFloat = 22
    var selected = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size > 30 ? 16 : 10, weight: .semibold))
                .frame(width: size, height: size)
                .background(Circle().fill(selected ? Color.accentColor.opacity(0.3) : Color.primary.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}
