// Older SDKs do not mark AVFoundation's media-selection types Sendable.
@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import CastorEngine

@Suite struct SeparateAudioPlanTests {
    private func film(container: String = "matroska,webm", audio: [AudioStream]) -> MediaInfo {
        MediaInfo(
            url: URL(fileURLWithPath: "/Films/film.mkv"),
            container: container,
            durationSeconds: 100,
            video: [VideoStream(index: 0, codec: "h264", width: 1920, height: 1080, pixelFormat: "yuv420p")],
            audio: audio,
            subtitles: []
        )
    }

    private let threeTracks = [
        AudioStream(index: 1, codec: "aac", channels: 2, language: "eng", isDefault: true),
        AudioStream(index: 2, codec: "ac3", channels: 6, language: "fre"),
        AudioStream(index: 3, codec: "dts", channels: 6, language: "eng"),
    ]

    @Test func everyTrackBecomesAStreamCopiedWhereTheDeviceTakesIt() throws {
        let plan = try Planner.plan(
            media: film(audio: threeTracks),
            device: .appleTV,
            options: .init(preferredAudioStreamIndex: 2, separateAudioTracks: true)
        )
        #expect(plan.audioRenditions == [
            .init(streamIndex: 1, action: .copy),
            .init(streamIndex: 2, action: .copy),
            .init(streamIndex: 3, action: .encodeAAC),
        ])
        // The chosen track is the one that plays first.
        #expect(plan.audioStreamIndex == 2)
        #expect(plan.delivery == .hls)
        #expect(plan.video == .copy)
    }

    @Test func aFileThatCouldPlayAsIsIsRepackagedToMakeItsTracksSwitchable() throws {
        let mp4 = film(container: "mov,mp4,m4a,3gp,3g2,mj2", audio: Array(threeTracks.prefix(2)))
        #expect(try Planner.plan(media: mp4, device: .appleTV).delivery == .directFile)
        let plan = try Planner.plan(media: mp4, device: .appleTV, options: .init(separateAudioTracks: true))
        #expect(plan.delivery == .hls)
        #expect(plan.audioRenditions.count == 2)
    }

    @Test func oneTrackOrNoRequestKeepsTheSingleStream() throws {
        let single = film(audio: [threeTracks[0]])
        #expect(try Planner.plan(media: single, device: .appleTV, options: .init(separateAudioTracks: true)).audioRenditions.isEmpty)
        #expect(try Planner.plan(media: film(audio: threeTracks), device: .appleTV).audioRenditions.isEmpty)
    }

    @Test func renditionsAreNamedLikeThePickerAndToldApart() throws {
        let media = film(audio: threeTracks + [AudioStream(index: 4, codec: "dts", channels: 6, language: "eng")])
        let plan = try Planner.plan(
            media: media,
            device: .appleTV,
            options: .init(preferredAudioStreamIndex: 3, separateAudioTracks: true)
        )
        let renditions = HLSAudioRendition.renditions(for: media, plan: plan, locale: Locale(identifier: "en_US"))
        #expect(renditions.map(\.name) == [
            "English · Stereo · AAC",
            "French · 5.1 · AC3",
            "English · 5.1 · DTS",
            "English · 5.1 · DTS (2)",
        ])
        #expect(renditions.map(\.isDefault) == [false, false, true, false])
        #expect(renditions.map(\.channels) == [2, 6, 6, 6])
    }
}

