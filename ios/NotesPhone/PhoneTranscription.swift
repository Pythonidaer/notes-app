import AVFoundation
import SwiftUI

extension Notification.Name {
    static let phoneTranscriptUpdated = Notification.Name("phoneTranscriptUpdated")
}

/// On-device transcripts for files in the phone sandbox. Audio is not sent anywhere.
@MainActor
final class PhoneTranscription: ObservableObject {
    static let shared = PhoneTranscription()

    @Published private(set) var transcripts: [String: AudioTranscript] = [:]
    @Published private(set) var messages: [String: String] = [:]

    private struct Job {
        var path: String
        var url: URL
    }

    private var queue: [Job] = []
    private var activePath: String?
    private var pumping = false

    private init() {}

    func segments(for storagePath: String) -> [TranscriptSegment] {
        transcripts[storagePath]?.segments ?? []
    }

    func hasTranscript(for storagePath: String) -> Bool {
        !segments(for: storagePath).isEmpty
    }

    func preview(for storagePath: String) -> String {
        let text = segments(for: storagePath).map(\.text).joined(separator: " ")
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty else { return "" }
        if collapsed.count <= 160 { return collapsed }
        return String(collapsed.prefix(157)) + "…"
    }

    func message(for storagePath: String) -> String? {
        messages[storagePath]
    }

    /// Recognizes `url` unless this path already has a transcript or is already queued.
    /// A promoted file is recognized before files that are only waiting in the library.
    func prepare(storagePath: String, url: URL, promoted: Bool = false) {
        guard !storagePath.isEmpty else { return }
        if transcripts[storagePath] != nil || activePath == storagePath { return }
        if let index = queue.firstIndex(where: { $0.path == storagePath }) {
            if promoted, index > 0 {
                let job = queue.remove(at: index)
                queue.insert(job, at: 0)
            }
            return
        }
        let job = Job(path: storagePath, url: url)
        if promoted { queue.insert(job, at: 0) } else { queue.append(job) }
        pump()
    }

    private func pump() {
        guard !pumping, let job = queue.first else { return }
        pumping = true
        queue.removeFirst()
        activePath = job.path
        messages[job.path] = "Transcribing"
        Task { [weak self] in
            await self?.recognize(job)
            self?.activePath = nil
            self?.pumping = false
            self?.pump()
        }
    }

    private func recognize(_ job: Job) async {
        let root = PhoneAudioSamples.managedRoot
        do {
            let transcript = try await TranscriptionService.transcribe(
                fileAt: job.url, storagePath: job.path, cacheRoot: root
            )
            let saved = try TranscriptStorage.saveIfNeeded(transcript, in: root)
            transcripts[job.path] = saved
            messages[job.path] = nil
            NotificationCenter.default.post(
                name: .phoneTranscriptUpdated, object: nil, userInfo: ["path": job.path]
            )
        } catch is CancellationError {
            messages[job.path] = nil
        } catch {
            messages[job.path] = error.localizedDescription
        }
    }
}

/// Transcript for a saved recording. Scrolling it away hides the clock and transport.
struct PhoneSavedTranscript: View {
    @ObservedObject var recording: PhoneNoteRecording
    @ObservedObject private var transcription = PhoneTranscription.shared
    @State private var scrolled = false
    @State private var showsSearch = false
    @State private var query = ""

    var body: some View {
        let paragraphs = transcription.segments(for: recording.storagePath)
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if paragraphs.isEmpty {
                        Text(transcription.message(for: recording.storagePath) ?? "Transcribing")
                            .font(.body)
                            .foregroundStyle(Color(white: 0.62))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, segment in
                            Text(segment.text)
                                .font(.body)
                                .foregroundStyle(matches(segment.text) ? Color.white : Color(white: 0.38))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 22)
                .padding(.bottom, scrolled ? 96 : 230)
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(
                            key: TranscriptScrollOffset.self,
                            value: geometry.frame(in: .named("savedTranscript")).minY
                        )
                    }
                }
            }
            .coordinateSpace(name: "savedTranscript")
            .onPreferenceChange(TranscriptScrollOffset.self) { offset in
                let next = offset < -28
                if next != scrolled {
                    scrolled = next
                    if !next { showsSearch = false }
                }
            }
            .accessibilityIdentifier("recording-transcript")

            if scrolled {
                searchControl
                    .padding(.bottom, 18)
            } else {
                playbackControls
            }
        }
        .onAppear {
            if let url = recording.reviewFileURL {
                transcription.prepare(storagePath: recording.storagePath, url: url, promoted: true)
            }
        }
    }

    private var playbackControls: some View {
        VStack(spacing: 18) {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: recording.phase != .playing)) { context in
                Text(PhoneRecordingTime.clock(recording.displayPosition(at: context.date)))
                    .font(.system(size: 48, weight: .medium, design: .rounded))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .accessibilityIdentifier("recording-clock")
            }
            HStack {
                control("gobackward.15", label: "Back 15 Seconds") { recording.skip(by: -15) }
                Spacer()
                control(recording.phase == .playing ? "pause.fill" : "play.fill",
                        label: recording.phase == .playing ? "Pause" : "Play", size: 30) {
                    recording.togglePlayback()
                }
                Spacer()
                control("goforward.15", label: "Forward 15 Seconds") { recording.skip(by: 15) }
            }
            .disabled(!recording.canReview)
            .foregroundStyle(recording.canReview ? Color.white : Color(white: 0.38))
            HStack {
                Image(systemName: "text.bubble")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .phoneGlass(in: Circle(), interactive: true)
                    .accessibilityLabel("Transcript")
                Spacer()
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
        .background {
            LinearGradient(colors: [.clear, .black, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: 250)
                .allowsHitTesting(false)
        }
    }

    private var searchControl: some View {
        VStack(spacing: 10) {
            if showsSearch {
                TextField("Search transcript", text: $query)
                    .textInputAutocapitalization(.never)
                    .padding(.horizontal, 16)
                    .frame(height: 44)
                    .background(Color(white: 0.16), in: Capsule())
                    .foregroundStyle(.white)
                    .accessibilityLabel("Search transcript")
            }
            Button {
                showsSearch.toggle()
            } label: {
                Label("Search", systemImage: "magnifyingglass")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(PhonePalette.confirmation, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("transcript-search")
        }
        .padding(.horizontal, 24)
    }

    private func matches(_ text: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return true }
        return text.localizedStandardContains(term)
    }

    private func control(_ symbol: String, label: String, size: CGFloat = 26, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .regular))
                .frame(width: 52, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private struct TranscriptScrollOffset: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
