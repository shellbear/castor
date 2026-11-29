import Foundation
import Testing
@testable import CastorEngine

@Suite struct PlaylistTests {
    private func url(_ name: String) -> URL { URL(fileURLWithPath: "/Films/\(name)") }

    @Test func addsInOrderWithoutDuplicates() {
        var playlist = Playlist()
        let first = playlist.add([url("a.mkv"), url("b.mkv")])
        let second = playlist.add([url("b.mkv"), url("c.mkv")])
        let third = playlist.add([url("a.mkv")])
        #expect(first && second && !third)
        #expect(playlist.items.map(\.title) == ["a", "b", "c"])
    }

    @Test func treatsDifferentSpellingsOfOnePathAsOneVideo() {
        var playlist = Playlist(urls: [url("a.mkv")])
        let added = playlist.add([URL(fileURLWithPath: "/Films/Season/../a.mkv")])
        #expect(!added)
        #expect(playlist.contains(URL(fileURLWithPath: "/Films/./a.mkv")))
        #expect(playlist.items.count == 1)
    }

    @Test func knowsWhatComesBeforeAndAfter() {
        let playlist = Playlist(urls: [url("a.mkv"), url("b.mkv"), url("c.mkv")])
        #expect(playlist.item(after: url("a.mkv"))?.title == "b")
        #expect(playlist.item(before: url("c.mkv"))?.title == "b")
        // The ends, an unknown video and no video have no neighbour.
        #expect(playlist.item(after: url("c.mkv")) == nil)
        #expect(playlist.item(before: url("a.mkv")) == nil)
        #expect(playlist.item(after: url("z.mkv")) == nil)
        #expect(playlist.item(after: nil) == nil)
    }

    @Test func removingAnEntryClosesTheGap() {
        var playlist = Playlist(urls: [url("a.mkv"), url("b.mkv"), url("c.mkv")])
        playlist.remove(id: playlist.items[1].id)
        #expect(playlist.item(after: url("a.mkv"))?.title == "c")
    }

    @Test func clearingKeepsWhatIsSelectedOrPlaying() {
        var playlist = Playlist(urls: [url("a.mkv"), url("b.mkv"), url("c.mkv"), url("d.mkv")])
        playlist.clear(keeping: [url("b.mkv"), nil, url("d.mkv")])
        #expect(playlist.items.map(\.title) == ["b", "d"])
        playlist.clear(keeping: [])
        #expect(playlist.items.isEmpty)
    }

    @Test func tracksWhichLengthsAreStillUnread() {
        var playlist = Playlist(urls: [url("a.mkv"), url("b.mkv")])
        #expect(playlist.firstWithoutDuration?.title == "a")
        playlist.setDuration(1200, for: url("a.mkv"))
        #expect(playlist.firstWithoutDuration?.title == "b")
        // Zero means "could not be read" and is not asked for again.
        playlist.setDuration(0, for: url("b.mkv"))
        #expect(playlist.firstWithoutDuration == nil)
        #expect(playlist.items.map(\.duration) == [1200, 0])
        // A video that left the playlist meanwhile is ignored.
        playlist.setDuration(5, for: url("gone.mkv"))
        #expect(playlist.items.count == 2)
    }
}

@Suite struct SessionStoreTests {
    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("castor-session-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func startsEmpty() async {
        let directory = makeDirectory()
        #expect(await SessionStore(directory: directory).load() == SavedSession())
        // Reading must not create anything.
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func survivesARelaunch() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = SessionStore(directory: directory)
        await store.update {
            $0.playlist = ["/Films/a.mkv", "/Films/b.mkv"]
            $0.selectedPath = "/Films/b.mkv"
        }
        await store.update { $0.interrupted = .init(path: "/Films/b.mkv", deviceName: "Living Room TV") }

        let relaunched = await SessionStore(directory: directory).load()
        #expect(relaunched.playlist == ["/Films/a.mkv", "/Films/b.mkv"])
        #expect(relaunched.selectedPath == "/Films/b.mkv")
        #expect(relaunched.interrupted == .init(path: "/Films/b.mkv", deviceName: "Living Room TV"))

        // Stopping clears the note without touching the playlist.
        await store.update { $0.interrupted = nil }
        let afterStop = await SessionStore(directory: directory).load()
        #expect(afterStop.interrupted == nil)
        #expect(afterStop.playlist.count == 2)
    }