@Suite struct SeparateAudioPlaylistTests {
    @Test func masterOffersEachAudioTrackBesideTheVideo() {
        let master = HLSPlaylist.master(
            bandwidth: 8_000_000,
            width: 1920,
            height: 1080,
            subtitles: [HLSSubtitleRendition(id: 5, name: "English", language: "eng", file: URL(fileURLWithPath: "/tmp/a.vtt"))],
            audio: [
                HLSAudioRendition(streamIndex: 1, name: "English · Stereo · AAC", language: "eng", channels: 2),
                HLSAudioRendition(streamIndex: 2, name: "French · 5.1 · AC3", language: "fre", channels: 6, isDefault: true),
                HLSAudioRendition(streamIndex: 3, name: "Track \"3\"", language: nil, channels: 0),
            ]
        )
        let lines = master.split(separator: "\n").map(String.init)
        #expect(lines.contains(#"#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="English · Stereo · AAC",LANGUAGE="en",DEFAULT=NO,AUTOSELECT=YES,CHANNELS="2",URI="audio-1.m3u8""#))
        #expect(lines.contains(#"#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="French · 5.1 · AC3",LANGUAGE="fr",DEFAULT=YES,AUTOSELECT=YES,CHANNELS="6",URI="audio-2.m3u8""#))
        #expect(lines.contains(#"#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="Track '3'",DEFAULT=NO,AUTOSELECT=YES,CHANNELS="1",URI="audio-3.m3u8""#))
        #expect(lines.suffix(2) == [
            #"#EXT-X-STREAM-INF:BANDWIDTH=8000000,RESOLUTION=1920x1080,AUDIO="audio",SUBTITLES="subs""#,
            "index.m3u8",
        ])
    }

    @Test func anAudioPlaylistPointsAtItsOwnSegments() {
        let playlist = HLSPlaylist.vod(duration: 14, segmentDuration: 6, audioStream: 2)
        let lines = playlist.split(separator: "\n").map(String.init)
        #expect(lines.contains(#"#EXT-X-MAP:URI="a2-init.mp4""#))
        #expect(lines.filter { $0.hasSuffix(".m4s") } == ["a2-seg00000.m4s", "a2-seg00001.m4s", "a2-seg00002.m4s"])
        // The video's playlist is unchanged by all this.
        #expect(HLSPlaylist.vod(duration: 14, segmentDuration: 6).contains(#"#EXT-X-MAP:URI="init.mp4""#))
    }

    @Test func namesRoundTrip() {
        #expect(HLSPlaylist.audioStream(fromPlaylistName: HLSPlaylist.audioPlaylistName(12)) == 12)
        #expect(HLSPlaylist.audioStream(fromPlaylistName: "index.m3u8") == nil)
        #expect(HLSPlaylist.audioStream(fromPlaylistName: "audio-x.m3u8") == nil)

        let video = HLSPlaylist.segment(fromName: HLSPlaylist.segmentName(42))
        #expect(video?.audioStream == nil)
        #expect(video?.number == 42)
        let audio = HLSPlaylist.segment(fromName: HLSPlaylist.segmentName(7, audioStream: 3))
        #expect(audio?.audioStream == 3)
        #expect(audio?.number == 7)
        // Only the video's segments count as "the" segment number.
        #expect(HLSPlaylist.segmentNumber(fromName: "seg00042.m4s") == 42)
        #expect(HLSPlaylist.segmentNumber(fromName: "a3-seg00007.m4s") == nil)
        for junk in ["init.mp4", "a3-init.mp4", "ax-seg00001.m4s", "a3-seg.m4s", "a-seg00001.m4s", "seg-1.m4s", "../seg00001.m4s"] {
            #expect(HLSPlaylist.segment(fromName: junk) == nil, "\(junk)")
        }
    }

    @Test func ffmpegWritesTheVideoThenEachAudioTrackFromOneRun() {
        let media = MediaInfo(
            url: URL(fileURLWithPath: "/Films/film.mkv"),
            container: "matroska,webm",
            durationSeconds: 100,
            video: [VideoStream(index: 0, codec: "h264", width: 1920, height: 1080, pixelFormat: "yuv420p")],
            audio: [
                AudioStream(index: 1, codec: "aac", channels: 2, language: "eng", isDefault: true),
                AudioStream(index: 2, codec: "dts", channels: 6, language: "fre"),
            ],
            subtitles: []
        )
        let plan = PlayPlan(
            video: .copy, audio: .copy, delivery: .hls, videoStreamIndex: 0, audioStreamIndex: 1,
            audioRenditions: [.init(streamIndex: 1, action: .copy), .init(streamIndex: 2, action: .encodeAAC)]
        )
        let args = FFmpegArgs.hls(
            media: media, plan: plan, startSegment: 3, segmentDuration: 6,
            directory: URL(fileURLWithPath: "/tmp/out"),
            capabilities: FFCapabilities(hasAudioToolboxAAC: true, hasVideoToolboxScaler: true)
        )
        // One input, read once.
        #expect(args.filter { $0 == "-i" }.count == 1)
        // Three outputs, in order, each with only its own stream.
        let outputs = args.filter { $0.hasSuffix(".m3u8") }
        #expect(outputs == ["/tmp/out/index.m3u8", "/tmp/out/audio-1.m3u8", "/tmp/out/audio-2.m3u8"])
        let joined = args.joined(separator: " ")
        #expect(joined.contains("-map 0:0 -c:v copy -output_ts_offset 18.000 -f hls"))
        // Copied audio must not bring along what precedes the seek point.
        #expect(joined.contains("-map 0:1 -c:a copy -copypriorss 0 -output_ts_offset 18.000 -f hls"))
        #expect(joined.contains("-map 0:2 -c:a aac_at -b:a 384k -output_ts_offset 18.000 -f hls"))
        #expect(joined.contains("-hls_fmp4_init_filename a2-init.mp4 -start_number 3 -hls_segment_filename /tmp/out/a2-seg%05d.m4s /tmp/out/audio-2.m3u8"))
        // Every output starts at the same segment number.
        #expect(args.indices.filter { args[$0] == "-start_number" }.map { args[$0 + 1] } == ["3", "3", "3"])
    }
}

