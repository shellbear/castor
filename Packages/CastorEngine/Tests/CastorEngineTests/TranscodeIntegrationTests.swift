import Foundation
import Testing
@testable import CastorEngine

/// Real transcodes through VideoToolbox. Skipped where there is no ffmpeg or
/// no working VideoToolbox encoder (some virtual machines).
@Suite(.serialized) struct TranscodeIntegrationTests {
    static let tools = TestTools.subject
    static let generator = TestTools.generator

    static func videoToolboxWorks() async -> Bool {
        guard tools != nil, let generator else { return false }
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("castor-vtprobe-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: output) }
        return (try? await Subprocess.run(generator.ffmpeg, arguments: [
            "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc=duration=0.5:size=320x180:rate=24",
            "-c:v", "h264_videotoolbox", "-allow_sw", "1", output.path,
        ])) != nil
    }

    /// Whether the ffmpeg that makes test clips can make AV1 ones.
    static func canMakeAV1() async -> Bool {
        guard await videoToolboxWorks(), let generator else { return false }
        let encoders = (try? await Subprocess.run(generator.ffmpeg, arguments: ["-hide_banner", "-encoders"])) ?? Data()
        return String(decoding: encoders, as: UTF8.self).contains(" libsvtav1 ")
    }

    private static func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("castor-transcodetest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Runs a session until its first segment exists and returns that segment
    /// joined to its init section: a playable file.
    private static func firstSegment(of session: HLSSession, into folder: URL) async throws -> URL {
        try await session.start()
        let initURL = try await session.fileURL(forRequested: "init.mp4")
        let segmentURL = try await session.fileURL(forRequested: "seg00000.m4s")
        var data = try Data(contentsOf: initURL)
        data.append(try Data(contentsOf: segmentURL))
        let joined = folder.appendingPathComponent("first-\(UUID().uuidString).mp4")
        try data.write(to: joined)
        return joined
    }

    /// Average brightness (0–255) of a rectangle of the frame at `time`.
    private static func meanLuma(of file: URL, at time: Double, crop: String) async throws -> Double {
        let raw = try await Subprocess.run(try #require(generator).ffmpeg, arguments: [
            "-hide_banner", "-loglevel", "error", "-i", file.path,
            "-vf", "select='gte(t,\(time))',crop=\(crop),format=gray",
            "-frames:v", "1", "-f", "rawvideo", "-",
        ])
        try #require(!raw.isEmpty)
        return Double(raw.reduce(0) { $0 + Int($1) }) / Double(raw.count)
    }

    @Test(.enabled { await videoToolboxWorks() }, .timeLimit(.minutes(2)))
    func tenBitHEVCStaysTenBitForDevicesThatTakeIt() async throws {
        let tools = try #require(Self.tools)
        let generator = try #require(Self.generator)
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        // 10-bit H.264: no receiver plays it, so it must be re-encoded.
        let clip = folder.appendingPathComponent("hi10.mkv")
        try await Subprocess.run(generator.ffmpeg, arguments: [
            "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc2=duration=8:size=1280x720:rate=24",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=8",
            "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p10le",
            "-c:a", "ac3", clip.path,
        ])
        let media = try await MediaProber(tools: tools).probe(clip)
        #expect(media.video.first?.bitDepth == 10)

        let plan = try Planner.plan(media: media, device: .chromecast(model: "Chromecast with Google TV"))
        #expect(plan.video == .encodeHEVC)
        #expect(plan.audio == .encodeAAC)

        let session = try HLSSession(media: media, plan: plan, tools: tools)
        let output = try await Self.firstSegment(of: session, into: folder)
        let result = try await MediaProber(tools: tools).probe(output)
        await session.stop()

        #expect(result.video.first?.codec == "hevc")
        #expect(result.video.first?.bitDepth == 10)
        #expect(result.audio.first?.codec == "aac")
    }

    @Test(.enabled { await videoToolboxWorks() }, .timeLimit(.minutes(2)))
    func fallsBackToSoftwareWhenTheGPUPipelineCannotRun() async throws {
        let tools = try #require(Self.tools)
        let generator = try #require(Self.generator)
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        // 10-bit H.264 has no hardware decoder, so the GPU scaler gets no GPU
        // frames and ffmpeg gives up; the session must retry in software.
        let clip = folder.appendingPathComponent("hi10-1440.mkv")
        try await Subprocess.run(generator.ffmpeg, arguments: [
            "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc2=duration=8:size=2560x1440:rate=24",
            "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p10le",
            clip.path,
        ])
        let media = try await MediaProber(tools: tools).probe(clip)
        let plan = try Planner.plan(media: media, device: .chromecast(model: "Chromecast"))
        #expect(plan.video == .encodeH264)
        #expect(plan.scaledSize == .init(width: 1920, height: 1080))

        let session = try HLSSession(media: media, plan: plan, tools: tools)
        let output = try await Self.firstSegment(of: session, into: folder)
        let result = try await MediaProber(tools: tools).probe(output)
        await session.stop()

        #expect(result.video.first?.codec == "h264")
        #expect(result.video.first?.bitDepth == 8)
        #expect(result.video.first?.width == 1920)
        #expect(result.video.first?.height == 1080)
    }

    @Test(.enabled { await videoToolboxWorks() }, .timeLimit(.minutes(2)))
    func burnsBluRaySubtitlesIntoThePicture() async throws {
        let tools = try #require(Self.tools)
        let generator = try #require(Self.generator)
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let video = folder.appendingPathComponent("video.mp4")
        try await Subprocess.run(generator.ffmpeg, arguments: [
            "-y", "-hide_banner", "-loglevel", "error",
            // A dark picture, so the white subtitle box is unmistakable.
            "-f", "lavfi", "-i", "color=c=0x202020:duration=8:size=640x360:rate=24",
            "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", video.path,
        ])
        let box = PGSBox(canvasWidth: 640, canvasHeight: 360, x: 160, y: 280, width: 320, height: 48)
        let sup = folder.appendingPathComponent("box.sup")
        try box.supData(from: 0, to: 7).write(to: sup)
        let clip = folder.appendingPathComponent("film.mkv")
        try await Subprocess.run(generator.ffmpeg, arguments: [
            "-y", "-hide_banner", "-loglevel", "error",
            "-i", video.path, "-i", sup.path, "-map", "0", "-map", "1", "-c", "copy", clip.path,
        ])

        let media = try await MediaProber(tools: tools).probe(clip)
        let track = try #require(media.subtitles.first)
        #expect(track.isBitmapBased)
        let options = SubtitleCatalog.options(for: media, siblingFileNames: [], locale: Locale(identifier: "en_US"))
        #expect(options.map(\.label) == ["Track \(track.index) (burned in)"])
        #expect(options.first?.burnInStreamIndex == track.index)

        let crop = "\(box.width - 20):\(box.height - 10):\(box.x + 10):\(box.y + 5)"
        func luma(burnIn: Int?) async throws -> Double {
            let plan = try Planner.plan(
                media: media,
                device: .appleTV,
                options: .init(forceTranscode: burnIn == nil, burnInSubtitleStreamIndex: burnIn)
            )
            #expect(plan.video == .encodeH264)
            let session = try HLSSession(media: media, plan: plan, tools: tools)
            let output = try await Self.firstSegment(of: session, into: folder)
            let value = try await Self.meanLuma(of: output, at: 2, crop: crop)
            await session.stop()
            return value
        }
        let plain = try await luma(burnIn: nil)
        let burned = try await luma(burnIn: track.index)
        #expect(plain < 60, "the picture itself is dark there")
        #expect(burned > 200, "the white subtitle box is drawn there")
    }

    @Test(.enabled { await canMakeAV1() }, .timeLimit(.minutes(2)))
    func av1IsConvertedWithOrWithoutAnAV1Chip() async throws {
        let tools = try #require(Self.tools)
        let generator = try #require(Self.generator)
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let clip = folder.appendingPathComponent("av1.mkv")
        try await Subprocess.run(generator.ffmpeg, arguments: [
            "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc2=duration=8:size=1280x720:rate=24",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=8",
            "-c:v", "libsvtav1", "-preset", "12", "-pix_fmt", "yuv420p",
            "-c:a", "aac", clip.path,
        ])
        let media = try await MediaProber(tools: tools).probe(clip)
        #expect(media.video.first?.codec == "av1")

        // No receiver here takes AV1, so it is always re-encoded.
        let plan = try Planner.plan(media: media, device: .chromecast(model: "Chromecast"))
        #expect(plan.video == .encodeH264)

        // As this Mac would do it: on the GPU where there is an AV1 chip.
        let automatic = try HLSSession(media: media, plan: plan, tools: tools)
        let automaticOutput = try await Self.firstSegment(of: automatic, into: folder)
        let automaticResult = try await MediaProber(tools: tools).probe(automaticOutput)
        await automatic.stop()
        #expect(automaticResult.video.first?.codec == "h264")
        #expect(automaticResult.video.first?.width == 1280)

        // As a Mac without one must: decoded on the CPU by dav1d. This is
        // the path that needs the decoder Castor's own ffmpeg carries.
        let software = try HLSSession(media: media, plan: plan, tools: tools)
        await software.usePipeline(.software)
        let softwareOutput = try await Self.firstSegment(of: software, into: folder)
        let softwareResult = try await MediaProber(tools: tools).probe(softwareOutput)
        await software.stop()
        #expect(softwareResult.video.first?.codec == "h264")
        // A real picture, not a grey frame from a decoder that gave up:
        // testsrc2's top-left is bright, well away from mid-grey.
        let decoded = try await Self.meanLuma(of: softwareOutput, at: 1, crop: "64:64:600:300")
        let reference = try await Self.meanLuma(of: clip, at: 1, crop: "64:64:600:300")
        #expect(abs(decoded - reference) < 12)
    }
}

/// Writes a minimal Blu-ray subtitle stream (.sup): one opaque white box.
/// ffmpeg cannot turn text into picture subtitles, so the test makes its own.
struct PGSBox {
    var canvasWidth: Int
    var canvasHeight: Int
    var x: Int
    var y: Int
    var width: Int
    var height: Int

