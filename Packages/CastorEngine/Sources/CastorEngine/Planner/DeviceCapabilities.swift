import Foundation

/// What a receiver can decode and how it accepts media. Deliberately
/// conservative: a wrong "no" costs a cheap transcode, a wrong "yes" costs a
/// black screen.
public struct DeviceCapabilities: Sendable, Equatable {
    public var displayName: String
    public var supportsHEVC: Bool
    /// Codecs playable without audio transcode.
    public var audioCodecs: Set<String>
    /// Can play a progressive file over HTTP (vs. HLS only).
    public var supportsDirectFile: Bool
    /// The largest picture the device decodes.
    public var maxVideoSize: PlayPlan.Size

    public init(
        displayName: String,
        supportsHEVC: Bool,
        audioCodecs: Set<String>,
        supportsDirectFile: Bool = true,
        maxVideoSize: PlayPlan.Size = PlayPlan.Size(width: 3840, height: 2160)
    ) {
        self.displayName = displayName
        self.supportsHEVC = supportsHEVC
        self.audioCodecs = audioCodecs
        self.supportsDirectFile = supportsDirectFile
        self.maxVideoSize = maxVideoSize
    }

    public static let appleTV = DeviceCapabilities(
        displayName: "Apple TV",
        supportsHEVC: true,
        audioCodecs: ["aac", "mp3", "ac3", "eac3", "alac", "flac"]
    )

    /// Built from the `md` (model) field of the Chromecast mDNS TXT record.
    public static func chromecast(model: String?) -> DeviceCapabilities {
        let model = (model ?? "").lowercased()
        let hevcCapable = model.contains("ultra")
            || model.contains("google tv")
            || model.contains("streamer")
        return DeviceCapabilities(
            displayName: model.isEmpty ? "Chromecast" : model,
            supportsHEVC: hevcCapable,
            audioCodecs: ["aac", "mp3", "opus", "vorbis", "flac"],
            // The models without HEVC are also the 1080p ones.
            maxVideoSize: hevcCapable
                ? PlayPlan.Size(width: 3840, height: 2160)
                : PlayPlan.Size(width: 1920, height: 1080)
        )
    }
}
