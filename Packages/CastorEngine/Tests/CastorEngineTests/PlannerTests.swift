import Foundation
import Testing
@testable import CastorEngine

private func media(
    container: String,
    videoCodec: String,
    pixelFormat: String = "yuv420p",
    audioCodec: String = "aac"
) -> MediaInfo {
    MediaInfo(
        url: URL(fileURLWithPath: "/tmp/test.file"),
        container: container,
        durationSeconds: 5400,
        video: [VideoStream(index: 0, codec: videoCodec, width: 1920, height: 1080, pixelFormat: pixelFormat)],
        audio: [AudioStream(index: 1, codec: audioCodec, channels: 6, isDefault: true)],
        subtitles: []
    )
}

private let hevc10MKV = media(container: "matroska,webm", videoCodec: "hevc", pixelFormat: "yuv420p10le")
private let h264MP4 = media(container: "mov,mp4,m4a,3gp,3g2,mj2", videoCodec: "h264")
private let oldChromecast = DeviceCapabilities.chromecast(model: "Chromecast")
private let googleTV = DeviceCapabilities.chromecast(model: "Chromecast with Google TV")

@Suite struct PlannerTests {
    @Test func compatibleMP4DirectPlaysEverywhere() throws {
        for device in [DeviceCapabilities.appleTV, oldChromecast, googleTV] {
            let plan = try Planner.plan(media: h264MP4, device: device)
            #expect(plan.isDirectPlay, "expected direct play on \(device.displayName)")
        }
    }

    @Test func hevc10MKVRemuxesToAppleTV() throws {
        let plan = try Planner.plan(media: hevc10MKV, device: .appleTV)
        #expect(plan.video == .copy)
        #expect(plan.audio == .copy)
        #expect(plan.delivery == .hls)
        #expect(plan.preservesVideoBits)
    }

    @Test func hevc10MKVTranscodesToOldChromecast() throws {
        let plan = try Planner.plan(media: hevc10MKV, device: oldChromecast)
        #expect(plan.video == .encodeH264)
        #expect(plan.audio == .copy)
        #expect(plan.delivery == .hls)
    }

    @Test func hevcRemuxesToHEVCCapableChromecast() throws {
        let plan = try Planner.plan(media: hevc10MKV, device: googleTV)
        #expect(plan.video == .copy)
        #expect(plan.delivery == .hls)
    }

    @Test func tenBitH264AlwaysTranscodes() throws {
        let anime = media(container: "matroska,webm", videoCodec: "h264", pixelFormat: "yuv420p10le")
        // No receiver decodes 10-bit H.264; one that takes HEVC keeps the
        // 10 bits, the others get plain H.264.
        #expect(try Planner.plan(media: anime, device: .appleTV).video == .encodeHEVC)
        #expect(try Planner.plan(media: anime, device: oldChromecast).video == .encodeH264)
    }

    @Test func dtsAudioTranscodesVideoCopies() throws {
        let dtsMKV = media(container: "matroska,webm", videoCodec: "h264", audioCodec: "dts")
        let plan = try Planner.plan(media: dtsMKV, device: .appleTV)
        #expect(plan.video == .copy)
        #expect(plan.audio == .encodeAAC)
        #expect(plan.delivery == .hls)
    }

    @Test func ac3PassesToAppleTVNotChromecast() throws {
        let ac3MP4 = media(container: "mov,mp4,m4a,3gp,3g2,mj2", videoCodec: "h264", audioCodec: "ac3")
        #expect(try Planner.plan(media: ac3MP4, device: .appleTV).isDirectPlay)
        #expect(try Planner.plan(media: ac3MP4, device: oldChromecast).audio == .encodeAAC)
    }

    @Test func forceTranscodeOverridesCopy() throws {
        let plan = try Planner.plan(
            media: h264MP4, device: .appleTV,
            options: .init(forceTranscode: true)
        )
        #expect(plan.video == .encodeH264)
        #expect(plan.delivery == .hls)
    }

    @Test func audiolessMediaThrowsNoError() throws {
        var silent = h264MP4
        silent.audio = []
        let plan = try Planner.plan(media: silent, device: .appleTV)
        #expect(plan.audioStreamIndex == nil)
        #expect(plan.isDirectPlay)
    }

