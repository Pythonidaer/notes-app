import AVFoundation
import SwiftUI

/// Trims a saved recording into a new note. The original file stays where it is.
@MainActor
final class PhoneTrimClip: ObservableObject {
    let sourceName: String
    let levels: [LevelSample]
    let library: PhoneLibrary
    private let sourceURL: URL
    private let storagePath: String
    private let noteID: String
    private let creation = AudioClipCreation()
    private var sourceDuration = CMTime.zero
    private var sourceHash: String?
    private var player: AVPlayer?
    private var playbackEnd: NSObjectProtocol?
    private var playbackGeneration = 0
    private var loadTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?

    @Published private(set) var duration = 0.0
    @Published private(set) var ready = false
    @Published var start = 0.0
    @Published var end = 0.0
    @Published private(set) var playing = false
    @Published private(set) var saving = false
    @Published var showsSave = false
    @Published var name = ""
    @Published var folderID: String?
    @Published var message: String?

    init(sourceURL: URL, storagePath: String, noteID: String, sourceName: String,
         levels: [LevelSample], duration: TimeInterval, folderID: String?, library: PhoneLibrary) {
        self.sourceURL = sourceURL
        self.storagePath = storagePath
        self.noteID = noteID
        self.sourceName = sourceName
        self.levels = levels
        self.library = library
        self.folderID = folderID
        self.duration = duration
        end = duration
    }

    var selectionDuration: TimeInterval { max(0, end - start) }

    func load() {
        loadTask?.cancel()
        let url = sourceURL
        loadTask = Task { [weak self] in
            do {
                let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                let time = try await asset.load(.duration)
                let hash = try await SavedFileTranscription.hashSource(fileAt: url)
                try Task.checkCancellation()
                guard let self else { return }
                sourceDuration = time
                sourceHash = hash
                ready = true
                let seconds = time.seconds
                guard seconds.isFinite, seconds > 0 else { return }
                duration = seconds
                if end <= 0 || end > seconds { end = seconds }
                start = min(start, max(0, end - 0.1))
            } catch is CancellationError {
            } catch {
                self?.message = error.localizedDescription
            }
        }
    }

    func moveStart(to time: TimeInterval) {
        let next = min(max(0, time), max(0, end - 0.1))
        guard next != start else { return }
        invalidatePlayback()
        start = next
        message = nil
    }

    func moveEnd(to time: TimeInterval) {
        let next = max(min(duration, time), min(duration, start + 0.1))
        guard next != end else { return }
        invalidatePlayback()
        end = next
        message = nil
    }

    func resetSelection() {
        invalidatePlayback()
        start = 0
        end = duration
        message = nil
    }

    func togglePlayback() {
        if playing {
            player?.pause()
            playing = false
            return
        }
        if player != nil {
            player?.play()
            playing = true
            return
        }
        guard let range = selectionRange() else { return }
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
                observeEnd(of: item, generation: generation)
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

    func showSave() {
        invalidatePlayback()
        message = nil
        showsSave = true
    }

    func dismissSave() {
        guard !saving else { return }
        showsSave = false
        saveTask?.cancel()
        message = nil
    }

    func save(onCreated: @escaping (String) -> Void) {
        guard showsSave, !saving, let range = selectionRange(), let sourceHash else {
            message = "The recording is still opening."
            return
        }
        invalidatePlayback()
        message = nil
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = AudioClipCreation.Request(
            sourceURL: sourceURL,
            sourceHash: sourceHash,
            range: range,
            name: trimmed.isEmpty ? "Untitled Clip" : trimmed,
            folderID: folderID
        )
        saving = true
        saveTask = Task { [weak self] in
            guard let self else { return }
            defer {
                saving = false
                saveTask = nil
            }
            do {
                _ = try await creation.save(request, in: PhoneAudioSamples.managedRoot) { audio, folder in
                    try self.library.createClipNote(audio: audio, from: self.noteID, storagePath: self.storagePath, in: folder)
                } present: { note in
                    onCreated(note.id)
                }
                showsSave = false
            } catch is CancellationError {
            } catch {
                message = error.localizedDescription
            }
        }
    }

    func cancel() {
        loadTask?.cancel()
        saveTask?.cancel()
        invalidatePlayback()
    }

    private func selectionRange() -> AudioClipRange? {
        guard sourceDuration.seconds.isFinite, sourceDuration.seconds > 0 else { return nil }
        return try? AudioClipRange(start: start, end: end, sourceDuration: sourceDuration)
    }

    private func activatePlayback() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setActive(true)
    }

