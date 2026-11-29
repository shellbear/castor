// Older SDKs do not mark AVFoundation's media-selection types Sendable.
@preconcurrency import AVFoundation
import Foundation

/// AirPlay via AVPlayer external playback: when the user routes to an Apple
/// TV, the device fetches our server URL directly — full quality, no
/// mirroring. Playback stays paused locally until an external route is
/// active, so nothing plays out of the Mac's speakers meanwhile.
@MainActor
public final class AirPlayController {
    public struct Snapshot: Sendable, Equatable {
        public var isPlaying: Bool
        public var isExternal: Bool
        public var position: Double
        /// The video played to its end.
        public var didEnd: Bool
    }

    public let player = AVPlayer()
    private var externalPlaybackObservation: NSKeyValueObservation?
    private var endObserver: (any NSObjectProtocol)?
    private var autoplayWhenExternal = false
    private var didEnd = false
    private var wantedSubtitleName: String?
    private var wantedAudioName: String?

    public init() {
        player.allowsExternalPlayback = true
        // Subtitles follow the choice made in Castor, not the system's
        // caption preferences.
        player.appliesMediaSelectionCriteriaAutomatically = false
        externalPlaybackObservation = player.observe(\.isExternalPlaybackActive, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.externalPlaybackChanged()
            }
        }
    }

    /// - Parameters:
    ///   - subtitleName: the subtitle rendition to show, by the name it has
    ///     in the stream; nil for none.
    ///   - audioName: the audio rendition to play, by its name in the stream;
    ///     nil leaves the stream's default.
    public func load(url: URL, startTime: Double = 0, subtitleName: String? = nil, audioName: String? = nil) {
        let item = AVPlayerItem(url: url)
        wantedSubtitleName = subtitleName
        wantedAudioName = audioName
        didEnd = false
        removeEndObserver()
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.didEnd = true
            }
        }
        player.replaceCurrentItem(with: item)
        if startTime > 0 {
            player.seek(to: CMTime(seconds: startTime, preferredTimescale: 600))
        }
        applySubtitleSelection(to: item)
        applyAudioSelection(to: item)
        // Wait for the user to pick a route; start on the TV, not the Mac.
        autoplayWhenExternal = true
        if player.isExternalPlaybackActive {
            player.play()
        }
    }

    public func play() {
        player.play()
    }

    /// Shows the named subtitle rendition of the current stream, or none.
    public func selectSubtitle(named name: String?) {
        wantedSubtitleName = name
        if let item = player.currentItem {
            applySubtitleSelection(to: item)
        }
    }

    private func applySubtitleSelection(to item: AVPlayerItem) {
        Task { [weak self] in
            guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else { return }
            guard let self, self.player.currentItem === item else { return }
            let option = self.wantedSubtitleName.flatMap { name in
                group.options.first { $0.displayName == name }
            }
            item.select(option, in: group)
        }
    }

    /// Switches to the named audio rendition of the current stream. The
    /// video keeps playing; only the sound changes.
    public func selectAudio(named name: String) {
        wantedAudioName = name
        if let item = player.currentItem {
            applyAudioSelection(to: item)
        }
    }

    private func applyAudioSelection(to item: AVPlayerItem) {
        guard wantedAudioName != nil else { return }
        Task { [weak self] in
            guard let group = try? await item.asset.loadMediaSelectionGroup(for: .audible) else { return }
            guard let self, self.player.currentItem === item,
                  let option = group.options.first(where: { Self.streamName(of: $0) == self.wantedAudioName })
            else { return }
            item.select(option, in: group)
        }
    }

    /// The name a rendition has in the stream. For audio AVFoundation's
    /// `displayName` is the language ("French"), not the stream's own name,
    /// which it keeps as the option's title.
    nonisolated static func streamName(of option: AVMediaSelectionOption) -> String {
        let titles = AVMetadataItem.metadataItems(
            from: option.commonMetadata,
            filteredByIdentifier: .commonIdentifierTitle
        )
        return titles.first?.stringValue ?? option.displayName
    }

    public func pause() {
        player.pause()
    }

    public func seek(to seconds: Double) {
        player.seek(
            to: CMTime(seconds: seconds, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .positiveInfinity
        )
    }

    public func stop() {
        autoplayWhenExternal = false
        removeEndObserver()
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    private func removeEndObserver() {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
    }

    public var snapshot: Snapshot {
        Snapshot(
            isPlaying: player.rate > 0,
            isExternal: player.isExternalPlaybackActive,
            position: player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0,
            didEnd: didEnd
        )
    }

    private func externalPlaybackChanged() {
        if player.isExternalPlaybackActive, autoplayWhenExternal, player.currentItem != nil {
            player.play()
        }
    }
}
