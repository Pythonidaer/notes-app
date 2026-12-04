import AppKit
import SwiftUI

/// The recorder beside the note, laid out like the Notes audio panel.
struct VoiceRecorderPanel: View {
    @ObservedObject var recorder: VoiceRecorderCoordinator
    var colorSchemeName: String

    @State private var renameShown = false
    @State private var pendingName = ""
    #if NOTES_DEV
    @State private var replaceTranscriptShown = false
    @ObservedObject private var transcriptionQueue = AudioTranscriptionQueue.shared
    #endif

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
                        #if NOTES_DEV
                        .background(AudioAppearance.waveformFill(isDark: colorSchemeName == "dark"))
                        #endif
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let message = statusMessage {
                statusView(message)
            }
            Text(AudioTimeFormat.clock(recorder.displayTime))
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
        .frame(maxHeight: .infinity)
        .background(AudioAppearance.panelFill(for: colorSchemeName))
        #if NOTES_DEV
        .alert("Replace Saved Transcript?", isPresented: $replaceTranscriptShown) {
            Button("Transcribe Again", action: recorder.transcribeAgain)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Notes will replace this recording’s saved transcript after transcription succeeds and the new result is saved.")
        }
        #endif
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
                    Text(AudioTimeFormat.short(recorder.isNewRecording ? recorder.recordedDuration : recorder.duration))
                        .monospacedDigit()
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            #if NOTES_DEV
            moreMenu
                .modifier(AudioHeaderControl())
            Button {
                Task { await recorder.finish() }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: AudioHeaderControl.diameter, height: AudioHeaderControl.diameter)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(AudioHeaderControl())
            .help("Close")
            .accessibilityLabel("Close")
            #else
            moreMenu
            CircleIconButton(symbol: "xmark", help: "Close") {
                Task { await recorder.finish() }
            }
            #endif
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
            if !recorder.isNewRecording, !recorder.transcriptSegments.isEmpty {
                Button {
                    Task { await recorder.addTranscriptToNote() }
                } label: {
                    Label("Add Transcript to Note", systemImage: "text.insert")
                }
            }
            Button {
                recorder.copyTranscript()
            } label: {
                Label("Copy Transcript", systemImage: "doc.on.doc")
            }
            .disabled(recorder.transcriptSegments.isEmpty)
            Button {
                recorder.saveCopy()
            } label: {
                Label("Save Attachment…", systemImage: "folder")
            }
            .disabled(recorder.isNewRecording)
            #if NOTES_DEV
            if !recorder.isNewRecording {
                Button(action: recorder.trimClip) {
                    Label("Trim Clip", systemImage: "scissors")
                }
                .disabled(!recorder.canTrimClip)
                Button {
                    replaceTranscriptShown = true
                } label: {
                    Label("Transcribe Again…", systemImage: "arrow.clockwise")
                }
                .disabled(!recorder.canTranscribeAgain)
            }
            #endif
            Divider()
            Button(role: .destructive) {
                Task { await recorder.delete() }
            } label: {
                Label(recorder.isNewRecording ? "Delete" : "Remove from Note", systemImage: "trash")
            }
        } label: {
            #if NOTES_DEV
            Image(nsImage: AudioHeaderControl.menuSymbol)
            #else
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.primary.opacity(0.12)))
            #endif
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
            AudioPlayPauseButton(isPlaying: recorder.isPlaying, action: recorder.togglePlayback)
            Button {
                recorder.skip(by: 15)
            } label: {
                Image(systemName: "goforward.15")
                    .font(.system(size: 19))
            }
            .help("Forward 15 Seconds")
        }
        .buttonStyle(.plain)
        .foregroundStyle(recorder.canPlay ? Color.primary : Color.secondary.opacity(0.6))
        .disabled(!recorder.canPlay)
    }

    private var bottomControls: some View {
        HStack(spacing: 12) {
            CircleIconButton(
                symbol: "quote.bubble",
                help: recorder.showsTranscript ? "Hide Transcript" : "Show Transcript",
                size: 40,
                selected: recorder.showsTranscript
            ) {
                recorder.toggleTranscript()
            }
            RecordControl(phase: recorder.phase, enabled: recorder.canToggleRecording) {
                recorder.toggleRecording()
            }
            .frame(maxWidth: .infinity)
            CircleIconButton(
                symbol: "checkmark",
                help: "Done",
                size: 40,
                fill: recorder.isReadyToAdd ? Color.accentColor : nil
            ) {
                Task { await recorder.finish() }
            }
            .disabled(recorder.phase == .finalizing || recorder.phase == .requestingPermission)
        }
        .animation(.easeInOut(duration: 0.2), value: recorder.phase)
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

enum AudioAppearance {
    static func panelFill(for colorSchemeName: String) -> Color {
        #if NOTES_DEV
        if colorSchemeName == "dark" { return Color(white: 20.0 / 255) }
        #endif
        return NoteChrome.noteFill(for: colorSchemeName)
    }

    #if NOTES_DEV
    static func waveformFill(isDark: Bool) -> Color {
        isDark ? Color(white: 24.0 / 255) : .clear
    }
    #endif
}

#if NOTES_DEV
private struct AudioHeaderControl: ViewModifier {
    static let diameter: CGFloat = 22
    @State private var hovered = false

    // The borderless menu adds three points per side. Give it a padded image that
    // leaves the same 22-point click target as the adjacent button.
    static let menuSymbol: NSImage = {
        let size = NSSize(width: diameter - 6, height: diameter)
        let symbol = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        let image = NSImage(size: size, flipped: false) { rect in
            if let symbol {
                symbol.draw(in: NSRect(x: rect.midX - symbol.size.width / 2,
                                       y: rect.midY - symbol.size.height / 2,
                                       width: symbol.size.width, height: symbol.size.height))
            }
            return true
        }
        image.isTemplate = true
        return image
    }()

    func body(content: Content) -> some View {
        content
            .frame(width: Self.diameter, height: Self.diameter)
            .background(Circle().fill(Color.primary.opacity(hovered ? 0.18 : 0.12)))
            .onHover { hovered = $0 }
    }
}
#endif

/// Recorded audio scrolling past a fixed playhead, as in Notes. Dragging scrubs when the audio can be played.
private struct AudioWaveformView: View {
    @ObservedObject var recorder: VoiceRecorderCoordinator
    @State private var dragStartTime: TimeInterval?

    private let pointsPerSecond: CGFloat = 120
    private let tickAreaHeight: CGFloat = 26

    var body: some View {
        Canvas { context, size in
            draw(in: &context, size: size)
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { value in
                    guard recorder.canPlay else { return }
                    let start = dragStartTime ?? recorder.displayTime
                    dragStartTime = start
                    recorder.seek(to: start - Double(value.translation.width / pointsPerSecond))
                }
                .onEnded { _ in dragStartTime = nil }
        )
        .accessibilityElement()
        .accessibilityLabel("Waveform")
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let waveHeight = max(0, size.height - tickAreaHeight)
        let playheadX = size.width / 2
        let now = recorder.displayTime
        let firstVisible = now - Double(playheadX / pointsPerSecond)
        let lastVisible = now + Double((size.width - playheadX) / pointsPerSecond)
        let levels = recorder.levels
        for index in AudioLevel.visibleRange(of: levels, from: firstVisible, to: lastVisible) {
            let sample = levels[index]
            let x = playheadX + CGFloat(sample.time - now) * pointsPerSecond - AudioWaveformStyle.barWidth
            AudioWaveformStyle.drawBar(in: &context, x: x, height: waveHeight, level: sample.level,
                                      played: sample.time <= now + 0.001)
        }
        drawTicks(in: &context, width: size.width, playheadX: playheadX, waveHeight: waveHeight, now: now)
        AudioWaveformStyle.drawPlayhead(in: &context, x: playheadX, height: waveHeight)
    }

    /// Quarter-second marks with a label every second, scrolling with the audio.
    private func drawTicks(in context: inout GraphicsContext, width: CGFloat, playheadX: CGFloat, waveHeight: CGFloat, now: TimeInterval) {
        context.stroke(
            Path { path in
                path.move(to: CGPoint(x: 0, y: waveHeight))
                path.addLine(to: CGPoint(x: width, y: waveHeight))
            },
            with: .color(.secondary.opacity(0.3)),
            lineWidth: 0.5
        )
        let first = Int(((now - Double(playheadX / pointsPerSecond)) * 4).rounded(.down))
        let last = Int(((now + Double((width - playheadX) / pointsPerSecond)) * 4).rounded(.up))
        guard last >= max(0, first) else { return }
        for quarter in max(0, first)...last {
            let time = Double(quarter) / 4
            let x = playheadX + CGFloat(time - now) * pointsPerSecond
            let whole = quarter % 4 == 0
            context.stroke(
                Path { path in
                    path.move(to: CGPoint(x: x, y: waveHeight))
                    path.addLine(to: CGPoint(x: x, y: waveHeight - (whole ? 8 : 4)))
                },
                with: .color(.secondary.opacity(whole ? 0.6 : 0.35)),
                lineWidth: 0.5
            )
            guard whole else { continue }
            context.draw(
                Text(AudioTimeFormat.short(time))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary),
                at: CGPoint(x: x, y: waveHeight + 13)
            )
        }
    }

}