    @Test func leavesTheFileAloneWhenNothingChanged() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("session.json")

        let store = SessionStore(directory: directory)
        await store.update { $0.playlist = ["/Films/a.mkv"] }
        let firstWrite = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        try await Task.sleep(for: .milliseconds(50))
        await store.update { $0.playlist = ["/Films/a.mkv"] }
        let secondWrite = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        #expect(firstWrite == secondWrite)
    }

    @Test func aDamagedFileReadsAsEmpty() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: directory.appendingPathComponent("session.json"))
        #expect(await SessionStore(directory: directory).load() == SavedSession())
    }

    @Test func dropsFilesThatAreGone() {
        let saved = SavedSession(
            playlist: ["/Films/a.mkv", "/Volumes/Unplugged/b.mkv", "/Films/c.mkv"],
            selectedPath: "/Volumes/Unplugged/b.mkv",
            interrupted: .init(path: "/Volumes/Unplugged/b.mkv", deviceName: "TV")
        )
        let kept = saved.keepingFiles { $0.hasPrefix("/Films/") }
        #expect(kept.playlist == ["/Films/a.mkv", "/Films/c.mkv"])
        #expect(kept.selectedPath == nil)
        #expect(kept.interrupted == nil)

        let all = saved.keepingFiles { _ in true }
        #expect(all == saved)
    }
}

@Suite struct TrackChoiceTests {
    private func makeStore() -> (HistoryStore, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("castor-tracks-\(UUID().uuidString)", isDirectory: true)
        return (HistoryStore(directory: directory), directory)
    }

    private let media = MediaInfo(
        url: URL(fileURLWithPath: "/Films/film.mkv"),
        container: "matroska,webm",
        durationSeconds: 6000,
        video: [VideoStream(index: 0, codec: "hevc", width: 1920, height: 1080, pixelFormat: "yuv420p")],
        audio: [
            AudioStream(index: 1, codec: "ac3", channels: 6, language: "eng", isDefault: true),
            AudioStream(index: 2, codec: "aac", channels: 2, language: "fre"),
        ],
        subtitles: []
    )
    private let subtitles = [
        SubtitleOption(id: 3, label: "English", language: "eng", source: .embedded(streamIndex: 3)),
        SubtitleOption(id: 4, label: "French", language: "fre", source: .embedded(streamIndex: 4)),
    ]

    @Test func aChoiceSurvivesProgressUpdatesAndRelaunches() async {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let choice = TrackChoice(audioStreamIndex: 2, subtitle: .named("French"))

        await store.update(path: "/Films/film.mkv", title: "film", position: 100, duration: 6000, deviceName: "TV")
        await store.setTracks(choice, path: "/Films/film.mkv", title: "film")
        // Progress is written every few seconds; it must not wipe the choice.
        await store.update(path: "/Films/film.mkv", title: "film", position: 200, duration: 6000, deviceName: "TV")

        let relaunched = await HistoryStore(directory: directory).entry(forPath: "/Films/film.mkv")
        #expect(relaunched?.tracks == choice)
        #expect(relaunched?.position == 200)
    }

    @Test func turningSubtitlesOffIsRememberedAsAChoice() async {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        await store.setTracks(TrackChoice(audioStreamIndex: 1, subtitle: .off), path: "/Films/film.mkv", title: "film")
        let relaunched = await HistoryStore(directory: directory).entry(forPath: "/Films/film.mkv")
        #expect(relaunched?.tracks?.subtitle == .off)
    }

