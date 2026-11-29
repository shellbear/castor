import Foundation
import Testing
@testable import CastorEngine

private let english = Locale(identifier: "en_US")

private func film(subtitles: [SubtitleStream]) -> MediaInfo {
    MediaInfo(
        url: URL(fileURLWithPath: "/films/Heat (1995).mkv"),
        container: "matroska,webm",
        durationSeconds: 100,
        video: [VideoStream(index: 0, codec: "h264", width: 1920, height: 1080)],
        audio: [AudioStream(index: 1, codec: "aac", channels: 2, language: "eng", isDefault: true)],
        subtitles: subtitles
    )
}

@Suite struct SubtitleCatalogTests {
    @Test func findsSidecarsNamedAfterTheVideo() {
        let found = SubtitleCatalog.sidecars(forVideoNamed: "Heat (1995).mkv", among: [
            "Heat (1995).mkv",
            "Heat (1995).srt",
            "heat (1995).EN.srt",
            "Heat (1995).fr.forced.ass",
            "Heat (1995).nfo",
            "Heat (1995) trailer.srt",
            "Heatwave.srt",
            "Other.srt",
        ])
        #expect(found == [
            .init(fileName: "Heat (1995).fr.forced.ass", language: "fr", isForced: true),
            .init(fileName: "Heat (1995).srt", language: nil, isForced: false),
            .init(fileName: "heat (1995).EN.srt", language: "en", isForced: false),
        ])
    }

    @Test func aVideoIsNotItsOwnSidecar() {
        // A .vtt "video" name must not match itself.
        #expect(SubtitleCatalog.sidecars(forVideoNamed: "clip.vtt", among: ["clip.vtt"]).isEmpty)
    }

    @Test func listsEmbeddedTextTracksThenFiles() {
        let media = film(subtitles: [
            SubtitleStream(index: 2, codec: "subrip", language: "fre"),
            SubtitleStream(index: 3, codec: "hdmv_pgs_subtitle", language: "eng"),
            SubtitleStream(index: 4, codec: "ass", language: "eng", title: "Signs & Songs", isForced: true),
        ])
        let options = SubtitleCatalog.options(
            for: media,
            siblingFileNames: ["Heat (1995).mkv", "Heat (1995).es.srt"],
            locale: english
        )
        #expect(options.map(\.id) == [2, 3, 4, 1000])
        #expect(options.map(\.label) == ["French", "English (burned in)", "Signs & Songs", "Spanish (file)"])
        #expect(options[0].source == .embedded(streamIndex: 2))
        // Blu-ray picture subtitles can only be drawn into the video.
        #expect(options[1].source == .burnIn(streamIndex: 3))
        #expect(options[3].source == .sidecar(URL(fileURLWithPath: "/films/Heat (1995).es.srt")))
    }

    @Test func labelsFallBackWhenLanguageIsUnknown() {
        let media = film(subtitles: [
            SubtitleStream(index: 2, codec: "subrip"),
            SubtitleStream(index: 3, codec: "subrip", language: "xx", isForced: true),
        ])
        let options = SubtitleCatalog.options(for: media, siblingFileNames: ["Heat (1995).srt"], locale: english)
        #expect(options.map(\.label) == ["Track 2", "XX (forced)", "Subtitle file (file)"])
    }

    @Test func defaultIsTheForcedTrackInTheAudioLanguage() {
        let options = [
            SubtitleOption(id: 2, label: "English", language: "eng", source: .embedded(streamIndex: 2)),
            SubtitleOption(id: 3, label: "French (forced)", language: "fre", isForced: true, source: .embedded(streamIndex: 3)),
            SubtitleOption(id: 4, label: "English (forced)", language: "eng", isForced: true, source: .embedded(streamIndex: 4)),
        ]
        #expect(SubtitleCatalog.defaultOption(in: options, audioLanguage: "eng")?.id == 4)
        #expect(SubtitleCatalog.defaultOption(in: options, audioLanguage: "jpn")?.id == 3)
        #expect(SubtitleCatalog.defaultOption(in: Array(options.prefix(1)), audioLanguage: "eng") == nil)

        // A forced track that needs burning in is never turned on unasked:
        // it would silently re-encode the whole film.
        let burned = [SubtitleOption(id: 5, label: "English (burned in)", language: "eng", isForced: true, source: .burnIn(streamIndex: 5))]
        #expect(SubtitleCatalog.defaultOption(in: burned, audioLanguage: "eng") == nil)
    }
}

