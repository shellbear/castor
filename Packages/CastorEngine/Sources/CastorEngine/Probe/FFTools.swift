import Foundation

/// Locations of the ffmpeg/ffprobe executables Castor drives as subprocesses.
public struct FFTools: Sendable {
    public let ffmpeg: URL
    public let ffprobe: URL

    public init(ffmpeg: URL, ffprobe: URL) {
        self.ffmpeg = ffmpeg
        self.ffprobe = ffprobe
    }

    /// Where Castor looks, in order:
    /// 1. `CASTOR_FFMPEG_DIR`, for someone who wants a particular build;
    /// 2. next to the app's own executable, where release builds carry
    ///    their own ffmpeg;
    /// 3. Homebrew on Apple Silicon, then `/usr/local` (Intel Homebrew,
    ///    manual installs).
    public static func locate(
        bundle: Bundle? = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> FFTools? {
        var folders: [URL] = []
        if let override = environment["CASTOR_FFMPEG_DIR"], !override.isEmpty {
            folders.append(URL(fileURLWithPath: override, isDirectory: true))
        }
        if let executable = bundle?.executableURL {
            folders.append(executable.deletingLastPathComponent())
        }
        folders.append(URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true))
        folders.append(URL(fileURLWithPath: "/usr/local/bin", isDirectory: true))

        let fm = FileManager.default
        for folder in folders {
            let ffmpeg = folder.appendingPathComponent("ffmpeg")
            let ffprobe = folder.appendingPathComponent("ffprobe")
            if fm.isExecutableFile(atPath: ffmpeg.path), fm.isExecutableFile(atPath: ffprobe.path) {
                return FFTools(ffmpeg: ffmpeg, ffprobe: ffprobe)
            }
        }
        return nil
    }
}
