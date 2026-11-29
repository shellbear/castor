import AVFoundation
import Foundation
import Testing
@testable import CastorEngine

@Suite struct HLSSubtitlePlaylistTests {
    private let renditions = [
        HLSSubtitleRendition(id: 2, name: "French", language: "fre", file: URL(fileURLWithPath: "/tmp/a.vtt")),
        HLSSubtitleRendition(id: 1000, name: "Signs \"and\" songs", language: nil, isForced: true, file: URL(fileURLWithPath: "/tmp/b.vtt")),
    ]

    @Test func masterListsEachSubtitleAndTheVideo() {
        let master = HLSPlaylist.master(bandwidth: 8_000_000, width: 1920, height: 1080, subtitles: renditions)
        let lines = master.split(separator: "\n").map(String.init)
        #expect(lines[0] == "#EXTM3U")
        #expect(lines.contains(#"#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="French",LANGUAGE="fr",DEFAULT=NO,AUTOSELECT=NO,FORCED=NO,URI="sub-2.m3u8""#))
        // No language attribute when unknown; quotes cannot appear in a name.
        #expect(lines.contains(#"#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="Signs 'and' songs",DEFAULT=NO,AUTOSELECT=YES,FORCED=YES,URI="sub-1000.m3u8""#))
        #expect(lines.suffix(2) == [
            #"#EXT-X-STREAM-INF:BANDWIDTH=8000000,RESOLUTION=1920x1080,SUBTITLES="subs""#,
            "index.m3u8",
        ])
    }

    @Test func masterWithoutSubtitlesHasNoSubtitleGroup() {
        let master = HLSPlaylist.master(bandwidth: 0, width: 0, height: 0, subtitles: [])
        #expect(!master.contains("SUBTITLES"))
        #expect(master.contains("#EXT-X-STREAM-INF:BANDWIDTH=1\nindex.m3u8"))
    }

    @Test func subtitlePlaylistIsOneSegmentCoveringTheFilm() {
        let playlist = HLSPlaylist.subtitleMedia(id: 2, duration: 5400.4)
        #expect(playlist.contains("#EXT-X-TARGETDURATION:5401"))
        #expect(playlist.contains("#EXTINF:5400.400,\nsub-2.vtt"))
        #expect(playlist.hasSuffix("#EXT-X-ENDLIST\n"))
    }

    @Test func subtitleNamesRoundTrip() {
        #expect(HLSPlaylist.subtitleID(fromPlaylistName: HLSPlaylist.subtitlePlaylistName(1000)) == 1000)
        #expect(HLSPlaylist.subtitleID(fromPlaylistName: "index.m3u8") == nil)
        #expect(HLSPlaylist.subtitleID(fromPlaylistName: "sub-x.m3u8") == nil)
    }

    @Test func webVTTGetsATimestampMapOnce() {
        let plain = "WEBVTT\n\n00:01.000 --> 00:02.000\nhello\n"
        let mapped = HLSPlaylist.webVTTForHLS(plain)
        #expect(mapped.hasPrefix("WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000\n\n00:01.000"))
        #expect(HLSPlaylist.webVTTForHLS(mapped) == mapped)
        // Windows line endings and a byte-order mark still parse.
        #expect(HLSPlaylist.webVTTForHLS("\u{FEFF}WEBVTT\r\n\r\ncue").hasPrefix("WEBVTT\nX-TIMESTAMP-MAP"))
    }

    @Test func languageCodesBecomeTwoLettersWhenPossible() {
        #expect(LanguageNames.bcp47(forCode: "fre") == "fr")
        #expect(LanguageNames.bcp47(forCode: "ENG") == "en")
        #expect(LanguageNames.bcp47(forCode: "pt-BR") == "pt")
        #expect(LanguageNames.bcp47(forCode: "und") == nil)
        #expect(LanguageNames.bcp47(forCode: "fr\"ench") == nil)
        #expect(LanguageNames.bcp47(forCode: nil) == nil)
    }

    @Test func duplicateLabelsAreNumbered() {
        let options = (0..<3).map {
            SubtitleOption(id: $0, label: $0 == 1 ? "French" : "English", source: .embedded(streamIndex: $0))
        }
        #expect(SubtitleCatalog.uniquelyLabeled(options).map(\.label) == ["English", "French", "English 2"])
    }

    @Test func forcingHLSNeverDirectPlays() throws {
        let film = MediaInfo(
            url: URL(fileURLWithPath: "/tmp/a.mp4"),
            container: "mov,mp4,m4a,3gp,3g2,mj2",
            durationSeconds: 60,
            video: [VideoStream(index: 0, codec: "h264", width: 1280, height: 720, pixelFormat: "yuv420p")],
            audio: [AudioStream(index: 1, codec: "aac", channels: 2, isDefault: true)],
            subtitles: []
        )
        #expect(try Planner.plan(media: film, device: .appleTV).isDirectPlay)
        let plan = try Planner.plan(media: film, device: .appleTV, options: .init(forceHLS: true))
        #expect(plan.delivery == .hls)
        #expect(plan.video == .copy)
    }
}