struct AudioPlayPauseButton: View {
    let isPlaying: Bool
    let action: () -> Void

    var body: some View {
        let title = isPlaying ? "Pause" : "Play"
        Button(action: action) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 22))
                .frame(width: 28)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
    }
}

enum AudioWaveformStyle {
    static let barWidth: CGFloat = 1.5
    private static let recordedColor = Color(red: 1, green: 0.27, blue: 0.23)

    static func drawBar(in context: inout GraphicsContext, x: CGFloat, height: CGFloat, level: Float,
                        played: Bool, isSelected: Bool = true) {
        let barHeight = max(1.5, CGFloat(level) * min(height, 360) * 0.85)
        let rect = CGRect(x: x, y: (height - barHeight) / 2, width: barWidth, height: barHeight)
        let color = played ? recordedColor : Color.secondary.opacity(isSelected ? 0.5 : 0.24)
        context.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2), with: .color(color))
    }

    static func drawPlayhead(in context: inout GraphicsContext, x: CGFloat, height: CGFloat) {
        let accent = Color.accentColor
        context.stroke(
            Path { path in
                path.move(to: CGPoint(x: x, y: 4))
                path.addLine(to: CGPoint(x: x, y: height))
            },
            with: .color(accent),
            lineWidth: 1.5
        )
        for y in [CGFloat(4), height] {
            context.fill(Path(ellipseIn: CGRect(x: x - 3.5, y: y - 3.5, width: 7, height: 7)), with: .color(accent))
        }
    }
}