@Suite struct LanguageNamesTests {
    @Test func namesCommonCodes() {
        #expect(LanguageNames.name(forCode: "fre", locale: english) == "French")
        #expect(LanguageNames.name(forCode: "fra", locale: english) == "French")
        #expect(LanguageNames.name(forCode: "fr", locale: english) == "French")
        #expect(LanguageNames.name(forCode: "GER", locale: english) == "German")
        #expect(LanguageNames.name(forCode: "pt-BR", locale: english) == "Portuguese")
    }

    @Test func unknownCodesHaveNoName() {
        #expect(LanguageNames.name(forCode: nil, locale: english) == nil)
        #expect(LanguageNames.name(forCode: "", locale: english) == nil)
        #expect(LanguageNames.name(forCode: "und", locale: english) == nil)
        #expect(LanguageNames.name(forCode: "xx", locale: english) == nil)
    }

    @Test func audioLabelsSayLanguageLayoutAndCodec() {
        let surround = AudioStream(index: 1, codec: "ac3", channels: 6, language: "fre")
        #expect(surround.displayLabel(locale: english) == "French · 5.1 · AC3")
        let commentary = AudioStream(index: 2, codec: "aac", channels: 2, title: "Commentary")
        #expect(commentary.displayLabel(locale: english) == "Commentary · Stereo · AAC")
        let bare = AudioStream(index: 3, codec: "dts", channels: 3)
        #expect(bare.displayLabel(locale: english) == "Track 3 · 3 ch · DTS")
    }
}

@Suite struct SubtitleExtractionTests {
    static let tools = TestTools.subject

    @Test func extractionReadsTheFileOnceForAllTracks() {
        let args = SubtitleExtractor.extractionArguments(
            input: URL(fileURLWithPath: "/films/a.mkv"),
            tracks: [(2, URL(fileURLWithPath: "/tmp/s2.vtt")), (4, URL(fileURLWithPath: "/tmp/s4.vtt"))]
        )
        #expect(args.filter { $0 == "-i" }.count == 1)
        #expect(args.suffix(10) == [
            "-map", "0:2", "-f", "webvtt", "/tmp/s2.vtt",
            "-map", "0:4", "-f", "webvtt", "/tmp/s4.vtt",
        ])
    }

    @Test(.enabled(if: TestTools.available))
    func preparesEmbeddedTracksAndSidecarFiles() async throws {
        let tools = try #require(Self.tools)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("castor-subtest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        func srt(_ text: String) -> String { "1\n00:00:00,500 --> 00:00:02,000\n\(text)\n" }
        let first = folder.appendingPathComponent("a.srt")
        let second = folder.appendingPathComponent("b.srt")
        try srt("bonjour").write(to: first, atomically: true, encoding: .utf8)
        try srt("hello").write(to: second, atomically: true, encoding: .utf8)
        try srt("hola").write(to: folder.appendingPathComponent("clip.es.srt"), atomically: true, encoding: .utf8)
        try "not a subtitle".write(to: folder.appendingPathComponent("clip.de.srt"), atomically: true, encoding: .utf8)

        let clip = folder.appendingPathComponent("clip.mkv")
        try await Subprocess.run(try #require(TestTools.generator).ffmpeg, arguments: [
            "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc=duration=3:size=320x180:rate=24",
            "-i", first.path, "-i", second.path,
            "-map", "0", "-map", "1", "-map", "2",
            "-c:v", "libx264", "-preset", "ultrafast", "-c:s", "srt",
            "-metadata:s:s:0", "language=fre", "-metadata:s:s:1", "language=eng",
            clip.path,
        ])

        let media = try await MediaProber(tools: tools).probe(clip)
        let options = SubtitleCatalog.options(
            for: media,
            siblingFileNames: SubtitleCatalog.siblingFileNames(of: clip),
            locale: Locale(identifier: "en_US")
        )
        #expect(options.map(\.label) == ["French", "English", "German (file)", "Spanish (file)"])

        let output = folder.appendingPathComponent("out", isDirectory: true)
        let prepared = await SubtitleExtractor(tools: tools).prepare(options, from: media, into: output)

        // The broken German file is left out; everything else converts.
        #expect(Set(prepared.keys) == [options[0].id, options[1].id, options[3].id])
        func text(_ option: SubtitleOption) throws -> String {
            try String(contentsOf: try #require(prepared[option.id]), encoding: .utf8)
        }
        #expect(try text(options[0]).hasPrefix("WEBVTT"))
        #expect(try text(options[0]).contains("bonjour"))
        #expect(try text(options[1]).contains("hello"))
        #expect(try text(options[3]).contains("hola"))
    }
}
