#if NOTES_DEV
import AppKit
import AVFoundation
import Combine
import SwiftUI

@MainActor
final class AudioClipEditorController: NSWindowController, NSWindowDelegate {
    private let editor: AudioClipEditor
    private let onClose: () -> Void

    init(sourceURL: URL, storagePath: String, source: NoteDetail, sourceName: String,
         levels: [LevelSample], store: LibraryStore, onClose: @escaping () -> Void) {
        self.onClose = onClose
        editor = AudioClipEditor(sourceURL: sourceURL, storagePath: storagePath, source: source,
                                 sourceName: sourceName, levels: levels, store: store)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 242),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Trim Clip"
        window.appearance = NSAppearance(named: store.colorSchemeName == "dark" ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        let hosting = NSHostingController(rootView: AudioClipEditorView(editor: editor))
        hosting.sizingOptions = [.minSize]
        window.contentViewController = hosting
        window.contentMinSize = NSSize(width: 500, height: 222)
        window.setContentSize(NSSize(width: 760, height: 242))
        window.center()
        window.delegate = self
        editor.dismiss = { [weak window] in window?.close() }
        editor.loadSource()
    }

    required init?(coder: NSCoder) { nil }

    func windowWillClose(_ notification: Notification) {
        editor.cancel()
        onClose()
    }
}

@MainActor
private final class AudioClipEditor: ObservableObject {
    let sourceName: String
    let levels: [LevelSample]
    let store: LibraryStore
    let playback = AudioPlaybackCoordinator.shared
    private let sourceURL: URL
    private let storagePath: String
    private let noteID: String
    private let previewID = UUID()
    private let creation = AudioClipCreation()
    private var sourceHash: String?
    private var loadTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var sourceDuration = CMTime.zero
    private var previewSource: AudioPlaybackCoordinator.Source { .recordingPreview(previewID) }

    @Published private(set) var duration = 0.0
    @Published private(set) var range: AudioClipRange?
    @Published private var queuedSeek: Double?
    @Published private(set) var saving = false
    @Published private(set) var saved = false
    @Published var message: String?
    @Published var showsSaveSheet = false
    @Published var name = ""
    @Published var folderID: String?
    var dismiss: () -> Void = {}

    init(sourceURL: URL, storagePath: String, source: NoteDetail, sourceName: String,
         levels: [LevelSample], store: LibraryStore) {
        self.sourceURL = sourceURL
        self.storagePath = storagePath
        self.sourceName = sourceName
        self.levels = levels
        self.store = store
        noteID = source.id
        folderID = source.folderID
    }

    func loadSource() {
        loadTask = Task { [weak self, sourceURL] in
            do {
                let asset = AVURLAsset(url: sourceURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                let time = try await asset.load(.duration)
                let selection = try AudioClipRange(start: 0, end: time.seconds, sourceDuration: time)
                let hash = try await SavedFileTranscription.hashSource(fileAt: sourceURL)
                try Task.checkCancellation()
                guard let self else { return }
                sourceDuration = time
                sourceHash = hash
                duration = time.seconds
                range = selection
            } catch is CancellationError {
            } catch {
                self?.message = error.localizedDescription
            }
        }
    }

    func sourcePlayhead(for state: AudioPlaybackCoordinator.State) -> Double {
        guard let range else { return 0 }
        if state.source == previewSource { return min(range.end, range.start + state.elapsed) }
        return queuedSeek ?? range.start
    }

    func isPlaying(_ state: AudioPlaybackCoordinator.State) -> Bool {
        state.source == previewSource && state.isPlaying
    }

    func seek(to seconds: Double) {
        guard let range else { return }
        let target = min(range.end, max(range.start, seconds))
        if playback.state.source == previewSource {
            playback.seek(to: target - range.start, in: previewSource)
        } else {
            queuedSeek = target
        }
    }

    func moveBoundary(isStart: Bool, to seconds: Double) {
        guard let range else { return }
        let minimum = min(range.duration, 0.001)
        let target = min(duration, max(0, seconds))
        let start = isStart ? min(target, max(0, range.end - minimum)) : range.start
        let end = isStart ? range.end : max(target, min(duration, range.start + minimum))
        if let selection = try? AudioClipRange(start: start, end: end, sourceDuration: sourceDuration) {
            setRange(selection)
        }
    }

    func resetSelection() {
        guard let selection = try? AudioClipRange(start: 0, end: duration, sourceDuration: sourceDuration) else { return }
        invalidatePreview()
        range = selection
        message = nil
    }

    private func setRange(_ selection: AudioClipRange) {
        guard range != selection else { return }
        invalidatePreview()
        range = selection
        message = nil
    }

    func togglePlayback() {
        guard let range else { return }
        if playback.state.source == previewSource {
            playback.togglePlayback(for: previewSource)
            return
        }
        if previewTask != nil {
            cancelPreparation()
            return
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
                if let queuedSeek, queuedSeek < range.end {
                    playback.seek(to: queuedSeek - range.start, in: previewSource)
                }
                queuedSeek = nil
                playback.togglePlayback(for: previewSource)
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                previewTask = nil
                message = error.localizedDescription
            }
        }
    }

