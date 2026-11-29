import Foundation
import Testing
@testable import CastorEngine

@Suite struct ToneMappingPlanTests {
    private func film(transfer: String?, codec: String = "hevc") -> MediaInfo {
        MediaInfo(
            url: URL(fileURLWithPath: "/Films/film.mkv"),
            container: "matroska,webm",
            durationSeconds: 100,
            video: [VideoStream(
                index: 0, codec: codec, width: 3840, height: 2160,
                pixelFormat: "yuv420p10le", colorTransfer: transfer
            )],
            audio: [AudioStream(index: 1, codec: "aac", channels: 2, isDefault: true)],
            subtitles: []
        )
    }

    @Test func hdrIsWhatTheTransferSaysItIs() {
        #expect(film(transfer: "smpte2084").video[0].isHDR)
        #expect(film(transfer: "arib-std-b67").video[0].isHDR)
        #expect(!film(transfer: "bt709").video[0].isHDR)
        // Ten bits alone is not HDR.
        #expect(!film(transfer: nil).video[0].isHDR)
    }

    @Test func hdrIsConvertedOnlyWhenTheOutputCannotCarryIt() throws {
        let hdr = film(transfer: "smpte2084")
        // A device without HEVC gets 8-bit H.264: converted.
        let old = try Planner.plan(media: hdr, device: .chromecast(model: "Chromecast"))
        #expect(old.video == .encodeH264)
        #expect(old.toneMapsToSDR)
        // A device with HEVC gets the film as it is.
        let ultra = try Planner.plan(media: hdr, device: .chromecast(model: "Chromecast Ultra"))
        #expect(ultra.video == .copy)
        #expect(!ultra.toneMapsToSDR)
        // Re-encoded to HEVC (AV1 source): still 10-bit, still HDR.
        let av1 = try Planner.plan(media: film(transfer: "smpte2084", codec: "av1"), device: .appleTV)
        #expect(av1.video == .encodeHEVC)
        #expect(!av1.toneMapsToSDR)
        // Compatibility mode is plain H.264 for everyone.
        let forced = try Planner.plan(media: hdr, device: .appleTV, options: .init(forceTranscode: true))
        #expect(forced.toneMapsToSDR)
        // Ordinary video is never touched.
        #expect(try !Planner.plan(media: film(transfer: "bt709"), device: .chromecast(model: "Chromecast")).toneMapsToSDR)
    }

    private let colours = "color_matrix=bt709:color_primaries=bt709:color_transfer=bt709"
    private let source = VideoStream(index: 0, codec: "hevc", width: 3840, height: 2160, pixelFormat: "yuv420p10le", colorTransfer: "smpte2084")
    private let withScaler = FFCapabilities(hasAudioToolboxAAC: true, hasVideoToolboxScaler: true)

    private func plan(scaled: Bool, burnIn: Int? = nil) -> PlayPlan {
        PlayPlan(
            video: .encodeH264, audio: .copy, delivery: .hls, videoStreamIndex: 0, audioStreamIndex: 1,
            scaledSize: scaled ? .init(width: 1920, height: 1080) : nil,
            burnInSubtitleStreamIndex: burnIn,
            toneMapsToSDR: true
        )
    }

    @Test func theGPUScalerDoesScalingAndColoursInOneStep() {
        let graph = FFmpegArgs.videoGraph(source: source, plan: plan(scaled: true), capabilities: withScaler, pipeline: .hardware)
        #expect(graph.inputOptions == ["-hwaccel", "videotoolbox", "-hwaccel_output_format", "videotoolbox_vld"])
        #expect(graph.simpleFilter == "scale_vt=w=1920:h=1080:\(colours)")
        #expect(graph.filterComplex == nil)
    }

    @Test func aFilmThatNeedsNoScalingIsStillConverted() {
        let graph = FFmpegArgs.videoGraph(source: source, plan: plan(scaled: false), capabilities: withScaler, pipeline: .hardware)
        #expect(graph.inputOptions.contains("videotoolbox_vld"))
        #expect(graph.simpleFilter == "scale_vt=\(colours)")
    }

    @Test func framesDecodedOnTheCPUAreSentToTheGPUForIt() {
        let graph = FFmpegArgs.videoGraph(source: source, plan: plan(scaled: true), capabilities: withScaler, pipeline: .software)
        #expect(graph.inputOptions == ["-init_hw_device", "videotoolbox=vt", "-filter_hw_device", "vt"])
        #expect(graph.simpleFilter == "format=p010le,hwupload,scale_vt=w=1920:h=1080:\(colours)")
    }

