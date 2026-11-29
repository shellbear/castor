import Foundation

/// What Castor puts back at its next launch.
public struct SavedSession: Codable, Sendable, Equatable {
    /// A video that was on a device when Castor last stopped running.
    public struct Interrupted: Codable, Sendable, Equatable {
        public var path: String
        public var deviceName: String

        public init(path: String, deviceName: String) {
            self.path = path
            self.deviceName = deviceName
        }
    }

    /// The playlist's files, in order.
    public var playlist: [String]
    public var selectedPath: String?
    /// Set while a video plays and cleared when it is stopped or ends, so it
    /// survives exactly the cases worth resuming: a quit, a crash, a restart.
    public var interrupted: Interrupted?

    public init(playlist: [String] = [], selectedPath: String? = nil, interrupted: Interrupted? = nil) {
        self.playlist = playlist
        self.selectedPath = selectedPath
        self.interrupted = interrupted
    }

    /// The same session without the files that are gone (a deleted film, an
    /// unplugged drive).
    public func keepingFiles(where exists: (String) -> Bool) -> SavedSession {
        SavedSession(
            playlist: playlist.filter(exists),
            selectedPath: selectedPath.flatMap { exists($0) ? $0 : nil },
            interrupted: interrupted.flatMap { exists($0.path) ? $0 : nil }
        )
    }
}

/// The saved session, as JSON next to the history. Writing is best-effort:
/// losing a playlist is an annoyance, never a reason to interrupt playback.
public actor SessionStore {
    private let fileURL: URL
    private var cached: SavedSession?

    /// - Parameter directory: override for tests; defaults to
    ///   `~/Library/Application Support/Castor`.
    public init(directory: URL? = nil) {
        self.fileURL = DataDirectory.resolve(directory).appendingPathComponent("session.json")
    }

    public func load() -> SavedSession {
        if let cached {
            return cached
        }
        let session = (try? Data(contentsOf: fileURL))
            .flatMap { try? JSONDecoder().decode(SavedSession.self, from: $0) } ?? SavedSession()
        cached = session
        return session
    }

    /// Changes the saved session; the file is only written when it differs.
    public func update(_ change: @Sendable (inout SavedSession) -> Void) {
        var session = load()
        change(&session)
        guard session != cached else { return }
        cached = session
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(session).write(to: fileURL, options: .atomic)
        } catch {
            // Best-effort, see above.
        }
    }
}
