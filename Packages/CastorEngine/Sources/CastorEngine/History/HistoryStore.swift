import Foundation

/// The audio and subtitle tracks someone picked for a video, kept so the
/// choice is made once per film rather than once per sitting.
public struct TrackChoice: Codable, Sendable, Equatable {
    public enum Subtitle: Codable, Sendable, Equatable {
        /// Subtitles were turned off on purpose.
        case off
        /// A subtitle, by the label it has in the menu.
        case named(String)

        public init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let label = try? container.decode(String.self) {
                self = .named(label)
            } else {
                self = .off
            }
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .off: try container.encode(false)
            case .named(let label): try container.encode(label)
            }
        }
    }

    /// nil when the audio track was never changed.
    public var audioStreamIndex: Int?
    /// nil when subtitles were never changed.
    public var subtitle: Subtitle?

    public init(audioStreamIndex: Int? = nil, subtitle: Subtitle? = nil) {
        self.audioStreamIndex = audioStreamIndex
        self.subtitle = subtitle
    }
}

public struct HistoryEntry: Codable, Sendable, Identifiable, Equatable {
    public var id: String { path }
    public var path: String
    public var title: String
    public var position: Double
    public var duration: Double
    public var deviceName: String?
    public var updatedAt: Date
    /// Absent until a track is picked by hand.
    public var tracks: TrackChoice?

    public var fractionWatched: Double {
        duration > 0 ? min(position / duration, 1) : 0
    }

    /// Worth offering a resume (not just started, not effectively finished).
    public var isResumable: Bool {
        position > 30 && fractionWatched < 0.95
    }
}

/// Playback history persisted as JSON in Application Support. Small, simple,
/// and diffable — a database earns its place once there's a library feature.
public actor HistoryStore {
    public static let maxEntries = 50

    private let fileURL: URL
    private var entries: [HistoryEntry] = []
    private var loaded = false

    /// - Parameter directory: override for tests; defaults to
    ///   `~/Library/Application Support/Castor`.
    public init(directory: URL? = nil) {
        self.fileURL = DataDirectory.resolve(directory).appendingPathComponent("history.json")
    }

    public func all() -> [HistoryEntry] {
        loadIfNeeded()
        return entries
    }

    public func entry(forPath path: String) -> HistoryEntry? {
        loadIfNeeded()
        return entries.first { $0.path == path }
    }

    /// Upserts by path and moves the entry to the front (most recent first).
    public func update(
        path: String,
        title: String,
        position: Double,
        duration: Double,
        deviceName: String?
    ) {
        loadIfNeeded()
        let tracks = entries.first { $0.path == path }?.tracks
        entries.removeAll { $0.path == path }
        entries.insert(
            HistoryEntry(
                path: path,
                title: title,
                position: position,
                duration: duration,
                deviceName: deviceName,
                updatedAt: Date(),
                tracks: tracks
            ),
            at: 0
        )
        trim()
        save()
    }

    /// Remembers the tracks picked for a video. A video that was never played
    /// gets an entry too, so the choice is there when it is.
    public func setTracks(_ tracks: TrackChoice, path: String, title: String) {
        loadIfNeeded()
        if let index = entries.firstIndex(where: { $0.path == path }) {
            guard entries[index].tracks != tracks else { return }
            entries[index].tracks = tracks
        } else {
            // At the back: it has not been watched, so it must not push a
            // film in progress off the list.
            if entries.count >= Self.maxEntries {
                entries.removeLast()
            }
            entries.append(
                HistoryEntry(
                    path: path, title: title, position: 0, duration: 0,
                    deviceName: nil, updatedAt: Date(), tracks: tracks
                )
            )
        }
        save()
    }

    private func trim() {
        if entries.count > Self.maxEntries {
            entries.removeLast(entries.count - Self.maxEntries)
        }
    }

    public func remove(path: String) {
        loadIfNeeded()
        entries.removeAll { $0.path == path }
        save()
    }

    // MARK: - Persistence

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: fileURL) else { return }
        entries = (try? JSONDecoder().decode([HistoryEntry].self, from: data)) ?? []
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(entries).write(to: fileURL, options: .atomic)
        } catch {
            // History is best-effort; never break playback over it.
        }
    }
}
