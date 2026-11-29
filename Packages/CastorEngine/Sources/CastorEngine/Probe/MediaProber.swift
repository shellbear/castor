import Foundation

public struct MediaProber: Sendable {
    private let tools: FFTools

    public init(tools: FFTools) {
        self.tools = tools
    }

    public func probe(_ url: URL) async throws -> MediaInfo {
        let json = try await Subprocess.run(tools.ffprobe, arguments: [
            "-v", "error",
            "-print_format", "json",
            "-show_format",
            "-show_streams",
            url.path,
        ])
        var info = try MediaInfo(ffprobeJSON: json, url: url)
        // Some files only say how brightness is encoded inside the video
        // itself. Whether a 10-bit film is HDR decides how it is converted,
        // so for those it is worth reading one frame to find out.
        for index in info.video.indices where info.video[index].bitDepth > 8 && info.video[index].colorTransfer == nil {
            info.video[index].colorTransfer = await firstFrameColorTransfer(of: url, streamIndex: info.video[index].index)
        }
        return info
    }

    private func firstFrameColorTransfer(of url: URL, streamIndex: Int) async -> String? {
        struct Document: Decodable {
            struct Frame: Decodable { let color_transfer: String? }
            let frames: [Frame]?
        }
        guard let json = try? await Subprocess.run(tools.ffprobe, arguments: [
            "-v", "error",
            "-select_streams", String(streamIndex),
            "-read_intervals", "%+#1",
            "-show_entries", "frame=color_transfer",
            "-print_format", "json",
            url.path,
        ]) else { return nil }
        let frames = (try? JSONDecoder().decode(Document.self, from: json))?.frames
        return MediaInfo.knownValue(frames?.first?.color_transfer)
    }
}