/// The live transcript while recording, or a clip's saved transcript.
private struct TranscriptPane: View {
    @ObservedObject var recorder: VoiceRecorderCoordinator
    @Environment(\.colorScheme) private var colorScheme
    @State private var wordTiming: TranscriptWordTiming?

    var body: some View {
        Group {
            if !recorder.transcriptSegments.isEmpty {
                VStack(spacing: 6) {
                    #if NOTES_DEV
                    if recorder.transcription == .running {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("Working on transcript…").font(.caption)
                            Button("Cancel", action: recorder.cancelTranscription)
                        }
                    } else if case .failed(let message) = recorder.transcription {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                    }
                    #endif
                    if let message = recorder.transcriptSaveError {
                        Text("Transcript could not be saved. " + message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Retry Save", action: recorder.retryTranscriptSave)
                            .disabled(recorder.transcription == .running)
                    }
                    transcriptList
                }
            } else if recorder.isNewRecording {
                placeholder(recorder.liveTranscriptMessage ?? newRecordingHint)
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
                        placeholder("Waiting for transcript…")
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

    private var newRecordingHint: String {
        switch recorder.phase {
        case .recording: "Listening…"
        case .paused: "No speech yet."
        default: "Speech is transcribed on this Mac as you record."
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var transcriptList: some View {
        ScrollViewReader { proxy in
            let activeWord = recorder.isPlaying && colorScheme == .dark
                ? wordTiming?.word(at: recorder.playbackTime) : nil
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if recorder.isNewRecording {
                        ForEach(recorder.liveSegments) { segment in
                            transcriptRow(segment)
                                .id(segment.id)
                        }
                    } else if let transcript = recorder.transcript {
                        ForEach(transcript.sidebarRows) { row in
                            transcriptRow(
                                row.segment,
                                highlightedWord: activeWord?.passageIndex == row.id ? activeWord?.range : nil
                            )
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .onChange(of: recorder.transcript, initial: true) { _, transcript in
                wordTiming = transcript.map {
                    TranscriptWordTiming(segments: $0.segments, locale: Locale(identifier: $0.localeIdentifier))
                }
            }
            .onChange(of: recorder.liveSegments.count) { _, _ in
                guard recorder.phase == .recording, let last = recorder.liveSegments.last else { return }
                proxy.scrollTo(last.id, anchor: .bottom)
            }
        }
    }

    private func transcriptRow(
        _ segment: TranscriptSegment,
        highlightedWord: NSRange? = nil
    ) -> some View {
        Button {
            recorder.seek(to: segment.start)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                passageText(segment, highlightedWord: highlightedWord)
                    .font(.system(size: 13))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func passageText(_ segment: TranscriptSegment, highlightedWord: NSRange?) -> Text {
        let text = segment.text
        if let highlightedWord, let range = Range(highlightedWord, in: text) {
            var styled = AttributedString(text)
            styled.foregroundColor = .secondary
            if let start = AttributedString.Index(range.lowerBound, within: styled),
               let end = AttributedString.Index(range.upperBound, within: styled) {
                styled[start..<end].foregroundColor = .white
            }
            return Text(styled)
        }
        return Text(text).foregroundColor(.secondary)
    }

}

/// Record (red circle), Pause (wide pill with red bars), and Resume (red pill), as in Notes.
private struct RecordControl: View {
    var phase: VoiceRecorderPhase
    var enabled: Bool
    var action: () -> Void

    private let red = Color(red: 1, green: 0.27, blue: 0.23)

    var body: some View {
        Button(action: action) {
            content
                .contentShape(Rectangle())
                .opacity(enabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(label)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .recording:
            pill(fill: Color.primary.opacity(0.1)) {
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(red).frame(width: 6, height: 20)
                    RoundedRectangle(cornerRadius: 2).fill(red).frame(width: 6, height: 20)
                }
            }
        case .paused:
            pill(fill: red.opacity(0.22)) {
                Text("RESUME")
                    .font(.system(size: 14, weight: .bold))
                    .tracking(0.4)
                    .foregroundStyle(red)
            }
        default:
            ZStack {
                Circle()
                    .strokeBorder(Color.primary.opacity(0.25), lineWidth: 2)
                    .frame(width: 48, height: 48)
                Circle()
                    .fill(red)
                    .frame(width: 38, height: 38)
            }
            .frame(height: 48)
        }
    }

    private func pill<Label: View>(fill: Color, @ViewBuilder label: () -> Label) -> some View {
        Capsule()
            .fill(fill)
            .frame(height: 48)
            .frame(maxWidth: .infinity)
            .overlay { label() }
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
    /// A solid fill with a white symbol, such as Done when there is audio to add.
    var fill: Color?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size > 30 ? 16 : 10, weight: .semibold))
                .foregroundStyle(fill == nil ? Color.primary : Color.white)
                .frame(width: size, height: size)
                .background(Circle().fill(background))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private var background: Color {
        if let fill { return fill }
        return selected ? Color.accentColor.opacity(0.3) : Color.primary.opacity(0.12)
    }
}
