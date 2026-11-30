// Older SDKs do not mark AVFoundation's media-selection types Sendable.
@preconcurrency import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import CastorEngine

/// Seeking while a video is being converted, judged by what AVFoundation (the
/// player inside an Apple TV) actually shows afterwards.
///
/// The test clip gets brighter as it goes (black at 0 s, white at 60 s), so
/// the brightness of the frame on screen says which moment of the film it is.
@Suite(.serialized) struct PlayerSeekTests {
    static let tools = TestTools.subject

    /// A minute of video whose brightness is its timestamp, with an audio
    /// track per codec path: AAC (copied for an Apple TV) and MP2 (encoded).
    static func makeRampClip(in folder: URL) async throws -> URL {
        let clip = folder.appendingPathComponent("ramp.mkv")
        try await Subprocess.run(try #require(TestTools.generator).ffmpeg, arguments: [
            "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "color=white:size=640x360:rate=24:duration=60,fade=type=in:start_time=0:duration=60",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=60",
            "-f", "lavfi", "-i", "sine=frequency=880:duration=60",
            "-map", "0", "-map", "1", "-map", "2",
            // 10-bit H.264 always has to be re-encoded: the on-demand path.
            "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p10le",
            "-c:a:0", "aac", "-c:a:1", "mp2",
            "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=fre",
            "-disposition:a:0", "default", "-disposition:a:1", "0",
            clip.path,
        ])
        return clip
    }

    /// The moment of the film a frame of the ramp clip shows, from its
    /// brightness.
    static func filmTime(of pixelBuffer: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return -1 }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)
        var total = 0
        var count = 0
        // BGRA; a grey picture has the same value in every channel.
        for y in stride(from: height / 4, to: 3 * height / 4, by: 8) {
            let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: UInt8.self)
            for x in stride(from: width / 4, to: 3 * width / 4, by: 8) {
                total += Int(row[x * 4 + 1])
                count += 1
            }
        }
        let full = Double(total) / Double(max(count, 1))
        // Black to white over the clip's 60 seconds.
        return full / 255 * 60
    }

    /// Plays `url` silently, seeks to each of `seeks` in turn, and reports the
    /// film time on screen after each. The first seek is made straight away,
    /// before anything has played, so with a paced conversion it is always
    /// past what has been converted.
    @MainActor
    static func play(_ url: URL, audioNamed audio: String? = nil, seeks: [Double]) async throws -> [(asked: Double, playerTime: Double, shown: Double)] {
        let item = AVPlayerItem(url: url)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        defer {
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
        if let audio {
            let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .audible))
            let option = try #require(group.options.first { AirPlayController.streamName(of: $0) == audio })
            item.select(option, in: group)
        }
        player.play()

        func settle(after target: Double) async throws -> (Double, Double) {
            let deadline = ContinuousClock.now + .seconds(30)
            // Far enough past the target that the frame is from the new spot.
            while true {
                try #require(item.status != .failed, "\(item.error.map(String.init(describing:)) ?? "player failed")")
                try #require(ContinuousClock.now < deadline, "playback never got going at \(target) s (at \(player.currentTime().seconds))")
                let now = player.currentTime()
                if now.seconds.isFinite, now.seconds > target + 1.5, now.seconds < target + 10,
                   let buffer = output.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: nil) {
                    return (now.seconds, filmTime(of: buffer))
                }
                try await Task.sleep(for: .milliseconds(50))
            }
        }

        var results: [(Double, Double, Double)] = []
        for target in seeks {
            await player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            let landed = try await settle(after: target)
            results.append((target, landed.0, landed.1))
        }
        // A seek leaves behind requests for where the player was; Castor
        // answers those "gone", which is not a fault in the stream.
        let errors = (item.errorLog()?.events ?? []).map {
            "\($0.errorDomain) \($0.errorStatusCode) \($0.errorComment ?? "") \($0.uri ?? "")"
        }.filter { !$0.contains("HTTP 410") }
        #expect(errors.isEmpty, "the player logged: \(errors)")
        return results
    }

    @Test(.enabled { await TranscodeIntegrationTests.videoToolboxWorks() }, .timeLimit(.minutes(3)))
    func thePictureAfterASeekIsFromWhereTheSeekWent() async throws {
        let tools = try #require(Self.tools)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("castor-seektest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = try await Self.makeRampClip(in: folder)

        let media = try await MediaProber(tools: tools).probe(clip)
        let plan = try Planner.plan(media: media, device: .appleTV, options: .init(forceHLS: true))
        #expect(plan.video == .encodeHEVC)
        #expect(plan.audio == .copy)

        let session = try HLSSession(media: media, plan: plan, tools: tools)
        await session.paceConversion(TestTools.pacing)
        try await session.start()
        #expect(await session.mode == .transcode)
        let server = StreamServer(hostOverride: "127.0.0.1")
        try await server.start(preferredPort: 28440)
        let url = try await server.register(session)

        // Forward past anything converted so far (a restart), back to the
        // start, then far ahead again. Each lands where the paced conversion
        // either has the picture already or restarts for it; a spot it would
        // merely wait for takes as long as the film does at this pace.
        let results = try await Self.play(url, seeks: [42, 3, 51])
        let launches = await session.launchCount
        #expect(launches >= 2, "ffmpeg was started \(launches) time(s): no seek restarted the conversion, so the test proves nothing")
        for result in results {
            #expect(
                abs(result.shown - result.playerTime) < 1.5,
                "asked for \(result.asked) s: the player says \(result.playerTime) s but shows the film at \(result.shown) s"
            )
        }

        await server.stop()
        await session.stop()
    }
}
