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

    public init(
        video: VideoAction,
        audio: AudioAction,
        delivery: Delivery,
        videoStreamIndex: Int,
        audioStreamIndex: Int?,
        scaledSize: Size? = nil,
        burnInSubtitleStreamIndex: Int? = nil
    ) {
        self.video = video
        self.audio = audio
        self.delivery = delivery
        self.videoStreamIndex = videoStreamIndex
        self.audioStreamIndex = audioStreamIndex
        self.scaledSize = scaledSize
        self.burnInSubtitleStreamIndex = burnInSubtitleStreamIndex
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
        if burnInSubtitleStreamIndex != nil {
            parts.append("subtitles burned in")
        }
        parts.append(audio == .copy ? "audio copy" : "audio → AAC")
        parts.append(delivery == .directFile ? "original file" : "HLS")
        return parts.joined(separator: ", ")
    }
}
