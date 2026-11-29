import Foundation

/// Where Castor keeps what it generates while casting (HLS segments,
/// converted subtitles), and how leftovers get cleaned up.
public enum TemporaryFiles {
    static let hlsPrefix = "castor-hls-"
    static let subtitlesPrefix = "castor-subs-"

    /// A fresh, not yet created, folder for one video's converted subtitles.
    public static func newSubtitlesDirectory(
        in root: URL = FileManager.default.temporaryDirectory
    ) -> URL {
        root.appendingPathComponent(subtitlesPrefix + UUID().uuidString.lowercased(), isDirectory: true)
    }

    /// Deletes folders left behind by an earlier run that crashed or was
    /// killed. Call at launch, before anything is being cast.
    /// - Returns: how many folders were removed.
    @discardableResult
    public static func sweepStale(in root: URL = FileManager.default.temporaryDirectory) -> Int {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        var removed = 0
        for name in names where name.hasPrefix(hlsPrefix) || name.hasPrefix(subtitlesPrefix) {
            if (try? fm.removeItem(at: root.appendingPathComponent(name))) != nil {
                removed += 1
            }
        }
        return removed
    }
}
