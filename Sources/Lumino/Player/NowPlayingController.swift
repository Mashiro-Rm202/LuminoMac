import AppKit
import MediaPlayer

@MainActor final class NowPlayingController: ObservableObject {
    enum Action { case play, pause, toggle, previous, next }
    private static weak var current: NowPlayingController?
    private var targets: [(MPRemoteCommand, Any)] = []
    private var handler: ((Action) -> Void)?

    func start(_ action: @escaping (Action) -> Void) {
        #if !LUMINO_RENDER_CHECKS && !LUMINO_CHECKS
        Self.current?.stop()
        Self.current = self
        handler = action
        let center = MPRemoteCommandCenter.shared()
        func add(_ command: MPRemoteCommand, _ event: Action) {
            command.isEnabled = true
            let target = command.addTarget { [weak self] _ in
                DispatchQueue.main.async { self?.handler?(event) }
                return .success
            }
            targets.append((command, target))
        }
        add(center.playCommand, .play)
        add(center.pauseCommand, .pause)
        add(center.togglePlayPauseCommand, .toggle)
        add(center.previousTrackCommand, .previous)
        add(center.nextTrackCommand, .next)
        #endif
    }

    func update(title: String, position: Double, duration: Double, rate: Double,
                previous: Bool, next: Bool) {
        guard Self.current === self else { return }
        let center = MPRemoteCommandCenter.shared()
        center.previousTrackCommand.isEnabled = previous
        center.nextTrackCommand.isEnabled = next
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title.contains("://") ? "Lumino" : title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position.isFinite ? max(0, position) : 0,
            MPNowPlayingInfoPropertyPlaybackRate: rate
        ]
        if duration.isFinite && duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = rate == 0 ? .paused : .playing
    }

    func stop() {
        guard Self.current === self else { return }
        handler = nil
        for (command, target) in targets {
            command.removeTarget(target)
            command.isEnabled = false
        }
        targets.removeAll()
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        Self.current = nil
    }
}