    @Test func burnedInSubtitlesAreDrawnAfterTheConversion() {
        let onGPU = FFmpegArgs.videoGraph(source: source, plan: plan(scaled: false, burnIn: 3), capabilities: withScaler, pipeline: .hardware)
        #expect(onGPU.inputOptions.contains("videotoolbox_vld"))
        #expect(onGPU.filterComplex?.hasPrefix("[0:0]scale_vt=\(colours),hwdownload,format=p010le[base];") == true)
        #expect(onGPU.filterComplex?.hasSuffix("[base][sub]overlay=x=0:y=H-h:eof_action=pass:format=yuv420,format=nv12[v]") == true)

        let onCPU = FFmpegArgs.videoGraph(source: source, plan: plan(scaled: true, burnIn: 3), capabilities: withScaler, pipeline: .software)
        #expect(onCPU.inputOptions == ["-init_hw_device", "videotoolbox=vt", "-filter_hw_device", "vt"])
        #expect(onCPU.filterComplex?.hasPrefix("[0:0]format=p010le,hwupload,scale_vt=w=1920:h=1080:\(colours),hwdownload,format=p010le[base];") == true)
    }

    @Test func anFFmpegWithoutTheGPUScalerScalesAsBeforeAndLeavesColoursAlone() {
        let graph = FFmpegArgs.videoGraph(source: source, plan: plan(scaled: true), capabilities: .minimal, pipeline: .hardware)
        #expect(graph.inputOptions == ["-hwaccel", "videotoolbox"])
        #expect(graph.simpleFilter == "scale=1920:1080")
        let unscaled = FFmpegArgs.videoGraph(source: source, plan: plan(scaled: false), capabilities: .minimal, pipeline: .software)
        #expect(unscaled.inputOptions.isEmpty)
        #expect(unscaled.simpleFilter == nil)
    }

    @Test func theProbeReadsHowBrightnessIsEncoded() throws {
        func info(_ transfer: String) throws -> MediaInfo {
            let json = #"{"streams":[{"index":0,"codec_name":"hevc","codec_type":"video","width":3840,"height":2160,"pix_fmt":"yuv420p10le"\#(transfer)}],"format":{"format_name":"matroska,webm","duration":"10.0"}}"#
            return try MediaInfo(ffprobeJSON: Data(json.utf8), url: URL(fileURLWithPath: "/Films/a.mkv"))
        }
        #expect(try info(#","color_transfer":"smpte2084""#).video[0].colorTransfer == "smpte2084")
        #expect(try info(#","color_transfer":"unknown""#).video[0].colorTransfer == nil)
        #expect(try info("").video[0].colorTransfer == nil)
    }
}

/// A real HDR10 clip made of known colours, converted for a device that only
/// takes 8-bit H.264, and the colours read back.
@Suite(.serialized) struct ToneMappingIntegrationTests {
    static let tools = TestTools.subject

    /// Colours as an ordinary (BT.709) screen shows them, 0…1 per channel.
    static let colours: [(name: String, rgb: (Double, Double, Double))] = [
        ("red", (1, 0.05, 0.05)),
        ("green", (0.05, 1, 0.05)),
        ("skin", (0.80, 0.52, 0.40)),
        ("grey", (0.5, 0.5, 0.5)),
    ]

    /// The HDR10 code values (10-bit Y, Cb, Cr) that show `rgb` on an HDR
    /// display, with SDR white at 203 nits as HDR is graded.
    static func hdr10Code(for rgb: (Double, Double, Double)) -> (y: Int, cb: Int, cr: Int) {
        func nits(_ channel: Double) -> Double { pow(channel, 2.4) * 203 }
        let (r, g, b) = (nits(rgb.0), nits(rgb.1), nits(rgb.2))
        // BT.709 primaries to BT.2020.
        let wide = (
            0.6274 * r + 0.3293 * g + 0.0433 * b,
            0.0691 * r + 0.9195 * g + 0.0114 * b,
            0.0164 * r + 0.0880 * g + 0.8956 * b
        )
        // The PQ curve (SMPTE ST 2084).
        func pq(_ nits: Double) -> Double {
            let y = pow(max(nits, 0) / 10000, 2610.0 / 16384)
            return pow((3424.0 / 4096 + 2413.0 / 4096 * 32 * y) / (1 + 2392.0 / 4096 * 32 * y), 2523.0 / 4096 * 128)
        }
        let (rp, gp, bp) = (pq(wide.0), pq(wide.1), pq(wide.2))
        let y = 0.2627 * rp + 0.6780 * gp + 0.0593 * bp
        return (
            Int((64 + 876 * y).rounded()),
            Int((512 + 896 * (bp - y) / 1.8814).rounded()),
            Int((512 + 896 * (rp - y) / 1.4746).rounded())
        )
    }