    private func observeEnd(of item: AVPlayerItem, generation: Int) {
        if let playbackEnd { NotificationCenter.default.removeObserver(playbackEnd) }
        playbackEnd = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, generation == self.playbackGeneration else { return }
                self.player?.seek(to: .zero)
                self.playing = false
            }
        }
    }

    private func invalidatePlayback() {
        playbackGeneration += 1
        player?.pause()
        player = nil
        playing = false
        if let playbackEnd { NotificationCenter.default.removeObserver(playbackEnd) }
        playbackEnd = nil
    }
}

struct PhoneTrimScreen: View {
    @ObservedObject var trim: PhoneTrimClip
    let onCancel: () -> Void
    let onCreated: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("Trimming")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                HStack {
                    Button(action: onCancel) {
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

            PhoneTrimWaveform(trim: trim)
                .padding(.top, 28)

            if let message = trim.message, !trim.showsSave {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(Color(white: 0.7))
                    .padding(.top, 12)
                    .padding(.horizontal, 24)
            }

            HStack(spacing: 28) {
                trimButton(trim.playing ? "pause.fill" : "play.fill",
                           label: trim.playing ? "Pause" : "Play",
                           fill: Self.waveformRed,
                           foreground: .white,
                           action: trim.togglePlayback)
                trimButton("scissors", label: "Trim", fill: nil, foreground: .white, action: trim.showSave)
                    .disabled(!trim.ready || trim.saving)
                    .accessibilityIdentifier("trim-save")
                trimButton("arrow.left.and.right", label: "Reset Selection", fill: nil, foreground: .white,
                           action: trim.resetSelection)
                    .disabled(trim.start == 0 && trim.end == trim.duration)
            }
            .padding(.top, 28)

            Spacer(minLength: 0)
        }
        .onAppear(perform: trim.load)
        .onDisappear(perform: trim.cancel)
        .sheet(isPresented: $trim.showsSave) {
            PhoneTrimSaveSheet(trim: trim, onCreated: onCreated)
        }
    }

    private func trimButton(
        _ symbol: String, label: String, fill: Color?, foreground: Color, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(foreground)
                .frame(width: 64, height: 64)
                .modifier(TrimControlChrome(fill: fill))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private static let waveformRed = Color(red: 0.86, green: 0.28, blue: 0.32)
}

private struct TrimControlChrome: ViewModifier {
    let fill: Color?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let fill {
            content.background(Circle().fill(fill))
        } else {
            content.phoneGlass(in: Circle(), interactive: true)
        }
    }
}

