import Foundation

/// Builds ffmpeg argument lists for the HLS pipeline. Pure and unit-tested —
/// these strings are the encoding contract of the whole app.
enum FFmpegArgs {
    /// How frames travel through a transcode.
    enum Pipeline: Sendable, Equatable {
        /// VideoToolbox decodes, scales and encodes, and frames stay on the
        /// GPU in between. Measured on an M3 Pro (1080p 10-bit HEVC → H.264):
        /// the same speed as copying frames to memory and back, for a fifth of
        /// the CPU time and half the memory.
        case hardware
        /// Decoding and filtering on the CPU, for sources VideoToolbox cannot
        /// decode. Encoding still uses VideoToolbox.
        case software
    }

    /// Arguments for producing fMP4 HLS from `media` according to `plan`,
    /// starting at `startSegment` (0 = beginning; >0 = seek-restart, which
    /// offsets output timestamps so segment N really covers N×duration).
    static func hls(
        media: MediaInfo,
        plan: PlayPlan,
        startSegment: Int,
        segmentDuration: Double,
        directory: URL,
        capabilities: FFCapabilities = .minimal,
        pipeline: Pipeline = .hardware
    ) -> [String] {
        var args = ["-y", "-nostdin", "-hide_banner", "-loglevel", "error"]

        let source = media.video.first { $0.index == plan.videoStreamIndex }
        let transcoding = plan.video != .copy
        let graph = transcoding
            ? videoGraph(source: source, plan: plan, capabilities: capabilities, pipeline: pipeline)
            : VideoGraph()
        args += graph.inputOptions

        let startTime = Double(startSegment) * segmentDuration
        if startSegment > 0 {
            args += ["-ss", String(format: "%.3f", startTime)]
        }

        args += ["-i", media.url.path]
        if let filterComplex = graph.filterComplex {
            args += ["-filter_complex", filterComplex, "-map", "[v]"]
        } else {
            args += ["-map", "0:\(plan.videoStreamIndex)"]
            if let filter = graph.simpleFilter {
                args += ["-vf", filter]
            }
        }
        if let audioIndex = plan.audioStreamIndex {
            args += ["-map", "0:\(audioIndex)"]
        }

        // Deterministic keyframes = deterministic segment boundaries, which
        // the predicted VOD playlist depends on.
        let keyframes = ["-force_key_frames", "expr:gte(t,n_forced*\(Int(segmentDuration)))"]
        let outputHeight = plan.scaledSize?.height ?? source?.height ?? 1080
        switch plan.video {
        case .copy:
            args += ["-c:v", "copy"]
            if source?.codec == "hevc" {
                // Apple players reject hev1-tagged HEVC in fMP4.
                args += ["-tag:v", "hvc1"]
            }
        case .encodeH264:
            args += [
                "-c:v", "h264_videotoolbox",
                "-profile:v", "high",
                "-b:v", outputHeight <= 720 ? "6M" : "12M",
                // Macs without a hardware encoder still get a stream.
                "-allow_sw", "1",
            ] + keyframes
        case .encodeHEVC:
            let tenBit = (source?.bitDepth ?? 8) > 8
            args += [
                "-c:v", "hevc_videotoolbox",
                "-profile:v", tenBit ? "main10" : "main",
                "-tag:v", "hvc1",
                "-b:v", outputHeight <= 1080 ? "10M" : outputHeight <= 1440 ? "18M" : "30M",
                "-allow_sw", "1",
            ] + keyframes
        }

        switch plan.audio {
        case .copy:
            args += ["-c:a", "copy"]
        case .encodeAAC:
            let channels = media.audio.first { $0.index == plan.audioStreamIndex }?.channels ?? 2
            args += [
                "-c:a", capabilities.hasAudioToolboxAAC ? "aac_at" : "aac",
                // Enough for transparent stereo; surround gets its share.
                "-b:a", channels <= 2 ? "192k" : channels <= 6 ? "384k" : "512k",
            ]
        }

        if startSegment > 0 {
            args += ["-output_ts_offset", String(format: "%.3f", startTime)]
        }

        args += [
            "-f", "hls",
            "-hls_time", String(Int(segmentDuration)),
            "-hls_playlist_type", "vod",
            "-hls_segment_type", "fmp4",
            // Segments appear atomically: written as .tmp, then renamed.
            "-hls_flags", "temp_file",
            "-hls_fmp4_init_filename", "init.mp4",
            "-start_number", String(startSegment),
            "-hls_segment_filename", directory.appendingPathComponent("seg%05d.m4s").path,
            directory.appendingPathComponent("index.m3u8").path,
        ]
        return args
    }

