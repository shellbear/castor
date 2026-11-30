import Foundation
import Testing
@testable import CastorEngine

// MARK: - Pure logic

@Suite struct HLSPlaylistTests {
    @Test func generatesFullVODPlaylist() {
        let playlist = HLSPlaylist.vod(duration: 20, segmentDuration: 6)
        #expect(playlist.contains("#EXT-X-PLAYLIST-TYPE:VOD"))
        #expect(playlist.contains("#EXT-X-TARGETDURATION:6"))
        #expect(playlist.contains("#EXT-X-MAP:URI=\"init.mp4\""))
        #expect(playlist.contains("seg00000.m4s"))
        #expect(playlist.contains("seg00003.m4s"))
        #expect(!playlist.contains("seg00004.m4s"))
        #expect(playlist.contains("#EXTINF:2.000000,"))
        #expect(playlist.hasSuffix("#EXT-X-ENDLIST\n"))
    }

    @Test func exactMultipleHasNoRemainderSegment() {
        #expect(HLSPlaylist.segmentCount(duration: 12, segmentDuration: 6) == 2)
        #expect(HLSPlaylist.segmentCount(duration: 12.5, segmentDuration: 6) == 3)
    }

    @Test func segmentNameRoundTrip() {
        #expect(HLSPlaylist.segmentName(42) == "seg00042.m4s")
        #expect(HLSPlaylist.segmentNumber(fromName: "seg00042.m4s") == 42)
        #expect(HLSPlaylist.segmentNumber(fromName: "init.mp4") == nil)
        #expect(HLSPlaylist.segmentNumber(fromName: "index.m3u8") == nil)
    }
}

@Suite struct FFmpegArgsTests {
    private let hevcMKV = MediaInfo(
        url: URL(fileURLWithPath: "/tmp/movie.mkv"),
        container: "matroska,webm",
        durationSeconds: 4907,
        video: [VideoStream(index: 0, codec: "hevc", width: 1920, height: 1080, pixelFormat: "yuv420p10le")],
        audio: [AudioStream(index: 1, codec: "aac", channels: 6, isDefault: true)],
        subtitles: []
    )

    @Test func remuxCopiesAndTagsHVC1() {
        let plan = PlayPlan(video: .copy, audio: .copy, delivery: .hls, videoStreamIndex: 0, audioStreamIndex: 1)
        let args = FFmpegArgs.hls(
            media: hevcMKV, plan: plan, startSegment: 0, segmentDuration: 6,
            directory: URL(fileURLWithPath: "/tmp/out")
        )
        let joined = args.joined(separator: " ")
        #expect(joined.contains("-c:v copy"))
        #expect(joined.contains("-tag:v hvc1"))
        #expect(joined.contains("-c:a copy"))
        #expect(joined.contains("-hls_segment_type fmp4"))
        #expect(joined.contains("-hls_flags temp_file"))
        #expect(!joined.contains("-hwaccel"))
        #expect(!joined.contains("-ss"))
    }

    @Test func theSourceIsReadAtFullSpeedUnlessATestPacesIt() {
        let plan = PlayPlan(video: .encodeH264, audio: .copy, delivery: .hls, videoStreamIndex: 0, audioStreamIndex: 1)
        let usual = FFmpegArgs.hls(
            media: hevcMKV, plan: plan, startSegment: 7, segmentDuration: 6,
            directory: URL(fileURLWithPath: "/tmp/out")
        )
        #expect(!usual.contains("-readrate"))
        let paced = FFmpegArgs.hls(
            media: hevcMKV, plan: plan, startSegment: 7, segmentDuration: 6,
            directory: URL(fileURLWithPath: "/tmp/out"), pacing: .init(rate: 1, burst: 12)
        )
        #expect(paced.joined(separator: " ").contains("-readrate 1 -readrate_initial_burst 12 -ss 42.000 -i"))
    }

    @Test func transcodeUsesVideoToolboxAndForcedKeyframes() {
        let plan = PlayPlan(video: .encodeH264, audio: .copy, delivery: .hls, videoStreamIndex: 0, audioStreamIndex: 1)
        let args = FFmpegArgs.hls(
            media: hevcMKV, plan: plan, startSegment: 0, segmentDuration: 6,
            directory: URL(fileURLWithPath: "/tmp/out")
        )
        let joined = args.joined(separator: " ")
        // Frames stay on the GPU between decoder and encoder.
        #expect(joined.contains("-hwaccel videotoolbox -hwaccel_output_format videotoolbox_vld -i"))
        #expect(joined.contains("-c:v h264_videotoolbox -profile:v high -b:v 12M -allow_sw 1"))
        #expect(joined.contains("-force_key_frames expr:gte(t,n_forced*6)"))
        #expect(!joined.contains("-tag:v hvc1"))
        #expect(!joined.contains("-vf"))
    }

