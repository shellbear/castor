import Foundation

/// Which audio and subtitle tracks a video starts with.
public enum TrackDefaults {
    public struct Selection: Sendable, Equatable {
        public var audioStreamIndex: Int?
        /// A `SubtitleOption.id`; nil for no subtitles.
        public var subtitleID: Int?

        public init(audioStreamIndex: Int?, subtitleID: Int?) {
            self.audioStreamIndex = audioStreamIndex
            self.subtitleID = subtitleID
        }
    }

    /// What was picked for this video before, where it still exists;
    /// otherwise the file's own defaults.
    public static func resolve(
        media: MediaInfo,
        subtitles: [SubtitleOption],
        remembered: TrackChoice?
    ) -> Selection {
        let audio = Planner.selectAudio(from: media, preferred: remembered?.audioStreamIndex)
        let fallback = SubtitleCatalog.defaultOption(in: subtitles, audioLanguage: audio?.language)?.id
        let subtitleID: Int?
        switch remembered?.subtitle {
        case .off:
            subtitleID = nil
        case .named(let label):
            // A subtitle file that has since been deleted falls back.
            subtitleID = subtitles.first { $0.label == label }?.id ?? fallback
        case nil:
            subtitleID = fallback
        }
        return Selection(audioStreamIndex: audio?.index, subtitleID: subtitleID)
    }
}