/// End to end: a real stream served by the real server, read by AVFoundation,
/// the player AirPlay hands the URL to.
@Suite struct HLSSubtitleStreamTests {
    static let tools = TestTools.subject

    @Test(.enabled(if: TestTools.available), .timeLimit(.minutes(1)))
    func avFoundationSeesTheSubtitleRenditions() async throws {
        let tools = try #require(Self.tools)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("castor-hlssubtest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let clip = folder.appendingPathComponent("clip.mp4")
        try await Subprocess.run(try #require(TestTools.generator).ffmpeg, arguments: [
            "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc=duration=8:size=640x360:rate=24",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=8",
            "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-shortest", clip.path,
        ])
        func vtt(_ name: String, _ text: String) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try "WEBVTT\n\n00:00:01.000 --> 00:00:03.000\n\(text)\n".write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        let renditions = [
            HLSSubtitleRendition(id: 2, name: "French", language: "fre", file: try vtt("fr.vtt", "bonjour")),
            HLSSubtitleRendition(id: 1000, name: "English (file)", language: "en", file: try vtt("en.vtt", "hello")),
        ]

        let media = try await MediaProber(tools: tools).probe(clip)
        let plan = try Planner.plan(media: media, device: .appleTV, options: .init(forceHLS: true))
        let session = try HLSSession(media: media, plan: plan, tools: tools, subtitles: renditions)
        try await session.start()

        let server = StreamServer(hostOverride: "127.0.0.1")
        try await server.start(preferredPort: 28410)
        let url = try await server.register(session)
        #expect(url.lastPathComponent == "master.m3u8")

        // What the server hands out for a subtitle.
        let base = url.deletingLastPathComponent()
        let (playlist, _) = try await URLSession.shared.data(from: base.appendingPathComponent("sub-2.m3u8"))
        #expect(String(decoding: playlist, as: UTF8.self).contains("sub-2.vtt"))
        let (cues, response) = try await URLSession.shared.data(from: base.appendingPathComponent("sub-2.vtt"))
        #expect((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") == "text/vtt")
        #expect(String(decoding: cues, as: UTF8.self).contains("X-TIMESTAMP-MAP"))
        #expect(String(decoding: cues, as: UTF8.self).contains("bonjour"))
        let (_, missing) = try await URLSession.shared.data(from: base.appendingPathComponent("sub-7.m3u8"))
        #expect((missing as? HTTPURLResponse)?.statusCode == 404)

        // What the player makes of it.
        let asset = AVURLAsset(url: url)
        let group = try #require(try await asset.loadMediaSelectionGroup(for: .legible))
        #expect(group.options.map(\.displayName).sorted() == ["English (file)", "French"])
        let french = try #require(group.options.first { $0.displayName == "French" })
        #expect(french.extendedLanguageTag == "fr")
        #expect(try await asset.load(.duration).seconds > 7)

        await server.stop()
        await session.stop()
    }
}
