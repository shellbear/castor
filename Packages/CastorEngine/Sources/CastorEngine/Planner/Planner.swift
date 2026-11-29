import Foundation

/// The decision engine: touch as little as possible, in this order —
/// direct play (serve bytes) → remux (repackage) → transcode (re-encode).
/// When a re-encode is unavoidable, keep as much of the picture as the
/// device can show.
public enum Planner {
    public struct Options: Sendable {
        /// Compatibility mode: always re-encode to plain H.264.
        public var forceTranscode: Bool
        public var preferredAudioStreamIndex: Int?
        /// Never serve the original file, even when it would play: needed
        /// when subtitles have to travel inside the stream (AirPlay).
        public var forceHLS: Bool
        /// A bitmap subtitle track to draw into the picture.
        public var burnInSubtitleStreamIndex: Int?
        /// Send each audio track as its own stream when there are several,
        /// for players that can switch between them (AirPlay).
        public var separateAudioTracks: Bool

        public init(
            forceTranscode: Bool = false,
            preferredAudioStreamIndex: Int? = nil,
            forceHLS: Bool = false,
            burnInSubtitleStreamIndex: Int? = nil,
            separateAudioTracks: Bool = false
        ) {
            self.forceTranscode = forceTranscode
            self.preferredAudioStreamIndex = preferredAudioStreamIndex
            self.forceHLS = forceHLS
            self.burnInSubtitleStreamIndex = burnInSubtitleStreamIndex
            self.separateAudioTracks = separateAudioTracks
        }
    }

    public enum PlanError: Error, Equatable {
        case noVideoStream
    }

    /// H.264 beyond 1080p is poorly supported by receivers; anything larger
    /// is either sent as HEVC or scaled down.
    static let maxH264Size = PlayPlan.Size(width: 1920, height: 1080)

    public static func plan(
        media: MediaInfo,
        device: DeviceCapabilities,
        options: Options = Options()
    ) throws -> PlayPlan {
        guard let video = media.video.first else {
            throw PlanError.noVideoStream
        }

        let audio = selectAudio(from: media, preferred: options.preferredAudioStreamIndex)
        let burnIn = options.burnInSubtitleStreamIndex.flatMap { index in
            media.subtitles.contains { $0.index == index } ? index : nil
        }

        let canCopyVideo = isVideoCompatible(video, device: device)
            && !options.forceTranscode
            && burnIn == nil
        let audioCompatible = audio.map { device.audioCodecs.contains($0.codec) } ?? true
        let audioAction: PlayPlan.AudioAction = audioCompatible ? .copy : .encodeAAC

        var videoAction: PlayPlan.VideoAction = .copy
        var scaledSize: PlayPlan.Size?
        if !canCopyVideo {
            let source = PlayPlan.Size(width: video.width, height: video.height)
            let deviceFit = fit(source, within: device.maxVideoSize)
            // HEVC when the device takes it and there is something to keep:
            // more than 8 bits per sample, or more pixels than H.264 should carry.
            let wantsHEVC = device.supportsHEVC && !options.forceTranscode
                && (video.bitDepth > 8 || exceeds(deviceFit, maxH264Size))
            videoAction = wantsHEVC ? .encodeHEVC : .encodeH264
            let target = wantsHEVC ? deviceFit : fit(source, within: maxH264Size)
            scaledSize = target == source ? nil : target
        }

        // Direct play needs a fully compatible file in an MP4-family container
        // and a device that accepts progressive files. Receivers play the
        // file's own default audio track, so any other choice has to be
        // repackaged with just that track.
        let usesDefaultAudio = audio?.index == selectAudio(from: media, preferred: nil)?.index
        // Separate audio streams only exist in HLS, and are only worth it
        // when there is something to switch to.
        let renditions: [PlayPlan.AudioRendition] = options.separateAudioTracks && media.audio.count > 1
            ? media.audio.map {
                .init(streamIndex: $0.index, action: device.audioCodecs.contains($0.codec) ? .copy : .encodeAAC)
            }
            : []
        let delivery: PlayPlan.Delivery =
            (videoAction == .copy && audioAction == .copy && usesDefaultAudio && renditions.isEmpty
                && !options.forceHLS && media.isMP4Family && device.supportsDirectFile)
            ? .directFile : .hls

        return PlayPlan(
            video: videoAction,
            audio: audioAction,
            delivery: delivery,
            videoStreamIndex: video.index,
            audioStreamIndex: audio?.index,
            scaledSize: scaledSize,
            burnInSubtitleStreamIndex: burnIn,
            audioRenditions: renditions,
            // H.264 here is 8-bit, which cannot carry HDR; HEVC output keeps
            // it, for the device (or its television) to deal with.
            toneMapsToSDR: videoAction == .encodeH264 && video.isHDR
        )
    }

    /// The requested track if it exists, else the file's default, else its first.
    public static func selectAudio(from media: MediaInfo, preferred: Int?) -> AudioStream? {
        if let preferred, let match = media.audio.first(where: { $0.index == preferred }) {
            return match
        }
        return media.audio.first(where: \.isDefault) ?? media.audio.first
    }

    private static func isVideoCompatible(_ video: VideoStream, device: DeviceCapabilities) -> Bool {
        // A picture larger than the device decodes is a black screen.
        guard !exceeds(PlayPlan.Size(width: video.width, height: video.height), device.maxVideoSize) else {
            return false
        }
        switch video.codec {
        case "h264":
            // 10-bit H.264 has no hardware decoder on any receiver.
            return video.bitDepth == 8
        case "hevc":
            return device.supportsHEVC
        default:
            return false
        }
    }

    private static func exceeds(_ size: PlayPlan.Size, _ limit: PlayPlan.Size) -> Bool {
        size.width > limit.width || size.height > limit.height
    }

    /// The largest size with the source's shape that fits the limit, never
    /// larger than the source, with the even dimensions encoders require.
    static func fit(_ source: PlayPlan.Size, within limit: PlayPlan.Size) -> PlayPlan.Size {
        guard source.width > 0, source.height > 0, exceeds(source, limit) else { return source }
        let scale = min(Double(limit.width) / Double(source.width), Double(limit.height) / Double(source.height))
        func even(_ value: Double) -> Int { max(2, Int((value / 2).rounded()) * 2) }
        return PlayPlan.Size(
            width: min(even(Double(source.width) * scale), limit.width),
            height: min(even(Double(source.height) * scale), limit.height)
        )
    }
}
