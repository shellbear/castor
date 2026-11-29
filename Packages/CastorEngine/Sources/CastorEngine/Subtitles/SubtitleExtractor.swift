import Foundation

/// Converts text subtitles (SRT/ASS/… tracks inside the video, or files next
/// to it) to WebVTT — the one format both Chromecast tracks and HLS
/// renditions accept. Bitmap tracks (PGS/VobSub) can't be converted this way;
/// they need burn-in (roadmap).
public struct SubtitleExtractor: Sendable {
    private let tools: FFTools

    public init(tools: FFTools) {
        self.tools = tools
    }

    /// Converts every option to a WebVTT file in `directory` and returns the
    /// files by option id. Options that fail to convert are left out; the rest
    /// still work.
    public func prepare(
        _ options: [SubtitleOption],
        from media: MediaInfo,
        into directory: URL
    ) async -> [Int: URL] {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var prepared: [Int: URL] = [:]

        // Embedded tracks: one pass over the file for all of them. Reading a
        // large film once per track would multiply the wait.
        var embedded: [(id: Int, streamIndex: Int, output: URL)] = []
        var sidecars: [(id: Int, file: URL, output: URL)] = []
        for option in options {
            let output = directory.appendingPathComponent("subtitle-\(option.id).vtt")
            switch option.source {
            case .embedded(let streamIndex):
                embedded.append((option.id, streamIndex, output))
            case .sidecar(let file):
                sidecars.append((option.id, file, output))
            case .burnIn:
                // Drawn into the video by the transcode; nothing to convert.
                continue
            }
        }

        if !embedded.isEmpty {
            let arguments = Self.extractionArguments(
                input: media.url,
                tracks: embedded.map { ($0.streamIndex, $0.output) }
            )
            if (try? await Subprocess.run(tools.ffmpeg, arguments: arguments)) != nil {
                for track in embedded {
                    prepared[track.id] = track.output
                }
            } else {
                // One undecodable track fails the whole pass; salvage the others.
                for track in embedded {
                    let single = Self.extractionArguments(input: media.url, tracks: [(track.streamIndex, track.output)])
                    if (try? await Subprocess.run(tools.ffmpeg, arguments: single)) != nil {
                        prepared[track.id] = track.output
                    }
                }
            }
        }

        for sidecar in sidecars {
            let arguments = [
                "-y", "-nostdin", "-hide_banner", "-loglevel", "error",
                "-i", sidecar.file.path,
                "-f", "webvtt", sidecar.output.path,
            ]
            if (try? await Subprocess.run(tools.ffmpeg, arguments: arguments)) != nil {
                prepared[sidecar.id] = sidecar.output
            }
        }
        return prepared
    }

    /// ffmpeg arguments that write each `(streamIndex, output)` pair as WebVTT
    /// in a single read of `input`.
    static func extractionArguments(input: URL, tracks: [(streamIndex: Int, output: URL)]) -> [String] {
        var arguments = ["-y", "-nostdin", "-hide_banner", "-loglevel", "error", "-i", input.path]
        for track in tracks {
            arguments += ["-map", "0:\(track.streamIndex)", "-f", "webvtt", track.output.path]
        }
        return arguments
    }
}
