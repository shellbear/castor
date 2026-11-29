import Foundation

/// Turns what a person hands Castor (files, folders) into the videos to queue.
public enum VideoFiles {
    public static let extensions: Set<String> = [
        "mkv", "mp4", "m4v", "mov", "avi", "webm", "ts", "m2ts", "mts", "mpg", "mpeg", "wmv", "flv", "ogv",
    ]

    public static func isVideo(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }

    /// Files are kept as given; a folder becomes the videos directly inside
    /// it, in the order a person expects ("Episode 2" before "Episode 10").
    /// Duplicates are dropped, first occurrence wins.
    public static func expand(_ urls: [URL]) -> [URL] {
        let fm = FileManager.default
        var result: [URL] = []
        var seen: Set<String> = []
        func add(_ url: URL) {
            let path = url.standardizedFileURL.path
            if seen.insert(path).inserted {
                result.append(URL(fileURLWithPath: path))
            }
        }
        for url in urls where url.isFileURL {
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue {
                let names = (try? fm.contentsOfDirectory(atPath: url.path)) ?? []
                names
                    .filter { !$0.hasPrefix(".") && extensions.contains(($0 as NSString).pathExtension.lowercased()) }
                    .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                    .forEach { add(url.appendingPathComponent($0)) }
            } else {
                add(url)
            }
        }
        return result
    }
}
