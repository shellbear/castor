import CastorEngine
import Foundation
import Testing

/// AppState driven the way the menu and the app delegate drive it, against
/// real files and real stores in a scratch folder. No device is involved:
/// these cover what Castor does before and between casts.
@MainActor
@Suite(.serialized, .enabled(if: FFTools.locate() != nil, "needs ffmpeg"))
struct AppStateTests {
    let folder: URL
    let dataFolder: URL
    let films: [URL]

    init() async throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("castor-apptest-\(UUID().uuidString)", isDirectory: true)
        dataFolder = folder.appendingPathComponent("data", isDirectory: true)
        let filmFolder = folder.appendingPathComponent("Show", isDirectory: true)
        try FileManager.default.createDirectory(at: filmFolder, withIntermediateDirectories: true)

        // Three short episodes, each with two audio tracks and two subtitles.
        let tools = try #require(FFTools.locate(bundle: nil, environment: [:]) ?? FFTools.locate())
        let subtitles = folder.appendingPathComponent("lines.srt")
        try "1\n00:00:00,500 --> 00:00:01,500\nHello\n".write(to: subtitles, atomically: true, encoding: .utf8)
        var made: [URL] = []
        for episode in 1...3 {
            let film = filmFolder.appendingPathComponent("Show S01E0\(episode).mkv")
            try Self.run(tools.ffmpeg, arguments: [
                "-y", "-hide_banner", "-loglevel", "error",
                "-f", "lavfi", "-i", "testsrc=duration=2:size=320x180:rate=24",
                "-f", "lavfi", "-i", "sine=frequency=440:duration=2",
                "-f", "lavfi", "-i", "sine=frequency=880:duration=2",
                "-i", subtitles.path, "-i", subtitles.path,
                "-map", "0", "-map", "1", "-map", "2", "-map", "3", "-map", "4",
                "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
                "-c:a", "aac", "-c:s", "srt",
                "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=fre",
                "-metadata:s:s:0", "language=eng", "-metadata:s:s:1", "language=fre",
                "-disposition:a:0", "default", "-disposition:a:1", "0",
                "-disposition:s:0", "0", "-disposition:s:1", "0",
                film.path,
            ])
            made.append(film.standardizedFileURL)
        }
        films = made
    }

    private static func run(_ tool: URL, arguments: [String]) throws {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "ffmpeg could not make a test clip")
    }

    /// A Castor "launch" sharing this test's saved data with the others.
    private func launch() -> AppState {
        AppState(
            history: HistoryStore(directory: dataFolder),
            sessionStore: SessionStore(directory: dataFolder),
            isTheApp: false
        )
    }

    private func eventually(
        _ what: String,
        timeout: Duration = .seconds(20),
        _ condition: () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("never happened: \(what)")
        throw CancellationError()
    }

    /// Launched and with the selected video's tracks read.
    private func ready(_ app: AppState, selected: URL?) async throws {
        try await eventually("session restored") { app.hasRestoredSession }
        if let selected {
            try await eventually("\(selected.lastPathComponent) selected and read") {
                app.selectedFile == selected && app.selectedMediaInfo?.url == selected
            }
        }
    }

    /// What is on disk for a video right now. A store reads its file once,
    /// so each look uses a fresh one.
    private func savedEntry(for film: URL) async -> HistoryEntry? {
        await HistoryStore(directory: dataFolder).entry(forPath: film.path)
    }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - Playlist

    @Test func openingAFolderQueuesItsEpisodesInOrderAndSelectsTheFirst() async throws {
        defer { cleanUp() }
        let app = launch()
        try await ready(app, selected: nil)

        app.add([films[0].deletingLastPathComponent()])
        #expect(app.queue.map(\.url) == films)
        #expect(app.selectedFile == films[0])
        #expect(app.nextInQueue?.url == films[1])
        #expect(app.previousInQueue == nil)

        // Lengths are read in the background.
        try await eventually("lengths read") { app.queue.allSatisfy { ($0.duration ?? 0) > 1 } }

        // Adding the same things again changes nothing.
        app.add(films)
        #expect(app.queue.count == 3)
    }

    @Test func choosingRemovingAndClearingKeepTheSelectionSensible() async throws {
        defer { cleanUp() }
        let app = launch()
        try await ready(app, selected: nil)
        app.add(films)

        app.choose(app.queue[1])
        #expect(app.selectedFile == films[1])
        #expect(app.previousInQueue?.url == films[0])
        #expect(app.nextInQueue?.url == films[2])

        app.remove(app.queue[2])
        #expect(app.nextInQueue == nil)

        // Clear keeps what is selected.
        app.clearQueue()
        #expect(app.queue.map(\.url) == [films[1]])

        // A video that has been deleted leaves the playlist when chosen.
        app.add([films[0]])
        try FileManager.default.removeItem(at: films[0])
        let gone = try #require(app.queue.first { $0.url == films[0] })
        app.choose(gone)
        #expect(app.queue.map(\.url) == [films[1]])
        #expect(app.errorMessage?.contains("no longer exists") == true)
        #expect(app.selectedFile == films[1])
    }

    @Test func openingSeveralFilesSelectsTheFirstOfThemOverAnOlderSelection() async throws {
        defer { cleanUp() }
        let app = launch()
        try await ready(app, selected: nil)
        app.add([films[2]])
        #expect(app.selectedFile == films[2])

        app.open([films[0], films[1]])
        #expect(app.selectedFile == films[0])
        #expect(app.queue.map(\.url) == [films[2], films[0], films[1]])
    }

    // MARK: - Between launches

    @Test func thePlaylistAndSelectionComeBackAtTheNextLaunch() async throws {
        defer { cleanUp() }
        let first = launch()
        try await ready(first, selected: nil)
        first.add(films)
        first.choose(first.queue[1])
        first.remove(first.queue[2])
        await first.flushSavedSession()

        let second = launch()
        try await ready(second, selected: films[1])
        #expect(second.queue.map(\.url) == [films[0], films[1]])
        #expect(second.selectedFile == films[1])
        // Nothing starts playing by itself.
        #expect(second.playback == nil)
        #expect(!second.isConnecting)
    }

    @Test func aVideoDeletedWhileCastorWasClosedIsLeftOut() async throws {
        defer { cleanUp() }
        let first = launch()
        try await ready(first, selected: nil)
        first.add(films)
        await first.flushSavedSession()
        try FileManager.default.removeItem(at: films[0])

        let second = launch()
        try await ready(second, selected: nil)
        #expect(second.queue.map(\.url) == [films[1], films[2]])
        // The selection was the deleted one; nothing is selected in its place.
        #expect(second.selectedFile == nil)
    }

    @Test func aVideoOpenedAtLaunchWinsOverTheRestoredSelection() async throws {
        defer { cleanUp() }
        let first = launch()
        try await ready(first, selected: nil)
        first.add([films[0], films[1]])
        await first.flushSavedSession()

        // Opened before the saved session has been read back, as when Castor
        // is started by double-clicking a video.
        let second = launch()
        second.add([films[2]])
        try await ready(second, selected: films[2])
        #expect(second.queue.map(\.url) == [films[0], films[1], films[2]])
    }

    // MARK: - Tracks

    @Test func tracksPickedByHandAreUsedAgainForThatVideoOnly() async throws {
        defer { cleanUp() }
        let first = launch()
        try await ready(first, selected: nil)
        first.add(films)
        try await ready(first, selected: films[0])

        let info = try #require(first.selectedMediaInfo)
        let french = try #require(info.audio.first { $0.language == "fre" })
        let frenchSubtitles = try #require(first.subtitleOptions.first { $0.language == "fre" })
        // What Castor picks by itself: the default audio track.
        #expect(first.selectedAudioIndex == info.audio.first(where: \.isDefault)?.index)
        #expect(first.selectedAudioIndex != french.index)
        #expect(first.selectedSubtitleID != frenchSubtitles.id)
        // ...and it does not record its own pick as anyone's choice.
        try await Task.sleep(for: .milliseconds(200))
        #expect(await savedEntry(for: films[0]) == nil)

        // The two pickers in the menu.
        first.selectedAudioIndex = french.index
        first.selectedSubtitleID = frenchSubtitles.id
        try await eventually("choice saved") {
            await savedEntry(for: films[0])?.tracks
                == TrackChoice(audioStreamIndex: french.index, subtitle: .named(frenchSubtitles.label))
        }
        await first.flushSavedSession()

        // Next launch: the same video comes back with the same tracks.
        let second = launch()
        try await ready(second, selected: films[0])
        #expect(second.selectedAudioIndex == french.index)
        #expect(second.selectedSubtitleID == frenchSubtitles.id)

        // Another episode still starts from its own defaults.
        second.choose(second.queue[1])
        try await ready(second, selected: films[1])
        #expect(second.selectedAudioIndex != french.index)
        // Coming back to the first, the choice is still there.
        second.choose(second.queue[0])
        try await ready(second, selected: films[0])
        #expect(second.selectedAudioIndex == french.index)
    }

    @Test func turningSubtitlesOffIsRememberedToo() async throws {
        defer { cleanUp() }
        let first = launch()
        try await ready(first, selected: nil)
        first.add([films[0]])
        try await ready(first, selected: films[0])
        let english = try #require(first.subtitleOptions.first { $0.language == "eng" })

        first.selectedSubtitleID = english.id
        first.selectedSubtitleID = nil
        try await eventually("choice saved") {
            await savedEntry(for: films[0])?.tracks?.subtitle == .off
        }

        let second = launch()
        second.add([films[0]])
        try await ready(second, selected: films[0])
        #expect(second.selectedSubtitleID == nil)
    }

    // MARK: - Resuming at launch

    /// Saved data as Castor leaves it when it quits with episode 3 on a TV
    /// while episode 1 was the menu's selection.
    private func saveInterruptedSession() async {
        await SessionStore(directory: dataFolder).update { [films] in
            $0.playlist = films.map(\.path)
            $0.selectedPath = films[0].path
            $0.interrupted = .init(path: films[2].path, deviceName: "A TV That Is Not There")
        }
        await HistoryStore(directory: dataFolder).update(
            path: films[2].path, title: "Show S01E03", position: 600, duration: 1200,
            deviceName: "A TV That Is Not There"
        )
    }

    @Test func withTheSettingOnWhatWasPlayingIsPickedUp() async throws {
        defer { cleanUp() }
        await saveInterruptedSession()
        let app = launch()
        app.resumesOnLaunch = true
        defer { app.resumesOnLaunch = false }
        try await ready(app, selected: films[2])
        // It waits for that TV rather than failing or playing elsewhere.
        #expect(app.playback == nil)
        #expect(app.errorMessage == nil)
        // The note is used once: a later launch does not resume it again.
        await app.flushSavedSession()
        #expect(await SessionStore(directory: dataFolder).load().interrupted == nil)
    }

    @Test func withTheSettingOffTheSelectionComesBackAndNothingResumes() async throws {
        defer { cleanUp() }
        await saveInterruptedSession()
        let app = launch()
        app.resumesOnLaunch = false
        try await ready(app, selected: films[0])
        #expect(app.playback == nil)
        await app.flushSavedSession()
        #expect(await SessionStore(directory: dataFolder).load().interrupted == nil)
    }

    @Test func continueWatchingListsUnfinishedVideosOnly() async throws {
        defer { cleanUp() }
        let history = HistoryStore(directory: dataFolder)
        await history.update(path: films[0].path, title: "A", position: 600, duration: 1200, deviceName: "TV")
        await history.update(path: films[1].path, title: "B", position: 5, duration: 1200, deviceName: "TV")
        await history.update(path: films[2].path, title: "C", position: 1190, duration: 1200, deviceName: "TV")

        let app = launch()
        try await eventually("history read") { !app.continueWatching.isEmpty }
        // Barely started and all but finished are not offered.
        #expect(app.continueWatching.map(\.path) == [films[0].path])
    }
}