    /// Vertical bands, one per colour, tagged HDR10 inside the video itself
    /// but (as x265 leaves it) not in the container.
    static func makeHDRClip(in folder: URL) async throws -> URL {
        let codes = colours.map { hdr10Code(for: $0.rgb) }
        let band = 1920 / colours.count
        func expression(_ value: (Int) -> Int, bandWidth: Int) -> String {
            var text = String(value(codes.count - 1))
            for index in stride(from: codes.count - 2, through: 0, by: -1) {
                text = "if(lt(X,\((index + 1) * bandWidth)),\(value(index)),\(text))"
            }
            return text
        }
        let clip = folder.appendingPathComponent("hdr.mkv")
        try await Subprocess.run(try #require(TestTools.generator).ffmpeg, arguments: [
            "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i",
            // The colour planes are half as wide as the brightness plane.
            "color=c=gray:s=1920x1080:r=24:d=8,format=yuv420p10le,geq="
                + "lum='\(expression({ codes[$0].y }, bandWidth: band))'"
                + ":cb='\(expression({ codes[$0].cb }, bandWidth: band / 2))'"
                + ":cr='\(expression({ codes[$0].cr }, bandWidth: band / 2))'",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=8",
            "-c:v", "libx265", "-preset", "ultrafast", "-tag:v", "hvc1",
            "-x265-params", "colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:range=limited:log-level=error",
            "-c:a", "aac", clip.path,
        ])
        return clip
    }

    /// The colour in the middle of each band of an 8-bit BT.709 file, 0…255.
    static func bandColours(of file: URL) async throws -> [(Double, Double, Double)] {
        let band = 1920 / colours.count
        var result: [(Double, Double, Double)] = []
        for index in colours.indices {
            let raw = try await Subprocess.run(try #require(TestTools.generator).ffmpeg, arguments: [
                "-hide_banner", "-loglevel", "error", "-i", file.path,
                "-vf", "scale=1920:1080,crop=100:100:\(index * band + band / 2 - 50):490,"
                    + "scale=1:1:in_color_matrix=bt709:in_range=tv:out_range=pc,format=rgb24",
                "-frames:v", "1", "-f", "rawvideo", "-",
            ])
            try #require(raw.count >= 3)
            let bytes = [UInt8](raw.prefix(3))
            result.append((Double(bytes[0]), Double(bytes[1]), Double(bytes[2])))
        }
        return result
    }

    private func convertAndCompare(using pipeline: FFmpegArgs.Pipeline) async throws {
        let tools = try #require(Self.tools)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("castor-hdrtest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = try await Self.makeHDRClip(in: folder)

        // The container does not say it is HDR; the probe has to look inside.
        let media = try await MediaProber(tools: tools).probe(clip)
        #expect(media.video.first?.colorTransfer == "smpte2084")

        let plan = try Planner.plan(media: media, device: .chromecast(model: "Chromecast"))
        #expect(plan.video == .encodeH264)
        #expect(plan.toneMapsToSDR)

        let session = try HLSSession(media: media, plan: plan, tools: tools)
        await session.usePipeline(pipeline)
        try await session.start()
        var data = try Data(contentsOf: try await session.fileURL(forRequested: "init.mp4"))
        data.append(try Data(contentsOf: try await session.fileURL(forRequested: "seg00000.m4s")))
        let output = folder.appendingPathComponent("out.mp4")
        try data.write(to: output)
        // Still on the path it was started on, not a silent fallback.
        #expect(await session.launchCount == 1)
        await session.stop()

        let result = try await MediaProber(tools: tools).probe(output)
        #expect(result.video.first?.codec == "h264")
        #expect(result.video.first?.bitDepth == 8)
        #expect(result.video.first?.colorTransfer == "bt709")

        let shown = try await Self.bandColours(of: output)
        for (colour, got) in zip(Self.colours, shown) {
            let wanted = (colour.rgb.0 * 255, colour.rgb.1 * 255, colour.rgb.2 * 255)
            let off = max(abs(got.0 - wanted.0), abs(got.1 - wanted.1), abs(got.2 - wanted.2))
            // Unconverted, these land 50 to 120 away: grey and flat.
            #expect(off < 30, "\(colour.name): wanted \(wanted), got \(got)")
        }
    }

    @Test(.enabled { await TranscodeIntegrationTests.videoToolboxWorks() }, .timeLimit(.minutes(2)))
    func hdrColoursComeOutRightForAnOrdinaryScreen() async throws {
        try await convertAndCompare(using: .hardware)
    }

    @Test(.enabled { await TranscodeIntegrationTests.videoToolboxWorks() }, .timeLimit(.minutes(2)))
    func theSameWhenTheVideoHadToBeDecodedOnTheCPU() async throws {
        try await convertAndCompare(using: .software)
    }
}