    private func cancelPreparation() {
        previewTask?.cancel()
        previewTask = nil
    }

    private func invalidatePreview() {
        cancelPreparation()
        queuedSeek = nil
        playback.stopPlayback(for: previewSource)
    }

    func showSaveSheet() {
        cancelPreparation()
        if isPlaying(playback.state) { playback.togglePlayback(for: previewSource) }
        message = nil
        showsSaveSheet = true
    }

    func dismissSaveSheet() {
        showsSaveSheet = false
        saveTask?.cancel()
        message = nil
    }

    func save() {
        guard showsSaveSheet, !saving, !saved, let range, let sourceHash else { return }
        invalidatePreview()
        message = nil
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = AudioClipCreation.Request(sourceURL: sourceURL, sourceHash: sourceHash, range: range,
                                                name: trimmed.isEmpty ? "Untitled Clip" : trimmed, folderID: folderID)
        saving = true
        saveTask = Task { [weak self] in
            guard let self else { return }
            defer {
                saving = false
                saveTask = nil
            }
            do {
                let storage = try LibraryStorage.current()
                let outcome = try await creation.save(request, in: storage.managedAudio) { audio, folder in
                    try self.store.createClipNote(audio: audio, from: self.noteID, storagePath: self.storagePath,
                                                  sourceURL: self.sourceURL, in: folder,
                                                  using: LibraryStorage.current())
                } present: { note in
                    guard let presenter = self.store.noteWindowPresenter else {
                        throw LibraryError.message("The new note could not open.")
                    }
                    try presenter.showCreatedClip(note.id)
                }
                saved = true
                showsSaveSheet = false
                switch outcome {
                case .presented:
                    dismiss()
                case .saved(let error):
                    message = "Clip saved. \(error)"
                }
            } catch is CancellationError {
            } catch {
                message = error.localizedDescription
            }
        }
    }

    func cancel() {
        loadTask?.cancel()
        invalidatePreview()
        saveTask?.cancel()
    }
}

private struct AudioClipEditorView: View {
    @ObservedObject var editor: AudioClipEditor
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(editor.sourceName)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
            ClipWaveform(editor: editor, playback: editor.playback)
                .frame(minHeight: 85, maxHeight: .infinity)
                .background(AudioAppearance.waveformFill(isDark: colorScheme == .dark))
            HStack {
                if let range = editor.range {
                    Text("\(AudioTimeFormat.clock(range.start)) – \(AudioTimeFormat.clock(range.end))")
                        .accessibilityLabel("Selection boundaries")
                        .accessibilityValue("\(AudioTimeFormat.clock(range.start)) to \(AudioTimeFormat.clock(range.end))")
                    Spacer()
                    Text("Duration \(AudioTimeFormat.clock(range.duration))")
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            if let message = editor.message, !editor.showsSaveSheet {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 14) {
                ClipPlayPause(editor: editor, playback: editor.playback)
                Button(action: editor.resetSelection) {
                    Image(systemName: "arrow.left.and.right")
                        .font(.system(size: 19))
                        .frame(width: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Reset Selection")
                .help("Reset Selection")
                Spacer()
                if editor.saving { ProgressView().controlSize(.small) }
                Button("Trim", action: editor.showSaveSheet)
                    .keyboardShortcut(.defaultAction)
            }
            .disabled(editor.range == nil || editor.saving || editor.saved)
        }
        .padding(18)
        .frame(minWidth: 500, minHeight: 222)
        .background(AudioAppearance.panelFill(for: colorScheme == .dark ? "dark" : "light"))
        .sheet(isPresented: $editor.showsSaveSheet) {
            ClipSaveSheet(editor: editor, store: editor.store)
        }
        .onExitCommand(perform: editor.dismiss)
    }
}

private struct ClipSaveSheet: View {
    @ObservedObject var editor: AudioClipEditor
    @ObservedObject var store: LibraryStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Name")
                    TextField("Name", text: $editor.name, prompt: Text("Untitled Clip"))
                        .labelsHidden()
                        .accessibilityLabel("Name")
                }
                GridRow {
                    Text("Folder")
                    Picker("Folder", selection: $editor.folderID) {
                        ForEach(audioMoveFolderEntries(store.folders), id: \.0) { id, name, depth in
                            Text(String(repeating: "  ", count: depth) + name).tag(id)
                        }
                    }
                    .labelsHidden()
                    .accessibilityLabel("Folder")
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .disabled(editor.saving)
            if let message = editor.message {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                if editor.saving { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel, action: editor.dismissSaveSheet)
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: editor.save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(editor.saving)
            }
        }
        .padding(20)
        .frame(width: 360)
    }
}

