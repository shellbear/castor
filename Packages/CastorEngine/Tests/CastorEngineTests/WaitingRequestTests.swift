import Foundation
import Testing
@testable import CastorEngine

/// What happens to a device's request for a segment that is not converted
/// yet. Both tests pace the conversion, so "not yet" is the same on every
/// machine: twelve seconds of the film at once, then real time.
@Suite struct WaitingRequestTests {
    static let tools = TestTools.subject

    /// A minute of 10-bit H.264, which is always re-encoded for an Apple TV:
    /// segments are made on demand.
    private static func session(in folder: URL) async throws -> HLSSession {
        let tools = try #require(Self.tools)
        let clip = folder.appendingPathComponent("clip.mkv")
        try await Subprocess.run(try #require(TestTools.generator).ffmpeg, arguments: [
            "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc2=duration=60:size=640x360:rate=24",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=60",
            "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p10le",
            "-c:a", "aac",
            clip.path,
        ])
        let media = try await MediaProber(tools: tools).probe(clip)
        let plan = try Planner.plan(media: media, device: .appleTV, options: .init(forceHLS: true))
        #expect(plan.video == .encodeHEVC)
        let session = try HLSSession(media: media, plan: plan, tools: tools)
        await session.paceConversion(TestTools.pacing)
        try await session.start()
        // Once the opening burst has produced the first two segments, the
        // tests know how far the conversion is.
        _ = try await session.fileURL(forRequested: HLSPlaylist.segmentName(1))
        return session
    }

    private static func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("castor-waittest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// The server used to answer 500 after 15 s, while the session was still
    /// prepared to wait: a slow conversion looked like a broken one.
    @Test(.enabled { await TranscodeIntegrationTests.videoToolboxWorks() }, .timeLimit(.minutes(2)))
    func aSegmentThatTakesLongerThanFifteenSecondsStillArrives() async throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = try await Self.session(in: folder)
        let server = StreamServer(hostOverride: "127.0.0.1")
        try await server.start(preferredPort: 28450)
        let base = try await server.register(session).deletingLastPathComponent()

        // Segment 4 ends 30 s into the film: about 18 s away at this pace,
        // and near enough to the conversion that Castor waits for it.
        let asked = ContinuousClock.now
        let (data, response) = try await URLSession.shared.data(
            from: base.appendingPathComponent(HLSPlaylist.segmentName(4))
        )
        let waited = ContinuousClock.now - asked
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(data.count > 1000)
        #expect(waited > .seconds(15), "the segment arrived after \(waited); the test did not outlast the old limit")
        #expect(await session.launchCount == 1)

        await server.stop()
        await session.stop()
    }

    /// A seek restarts the conversion somewhere else. A request still
    /// waiting for where the player was is answered at once, instead of
    /// holding its connection until it times out.
    @Test(.enabled { await TranscodeIntegrationTests.videoToolboxWorks() }, .timeLimit(.minutes(2)))
    func aRequestLeftBehindByASeekEndsAtOnce() async throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = try await Self.session(in: folder)

        // Segment 3 is on its way (12 s off at this pace)...
        let asked = ContinuousClock.now
        let leftBehind = Task {
            try await session.fileURL(forRequested: HLSPlaylist.segmentName(3))
        }
        try await Task.sleep(for: .milliseconds(500))
        // ...when the player jumps to the end of the film.
        _ = try await session.fileURL(forRequested: HLSPlaylist.segmentName(9))
        #expect(await session.launchCount == 2)

        await #expect {
            _ = try await leftBehind.value
        } throws: { error in
            if case HLSSession.SessionError.superseded = error { return true }
            return false
        }
        let waited = ContinuousClock.now - asked
        #expect(waited < .seconds(5), "the request left behind was held for \(waited)")

        // A request for somewhere the new run is heading still waits.
        _ = try await session.fileURL(forRequested: HLSPlaylist.segmentName(9))
        #expect(await session.launchCount == 2)
        await session.stop()
    }
}
