import Foundation

/// How a given file reaches a given device.
public struct PlayPlan: Sendable, Equatable {
    public enum VideoAction: Sendable, Equatable {
        case copy
        /// 8-bit H.264: plays on everything.
        case encodeH264
        /// HEVC, 10-bit when the source is: keeps bit depth and HDR for
        /// devices that can decode it.
        case encodeHEVC
    }

    public enum AudioAction: Sendable, Equatable {
        case copy
        case encodeAAC
    }

    public enum Delivery: Sendable, Equatable {
        /// Serve the original file bytes with Range support.
        case directFile
        /// Repackage (and possibly re-encode) into fMP4 HLS.
        case hls
    }

    /// One audio track sent as its own stream beside the video, so the
    /// player can change language without the video being reloaded.
    public struct AudioRendition: Sendable, Equatable {
        public var streamIndex: Int
        public var action: AudioAction

        public init(streamIndex: Int, action: AudioAction) {
            self.streamIndex = streamIndex
            self.action = action
        }
    }

    /// Picture size after scaling down for the device.
    public struct Size: Sendable, Equatable {
        public var width: Int
        public var height: Int

        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }
    }

    public var video: VideoAction
    public var audio: AudioAction
    public var delivery: Delivery
    public var videoStreamIndex: Int
    public var audioStreamIndex: Int?
    /// Set when the encode must shrink the picture; nil keeps the source size.
    public var scaledSize: Size?
    /// A bitmap subtitle track (PGS, VobSub) to draw into the picture.
    public var burnInSubtitleStreamIndex: Int?
    /// The source is HDR and the output is not: convert brightness and
    /// colour for an ordinary screen instead of sending HDR values that
    /// would look grey and flat on it.
    public var toneMapsToSDR: Bool
    /// Every audio track as a separate stream; empty when the one chosen
    /// track travels inside the video stream. `audioStreamIndex` is then the
    /// track that plays first.
    public var audioRenditions: [AudioRendition]

    public init(
        video: VideoAction,
        audio: AudioAction,
        delivery: Delivery,
        videoStreamIndex: Int,
        audioStreamIndex: Int?,
        scaledSize: Size? = nil,
        burnInSubtitleStreamIndex: Int? = nil,
        audioRenditions: [AudioRendition] = [],
        toneMapsToSDR: Bool = false
    ) {
        self.video = video
        self.audio = audio
        self.delivery = delivery
        self.videoStreamIndex = videoStreamIndex
        self.audioStreamIndex = audioStreamIndex
        self.scaledSize = scaledSize
        self.burnInSubtitleStreamIndex = burnInSubtitleStreamIndex
        self.audioRenditions = audioRenditions
        self.toneMapsToSDR = toneMapsToSDR
    }

    /// Original bytes served untouched — bit-exact quality, zero CPU.
    public var isDirectPlay: Bool {
        video == .copy && audio == .copy && delivery == .directFile
    }

    /// No video re-encode anywhere in the pipeline.
    public var preservesVideoBits: Bool {
        video == .copy
    }

    /// One line for the log: "video hevc 10-bit, audio copy, hls".
    public var summary: String {
        var parts: [String] = []
        switch video {
        case .copy: parts.append("video copy")
        case .encodeH264: parts.append("video → H.264")
        case .encodeHEVC: parts.append("video → HEVC")
        }
        if let scaledSize {
            parts.append("scaled to \(scaledSize.width)x\(scaledSize.height)")
        }
        if toneMapsToSDR {
            parts.append("HDR → SDR")
        }
        if burnInSubtitleStreamIndex != nil {
            parts.append("subtitles burned in")
        }
        parts.append(audio == .copy ? "audio copy" : "audio → AAC")
        if !audioRenditions.isEmpty {
            parts.append("\(audioRenditions.count) switchable audio tracks")
        }
        parts.append(delivery == .directFile ? "original file" : "HLS")
        return parts.joined(separator: ", ")
    }
}