/// Real streams with separate audio, read back by ffprobe and played by
/// AVFoundation, which is what an Apple TV runs.
@Suite(.serialized) struct SeparateAudioIntegrationTests {
    static let tools = TestTools.subject

    private static func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("castor-hlsaudiotest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// A clip with three audio tracks at different pitches: AAC and AC-3
    /// (which an Apple TV plays as they are) and MP2 (which it does not).
    private static func makeClip(in folder: URL, seconds: Int, video: [String]) async throws -> URL {
        let clip = folder.appendingPathComponent("clip.mkv")
        try await Subprocess.run(try #require(TestTools.generator).ffmpeg, arguments: [
            "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc2=duration=\(seconds):size=640x360:rate=24",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=\(seconds)",
            "-f", "lavfi", "-i", "sine=frequency=880:duration=\(seconds)",
            "-f", "lavfi", "-i", "sine=frequency=1320:duration=\(seconds)",
            "-map", "0", "-map", "1", "-map", "2", "-map", "3",
        ] + video + [
            "-c:a:0", "aac", "-c:a:1", "ac3", "-ac:a:1", "6", "-c:a:2", "mp2",
            "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=fre", "-metadata:s:a:2", "language=spa",
            "-disposition:a:0", "default", "-disposition:a:1", "0", "-disposition:a:2", "0",
            clip.path,
        ])
        return clip
    }

