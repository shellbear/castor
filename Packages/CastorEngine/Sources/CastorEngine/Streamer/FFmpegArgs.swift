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

        /// Where a transcode of this codec starts. Nearly everything starts
        /// on the GPU and only falls back if that fails; AV1 on a Mac without
        /// an AV1 chip is known to fail, so it skips the attempt.
        static func initial(
            forCodec codec: String?,
            hardwareAV1: Bool = HardwareDecoding.supportsAV1
        ) -> Pipeline {
            codec == "av1" && !hardwareAV1 ? .software : .hardware
        }
    }

    /// A limit on how fast the source is read: `burst` seconds of it at once,
    /// then `rate` times real time. Castor converts as fast as the Mac can;
    /// tests use this so that how far a conversion has got by a given moment
    /// does not depend on the machine.
    struct Pacing: Sendable, Equatable {
        var rate: Double
        var burst: Double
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
        pipeline: Pipeline = .hardware,
        pacing: Pacing? = nil
    ) -> [String] {
        var args = ["-y", "-nostdin", "-hide_banner", "-loglevel", "error"]

        let source = media.video.first { $0.index == plan.videoStreamIndex }
        let transcoding = plan.video != .copy
        let graph = transcoding
            ? videoGraph(source: source, plan: plan, capabilities: capabilities, pipeline: pipeline)
            : VideoGraph()
        args += graph.inputOptions

        if let pacing {
            args += [
                "-readrate", String(format: "%g", pacing.rate),
                "-readrate_initial_burst", String(format: "%g", pacing.burst),
            ]
        }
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
        // One audio track rides with the video unless every track gets a
        // stream of its own (see below).
        let separateAudio = !plan.audioRenditions.isEmpty
        if !separateAudio, let audioIndex = plan.audioStreamIndex {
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

        func audioCodec(_ action: PlayPlan.AudioAction, streamIndex: Int?) -> [String] {
            switch action {
            case .copy:
                // After a seek ffmpeg reads from the keyframe before the seek
                // point, which can be seconds earlier. Decoded streams are
                // trimmed to the seek point; copied ones are not unless told
                // to, and that extra audio would play against later picture.
                return ["-c:a", "copy"] + (startSegment > 0 ? ["-copypriorss", "0"] : [])
            case .encodeAAC:
                let channels = media.audio.first { $0.index == streamIndex }?.channels ?? 2
                return [
                    "-c:a", capabilities.hasAudioToolboxAAC ? "aac_at" : "aac",
                    // Enough for transparent stereo; surround gets its share.
                    "-b:a", channels <= 2 ? "192k" : channels <= 6 ? "384k" : "512k",
                ]
            }
        }

        /// The HLS muxer's side of one output: the video's (`audioStream`
        /// nil) or one audio rendition's.
        func output(audioStream: Int?) -> [String] {
            var output: [String] = []
            if startSegment > 0 {
                output += ["-output_ts_offset", String(format: "%.3f", startTime)]
            }
            let playlist = audioStream.map(HLSPlaylist.audioPlaylistName) ?? "index.m3u8"
            let segments = HLSPlaylist.filePrefix(audioStream: audioStream) + "seg%05d.m4s"
            return output + [
                "-f", "hls",
                "-hls_time", String(Int(segmentDuration)),
                "-hls_playlist_type", "vod",
                "-hls_segment_type", "fmp4",
                // Real timestamps in every segment, rather than each run
                // counting from zero and noting its offset in an init section
                // the player fetched long ago. A restart after a seek then
                // lands on the same clock as everything already sent.
                "-hls_segment_options", "movflags=+frag_discont",
                // Segments appear atomically: written as .tmp, then renamed.
                "-hls_flags", "temp_file",
                "-hls_fmp4_init_filename", HLSPlaylist.initName(audioStream: audioStream),
                "-start_number", String(startSegment),
                "-hls_segment_filename", directory.appendingPathComponent(segments).path,
                directory.appendingPathComponent(playlist).path,
            ]
        }

        guard separateAudio else {
            args += audioCodec(plan.audio, streamIndex: plan.audioStreamIndex)
            return args + output(audioStream: nil)
        }

        // The video alone, then each audio track as its own set of segments
        // from the same run, so they share one clock and one seek position.
        args += output(audioStream: nil)
        for rendition in plan.audioRenditions {
            args += ["-map", "0:\(rendition.streamIndex)"]
            args += audioCodec(rendition.action, streamIndex: rendition.streamIndex)
            args += output(audioStream: rendition.streamIndex)
        }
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
        let hasGPUScaler = capabilities.hasVideoToolboxScaler
        // HDR to SDR is done by VideoToolbox's scaler (told the colours to
        // aim for, it tone-maps), so it needs that filter and nothing else:
        // it costs no measurable time and keeps frames on the GPU.
        let toneMap = plan.toneMapsToSDR && hasGPUScaler
        /// What frames look like once downloaded from the GPU.
        let memoryFormat = tenBitSource ? "p010le" : "nv12"
        var graph = VideoGraph()

        /// VideoToolbox's scaler doing whatever of the two jobs is wanted.
        func gpuScaler() -> String {
            var options: [String] = []
            if let scale {
                options += ["w=\(scale.width)", "h=\(scale.height)"]
            }
            if toneMap {
                options += ["color_matrix=bt709", "color_primaries=bt709", "color_transfer=bt709"]
            }
            return "scale_vt=" + options.joined(separator: ":")
        }
        /// Frames decoded on the CPU, sent to the GPU for tone mapping.
        func uploadedToGPU() -> String {
            graph.inputOptions += ["-init_hw_device", "videotoolbox=vt", "-filter_hw_device", "vt"]
            return "format=\(memoryFormat),hwupload,\(gpuScaler())"
        }

        guard let subtitleIndex = plan.burnInSubtitleStreamIndex else {
            // No burn-in: nothing needs the frames in memory.
            if onGPU {
                graph.inputOptions = ["-hwaccel", "videotoolbox"]
                if (scale == nil && !toneMap) || hasGPUScaler {
                    graph.inputOptions += ["-hwaccel_output_format", "videotoolbox_vld"]
                }
                if scale != nil || toneMap {
                    graph.simpleFilter = hasGPUScaler ? gpuScaler() : scale.map { "scale=\($0.width):\($0.height)" }
                }
            } else if toneMap {
                graph.simpleFilter = uploadedToGPU()
            } else if let scale {
                graph.simpleFilter = "scale=\(scale.width):\(scale.height)"
            }
            return graph
        }

        // Burn-in: the subtitle picture is drawn on the CPU (ffmpeg has no
        // GPU overlay here), so frames come down once, after any GPU scaling
        // and tone mapping has already made them what they will be.
        var base = "[0:\(plan.videoStreamIndex)]"
        var steps: [String] = []
        if onGPU {
            graph.inputOptions = ["-hwaccel", "videotoolbox"]
            if scale != nil || toneMap, hasGPUScaler {
                graph.inputOptions += ["-hwaccel_output_format", "videotoolbox_vld"]
                steps.append("\(base)\(gpuScaler()),hwdownload,format=\(memoryFormat)[base]")
                base = "[base]"
            } else if let scale {
                steps.append("\(base)scale=\(scale.width):\(scale.height)[base]")
                base = "[base]"
            }
        } else if toneMap {
            steps.append("\(base)\(uploadedToGPU()),hwdownload,format=\(memoryFormat)[base]")
            base = "[base]"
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