    func supData(from start: Double, to end: Double) -> Data {
        var data = Data()
        // Show: composition, window, palette, picture, end of display set.
        data += segment(start, 0x16, composition(number: 0, state: 0x80, showsObject: true))
        data += segment(start, 0x17, window)
        data += segment(start, 0x14, Data([0, 0, 1, 235, 128, 128, 255]))  // entry 1: opaque white
        data += segment(start, 0x15, object)
        data += segment(start, 0x80, Data())
        // Hide: a composition with no objects.
        data += segment(end, 0x16, composition(number: 1, state: 0x00, showsObject: false))
        data += segment(end, 0x17, window)
        data += segment(end, 0x80, Data())
        return data
    }

    private func be16(_ value: Int) -> Data { Data([UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]) }

    private func segment(_ time: Double, _ kind: UInt8, _ payload: Data) -> Data {
        let pts = UInt32(time * 90_000)
        var data = Data("PG".utf8)
        data += Data([UInt8(pts >> 24 & 0xFF), UInt8(pts >> 16 & 0xFF), UInt8(pts >> 8 & 0xFF), UInt8(pts & 0xFF)])
        data += Data([0, 0, 0, 0, kind])
        data += be16(payload.count)
        return data + payload
    }

    private func composition(number: Int, state: UInt8, showsObject: Bool) -> Data {
        var data = be16(canvasWidth) + be16(canvasHeight) + Data([0x10]) + be16(number)
        data += Data([state, 0, 0, showsObject ? 1 : 0])
        if showsObject {
            data += be16(0) + Data([0, 0]) + be16(x) + be16(y)
        }
        return data
    }

    private var window: Data {
        Data([1, 0]) + be16(x) + be16(y) + be16(width) + be16(height)
    }

    private var object: Data {
        // One run of colour 1 per line (00 11LLLLLL LLLLLLLL CC), then end of line.
        let line = Data([0x00, UInt8(0xC0 | (width >> 8)), UInt8(width & 0xFF), 0x01, 0x00, 0x00])
        var picture = be16(width) + be16(height)
        for _ in 0..<height { picture += line }
        let length = picture.count
        return be16(0) + Data([0, 0xC0])
            + Data([UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF)])
            + picture
    }
}