    private func args(
        _ plan: PlayPlan,
        capabilities: FFCapabilities = .init(hasAudioToolboxAAC: true, hasVideoToolboxScaler: true),
        pipeline: FFmpegArgs.Pipeline = .hardware,
        media: MediaInfo? = nil
    ) -> String {
        FFmpegArgs.hls(
            media: media ?? hevcMKV, plan: plan, startSegment: 0, segmentDuration: 6,
            directory: URL(fileURLWithPath: "/tmp/out"),
            capabilities: capabilities, pipeline: pipeline
        ).joined(separator: " ")
    }

    private func plan(
        _ video: PlayPlan.VideoAction,
        audio: PlayPlan.AudioAction = .copy,
        scaled: PlayPlan.Size? = nil,
        burnIn: Int? = nil
    ) -> PlayPlan {
        PlayPlan(
            video: video, audio: audio, delivery: .hls, videoStreamIndex: 0, audioStreamIndex: 1,
            scaledSize: scaled, burnInSubtitleStreamIndex: burnIn
        )
    }

    @Test func tenBitSourcesEncodeToTenBitHEVC() {
        let joined = args(plan(.encodeHEVC))
        #expect(joined.contains("-c:v hevc_videotoolbox -profile:v main10 -tag:v hvc1 -b:v 10M -allow_sw 1"))
        #expect(joined.contains("-hwaccel_output_format videotoolbox_vld"))

        var eightBit = hevcMKV
        eightBit.video[0] = VideoStream(index: 0, codec: "vp9", width: 3840, height: 2160, pixelFormat: "yuv420p")
        let fourK = args(plan(.encodeHEVC), media: eightBit)
        #expect(fourK.contains("-profile:v main -tag:v hvc1 -b:v 30M"))
    }

    @Test func scalingHappensOnTheGPUWhenItCan() {
        let size = PlayPlan.Size(width: 1280, height: 720)
        let gpu = args(plan(.encodeH264, scaled: size))
        #expect(gpu.contains("-hwaccel_output_format videotoolbox_vld"))
        #expect(gpu.contains("-vf scale_vt=w=1280:h=720"))
        #expect(gpu.contains("-b:v 6M"))

        // An ffmpeg without the GPU scaler: frames come down and scale on the CPU.
        let noScaler = args(plan(.encodeH264, scaled: size), capabilities: .minimal)
        #expect(noScaler.contains("-hwaccel videotoolbox -i"))
        #expect(noScaler.contains("-vf scale=1280:720"))

        // The software pipeline never asks the decoder for GPU frames.
        let software = args(plan(.encodeH264, scaled: size), pipeline: .software)
        #expect(!software.contains("-hwaccel"))
        #expect(software.contains("-vf scale=1280:720"))
    }

    @Test func burnInOverlaysTheSubtitleStream() {
        let joined = args(plan(.encodeH264, burnIn: 3))
        #expect(joined.contains("-hwaccel videotoolbox -i"))
        #expect(!joined.contains("videotoolbox_vld"))
        #expect(joined.contains("-filter_complex [0:3]scale=1920:-2[sub];[0:0][sub]overlay=x=0:y=H-h:eof_action=pass:format=yuv420,format=nv12[v] -map [v] -map 0:1"))
        #expect(!joined.contains("-map 0:0"))

        // 10-bit HEVC output blends in 10 bits.
        #expect(args(plan(.encodeHEVC, burnIn: 3)).contains("overlay=x=0:y=H-h:eof_action=pass:format=yuv420p10,format=p010le[v]"))
    }

    @Test func burnInAfterAGPUDownscaleDownloadsTheSmallFrames() {
        let joined = args(plan(.encodeH264, scaled: .init(width: 1280, height: 720), burnIn: 3))
        #expect(joined.contains("-hwaccel_output_format videotoolbox_vld"))
        #expect(joined.contains("[0:0]scale_vt=w=1280:h=720,hwdownload,format=p010le[base];[0:3]scale=1280:-2[sub];[base][sub]overlay="))

        let software = args(plan(.encodeH264, scaled: .init(width: 1280, height: 720), burnIn: 3), pipeline: .software)
        #expect(software.contains("[0:0]scale=1280:720[base];[0:3]scale=1280:-2[sub];[base][sub]overlay="))
    }

    @Test func audioUsesAudioToolboxAndScalesBitrateWithChannels() {
        #expect(args(plan(.copy, audio: .encodeAAC)).contains("-c:a aac_at -b:a 384k"))
        #expect(args(plan(.copy, audio: .encodeAAC), capabilities: .minimal).contains("-c:a aac -b:a 384k"))
        var stereo = hevcMKV
        stereo.audio[0].channels = 2
        #expect(args(plan(.copy, audio: .encodeAAC), media: stereo).contains("-b:a 192k"))
        stereo.audio[0].channels = 8
        #expect(args(plan(.copy, audio: .encodeAAC), media: stereo).contains("-b:a 512k"))
    }

