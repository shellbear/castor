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

/// An audio track that travels with an HLS stream as its own rendition.
public struct HLSAudioRendition: Sendable, Equatable {
    public var streamIndex: Int
    /// Shown in the player's audio menu; unique within one stream.
    public var name: String
    public var language: String?
    public var channels: Int
    /// The track that plays unless another is chosen.
    public var isDefault: Bool

    public init(streamIndex: Int, name: String, language: String? = nil, channels: Int = 2, isDefault: Bool = false) {
        self.streamIndex = streamIndex
        self.name = name
        self.language = language
        self.channels = channels
        self.isDefault = isDefault
    }

    /// The renditions a plan asks for, named as the track picker names them.
    /// Two tracks that would read the same ("English · 5.1 · AC3" twice, a
    /// film and its commentary) are told apart by number.
    public static func renditions(for media: MediaInfo, plan: PlayPlan, locale: Locale = .current) -> [HLSAudioRendition] {
        var used: [String: Int] = [:]
        return plan.audioRenditions.compactMap { rendition in
            guard let stream = media.audio.first(where: { $0.index == rendition.streamIndex }) else { return nil }
            let label = stream.displayLabel(locale: locale)
            let count = used[label, default: 0] + 1
            used[label] = count
            return HLSAudioRendition(
                streamIndex: stream.index,
                name: count == 1 ? label : "\(label) (\(count))",
                language: stream.language,
                channels: stream.channels,
                isDefault: stream.index == plan.audioStreamIndex
            )
        }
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
        /// A later seek moved the conversion elsewhere, so this segment is
        /// no longer on its way.
        case superseded(String)
    }

    /// The longest a request is kept waiting for a file. The HTTP server has
    /// to allow at least this long.
    public static let longestWait: TimeInterval = 30

    public let id = UUID().uuidString.lowercased()
    public let directory: URL
    /// Subtitles offered alongside the video.
    public nonisolated let subtitles: [HLSSubtitleRendition]

    /// Audio tracks offered alongside the video; empty when the one chosen
    /// track is part of the video stream.
    public nonisolated let audio: [HLSAudioRendition]

    /// The playlist to hand to a player.
    public nonisolated var entryPlaylistName: String {
        subtitles.isEmpty && audio.isEmpty ? "index.m3u8" : "master.m3u8"
    }

    private let media: MediaInfo
    private let plan: PlayPlan
    private let tools: FFTools
    private let segmentDuration: Double
    private let process = FFmpegProcess()
    private var currentStartSegment = 0
    /// How many times ffmpeg has been started: once, plus once per seek that
    /// went outside what was already converted.
    private(set) var launchCount = 0
    private var started = false
    private var capabilities = FFCapabilities.minimal
    /// Starts on the GPU; drops to software once if that pipeline cannot
    /// handle the source.
    private var pipeline: FFmpegArgs.Pipeline
    private var pacing: FFmpegArgs.Pacing?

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
        self.audio = HLSAudioRendition.renditions(for: media, plan: plan)
        self.media = media
        self.plan = plan
        self.tools = tools
        self.segmentDuration = segmentDuration
        self.pipeline = .initial(forCodec: media.video.first { $0.index == plan.videoStreamIndex }?.codec)
        self.directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("castor-hls-\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Tests only: start on a given pipeline instead of the one this Mac
    /// would pick.
    func usePipeline(_ pipeline: FFmpegArgs.Pipeline) {
        self.pipeline = pipeline
    }

    /// Tests only: limit how fast the source is read, so a seek far ahead
    /// is past what has been converted on any machine.
    func paceConversion(_ pacing: FFmpegArgs.Pacing) {
        self.pacing = pacing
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
                subtitles: subtitles,
                audio: audio
            ).utf8)
        default:
            if let stream = HLSPlaylist.audioStream(fromPlaylistName: name) {
                guard audio.contains(where: { $0.streamIndex == stream }) else { throw SessionError.invalidFileName }
                return try await playlistData(audioStream: stream)
            }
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