    @Test func aChoiceForAnUnwatchedVideoStaysOutOfContinueWatching() async {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        await store.update(path: "/Films/started.mkv", title: "started", position: 600, duration: 6000, deviceName: "TV")
        await store.setTracks(TrackChoice(audioStreamIndex: 2), path: "/Films/unwatched.mkv", title: "unwatched")

        let entries = await store.all()
        #expect(entries.map(\.path) == ["/Films/started.mkv", "/Films/unwatched.mkv"])
        #expect(entries.filter(\.isResumable).map(\.path) == ["/Films/started.mkv"])
    }

    @Test func aFullHistoryStillTakesANewChoice() async {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        for index in 0..<HistoryStore.maxEntries {
            await store.update(path: "/Films/\(index).mkv", title: "\(index)", position: 600, duration: 6000, deviceName: nil)
        }
        await store.setTracks(TrackChoice(audioStreamIndex: 2), path: "/Films/new.mkv", title: "new")

        let entries = await store.all()
        #expect(entries.count == HistoryStore.maxEntries)
        #expect(entries.last?.tracks == TrackChoice(audioStreamIndex: 2))
        // The most recently watched film is untouched at the front.
        #expect(entries.first?.path == "/Films/\(HistoryStore.maxEntries - 1).mkv")
    }

    @Test func historyWrittenBeforeTrackChoicesExistedStillLoads() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("castor-tracks-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let old = #"[{"path":"/Films/film.mkv","title":"film","position":90,"duration":6000,"deviceName":"TV","updatedAt":786000000}]"#
        try Data(old.utf8).write(to: directory.appendingPathComponent("history.json"))

        let entry = await HistoryStore(directory: directory).entry(forPath: "/Films/film.mkv")
        #expect(entry?.position == 90)
        #expect(entry?.tracks == nil)
    }

    @Test func withoutAChoiceTheFileDefaultsApply() {
        let selection = TrackDefaults.resolve(media: media, subtitles: subtitles, remembered: nil)
        #expect(selection.audioStreamIndex == 1)
        #expect(selection.subtitleID == SubtitleCatalog.defaultOption(in: subtitles, audioLanguage: "eng")?.id)
    }

    @Test func aRememberedChoiceWinsOverTheDefaults() {
        let selection = TrackDefaults.resolve(
            media: media,
            subtitles: subtitles,
            remembered: TrackChoice(audioStreamIndex: 2, subtitle: .named("English"))
        )
        #expect(selection == .init(audioStreamIndex: 2, subtitleID: 3))

        let off = TrackDefaults.resolve(
            media: media,
            subtitles: subtitles,
            remembered: TrackChoice(audioStreamIndex: 2, subtitle: .off)
        )
        #expect(off == .init(audioStreamIndex: 2, subtitleID: nil))
    }

    @Test func aRememberedTrackThatIsGoneFallsBackToTheDefault() {
        let selection = TrackDefaults.resolve(
            media: media,
            subtitles: subtitles,
            remembered: TrackChoice(audioStreamIndex: 9, subtitle: .named("Klingon"))
        )
        let fallback = TrackDefaults.resolve(media: media, subtitles: subtitles, remembered: nil)
        #expect(selection == fallback)
    }
}

@Suite struct DataDirectoryTests {
    @Test func anExplicitFolderWinsThenTheEnvironmentThenApplicationSupport() {
        let explicit = URL(fileURLWithPath: "/tmp/explicit")
        #expect(DataDirectory.resolve(explicit, environment: ["CASTOR_DATA_DIR": "/tmp/env"]) == explicit)
        #expect(DataDirectory.resolve(environment: ["CASTOR_DATA_DIR": "/tmp/env"]).path == "/tmp/env")
        let standard = DataDirectory.resolve(environment: ["CASTOR_DATA_DIR": ""])
        #expect(standard.path.hasSuffix("/Library/Application Support/Castor"))
    }
}
