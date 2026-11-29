import Foundation

/// One file → fMP4 HLS conversion session.
///
/// Remux mode (`-c copy`) runs hundreds of times faster than realtime, so the
/// whole file is repackaged ahead and ffmpeg's own playlist is served.
/// Transcode mode serves a predicted VOD playlist; when the player requests a
/// segment far from the encode head (a seek), ffmpeg is restarted at that
/// segment with matching timestamp offsets.
/// A subtitle that travels with an HLS stream as a WebVTT rendition.
public struct HLSSubtitleRendition: Sendable, Equatable {
    public var id: Int
    /// Shown in the player's subtitle menu; unique within one stream.
    public var name: String
    public var language: String?
    public var isForced: Bool
    /// The WebVTT file.
    public var file: URL

    public init(id: Int, name: String, language: String? = nil, isForced: Bool = false, file: URL) {
        self.id = id
        self.name = name
        self.language = language
        self.isForced = isForced
        self.file = file
    }
}

public actor HLSSession {
    public enum Mode: Sendable {
        case remux
        case transcode
    }

    public enum SessionError: Error {
        case invalidFileName
        case timedOutWaiting(String)
        case ffmpegFailed(String)
    }

    public let id = UUID().uuidString.lowercased()
    public let directory: URL
    /// Subtitles offered alongside the video.
    public nonisolated let subtitles: [HLSSubtitleRendition]

    /// The playlist to hand to a player.
    public nonisolated var entryPlaylistName: String {
        subtitles.isEmpty ? "index.m3u8" : "master.m3u8"
    }

    private let media: MediaInfo
    private let plan: PlayPlan
    private let tools: FFTools
    private let segmentDuration: Double
    private let process = FFmpegProcess()
    private var currentStartSegment = 0
    private var started = false
    private var capabilities = FFCapabilities.minimal
    /// Starts on the GPU; drops to software once if that pipeline cannot
    /// handle the source.
    private var pipeline = FFmpegArgs.Pipeline.hardware

    public var mode: Mode {
        plan.video == .copy ? .remux : .transcode
    }

    public init(
        media: MediaInfo,
        plan: PlayPlan,
        tools: FFTools,
        subtitles: [HLSSubtitleRendition] = [],
        segmentDuration: Double = 6
    ) throws {
        self.subtitles = subtitles
        self.media = media
        self.plan = plan
        self.tools = tools
        self.segmentDuration = segmentDuration
        self.directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("castor-hls-\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func start() async throws {
        guard !started else { return }
        started = true
        capabilities = await tools.capabilities()
        for subtitle in subtitles {
            let text = try String(contentsOf: subtitle.file, encoding: .utf8)
            try HLSPlaylist.webVTTForHLS(text).write(
                to: directory.appendingPathComponent(HLSPlaylist.subtitleFileName(subtitle.id)),
                atomically: true,
                encoding: .utf8
            )
        }
        try await launch(fromSegment: 0)
    }

    public func stop() async {
        await process.terminate()
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Content

    /// Any of the session's playlists: the video's ("index.m3u8"), the master
    /// ("master.m3u8") or a subtitle rendition's ("sub-<id>.m3u8").
    public func playlistData(named name: String) async throws -> Data {
        switch name {
        case "index.m3u8":
            return try await playlistData()
        case "master.m3u8":
            let video = media.video.first { $0.index == plan.videoStreamIndex }
            return Data(HLSPlaylist.master(
                bandwidth: estimatedBandwidth,
                width: video?.width ?? 0,
                height: video?.height ?? 0,
                subtitles: subtitles
            ).utf8)
        default:
            guard let subtitleID = HLSPlaylist.subtitleID(fromPlaylistName: name),
                  subtitles.contains(where: { $0.id == subtitleID })
            else { throw SessionError.invalidFileName }
            return Data(HLSPlaylist.subtitleMedia(id: subtitleID, duration: media.durationSeconds).utf8)
        }
    }

    /// Bits per second, for the master playlist. Players only use it to rank
    /// variants and there is one, so a rough figure is enough.
    private var estimatedBandwidth: Int {
        if mode == .transcode {
            return 12_256_000
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: media.url.path)[.size] as? Int) ?? nil
        guard let size, media.durationSeconds > 0 else { return 20_000_000 }
        return Int(Double(size) * 8 / media.durationSeconds)
    }

    public func playlistData() async throws -> Data {
        switch mode {
        case .transcode:
            return Data(HLSPlaylist.vod(
                duration: media.durationSeconds,
                segmentDuration: segmentDuration
            ).utf8)
        case .remux:
            // ffmpeg writes the real playlist (variable, keyframe-aligned
            // segment durations); remux-ahead finishes in seconds.
            let url = directory.appendingPathComponent("index.m3u8")
            try await waitForFile(url, timeout: 15)
            return try Data(contentsOf: url)
        }
    }

    /// Returns the on-disk URL for a requested file once it exists,
    /// restarting the encoder for out-of-window seeks in transcode mode.
    public func fileURL(forRequested name: String) async throws -> URL {
        guard name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" }),
              !name.hasPrefix(".")
        else { throw SessionError.invalidFileName }

        let url = directory.appendingPathComponent(name)
        guard let segment = HLSPlaylist.segmentNumber(fromName: name) else {
            try await waitForFile(url, timeout: 15)
            return url
        }

        if FileManager.default.fileExists(atPath: url.path) {
            return url
        }

        if mode == .transcode {
            let head = highestExistingSegment() ?? (currentStartSegment - 1)
            let isBehindCurrentRun = segment < currentStartSegment
            let isFarAhead = segment > head + 4
            if isBehindCurrentRun || isFarAhead {
                try await launch(fromSegment: segment)
            }
        }

        try await waitForFile(url, timeout: 30)
        return url
    }

    // MARK: - Internals

    private func launch(fromSegment segment: Int) async throws {
        await process.terminate()
        currentStartSegment = segment
        let args = FFmpegArgs.hls(
            media: media,
            plan: plan,
            startSegment: segment,
            segmentDuration: segmentDuration,
            directory: directory,
            capabilities: capabilities,
            pipeline: pipeline
        )
        try await process.start(tool: tools.ffmpeg, arguments: args)
    }

    private func highestExistingSegment() -> Int? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap(HLSPlaylist.segmentNumber(fromName:)).max()
    }

    private func waitForFile(_ url: URL, timeout: TimeInterval) async throws {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while ContinuousClock.now < deadline {
            if FileManager.default.fileExists(atPath: url.path) {
                return
            }
            if await !process.isRunning, highestExistingSegment() == nil,
               url.lastPathComponent != "index.m3u8" || mode == .remux {
                // ffmpeg died before producing anything.
                let stderr = await process.lastErrorOutput
                if mode == .transcode, pipeline == .hardware {
                    // Typically a source VideoToolbox cannot decode, which
                    // leaves the GPU filters without GPU frames.
                    pipeline = .software
                    try await launch(fromSegment: currentStartSegment)
                    continue
                }
                if !stderr.isEmpty {
                    throw SessionError.ffmpegFailed(stderr)
                }
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw SessionError.timedOutWaiting(url.lastPathComponent)
    }
}
