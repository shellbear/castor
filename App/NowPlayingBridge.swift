import AppKit
import MediaPlayer

/// Makes what plays on the TV the Mac's "Now Playing": the keyboard's media
/// keys, headphone buttons and Control Center then drive the TV.
@MainActor
final class NowPlayingBridge {
    struct Handlers {
        var setPlaying: (Bool) -> Void
        var toggle: () -> Void
        var stop: () -> Void
        var skip: (Double) -> Void
        var seek: (Double) -> Void
        var next: () -> Void
        var previous: () -> Void
    }

    struct State: Equatable {
        var title: String
        var deviceName: String
        var isPlaying: Bool
        var position: Double
        var duration: Double?
        var hasNext: Bool
        var hasPrevious: Bool
    }

    private var handlers: Handlers?
    private var published: State?
    private var publishedAt = Date.distantPast

    /// What a command carries, copied out of its event so it can cross to
    /// the main actor.
    private struct Payload: Sendable {
        var interval: Double?
        var position: Double?
    }

    func install(_ handlers: Handlers) {
        self.handlers = handlers
        let center = MPRemoteCommandCenter.shared()
        // The system does not promise which thread it calls these on, so the
        // handler itself touches nothing of ours and hops to the main actor.
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (NowPlayingBridge, Payload) -> Void) {
            command.addTarget { @Sendable [weak self] event in
                let payload = Payload(
                    interval: (event as? MPSkipIntervalCommandEvent)?.interval,
                    position: (event as? MPChangePlaybackPositionCommandEvent)?.positionTime
                )
                Task { @MainActor in
                    guard let self, self.published != nil else { return }
                    action(self, payload)
                }
                return .success
            }
        }
        on(center.playCommand) { bridge, _ in bridge.handlers?.setPlaying(true) }
        on(center.pauseCommand) { bridge, _ in bridge.handlers?.setPlaying(false) }
        on(center.togglePlayPauseCommand) { bridge, _ in bridge.handlers?.toggle() }
        on(center.stopCommand) { bridge, _ in bridge.handlers?.stop() }
        on(center.nextTrackCommand) { bridge, _ in bridge.handlers?.next() }
        on(center.previousTrackCommand) { bridge, _ in bridge.handlers?.previous() }
        center.skipForwardCommand.preferredIntervals = [30]
        on(center.skipForwardCommand) { bridge, payload in bridge.handlers?.skip(payload.interval ?? 30) }
        center.skipBackwardCommand.preferredIntervals = [10]
        on(center.skipBackwardCommand) { bridge, payload in bridge.handlers?.skip(-(payload.interval ?? 10)) }
        on(center.changePlaybackPositionCommand) { bridge, payload in
            if let position = payload.position {
                bridge.handlers?.seek(position)
            }
        }
        setCommandsEnabled(false, state: nil)
    }

    /// Publishes the state, skipping updates that say nothing new: the system
    /// advances the position itself while playing.
    func update(_ state: State?) {
        let center = MPNowPlayingInfoCenter.default()
        guard let state else {
            guard published != nil else { return }
            published = nil
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            setCommandsEnabled(false, state: nil)
            return
        }

        if let published {
            var expected = published
            if published.isPlaying {
                expected.position += Date().timeIntervalSince(publishedAt)
            }
            let drift = abs(expected.position - state.position)
            expected.position = state.position
            if expected == state, drift < 2 {
                return
            }
        }

        published = state
        publishedAt = Date()
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: state.title,
            MPMediaItemPropertyArtist: state.deviceName,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: state.position,
            MPNowPlayingInfoPropertyPlaybackRate: state.isPlaying ? 1.0 : 0.0,
        ]
        if let duration = state.duration, duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        center.nowPlayingInfo = info
        center.playbackState = state.isPlaying ? .playing : .paused
        setCommandsEnabled(true, state: state)
    }

    private func setCommandsEnabled(_ enabled: Bool, state: State?) {
        let center = MPRemoteCommandCenter.shared()
        for command in [
            center.playCommand, center.pauseCommand, center.togglePlayPauseCommand, center.stopCommand,
            center.skipForwardCommand, center.skipBackwardCommand, center.changePlaybackPositionCommand,
        ] {
            command.isEnabled = enabled
        }
        center.nextTrackCommand.isEnabled = enabled && (state?.hasNext ?? false)
        center.previousTrackCommand.isEnabled = enabled && (state?.hasPrevious ?? false)
    }
}
