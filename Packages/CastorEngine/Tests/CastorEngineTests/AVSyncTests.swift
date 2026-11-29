import Foundation
import Testing
@testable import CastorEngine

/// Picture and sound must line up, from the start and after a seek restarts
/// the conversion.
///
/// The test clip is black and silent except for half a second at 5 s and at
/// 50 s, where it flashes white and beeps. What comes out of a session is
/// read back the way a player holds it (the init section it fetched at the
/// start, plus whatever segments it asks for later) and the flash and the
/// beep are timed.
@Suite(.serialized) struct AVSyncTests {
    static let tools = TestTools.subject

    static func makeFlashClip(in folder: URL) async throws -> URL {
        let clip = folder.appendingPathComponent("flash.mkv")
        let window = "between(t,5,5.5)+between(t,50,50.5)"
        try await Subprocess.run(try #require(TestTools.generator).ffmpeg, arguments: [
            "-y", "-hide_banner", "-loglevel", "error",
            // Large enough that converting it takes seconds, so a seek far
            // ahead really does arrive before the conversion gets there.
            "-f", "lavfi", "-i", "color=black:size=1920x1080:rate=24:duration=60",
            "-f", "lavfi", "-i", "color=white:size=1920x1080:rate=24:duration=60",
            "-f", "lavfi", "-i", "sine=frequency=1000:duration=60,volume='if(\(window),1,0)':eval=frame",
            "-f", "lavfi", "-i", "sine=frequency=500:duration=60,volume='if(\(window),1,0)':eval=frame",
            "-filter_complex", "[0][1]overlay=enable='\(window)'[v]",
            "-map", "[v]", "-map", "2", "-map", "3",
            // 10-bit H.264 is always re-encoded (segments made on demand),
            // and x264's default keyframes are ten seconds apart, so a seek
            // lands well after the keyframe ffmpeg has to start reading from.
            "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p10le",
            // AAC is copied for an Apple TV; MP2 is encoded.
            "-c:a:0", "aac", "-c:a:1", "mp2",
            "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=fre",
            "-disposition:a:0", "default", "-disposition:a:1", "0",
            clip.path,
        ])
        return clip
    }

    /// The first init section a session served plus the given segments,
    /// joined into one file per stream set, as a player would have them.
    static func held(
        _ session: HLSSession,
        firstInit: Data,
        segments: [Int],
        audioStream: Int?,
        into folder: URL
    ) async throws -> URL {
        var data = firstInit
        for segment in segments {
            let url = try await session.fileURL(forRequested: HLSPlaylist.segmentName(segment, audioStream: audioStream))
            data.append(try Data(contentsOf: url))
        }
        let file = folder.appendingPathComponent("held-\(UUID().uuidString).mp4")
        try data.write(to: file)
        return file
    }

    /// When the picture first turns white, in the file's own timestamps
    /// (`-copyts`: ffmpeg would otherwise renumber them from zero).
    static func flashTime(in file: URL) async throws -> Double? {
        let output = try await Subprocess.run(try #require(TestTools.generator).ffmpeg, arguments: [
            "-hide_banner", "-loglevel", "error", "-copyts", "-i", file.path, "-map", "0:v:0",
            "-vf", "signalstats,metadata=print:key=lavfi.signalstats.YAVG:file=-",
            "-f", "null", "-",
        ])
        return firstTime(in: output, key: "lavfi.signalstats.YAVG") { $0 > 120 }
    }

    /// When the sound first rises out of silence, in the file's own timestamps.
    static func beepTime(in file: URL) async throws -> Double? {
        let output = try await Subprocess.run(try #require(TestTools.generator).ffmpeg, arguments: [
            "-hide_banner", "-loglevel", "error", "-copyts", "-i", file.path, "-map", "0:a:0",
            // Ten-millisecond blocks.
            "-af", "aresample=48000,asetnsamples=n=480,astats=metadata=1:reset=1,ametadata=print:key=lavfi.astats.Overall.RMS_level:file=-",
            "-f", "null", "-",
        ])
        return firstTime(in: output, key: "lavfi.astats.Overall.RMS_level") { $0 > -30 }
    }

    /// Parses ffmpeg's "frame:N pts:N pts_time:T" / "key=value" pairs.
    private static func firstTime(in output: Data, key: String, where matches: (Double) -> Bool) -> Double? {
        var time: Double?
        for line in String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline) {
            if let range = line.range(of: "pts_time:") {
                time = Double(line[range.upperBound...].trimmingCharacters(in: .whitespaces))
            } else if line.hasPrefix(key + "="), let value = Double(line.dropFirst(key.count + 1)), matches(value) {
                return time
            }
        }
        return nil
    }

    /// Runs a session over the flash clip and times the flash and the beep
    /// near 5 s (from the start) and near 50 s (after a seek to 48 s, with
    /// the init section from the start still in hand).
    private func measure(
        options: Planner.Options,
        audioStream: (PlayPlan) -> Int?
    ) async throws -> (plan: PlayPlan, start: (flash: Double?, beep: Double?), afterSeek: (flash: Double?, beep: Double?)) {
        let tools = try #require(Self.tools)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("castor-synctest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = try await Self.makeFlashClip(in: folder)

        let media = try await MediaProber(tools: tools).probe(clip)
        let plan = try Planner.plan(media: media, device: .appleTV, options: options)
        let separate = audioStream(plan)
        let session = try HLSSession(media: media, plan: plan, tools: tools)
        try await session.start()

        // A player fetches each init section once, at the start.
        let videoInit = try Data(contentsOf: try await session.fileURL(forRequested: HLSPlaylist.initName()))
        var audioInit = videoInit
        if let separate {
            audioInit = try Data(contentsOf: try await session.fileURL(forRequested: HLSPlaylist.initName(audioStream: separate)))
        }

        func times(segments: [Int]) async throws -> (flash: Double?, beep: Double?) {
            let video = try await Self.held(session, firstInit: videoInit, segments: segments, audioStream: nil, into: folder)
            let audio = try await Self.held(session, firstInit: audioInit, segments: segments, audioStream: separate, into: folder)
            return (try await Self.flashTime(in: video), try await Self.beepTime(in: audio))
        }
        // The seek first, while the conversion is still near the beginning:
        // segment 8 starts at 48 s, far past anything converted, so ffmpeg
        // is restarted there.
        let afterSeek = try await times(segments: [8, 9])
        #expect(await session.launchCount >= 2, "the seek did not restart the conversion; the test proves nothing")
        // Then back to the start, which the first run only began.
        let start = try await times(segments: [0, 1])
        await session.stop()
        return (plan, start, afterSeek)
    }

    private func expectInSync(
        _ times: (flash: Double?, beep: Double?),
        at expected: Double,
        _ what: String
    ) throws {
        let flash = try #require(times.flash, "no flash found \(what)")
        let beep = try #require(times.beep, "no beep found \(what)")
        // A film frame is 42 ms; an audio frame up to 32 ms.
        #expect(abs(flash - beep) < 0.06, "\(what): flash at \(flash) s, beep at \(beep) s")
        // And both where the film has them, so every run and every stream
        // shares one clock.
        #expect(abs(flash - expected) < 0.06, "\(what): flash at \(flash) s, expected \(expected) s")
        #expect(abs(beep - expected) < 0.06, "\(what): beep at \(beep) s, expected \(expected) s")
    }

    @Test(.enabled { await TranscodeIntegrationTests.videoToolboxWorks() }, .timeLimit(.minutes(3)))
    func copiedAudioStaysWithThePicture() async throws {
        let result = try await measure(options: .init(forceHLS: true)) { _ in nil }
        #expect(result.plan.video == .encodeHEVC)
        #expect(result.plan.audio == .copy)
        try expectInSync(result.start, at: 5, "from the start")
        try expectInSync(result.afterSeek, at: 50, "after a seek")
    }

    @Test(.enabled { await TranscodeIntegrationTests.videoToolboxWorks() }, .timeLimit(.minutes(3)))
    func encodedAudioStaysWithThePicture() async throws {
        // The second track is MP2, which has to become AAC.
        let result = try await measure(options: .init(preferredAudioStreamIndex: 2, forceHLS: true)) { _ in nil }
        #expect(result.plan.audio == .encodeAAC)
        try expectInSync(result.start, at: 5, "from the start")
        try expectInSync(result.afterSeek, at: 50, "after a seek")
    }

    @Test(.enabled { await TranscodeIntegrationTests.videoToolboxWorks() }, .timeLimit(.minutes(3)), arguments: [1, 2])
    func separateAudioStaysWithThePicture(stream: Int) async throws {
        let result = try await measure(options: .init(separateAudioTracks: true)) { _ in stream }
        #expect(result.plan.audioRenditions.map(\.action) == [.copy, .encodeAAC])
        try expectInSync(result.start, at: 5, "track \(stream) from the start")
        try expectInSync(result.afterSeek, at: 50, "track \(stream) after a seek")
    }
}