    @Test func capabilitiesAreReadFromFFmpegListings() {
        let encoders = """
         V....D h264_videotoolbox    VideoToolbox H.264 Encoder (codec h264)
         A....D aac                  AAC (Advanced Audio Coding)
         A..... aac_at               aac (AudioToolbox) (codec aac)
        """
        let filters = """
         TS overlay           VV->V      Overlay a video source on top of the input.
         .. scale_vt          V->V       Scale Videotoolbox frames
        """
        #expect(FFCapabilities(encoderList: encoders, filterList: filters)
            == .init(hasAudioToolboxAAC: true, hasVideoToolboxScaler: true))
        // "aac" alone must not be mistaken for "aac_at", nor "scale" for "scale_vt".
        #expect(FFCapabilities(
            encoderList: " A....D aac                  AAC",
            filterList: " .. scale             V->V       Scale the input video size"
        ) == .minimal)
    }

    @Test func seekRestartOffsetsTimestamps() {
        let plan = PlayPlan(video: .encodeH264, audio: .encodeAAC, delivery: .hls, videoStreamIndex: 0, audioStreamIndex: 1)
        let args = FFmpegArgs.hls(
            media: hevcMKV, plan: plan, startSegment: 100, segmentDuration: 6,
            directory: URL(fileURLWithPath: "/tmp/out")
        )
        let joined = args.joined(separator: " ")
        // -ss must precede -i for fast input seeking.
        let ssIndex = try! #require(args.firstIndex(of: "-ss"))
        let inputIndex = try! #require(args.firstIndex(of: "-i"))
        #expect(ssIndex < inputIndex)
        #expect(joined.contains("-ss 600.000"))
        #expect(joined.contains("-output_ts_offset 600.000"))
        #expect(joined.contains("-start_number 100"))
        #expect(joined.contains("-c:a aac"))
    }

    @Test func av1StartsOnTheCPUOnlyWithoutAnAV1Chip() {
        #expect(FFmpegArgs.Pipeline.initial(forCodec: "av1", hardwareAV1: true) == .hardware)
        #expect(FFmpegArgs.Pipeline.initial(forCodec: "av1", hardwareAV1: false) == .software)
        // Everything else tries the GPU first whatever the Mac.
        #expect(FFmpegArgs.Pipeline.initial(forCodec: "hevc", hardwareAV1: false) == .hardware)
        #expect(FFmpegArgs.Pipeline.initial(forCodec: nil, hardwareAV1: false) == .hardware)
    }
}

// MARK: - Integration (requires ffmpeg)

@Suite struct HLSSessionIntegrationTests {
    static let tools = TestTools.subject

    /// Synthetic 8-second h264+aac clip (libx264: works everywhere, no
    /// hardware encoder needed to *generate* the fixture).
    private static func makeClip() async throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("castor-clip-\(UUID().uuidString).mp4")
        try await Subprocess.run(try #require(TestTools.generator).ffmpeg, arguments: [
            "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc=duration=8:size=640x360:rate=24",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=8",
            "-c:v", "libx264", "-preset", "ultrafast",
            "-c:a", "aac", "-shortest",
            url.path,
        ])
        return url
    }

    @Test(.enabled(if: TestTools.available))
    func remuxSessionProducesCompletePlaylist() async throws {
        let tools = try #require(Self.tools)
        let clip = try await Self.makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }

        let media = try await MediaProber(tools: tools).probe(clip)
        let plan = PlayPlan(video: .copy, audio: .copy, delivery: .hls, videoStreamIndex: 0, audioStreamIndex: 1)
        let session = try HLSSession(media: media, plan: plan, tools: tools)
        try await session.start()
        defer { Task { await session.stop() } }

        #expect(await session.mode == .remux)

        // Remux-ahead completes fast; poll until ENDLIST appears.
        var playlist = ""
        for _ in 0..<50 {
            playlist = String(decoding: try await session.playlistData(), as: UTF8.self)
            if playlist.contains("#EXT-X-ENDLIST") { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(playlist.contains("#EXT-X-ENDLIST"))
        #expect(playlist.contains(".m4s"))

        let initURL = try await session.fileURL(forRequested: "init.mp4")
        #expect(FileManager.default.fileExists(atPath: initURL.path))
        let segment = try await session.fileURL(forRequested: "seg00000.m4s")
        #expect(FileManager.default.fileExists(atPath: segment.path))

        // Path traversal is rejected.
        await #expect(throws: HLSSession.SessionError.self) {
            _ = try await session.fileURL(forRequested: "../../../etc/hosts")
        }
    }
}
