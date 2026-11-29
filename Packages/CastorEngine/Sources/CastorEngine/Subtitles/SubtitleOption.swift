import Foundation

/// One subtitle a viewer can turn on: a text track inside the video file, or
/// a subtitle file sitting next to it.
public struct SubtitleOption: Sendable, Equatable, Identifiable {
    public enum Source: Sendable, Equatable {
        /// A text track inside the video file.
        case embedded(streamIndex: Int)
        /// A subtitle file next to the video.
        case sidecar(URL)
        /// A picture-based track inside the video file (Blu-ray, DVD): it is
        /// drawn into the video, which means re-encoding it.
        case burnIn(streamIndex: Int)
    }

    /// Stable within one video; also the track id receivers are given.
    public var id: Int
    public var label: String
    public var language: String?
    public var isForced: Bool
    public var source: Source

    public init(id: Int, label: String, language: String? = nil, isForced: Bool = false, source: Source) {
        self.id = id
        self.label = label
        self.language = language
        self.isForced = isForced
        self.source = source
    }

    /// The stream to draw into the picture, for picture-based subtitles.
    public var burnInStreamIndex: Int? {
        if case .burnIn(let streamIndex) = source { return streamIndex }
        return nil
    }
}

/// Lists the subtitles available for a video.
public enum SubtitleCatalog {
    /// File types ffmpeg can turn into WebVTT.
    static let sidecarExtensions: Set<String> = ["srt", "vtt", "ass", "ssa"]
    /// Sidecar ids start here so they never collide with stream indexes.
    static let firstSidecarID = 1000

    /// Embedded text tracks first, then sidecar files, each in file order.
    /// - Parameter siblingFileNames: names of the files in the video's folder.
    public static func options(
        for media: MediaInfo,
        siblingFileNames: [String],
        locale: Locale = .current
    ) -> [SubtitleOption] {
        var options = media.subtitles.filter { $0.isTextBased || $0.isBitmapBased }.map { track in
            SubtitleOption(
                id: track.index,
                label: label(
                    title: track.title,
                    language: track.language,
                    isForced: track.isForced,
                    fallback: "Track \(track.index)",
                    locale: locale
                ) + (track.isBitmapBased ? " (burned in)" : ""),
                language: track.language,
                isForced: track.isForced,
                source: track.isBitmapBased
                    ? .burnIn(streamIndex: track.index)
                    : .embedded(streamIndex: track.index)
            )
        }

        let folder = media.url.deletingLastPathComponent()
        let sidecars = sidecars(forVideoNamed: media.url.lastPathComponent, among: siblingFileNames)
        for (offset, sidecar) in sidecars.enumerated() {
            options.append(SubtitleOption(
                id: firstSidecarID + offset,
                label: label(
                    title: nil,
                    language: sidecar.language,
                    isForced: sidecar.isForced,
                    fallback: "Subtitle file",
                    locale: locale
                ) + " (file)",
                language: sidecar.language,
                isForced: sidecar.isForced,
                source: .sidecar(folder.appendingPathComponent(sidecar.fileName))
            ))
        }
        return uniquelyLabeled(options)
    }

    /// Two tracks in the same language get "English" and "English 2": the
    /// label is how a viewer, and an AirPlay device, tells them apart.
    static func uniquelyLabeled(_ options: [SubtitleOption]) -> [SubtitleOption] {
        var seen: [String: Int] = [:]
        return options.map { option in
            var option = option
            let count = (seen[option.label] ?? 0) + 1
            seen[option.label] = count
            if count > 1 {
                option.label += " \(count)"
            }
            return option
        }
    }

    /// Names of the files in `folder`, or none if it cannot be read.
    public static func siblingFileNames(of video: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: video.deletingLastPathComponent().path)) ?? []
    }

    /// The option to turn on without being asked: a forced track (signs,
    /// foreign dialogue) in the audio's language, else any forced track.
    public static func defaultOption(in options: [SubtitleOption], audioLanguage: String?) -> SubtitleOption? {
        // Burned-in tracks cost a re-encode of the whole video; that is the
        // viewer's call, never a default.
        let forced = options.filter { $0.isForced && $0.burnInStreamIndex == nil }
        if let audioLanguage, let match = forced.first(where: { $0.language == audioLanguage }) {
            return match
        }
        return forced.first
    }

    // MARK: - Sidecar files

    struct Sidecar: Equatable {
        var fileName: String
        var language: String?
        var isForced: Bool
    }

    /// Subtitle files that belong to a video: same name, a subtitle extension,
    /// and optionally tags in between ("Film.mkv" → "Film.srt",
    /// "Film.en.srt", "Film.fr.forced.srt"). Sorted by file name.
    static func sidecars(forVideoNamed videoName: String, among fileNames: [String]) -> [Sidecar] {
        let stem = (videoName as NSString).deletingPathExtension.lowercased()
        guard !stem.isEmpty else { return [] }

        return fileNames.sorted().compactMap { fileName in
            let lowered = fileName.lowercased()
            let fileExtension = (lowered as NSString).pathExtension
            guard sidecarExtensions.contains(fileExtension), lowered != videoName.lowercased() else { return nil }
            let base = (lowered as NSString).deletingPathExtension
            guard base == stem || base.hasPrefix(stem + ".") else { return nil }

            let tags = base.dropFirst(stem.count).split(separator: ".").map(String.init)
            let isForced = tags.contains("forced")
            let language = tags.first { $0 != "forced" && $0 != "sdh" && $0 != "cc" && $0 != "default" }
            return Sidecar(fileName: fileName, language: language, isForced: isForced)
        }
    }

    private static func label(
        title: String?,
        language: String?,
        isForced: Bool,
        fallback: String,
        locale: Locale
    ) -> String {
        if let title, !title.isEmpty {
            return title
        }
        let name = LanguageNames.name(forCode: language, locale: locale)
            ?? language.map { $0.uppercased() }
            ?? fallback
        return isForced ? "\(name) (forced)" : name
    }
}