private struct ClipPlayPause: View {
    @ObservedObject var editor: AudioClipEditor
    @ObservedObject var playback: AudioPlaybackCoordinator

    var body: some View {
        AudioPlayPauseButton(isPlaying: editor.isPlaying(playback.state), action: editor.togglePlayback)
    }
}

private struct ClipWaveform: View {
    private enum Boundary: Hashable { case start, end }

    @ObservedObject var editor: AudioClipEditor
    @ObservedObject var playback: AudioPlaybackCoordinator
    @FocusState private var focusedHandle: Boundary?
    private let inset: CGFloat = 9

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width - 2 * inset)
            ZStack(alignment: .topLeading) {
                Canvas { context, size in draw(in: &context, size: size, width: width) }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                        focusedHandle = nil
                        editor.seek(to: time(at: gesture.location.x, width: width))
                    })
                    .accessibilityElement()
                    .accessibilityLabel("Waveform playhead")
                    .accessibilityValue(AudioTimeFormat.clock(editor.sourcePlayhead(for: playback.state)))
                    .accessibilityAdjustableAction { direction in
                        editor.seek(to: editor.sourcePlayhead(for: playback.state) + (direction == .increment ? 1 : -1))
                    }
                if let range = editor.range {
                    let closeHandles = (range.end - range.start) / editor.duration * width < 18
                    handle(.start, at: range.start, width: width, height: geometry.size.height, close: closeHandles)
                    handle(.end, at: range.end, width: width, height: geometry.size.height, close: closeHandles)
                }
            }
            .coordinateSpace(name: "trimWaveform")
        }
        .disabled(editor.range == nil || editor.saving || editor.saved)
    }

    private func handle(_ boundary: Boundary, at time: Double, width: CGFloat, height: CGFloat, close: Bool) -> some View {
        let isStart = boundary == .start
        let handleHeight = close ? height / 2 : height
        let label = isStart ? "Start boundary" : "End boundary"
        return Capsule()
            .fill(focusedHandle == boundary ? Color.accentColor : Color.primary.opacity(0.7))
            .frame(width: 4, height: max(14, handleHeight - 12))
            .frame(width: inset * 2, height: handleHeight)
            .contentShape(Rectangle())
            .focusable()
            .focused($focusedHandle, equals: boundary)
            .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
                let step = press.modifiers.contains(.shift) ? 1.0 : 0.1
                adjust(boundary, by: press.key == .leftArrow ? -step : step)
                return .handled
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("trimWaveform"))
                .onChanged { gesture in
                    focusedHandle = boundary
                    editor.moveBoundary(isStart: isStart, to: self.time(at: gesture.location.x, width: width))
                })
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(AudioTimeFormat.clock(time))
            .accessibilityAdjustableAction { direction in
                adjust(boundary, by: direction == .increment ? 0.1 : -0.1)
            }
            .offset(x: width * time / editor.duration, y: close && !isStart ? handleHeight : 0)
    }

    private func adjust(_ boundary: Boundary, by delta: Double) {
        guard let range = editor.range else { return }
        let isStart = boundary == .start
        editor.moveBoundary(isStart: isStart, to: (isStart ? range.start : range.end) + delta)
    }

    private func time(at x: CGFloat, width: CGFloat) -> Double { editor.duration * (x - inset) / width }

    private func draw(in context: inout GraphicsContext, size: CGSize, width: CGFloat) {
        guard let range = editor.range, editor.duration > 0 else { return }
        let playhead = editor.sourcePlayhead(for: playback.state)
        let columns = max(1, Int(width / 3))
        var peaks = [Float](repeating: 0, count: columns)
        for sample in editor.levels {
            let column = min(columns - 1, max(0, Int(sample.time / editor.duration * Double(columns))))
            peaks[column] = max(peaks[column], sample.level)
        }
        for (index, peak) in peaks.enumerated() {
            let fraction = (Double(index) + 0.5) / Double(columns)
            let time = editor.duration * fraction
            let selected = time >= range.start && time <= range.end
            AudioWaveformStyle.drawBar(in: &context, x: inset + width * fraction - AudioWaveformStyle.barWidth / 2,
                                      height: size.height, level: peak, played: selected && time <= playhead,
                                      isSelected: selected)
        }
        AudioWaveformStyle.drawPlayhead(in: &context, x: inset + width * playhead / editor.duration, height: size.height - 4)
    }
}
#endif
