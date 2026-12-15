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
        var replacing: Bool
        var generation: Int
    }

    private var queue: [Job] = []
    private var activePath: String?
    private var pumping = false
    private var generation: [String: Int] = [:]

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

    func isWorking(on storagePath: String) -> Bool {
        activePath == storagePath || queue.contains { $0.path == storagePath }
    }

    /// Recognizes `url` unless this path already has a transcript or is already queued.
    /// A promoted file is recognized before files that are only waiting in the library.
    func prepare(storagePath: String, url: URL, promoted: Bool = false) {
        guard !storagePath.isEmpty else { return }
        if transcripts[storagePath] != nil || activePath == storagePath { return }
        if let index = queue.firstIndex(where: { $0.path == storagePath }) {
            if promoted, index > 0, !queue[index].replacing {
                let job = queue.remove(at: index)
                queue.insert(job, at: 0)
            }
            return
        }
        enqueue(storagePath: storagePath, url: url, replacing: false, promoted: promoted)
    }

    /// Recognizes `url` again and replaces the transcript saved for this file.
    func transcribeAgain(storagePath: String, url: URL) {
        guard !storagePath.isEmpty else { return }
        let next = (generation[storagePath] ?? 0) + 1
        generation[storagePath] = next
        transcripts[storagePath] = nil
        messages[storagePath] = "Transcribing"
        queue.removeAll { $0.path == storagePath }
        queue.insert(Job(path: storagePath, url: url, replacing: true, generation: next), at: 0)
        if activePath != storagePath { pump() }
    }

    /// Queues each file that does not already have a transcript. A saved sidecar is reused.
    func transcribeMissing(_ items: [AudioLibraryItem]) {
        for item in items where !hasTranscript(for: item.storagePath) {
            prepare(storagePath: item.storagePath, url: item.fileURL)
        }
    }

    private func enqueue(storagePath: String, url: URL, replacing: Bool, promoted: Bool) {
        let job = Job(
            path: storagePath,
            url: url,
            replacing: replacing,
            generation: generation[storagePath] ?? 0
        )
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
                fileAt: job.url, storagePath: job.path, cacheRoot: job.replacing ? nil : root
            )
            guard job.generation == generation[job.path] ?? 0 else { return }
            let saved: AudioTranscript
            if job.replacing {
                try TranscriptStorage.save(transcript, in: root)
                saved = transcript
            } else {
                saved = try TranscriptStorage.saveIfNeeded(transcript, in: root)
            }
            transcripts[job.path] = saved
            messages[job.path] = nil
            NotificationCenter.default.post(
                name: .phoneTranscriptUpdated, object: nil, userInfo: ["path": job.path]
            )
        } catch is CancellationError {
            guard job.generation == generation[job.path] ?? 0 else { return }
            messages[job.path] = nil
        } catch {
            guard job.generation == generation[job.path] ?? 0 else { return }
            messages[job.path] = error.localizedDescription
        }
    }
}

/// The saved recording's transcript. Scrolling down moves the clock and transport away.
struct PhoneSavedTranscript: View {
    @ObservedObject var recording: PhoneNoteRecording
    @Binding var controlsAway: Bool
    @Binding var query: String
    @ObservedObject private var transcription = PhoneTranscription.shared
    @State private var lastOffset: CGFloat = 0
    @State private var travel: CGFloat = 0
    @State private var acceptScroll = true
    @State private var primedScroll = false

    var body: some View {
        let paragraphs = transcription.segments(for: recording.storagePath)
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
            .padding(.bottom, 8)
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: TranscriptScrollOffset.self,
                        value: geometry.frame(in: .named("savedTranscript")).minY
                    )
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .coordinateSpace(name: "savedTranscript")
        .onPreferenceChange(TranscriptScrollOffset.self) { minY in
            if #available(iOS 18, *) { return }
            followScroll(-minY)
        }
        .modifier(TranscriptOffsetTracker(follow: followScroll))
        .accessibilityIdentifier("recording-transcript")
        .onAppear {
            if let url = recording.reviewFileURL {
                transcription.prepare(storagePath: recording.storagePath, url: url, promoted: true)
            }
        }
    }

    /// `offset` grows as the transcript scrolls down. That translates the controls away.
    /// Scrolling back up brings them back. The title stays outside this view.
    private func followScroll(_ offset: CGFloat) {
        let delta = offset - lastOffset
        lastOffset = offset
        guard primedScroll else {
            primedScroll = true
            return
        }
        guard acceptScroll else { return }
        if offset < 8 {
            travel = 0
            setControlsAway(false)
            return
        }
        travel += delta
        if travel > 36 {
            travel = 0
            setControlsAway(true)
        } else if travel < -36 {
            travel = 0
            setControlsAway(false)
        }
    }

    private func setControlsAway(_ away: Bool) {
        guard away != controlsAway else { return }
        controlsAway = away
        acceptScroll = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(420))
            acceptScroll = true
        }
    }

    private func matches(_ text: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return true }
        return text.localizedStandardContains(term)
    }
}

private struct TranscriptOffsetTracker: ViewModifier {
    var follow: (CGFloat) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y
            } action: { _, offset in
                follow(offset)
            }
        } else {
            content
        }
    }
}

private struct TranscriptScrollOffset: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