private struct PhoneTrimWaveform: View {
    @ObservedObject var trim: PhoneTrimClip

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            let labelHeight: CGFloat = 28
            let waveTop = labelHeight + 8
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    draw(in: &context, size: size, width: width, waveTop: waveTop)
                }
                timePill(PhoneRecordingTime.wholeSeconds(trim.selectionDuration))
                    .position(x: midpoint(width: width), y: 14)
                timePill(PhoneRecordingTime.wholeSeconds(trim.start))
                    .position(x: min(width - 28, max(28, x(trim.start, width: width))), y: labelHeight)
                timePill(PhoneRecordingTime.wholeSeconds(trim.end))
                    .position(x: min(width - 28, max(28, x(trim.end, width: width))), y: labelHeight)
                handle(isStart: true, width: width, height: geometry.size.height, waveTop: waveTop)
                handle(isStart: false, width: width, height: geometry.size.height, waveTop: waveTop)
            }
            .coordinateSpace(name: "trimWave")
        }
        .frame(height: 188)
        .accessibilityElement(children: .contain)
    }

    private func timePill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.black)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .accessibilityHidden(true)
    }

    private func handle(isStart: Bool, width: CGFloat, height: CGFloat, waveTop: CGFloat) -> some View {
        let time = isStart ? trim.start : trim.end
        let label = isStart ? "Start boundary" : "End boundary"
        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .stroke(Color.white, lineWidth: 1.5)
                .frame(width: 16, height: 14)
                .overlay {
                    VStack(spacing: 2) {
                        ForEach(0..<3, id: \.self) { _ in
                            Capsule().fill(Color.white).frame(width: 8, height: 1.5)
                        }
                    }
                }
                .padding(.bottom, 4)
        }
        .frame(width: 44, height: height - waveTop)
        .background(alignment: .center) {
            Rectangle().fill(Color.white).frame(width: 2)
        }
        .contentShape(Rectangle())
        .offset(x: x(time, width: width) - 22, y: waveTop)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("trimWave"))
            .onChanged { value in
                let next = trim.duration * value.location.x / width
                if isStart { trim.moveStart(to: next) } else { trim.moveEnd(to: next) }
            })
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(PhoneRecordingTime.wholeSeconds(time))
        .accessibilityAdjustableAction { direction in
            let delta: TimeInterval = direction == .increment ? 0.1 : -0.1
            if isStart { trim.moveStart(to: time + delta) } else { trim.moveEnd(to: time + delta) }
        }
    }

    private func x(_ time: TimeInterval, width: CGFloat) -> CGFloat {
        guard trim.duration > 0 else { return 0 }
        return width * time / trim.duration
    }

    private func midpoint(width: CGFloat) -> CGFloat {
        (x(trim.start, width: width) + x(trim.end, width: width)) / 2
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, width: CGFloat, waveTop: CGFloat) {
        guard trim.duration > 0 else { return }
        let waveHeight = size.height - waveTop
        let midY = waveTop + waveHeight / 2
        let columns = max(1, Int(width / 3))
        var peaks = [Float](repeating: 0, count: columns)
        for sample in trim.levels {
            let column = min(columns - 1, max(0, Int(sample.time / trim.duration * Double(columns))))
            peaks[column] = max(peaks[column], sample.level)
        }
        let startX = x(trim.start, width: width)
        let endX = x(trim.end, width: width)
        let selection = CGRect(x: startX, y: waveTop + 6, width: max(8, endX - startX), height: waveHeight - 16)
        context.fill(Path(roundedRect: selection, cornerRadius: 10), with: .color(Color(white: 0.45).opacity(0.55)))
        for (index, peak) in peaks.enumerated() {
            let fraction = (Double(index) + 0.5) / Double(columns)
            let barX = width * fraction
            let selected = barX >= startX && barX <= endX
            let height = max(2, CGFloat(peak) * (waveHeight - 28) * 0.9)
            let rect = CGRect(x: barX - 1.25, y: midY - height / 2, width: 2.5, height: height)
            let color = selected ? Color(red: 0.95, green: 0.62, blue: 0.66) : Self.waveformRed
            context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(color))
        }
        context.stroke(Path(roundedRect: selection, cornerRadius: 10), with: .color(.white.opacity(0.9)), lineWidth: 1.5)
        var bracket = Path()
        let bracketY: CGFloat = 14
        let gap = min(34, max(0, (endX - startX) / 2 - 8))
        let center = (startX + endX) / 2
        bracket.move(to: CGPoint(x: startX, y: waveTop))
        bracket.addLine(to: CGPoint(x: startX, y: bracketY))
        bracket.addLine(to: CGPoint(x: center - gap, y: bracketY))
        bracket.move(to: CGPoint(x: center + gap, y: bracketY))
        bracket.addLine(to: CGPoint(x: endX, y: bracketY))
        bracket.addLine(to: CGPoint(x: endX, y: waveTop))
        context.stroke(bracket, with: .color(.white), lineWidth: 1.5)
    }

    private static let waveformRed = Color(red: 0.86, green: 0.28, blue: 0.32)
}

private struct PhoneTrimSaveSheet: View {
    @ObservedObject var trim: PhoneTrimClip
    let onCreated: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                PhoneGlassButton(symbol: "xmark", title: "Cancel", action: trim.dismissSave)
                    .disabled(trim.saving)
                Spacer(minLength: 8)
                Text("Save Clip")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                PhoneGlassButton(symbol: "checkmark", title: "Save", fill: PhonePalette.confirmation) {
                    trim.save(onCreated: onCreated)
                }
                .disabled(trim.saving)
                .accessibilityIdentifier("save-clip")
            }
            TextField("Untitled Clip", text: $trim.name)
                .textInputAutocapitalization(.words)
                .padding(.horizontal, 17)
                .frame(height: 54)
                .background(PhonePalette.field, in: Capsule())
                .accessibilityLabel("Name")
            Text("Folder")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(PhonePalette.secondaryInk)
            ScrollView {
                VStack(spacing: 0) {
                    folderRow("Unfiled", depth: 0, id: nil)
                    ForEach(trim.library.folderRows()) { row in
                        folderRow(row.folder.name, depth: row.depth + 1, id: row.folder.id)
                    }
                }
            }
            if let message = trim.message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            if trim.saving {
                ProgressView("Saving clip")
                    .frame(maxWidth: .infinity)
            }
        }
        .foregroundStyle(PhonePalette.ink)
        .padding(PhoneBrowseLayout.inset)
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        .presentationBackground(PhonePalette.surface)
        .interactiveDismissDisabled(trim.saving)
    }

    private func folderRow(_ name: String, depth: Int, id: String?) -> some View {
        Button {
            trim.folderID = id
        } label: {
            HStack {
                Text(name)
                    .padding(.leading, CGFloat(min(depth, 6)) * 16)
                Spacer()
                if trim.folderID == id {
                    Image(systemName: "checkmark")
                        .foregroundStyle(PhonePalette.confirmation)
                }
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(trim.folderID == id ? .isSelected : [])
    }
}