    // MARK: - Video filtering

    struct VideoGraph: Equatable {
        /// Decoder options, placed before the input.
        var inputOptions: [String] = []
        /// A `-vf` chain for the plain one-input case.
        var simpleFilter: String?
        /// A `-filter_complex` graph ending in `[v]` (subtitle burn-in).
        var filterComplex: String?
    }

    static func videoGraph(
        source: VideoStream?,
        plan: PlayPlan,
        capabilities: FFCapabilities,
        pipeline: Pipeline
    ) -> VideoGraph {
        let tenBitSource = (source?.bitDepth ?? 8) > 8
        let tenBitOutput = plan.video == .encodeHEVC && tenBitSource
        let scale = plan.scaledSize
        let onGPU = pipeline == .hardware
        let gpuScale = onGPU && capabilities.hasVideoToolboxScaler
        var graph = VideoGraph()

        guard let subtitleIndex = plan.burnInSubtitleStreamIndex else {
            // No burn-in: nothing needs the frames in memory.
            if onGPU {
                graph.inputOptions = ["-hwaccel", "videotoolbox"]
                if scale == nil || gpuScale {
                    graph.inputOptions += ["-hwaccel_output_format", "videotoolbox_vld"]
                }
            }
            if let scale {
                graph.simpleFilter = gpuScale
                    ? "scale_vt=w=\(scale.width):h=\(scale.height)"
                    : "scale=\(scale.width):\(scale.height)"
            }
            return graph
        }

        // Burn-in: the subtitle picture is drawn on the CPU (ffmpeg has no
        // GPU overlay here), so frames come down once, after any GPU scaling
        // has already made them as small as they will be.
        var base = "[0:\(plan.videoStreamIndex)]"
        var steps: [String] = []
        if onGPU {
            graph.inputOptions = ["-hwaccel", "videotoolbox"]
            if let scale, gpuScale {
                graph.inputOptions += ["-hwaccel_output_format", "videotoolbox_vld"]
                let downloaded = tenBitSource ? "p010le" : "nv12"
                steps.append("\(base)scale_vt=w=\(scale.width):h=\(scale.height),hwdownload,format=\(downloaded)[base]")
                base = "[base]"
            } else if let scale {
                steps.append("\(base)scale=\(scale.width):\(scale.height)[base]")
                base = "[base]"
            }
        } else if let scale {
            steps.append("\(base)scale=\(scale.width):\(scale.height)[base]")
            base = "[base]"
        }

        // Blu-ray subtitles are laid out for the full 16:9 frame, while rips
        // usually crop the black bars. Matching widths and aligning bottoms
        // keeps lines where they were drawn relative to the picture's foot.
        let width = scale?.width ?? source?.width ?? 1920
        steps.append("[0:\(subtitleIndex)]scale=\(width):-2[sub]")
        let blend = tenBitOutput ? "yuv420p10" : "yuv420"
        let encoderFormat = tenBitOutput ? "p010le" : "nv12"
        steps.append("\(base)[sub]overlay=x=0:y=H-h:eof_action=pass:format=\(blend),format=\(encoderFormat)[v]")
        graph.filterComplex = steps.joined(separator: ";")
        return graph
    }
}
