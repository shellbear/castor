import Foundation

/// The decision engine: touch as little as possible, in this order —
/// direct play (serve bytes) → remux (repackage) → transcode (re-encode).
public enum Planner {
    public struct Options: Sendable {
        public var forceTranscode: Bool
        public var preferredAudioStreamIndex: Int?
        /// Never serve the original file, even when it would play: needed
        /// when subtitles have to travel inside the stream (AirPlay).
        public var forceHLS: Bool

        public init(
            forceTranscode: Bool = false,
            preferredAudioStreamIndex: Int? = nil,
            forceHLS: Bool = false
        ) {
            self.forceTranscode = forceTranscode
            self.preferredAudioStreamIndex = preferredAudioStreamIndex
            self.forceHLS = forceHLS
        }
    }

    public enum PlanError: Error, Equatable {
        case noVideoStream
    }

    public static func plan(
        media: MediaInfo,
        device: DeviceCapabilities,
        options: Options = Options()
    ) throws -> PlayPlan {
        guard let video = media.video.first else {
            throw PlanError.noVideoStream
        }

        let audio = selectAudio(from: media, preferred: options.preferredAudioStreamIndex)

        let videoCompatible = isVideoCompatible(video, device: device)
        let audioCompatible = audio.map { device.audioCodecs.contains($0.codec) } ?? true

        let videoAction: PlayPlan.VideoAction =
            (videoCompatible && !options.forceTranscode) ? .copy : .encodeH264
        let audioAction: PlayPlan.AudioAction = audioCompatible ? .copy : .encodeAAC

        // Direct play needs a fully compatible file in an MP4-family container
        // and a device that accepts progressive files. Receivers play the
        // file's own default audio track, so any other choice has to be
        // repackaged with just that track.
        let usesDefaultAudio = audio?.index == selectAudio(from: media, preferred: nil)?.index
        let delivery: PlayPlan.Delivery =
            (videoAction == .copy && audioAction == .copy && usesDefaultAudio
                && !options.forceHLS && media.isMP4Family && device.supportsDirectFile)
            ? .directFile : .hls

        return PlayPlan(
            video: videoAction,
            audio: audioAction,
            delivery: delivery,
            videoStreamIndex: video.index,
            audioStreamIndex: audio?.index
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
}
