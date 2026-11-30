import AVFoundation
import Combine

/// Owns the active playback item across notes, windows, and recorder panels.
@MainActor
final class AudioPlaybackCoordinator: ObservableObject {
    static let shared = AudioPlaybackCoordinator()

    enum Source: Equatable {
        case attachment(URL)
        case recordingPreview(UUID)
    }

    struct State: Equatable {
        var source: Source?
        var elapsed: TimeInterval = 0
        var duration: TimeInterval = 0
        var isPlaying = false
        var isComplete = false
    }

    @Published private(set) var state = State()
    private(set) var commandVersion = 0
    private let player = AVPlayer()
    private var boundaryObservers: Set<AnyCancellable> = []
    private var timeObserver: Any?
    private var pendingSeek = false
    private var seekGeneration = 0

    init() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30), queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTime() }
        }
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
    }

    func toggleAttachment(at url: URL) {
        let source = Source.attachment(url)
        if state.source != source {
            select(source, item: AVPlayerItem(url: url), duration: 0)
        }
        togglePlayback(for: source)
    }

    func preparePreview(_ composition: AVComposition, id: UUID, duration: TimeInterval) {
        let source = Source.recordingPreview(id)
        guard state.source != source else { return }
        select(source, item: AVPlayerItem(asset: composition), duration: duration)
    }

    func seekAttachment(at url: URL, to seconds: TimeInterval) {
        let source = Source.attachment(url)
        if state.source != source {
            select(source, item: AVPlayerItem(url: url), duration: 0)
        }
        seek(to: seconds, in: source)
    }

    func togglePlayback(for source: Source) {
        guard state.source == source else { return }
        commandVersion += 1
        if state.isPlaying {
            player.pause()
            state.isPlaying = false
        } else if state.isComplete {
            seek(to: 0, in: source)
            player.play()
            state.isPlaying = true
        } else {
            player.play()
            state.isPlaying = true
        }
    }

    func seek(to seconds: TimeInterval, in source: Source) {
        guard state.source == source, seconds.isFinite, let item = player.currentItem else { return }
        commandVersion += 1
        let target = state.duration > 0 ? min(max(0, seconds), state.duration) : max(0, seconds)
        seekGeneration += 1
        let generation = seekGeneration
        pendingSeek = true
        state.elapsed = target
        if state.duration > 0, target >= state.duration {
            completePlayback()
        } else {
            state.isComplete = false
        }
        item.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                  toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.seekGeneration == generation else { return }
                self.pendingSeek = false
                self.updateTime()
            }
        }
    }

    /// Stops the active item only if it belongs to the specified attachment or preview.
    func stopPlayback(for source: Source) {
        guard state.source == source else { return }
        commandVersion += 1
        clearItem()
        state = State()
    }

    private func select(_ source: Source, item: AVPlayerItem, duration: TimeInterval) {
        commandVersion += 1
        clearItem()
        player.replaceCurrentItem(with: item)
        state = State(source: source, duration: duration)
        item.publisher(for: \.duration, options: [.initial, .new])
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] duration in
                guard let self, let item, player.currentItem === item,
                      duration.seconds.isFinite, duration.seconds > 0 else { return }
                state.duration = duration.seconds
            }
            .store(in: &boundaryObservers)
        item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] status in
                guard let self, let item, player.currentItem === item, status == .failed else { return }
                state.isPlaying = false
            }
            .store(in: &boundaryObservers)
        NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] _ in
                guard let self, let item, player.currentItem === item, !pendingSeek,
                      item.currentTime().seconds >= state.duration - 0.05 else { return }
                completePlayback()
            }
            .store(in: &boundaryObservers)
    }

    private func completePlayback() {
        player.pause()
        state.elapsed = state.duration
        state.isPlaying = false
        state.isComplete = true
    }

    private func clearItem() {
        seekGeneration += 1
        pendingSeek = false
        boundaryObservers.removeAll()
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    private func updateTime() {
        guard !pendingSeek, state.source != nil, !state.isComplete else { return }
        let seconds = player.currentTime().seconds
        guard seconds.isFinite else { return }
        let elapsed = state.duration > 0 ? min(seconds, state.duration) : seconds
        if state.elapsed != elapsed { state.elapsed = elapsed }
    }
}
