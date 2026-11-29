import Foundation

/// Generates the predicted VOD playlist for transcode sessions: every segment
/// is listed up front (total duration is known from probing), so the receiver
/// shows a full seek bar immediately — segments are produced on demand.
enum HLSPlaylist {
    static func vod(duration: Double, segmentDuration: Double) -> String {
        let fullSegments = Int(duration / segmentDuration)
        let remainder = duration - Double(fullSegments) * segmentDuration

        var lines = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-TARGETDURATION:\(Int(segmentDuration))",
            "#EXT-X-PLAYLIST-TYPE:VOD",
            "#EXT-X-MEDIA-SEQUENCE:0",
            "#EXT-X-MAP:URI=\"init.mp4\"",
        ]
        for index in 0..<fullSegments {
            lines.append(String(format: "#EXTINF:%.6f,", segmentDuration))
            lines.append(segmentName(index))
        }
        if remainder > 0.01 {
            lines.append(String(format: "#EXTINF:%.6f,", remainder))
            lines.append(segmentName(fullSegments))
        }
        lines.append("#EXT-X-ENDLIST")
        return lines.joined(separator: "\n") + "\n"
    }

    /// The playlist handed to players when subtitles travel with the video:
    /// one video variant plus a WebVTT rendition per subtitle. This is the
    /// only way subtitles reach an AirPlay device.
    static func master(
        bandwidth: Int,
        width: Int,
        height: Int,
        subtitles: [HLSSubtitleRendition]
    ) -> String {
        var lines = ["#EXTM3U", "#EXT-X-VERSION:7"]
        for subtitle in subtitles {
            var attributes = [
                "TYPE=SUBTITLES",
                "GROUP-ID=\"subs\"",
                "NAME=\"\(quoted(subtitle.name))\"",
            ]
            if let language = LanguageNames.bcp47(forCode: subtitle.language) {
                attributes.append("LANGUAGE=\"\(language)\"")
            }
            attributes += [
                "DEFAULT=NO",
                // Forced tracks are the only ones a player may turn on by itself.
                "AUTOSELECT=\(subtitle.isForced ? "YES" : "NO")",
                "FORCED=\(subtitle.isForced ? "YES" : "NO")",
                "URI=\"\(subtitlePlaylistName(subtitle.id))\"",
            ]
            lines.append("#EXT-X-MEDIA:" + attributes.joined(separator: ","))
        }
        var stream = "#EXT-X-STREAM-INF:BANDWIDTH=\(max(bandwidth, 1))"
        if width > 0, height > 0 {
            stream += ",RESOLUTION=\(width)x\(height)"
        }
        if !subtitles.isEmpty {
            stream += ",SUBTITLES=\"subs\""
        }
        lines.append(stream)
        lines.append("index.m3u8")
        return lines.joined(separator: "\n") + "\n"
    }

    /// A subtitle rendition's playlist: the whole WebVTT file as one segment.
    static func subtitleMedia(id: Int, duration: Double) -> String {
        let length = max(duration, 1)
        return [
            "#EXTM3U",
            "#EXT-X-VERSION:3",
            "#EXT-X-TARGETDURATION:\(Int(length.rounded(.up)))",
            "#EXT-X-PLAYLIST-TYPE:VOD",
            "#EXT-X-MEDIA-SEQUENCE:0",
            String(format: "#EXTINF:%.3f,", length),
            subtitleFileName(id),
            "#EXT-X-ENDLIST",
        ].joined(separator: "\n") + "\n"
    }

    static func subtitlePlaylistName(_ id: Int) -> String { "sub-\(id).m3u8" }
    static func subtitleFileName(_ id: Int) -> String { "sub-\(id).vtt" }

    /// "sub-12.m3u8" → 12
    static func subtitleID(fromPlaylistName name: String) -> Int? {
        guard name.hasPrefix("sub-"), name.hasSuffix(".m3u8") else { return nil }
        return Int(name.dropFirst(4).dropLast(5))
    }

    /// WebVTT as HLS wants it: with a timestamp map tying cue times to the
    /// video's clock (both start at zero here).
    static func webVTTForHLS(_ text: String) -> String {
        guard !text.contains("X-TIMESTAMP-MAP") else { return text }
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if lines.first?.hasPrefix("\u{FEFF}") == true {
            lines[0] = String(lines[0].dropFirst())
        }
        guard lines.first?.hasPrefix("WEBVTT") == true else {
            return "WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000\n\n" + text
        }
        lines.insert("X-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000", at: 1)
        return lines.joined(separator: "\n")
    }

    /// Playlist attribute values cannot contain quotes or line breaks.
    private static func quoted(_ value: String) -> String {
        value.replacingOccurrences(of: "\"", with: "'")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }

    static func segmentName(_ index: Int) -> String {
        String(format: "seg%05d.m4s", index)
    }

    /// "seg00042.m4s" → 42
    static func segmentNumber(fromName name: String) -> Int? {
        guard name.hasPrefix("seg"), name.hasSuffix(".m4s") else { return nil }
        return Int(name.dropFirst(3).dropLast(4))
    }

    static func segmentCount(duration: Double, segmentDuration: Double) -> Int {
        let fullSegments = Int(duration / segmentDuration)
        let remainder = duration - Double(fullSegments) * segmentDuration
        return fullSegments + (remainder > 0.01 ? 1 : 0)
    }
}