    /// The video's playlist, or one audio rendition's.
    public func playlistData(audioStream: Int? = nil) async throws -> Data {
        switch mode {
        case .transcode:
            return Data(HLSPlaylist.vod(
                duration: media.durationSeconds,
                segmentDuration: segmentDuration,
                audioStream: audioStream
            ).utf8)
        case .remux:
            // ffmpeg writes the real playlist (variable, keyframe-aligned
            // segment durations); remux-ahead finishes in seconds.
            let name = audioStream.map(HLSPlaylist.audioPlaylistName) ?? "index.m3u8"
            let url = directory.appendingPathComponent(name)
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
        guard let requested = HLSPlaylist.segment(fromName: name) else {
            if name.hasSuffix(HLSPlaylist.initName()) {
                return try await initSection(named: name)
            }
            try await waitForFile(url, timeout: 15)
            return url
        }
        let segment = requested.number

        if FileManager.default.fileExists(atPath: url.path) {
            return url
        }

        if mode == .transcode, isOutsideCurrentRun(requested) {
            try await launch(fromSegment: segment)
        }

        // A seek that arrives while this request waits restarts the
        // conversion somewhere else. The player has moved on by then, so the
        // request ends at once rather than hold its connection to no purpose.
        let launchesBefore = launchCount
        try await waitForFile(url, timeout: Self.longestWait) {
            if self.mode == .transcode, self.launchCount != launchesBefore, self.isOutsideCurrentRun(requested) {
                throw SessionError.superseded(name)
            }
        }
        return url
    }

    /// Whether the conversion as it is running will not reach a segment
    /// soon: it began after the segment, or is still well short of it.
    /// Measured against the same stream's progress: video and audio segments
    /// are produced side by side, but not in lockstep.
    private func isOutsideCurrentRun(_ requested: (audioStream: Int?, number: Int)) -> Bool {
        requested.number < currentStartSegment
            || requested.number > currentRunHead(audioStream: requested.audioStream) + 4
    }

    /// An init section, once ffmpeg has finished writing it. ffmpeg creates
    /// the file before it fills it, and writes it again on every restart, so
    /// the first complete one is set aside and served from then on (it is the
    /// same for every run of one session).
    private func initSection(named name: String) async throws -> URL {
        let source = directory.appendingPathComponent(name)
        let settled = directory.appendingPathComponent("settled-" + name)
        let deadline = ContinuousClock.now + .seconds(Self.longestWait)
        while ContinuousClock.now < deadline {
            if FileManager.default.fileExists(atPath: settled.path) {
                return settled
            }
            if let data = try? Data(contentsOf: source), MP4Boxes.isCompleteInit(data) {
                try data.write(to: settled, options: .atomic)
                return settled
            }
            try await failIfConversionDied(waitingFor: name)
            try await Task.sleep(for: .milliseconds(100))
        }
        throw SessionError.timedOutWaiting(name)
    }

    // MARK: - Internals

    private func launch(fromSegment segment: Int) async throws {
        await process.terminate()
        currentStartSegment = segment
        launchCount += 1
        let args = FFmpegArgs.hls(
            media: media,
            plan: plan,
            startSegment: segment,
            segmentDuration: segmentDuration,
            directory: directory,
            capabilities: capabilities,
            pipeline: pipeline,
            pacing: pacing
        )
        try await process.start(tool: tools.ffmpeg, arguments: args)
    }

    /// The newest segment of any stream, from any run.
    private func highestExistingSegment() -> Int? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { HLSPlaylist.segment(fromName: $0)?.number }.max()
    }

    /// How far the current run has got on one stream: the last segment of the
    /// unbroken series from where it started. Segments left by earlier runs
    /// elsewhere in the film say nothing about this one's progress, and
    /// counting them made a second stream's request for the same seek look
    /// like another seek.
    private func currentRunHead(audioStream: Int?) -> Int {
        var head = currentStartSegment - 1
        while FileManager.default.fileExists(
            atPath: directory.appendingPathComponent(HLSPlaylist.segmentName(head + 1, audioStream: audioStream)).path
        ) {
            head += 1
        }
        return head
    }

    private func waitForFile(
        _ url: URL,
        timeout: TimeInterval,
        stillWanted: () throws -> Void = {}
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while ContinuousClock.now < deadline {
            if FileManager.default.fileExists(atPath: url.path) {
                return
            }
            try stillWanted()
            if url.pathExtension != "m3u8" || mode == .remux {
                try await failIfConversionDied(waitingFor: url.lastPathComponent)
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw SessionError.timedOutWaiting(url.lastPathComponent)
    }

    /// If ffmpeg exited before producing anything: retries once on the CPU
    /// when it was on the GPU, and otherwise throws what ffmpeg said.
    private func failIfConversionDied(waitingFor name: String) async throws {
        guard await !process.isRunning, highestExistingSegment() == nil else { return }
        let stderr = await process.lastErrorOutput
        if mode == .transcode, pipeline == .hardware {
            // Typically a source VideoToolbox cannot decode, which leaves
            // the GPU filters without GPU frames.
            pipeline = .software
            try await launch(fromSegment: currentStartSegment)
            return
        }
        if !stderr.isEmpty {
            throw SessionError.ffmpegFailed(stderr)
        }
    }
}