    /// A segment joined to its init section and described by ffprobe.
    private static func describe(
        _ session: HLSSession,
        segment: Int,
        audioStream: Int?,
        into folder: URL
    ) async throws -> (codec: String, channels: Int, start: Double) {
        let tools = try #require(Self.tools)
        var data = try Data(contentsOf: try await session.fileURL(forRequested: HLSPlaylist.initName(audioStream: audioStream)))
        data.append(try Data(contentsOf: try await session.fileURL(
            forRequested: HLSPlaylist.segmentName(segment, audioStream: audioStream)
        )))
        let joined = folder.appendingPathComponent("joined-\(UUID().uuidString).mp4")
        try data.write(to: joined)
        let output = try await Subprocess.run(tools.ffprobe, arguments: [
            "-v", "error", "-show_entries", "stream=codec_name,channels,start_time",
            "-of", "default=nw=1", joined.path,
        ])
        var fields: [String: String] = [:]
        for line in String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { fields[parts[0]] = parts[1] }
        }
        return (
            fields["codec_name"] ?? "",
            Int(fields["channels"] ?? "") ?? 0,
            Double(fields["start_time"] ?? "") ?? -1
        )
    }

    @Test(.enabled(if: TestTools.available), .timeLimit(.minutes(2)))
    func avFoundationPlaysTheStreamAndSwitchesLanguage() async throws {
        let tools = try #require(Self.tools)
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = try await Self.makeClip(
            in: folder, seconds: 14,
            video: ["-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-g", "24"]
        )

        let media = try await MediaProber(tools: tools).probe(clip)
        let plan = try Planner.plan(media: media, device: .appleTV, options: .init(separateAudioTracks: true))
        #expect(plan.video == .copy)
        #expect(plan.audioRenditions.map(\.action) == [.copy, .copy, .encodeAAC])

        let session = try HLSSession(media: media, plan: plan, tools: tools)
        try await session.start()
        let server = StreamServer(hostOverride: "127.0.0.1")
        try await server.start(preferredPort: 28430)
        let url = try await server.register(session)
        #expect(url.lastPathComponent == "master.m3u8")

        // What is on disk: each track in its own segments, untouched where
        // the device plays the codec, AAC where it does not, all starting
        // with the picture.
        let videoStart = try await Self.describe(session, segment: 0, audioStream: nil, into: folder).start
        var codecs: [String] = []
        for rendition in session.audio {
            let track = try await Self.describe(session, segment: 0, audioStream: rendition.streamIndex, into: folder)
            codecs.append("\(track.codec)/\(track.channels)")
            #expect(abs(track.start - videoStart) < 0.05, "audio \(rendition.streamIndex) starts \(track.start), video \(videoStart)")
        }
        #expect(codecs == ["aac/1", "ac3/6", "aac/1"], "\(codecs)")

        // What the server says.
        let base = url.deletingLastPathComponent()
        let (master, _) = try await URLSession.shared.data(from: url)
        #expect(String(decoding: master, as: UTF8.self).components(separatedBy: "TYPE=AUDIO").count == 4)
        let (playlist, _) = try await URLSession.shared.data(from: base.appendingPathComponent("audio-2.m3u8"))
        #expect(String(decoding: playlist, as: UTF8.self).contains("a2-seg00000.m4s"))
        let (_, missing) = try await URLSession.shared.data(from: base.appendingPathComponent("audio-9.m3u8"))
        #expect((missing as? HTTPURLResponse)?.statusCode == 404)

        // What the player makes of it.
        let names = session.audio.map(\.name)
        let item = AVPlayerItem(url: url)
        let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .audible))
        // AVFoundation shows audio options by language; the stream's own
        // name, which Castor selects by, is each option's title.
        #expect(group.options.map(AirPlayController.streamName(of:)).sorted() == names.sorted())
        #expect(group.defaultOption.map(AirPlayController.streamName(of:)) == names[0])
        let french = try #require(group.options.first { AirPlayController.streamName(of: $0) == names[1] })
        #expect(french.extendedLanguageTag == "fr")

        // Play it for real (silently), switch language mid-way, and see the
        // picture carry on from where it was rather than start over.
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.play()
        func waitForTime(past seconds: Double) async throws {
            let deadline = ContinuousClock.now + .seconds(20)
            while player.currentTime().seconds.isNaN || player.currentTime().seconds < seconds {
                try #require(item.status != .failed, "\(item.error.map(String.init(describing:)) ?? "player failed")")
                try #require(ContinuousClock.now < deadline, "playback never passed \(seconds) s")
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        try await waitForTime(past: 1.5)
        let before = player.currentTime().seconds
        item.select(french, in: group)
        try await waitForTime(past: before + 2)
        // Older SDKs keep the item's selection on the main actor.
        let selected = await MainActor.run {
            item.currentMediaSelection.selectedMediaOption(in: group).map(AirPlayController.streamName(of:))
        }
        #expect(selected == names[1])
        #expect(item.status == .readyToPlay)
        let errors = (item.errorLog()?.events ?? []).map {
            "\($0.errorDomain) \($0.errorStatusCode) \($0.errorComment ?? "") \($0.uri ?? "")"
        }
        #expect(errors.isEmpty, "the player logged: \(errors)")
        player.pause()
        player.replaceCurrentItem(with: nil)

        await server.stop()
        await session.stop()
    }

    @Test(.enabled { await TranscodeIntegrationTests.videoToolboxWorks() }, .timeLimit(.minutes(2)))
    func seekingWhileConvertingRestartsEveryTrackAtTheSameSpot() async throws {
        let tools = try #require(Self.tools)
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // 10-bit H.264 has to be re-encoded, which makes this the predicted
        // playlist path: segments are made on demand.
        let clip = try await Self.makeClip(
            in: folder, seconds: 60,
            video: ["-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p10le"]
        )
        let media = try await MediaProber(tools: tools).probe(clip)
        let plan = try Planner.plan(media: media, device: .appleTV, options: .init(separateAudioTracks: true))
        #expect(plan.video == .encodeHEVC)

        let session = try HLSSession(media: media, plan: plan, tools: tools)
        await session.paceConversion(TestTools.pacing)
        try await session.start()
        #expect(await session.mode == .transcode)
        let audioPlaylist = String(decoding: try await session.playlistData(named: "audio-3.m3u8"), as: UTF8.self)
        #expect(audioPlaylist.contains("a3-seg00009.m4s"))
        #expect(audioPlaylist.contains("#EXT-X-ENDLIST"))

        // Jump straight to 48 s, as a player does after a seek: the audio
        // asks first here, and the video must come from the same restart.
        let audio = try await Self.describe(session, segment: 8, audioStream: 3, into: folder)
        let video = try await Self.describe(session, segment: 8, audioStream: nil, into: folder)
        let copied = try await Self.describe(session, segment: 8, audioStream: 2, into: folder)
        let launches = await session.launchCount
        #expect(launches == 2, "ffmpeg was started \(launches) times")
        #expect(audio.codec == "aac")
        #expect(copied.codec == "ac3")
        #expect(video.codec == "hevc")
        // Every stream's segment 8 starts at 48 s on the same clock, the
        // copied track included (its source keyframe is seconds earlier).
        #expect(abs(audio.start - 48) < 0.1, "encoded audio starts at \(audio.start)")
        #expect(abs(copied.start - 48) < 0.1, "copied audio starts at \(copied.start)")
        #expect(abs(video.start - 48) < 0.1, "video starts at \(video.start)")
        // The conversion jumped there rather than grinding through the
        // forty seconds in between.
        let files = try FileManager.default.contentsOfDirectory(atPath: await session.directory.path)
        #expect(!files.contains("seg00005.m4s"))
        #expect(!files.contains("a3-seg00005.m4s"))

        // And back to the beginning.
        let rewound = try await Self.describe(session, segment: 0, audioStream: 2, into: folder)
        #expect(rewound.codec == "ac3")
        #expect(abs(rewound.start) < 0.1)
        await session.stop()
    }
}