    @Test func noVideoStreamThrows() {
        var broken = h264MP4
        broken.video = []
        #expect(throws: Planner.PlanError.noVideoStream) {
            try Planner.plan(media: broken, device: .appleTV)
        }
    }

    // MARK: - Picture size and codec of a re-encode

    private func film(codec: String, width: Int, height: Int, pixelFormat: String = "yuv420p") -> MediaInfo {
        var film = media(container: "matroska,webm", videoCodec: codec, pixelFormat: pixelFormat)
        film.video[0].width = width
        film.video[0].height = height
        return film
    }

    @Test func fourKForA1080pDeviceIsScaledDownEvenIfTheCodecFits() throws {
        // H.264 itself plays on an old Chromecast, 4K does not.
        let plan = try Planner.plan(media: film(codec: "h264", width: 3840, height: 2160), device: oldChromecast)
        #expect(plan.video == .encodeH264)
        #expect(plan.scaledSize == .init(width: 1920, height: 1080))
    }

    @Test func scalingKeepsTheShapeAndEvenDimensions() throws {
        let scope = try Planner.plan(media: film(codec: "hevc", width: 3840, height: 1600), device: oldChromecast)
        #expect(scope.scaledSize == .init(width: 1920, height: 800))
        let tall = try Planner.plan(media: film(codec: "vp9", width: 1080, height: 1920), device: oldChromecast)
        #expect(tall.scaledSize == .init(width: 608, height: 1080))
        #expect(Planner.fit(.init(width: 1280, height: 720), within: .init(width: 1920, height: 1080)) == .init(width: 1280, height: 720))
    }

    @Test func reencodesKeepWhatTheDeviceCanShow() throws {
        // 4K VP9 to a 4K HEVC device: HEVC at full size, not 1080p H.264.
        let fourK = try Planner.plan(media: film(codec: "vp9", width: 3840, height: 2160), device: googleTV)
        #expect(fourK.video == .encodeHEVC)
        #expect(fourK.scaledSize == nil)
        // 8-bit 1080p has nothing HEVC would preserve: H.264 plays everywhere.
        let hd = try Planner.plan(media: film(codec: "vp9", width: 1920, height: 1080), device: googleTV)
        #expect(hd.video == .encodeH264)
        #expect(hd.scaledSize == nil)
        // 10-bit stays 10-bit where possible.
        let tenBit = try Planner.plan(media: film(codec: "av1", width: 1920, height: 1080, pixelFormat: "yuv420p10le"), device: googleTV)
        #expect(tenBit.video == .encodeHEVC)
    }

    @Test func compatibilityModeIsPlainH264AtMost1080p() throws {
        let plan = try Planner.plan(
            media: film(codec: "hevc", width: 3840, height: 2160, pixelFormat: "yuv420p10le"),
            device: .appleTV,
            options: .init(forceTranscode: true)
        )
        #expect(plan.video == .encodeH264)
        #expect(plan.scaledSize == .init(width: 1920, height: 1080))
    }

    // MARK: - Burned-in subtitles

    @Test func burningInSubtitlesForcesAReencode() throws {
        var film = hevc10MKV
        film.subtitles = [SubtitleStream(index: 3, codec: "hdmv_pgs_subtitle", language: "eng")]
        let plain = try Planner.plan(media: film, device: .appleTV)
        #expect(plain.video == .copy)

        let burned = try Planner.plan(media: film, device: .appleTV, options: .init(burnInSubtitleStreamIndex: 3))
        #expect(burned.video == .encodeHEVC)
        #expect(burned.burnInSubtitleStreamIndex == 3)
        #expect(burned.delivery == .hls)

        // A track that is not in the file is ignored rather than trusted.
        let bogus = try Planner.plan(media: film, device: .appleTV, options: .init(burnInSubtitleStreamIndex: 9))
        #expect(bogus.video == .copy)
        #expect(bogus.burnInSubtitleStreamIndex == nil)
    }

    // MARK: - Audio track choice

    private var twoLanguageMP4: MediaInfo {
        var film = h264MP4
        film.audio = [
            AudioStream(index: 1, codec: "aac", channels: 6, language: "eng", isDefault: true),
            AudioStream(index: 2, codec: "aac", channels: 2, language: "fre"),
        ]
        return film
    }

    @Test func defaultAudioStillDirectPlays() throws {
        let plan = try Planner.plan(media: twoLanguageMP4, device: .appleTV)
        #expect(plan.isDirectPlay)
        #expect(plan.audioStreamIndex == 1)

        let explicit = try Planner.plan(
            media: twoLanguageMP4, device: .appleTV,
            options: .init(preferredAudioStreamIndex: 1)
        )
        #expect(explicit.isDirectPlay)
    }

    @Test func anotherAudioTrackIsRepackagedNotDirectPlayed() throws {
        // Receivers play the file's own default track, so serving the
        // original bytes would play the wrong language.
        let plan = try Planner.plan(
            media: twoLanguageMP4, device: .appleTV,
            options: .init(preferredAudioStreamIndex: 2)
        )
        #expect(plan.audioStreamIndex == 2)
        #expect(plan.delivery == .hls)
        #expect(plan.video == .copy)
        #expect(plan.audio == .copy)
    }

    @Test func unknownPreferredAudioFallsBackToDefault() throws {
        let plan = try Planner.plan(
            media: twoLanguageMP4, device: .appleTV,
            options: .init(preferredAudioStreamIndex: 99)
        )
        #expect(plan.audioStreamIndex == 1)
        #expect(plan.isDirectPlay)
    }
}
