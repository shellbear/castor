import Foundation
import Testing
@testable import CastorEngine

@Suite struct CastorCommandTests {
    private func command(_ text: String) -> CastorCommand? {
        URL(string: text).flatMap(CastorCommand.init(url:))
    }

    @Test func parsesCastWithAndWithoutDevice() {
        #expect(command("castor://cast?path=/films/Heat%20(1995).mkv&device=Living%20Room%20TV")
            == .cast(file: URL(fileURLWithPath: "/films/Heat (1995).mkv"), device: "Living Room TV"))
        #expect(command("castor://cast?path=%2Ffilms%2Fa.mkv")
            == .cast(file: URL(fileURLWithPath: "/films/a.mkv"), device: nil))
        #expect(command("castor://cast?path=/films/a.mkv&device=")
            == .cast(file: URL(fileURLWithPath: "/films/a.mkv"), device: nil))
    }

    @Test func acceptsFullyPercentEncodedPaths() {
        // The `castor` launcher encodes every byte, accents included.
        #expect(command("castor://cast?path=%2f%66%69%6c%6d%73%2f%c3%a9%74%c3%a9%2e%6d%6b%76")
            == .cast(file: URL(fileURLWithPath: "/films/été.mkv"), device: nil))
    }

    @Test func parsesTransportCommands() {
        #expect(command("castor://toggle") == .toggle)
        #expect(command("castor://stop") == .stop)
        #expect(command("castor://resume-last") == .resumeLast)
        #expect(command("CASTOR://Toggle") == .toggle)
    }

    @Test func openedFilesBecomeCastWithoutDevice() {
        let file = URL(fileURLWithPath: "/films/a.mkv")
        #expect(CastorCommand(url: file) == .cast(file: file, device: nil))
    }

    @Test func rejectsWhatItDoesNotUnderstand() {
        #expect(command("castor://cast") == nil)
        #expect(command("castor://cast?device=TV") == nil)
        #expect(command("castor://explode") == nil)
        #expect(command("https://example.com/toggle") == nil)
    }
}

@Suite struct TemporaryFilesTests {
    @Test func sweepRemovesOnlyCastorLeftovers() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("castor-sweeptest-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let stale = ["castor-hls-abc", "castor-subs-def"]
        let kept = ["castor-history", "other-app", "notes.txt"]
        for name in stale + kept.prefix(2) {
            try fm.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try "x".write(to: root.appendingPathComponent("castor-hls-abc/seg00000.m4s"), atomically: true, encoding: .utf8)
        try "x".write(to: root.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)

        #expect(TemporaryFiles.sweepStale(in: root) == 2)
        #expect(Set(try fm.contentsOfDirectory(atPath: root.path)) == Set(kept))
        #expect(TemporaryFiles.sweepStale(in: root) == 0)
    }

    @Test func subtitleDirectoriesAreUniqueAndSweepable() {
        let root = URL(fileURLWithPath: "/tmp/x")
        let a = TemporaryFiles.newSubtitlesDirectory(in: root)
        let b = TemporaryFiles.newSubtitlesDirectory(in: root)
        #expect(a != b)
        #expect(a.lastPathComponent.hasPrefix("castor-subs-"))
    }
}

@Suite struct VideoFilesTests {
    @Test func foldersBecomeTheirVideosInEpisodeOrder() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("castor-videofiles-\(UUID().uuidString)", isDirectory: true)
        let season = root.appendingPathComponent("Season 1", isDirectory: true)
        try fm.createDirectory(at: season.appendingPathComponent("Extras"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        for name in ["Episode 10.mkv", "Episode 2.MKV", "Episode 1.mp4", "Episode 1.srt", ".hidden.mkv", "notes.txt", "Extras/Bloopers.mkv"] {
            try Data().write(to: season.appendingPathComponent(name))
        }
        let single = root.appendingPathComponent("film.webm")
        try Data().write(to: single)
        let oddlyNamed = root.appendingPathComponent("recording.bin")
        try Data().write(to: oddlyNamed)

        let expanded = VideoFiles.expand([
            single,
            season,
            season.appendingPathComponent("Episode 2.MKV"),   // already listed by the folder
            oddlyNamed,                                        // chosen on purpose: kept
            root.appendingPathComponent("missing.mkv"),
            URL(string: "https://example.com/a.mkv")!,
        ])
        #expect(expanded.map(\.lastPathComponent) == [
            "film.webm", "Episode 1.mp4", "Episode 2.MKV", "Episode 10.mkv", "recording.bin",
        ])
    }

    @Test func recognisesVideoExtensions() {
        #expect(VideoFiles.isVideo(URL(fileURLWithPath: "/a/b.MKV")))
        #expect(!VideoFiles.isVideo(URL(fileURLWithPath: "/a/b.srt")))
    }
}
