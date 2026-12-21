import AVFoundation
import MediaPlayer
import SwiftUI

@MainActor
final class Playback: ObservableObject {
    struct Entry: Identifiable {
        let track: Track
        let url: URL
        var id: UUID { track.id }
    }

    @Published private(set) var queue: [Entry] = []
    @Published private(set) var index: Int?
    @Published private(set) var position: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var isPlaying = false
    @Published var errorMessage: String?

    var current: Entry? { index.map { queue[$0] } }
    var hasNext: Bool { index.map { $0 + 1 < queue.count } ?? false }

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var statusObserver: NSKeyValueObservation?
    private var notifications: [NSObjectProtocol] = []
    private var commands: [(MPRemoteCommand, Any)] = []
    private var seekID: UUID?
    private var resumeAfterInterruption = false

    init() {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 5), queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updateTime() }
        }
        let center = NotificationCenter.default
        notifications.append(center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] notification in
            guard let item = notification.object as? AVPlayerItem else { return }
            Task { @MainActor in
                guard let self, self.player.currentItem === item, self.seekID == nil else { return }
                if self.hasNext { self.next() }
                else {
                    self.pause()
                    self.seek(to: 0)
                }
            }
        })
        notifications.append(center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] notification in
            guard let item = notification.object as? AVPlayerItem else { return }
            let message = (notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
            Task { @MainActor in
                guard let self, self.player.currentItem === item else { return }
                self.fail(message)
            }
        })
        notifications.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
            guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
            let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor in
                guard let self else { return }
                switch type {
                case .began:
                    let wasPlaying = self.isPlaying
                    self.pause()
                    self.resumeAfterInterruption = wasPlaying
                case .ended:
                    let shouldResume = self.resumeAfterInterruption && AVAudioSession.InterruptionOptions(rawValue: rawOptions).contains(.shouldResume)
                    self.resumeAfterInterruption = false
                    if shouldResume { self.play() }
                @unknown default: break
                }
            }
        })
        notifications.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] notification in
            guard let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            Task { @MainActor in self?.pause() }
        })
        configureRemoteCommands()
        publishNowPlaying()
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        for notification in notifications { NotificationCenter.default.removeObserver(notification) }
        for (command, token) in commands { command.removeTarget(token) }
    }

    func start(_ entries: [Entry], at id: UUID) {
        guard let target = entries.firstIndex(where: { $0.id == id }) else { return }
        index = nil
        queue = entries
        select(target)
    }

    func select(_ target: Int) {
        guard queue.indices.contains(target) else { return }
        pause()
        statusObserver = nil
        seekID = nil
        errorMessage = nil
        position = 0
        duration = 0
        index = target
        let item = AVPlayerItem(url: queue[target].url)
        player.replaceCurrentItem(with: item)
        statusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self, self.player.currentItem === observed else { return }
                if observed.status == .failed { self.fail(observed.error?.localizedDescription) }
                else if observed.status == .readyToPlay {
                    self.updateTime()
                    self.publishNowPlaying()
                }
            }
        }
        play()
    }

    func remove(_ id: UUID) {
        if current?.id == id {
            pause()
            index = nil
            position = 0
            duration = 0
            seekID = nil
            statusObserver = nil
            player.replaceCurrentItem(with: nil)
            queue = []
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } else {
            let playingID = current?.id
            index = nil
            queue.removeAll { $0.id == id }
            index = queue.firstIndex { $0.id == playingID }
        }
        publishNowPlaying()
    }

    func toggle() { isPlaying ? pause() : play(retryFailed: true) }

    func previous() {
        guard let index else { return }
        if position > 3 || index == 0 { seek(to: 0) }
        else { select(index - 1) }
    }

    func next() {
        if let index, hasNext { select(index + 1) }
    }

    func seek(to time: TimeInterval) {
        guard let item = player.currentItem, duration > 0, time.isFinite else { return }
        let target = min(max(time, 0), duration)
        let request = UUID()
        seekID = request
        position = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.seekID == request, self.player.currentItem === item else { return }
                self.seekID = nil
                self.updateTime()
                self.publishNowPlaying()
            }
        }
        publishNowPlaying()
    }

    private func play(retryFailed: Bool = false) {
        guard let item = player.currentItem else { return }
        resumeAfterInterruption = false
        if item.status == .failed {
            if retryFailed, let index { select(index) }
            else { fail(item.error?.localizedDescription) }
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            player.play()
            isPlaying = true
            publishNowPlaying()
        } catch { fail(error.localizedDescription) }
    }

    private func pause() {
        resumeAfterInterruption = false
        player.pause()
        isPlaying = false
        publishNowPlaying()
    }

    private func fail(_ detail: String?) {
        pause()
        errorMessage = "无法播放此音频。\(detail.map { "\n\($0)" } ?? "")"
    }

    private func updateTime() {
        guard let item = player.currentItem else { return }
        let length = item.duration.seconds
        let newDuration = length.isFinite && length > 0 ? length : 0
        let durationChanged = newDuration != duration
        if durationChanged { duration = newDuration }
        let time = item.currentTime().seconds
        if seekID == nil, time.isFinite, time >= 0, time != position { position = time }
        if durationChanged { publishNowPlaying() }
    }

    private func publishNowPlaying() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = current != nil
        center.pauseCommand.isEnabled = current != nil
        center.togglePlayPauseCommand.isEnabled = current != nil
        center.previousTrackCommand.isEnabled = current != nil
        center.nextTrackCommand.isEnabled = hasNext
        center.changePlaybackPositionCommand.isEnabled = duration > 0
        guard let entry = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [MPMediaItemPropertyTitle: entry.track.title,
                                   MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
                                   MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        register(center.playCommand) { $0.play(retryFailed: true) }
        register(center.pauseCommand) { $0.pause() }
        register(center.togglePlayPauseCommand) { $0.toggle() }
        register(center.previousTrackCommand) { $0.previous() }
        register(center.nextTrackCommand) { $0.next() }
        let token = center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in self?.seek(to: position) }
            return .success
        }
        commands.append((center.changePlaybackPositionCommand, token))
    }

    private func register(_ command: MPRemoteCommand, action: @escaping @MainActor (Playback) -> Void) {
        let token = command.addTarget { [weak self] _ in
            Task { @MainActor in if let self { action(self) } }
            return .success
        }
        commands.append((command, token))
    }
}
