import Foundation

/// The videos queued for playing, in order. A value type with no I/O, so the
/// rules (no duplicates, what follows what) are testable on their own.
public struct Playlist: Sendable, Equatable {
    public struct Item: Identifiable, Sendable, Equatable {
        public let id: UUID
        public let url: URL
        /// Seconds, once the file has been read; zero when it could not be.
        public var duration: Double?

        public var title: String { url.deletingPathExtension().lastPathComponent }

        public init(url: URL, duration: Double? = nil, id: UUID = UUID()) {
            self.id = id
            self.url = url
            self.duration = duration
        }
    }

    public private(set) var items: [Item] = []

    public init(urls: [URL] = []) {
        add(urls)
    }

    /// Appends the videos that are not queued yet, in the order given.
    /// - Returns: true when anything was added.
    @discardableResult
    public mutating func add(_ urls: [URL]) -> Bool {
        var added = false
        for url in urls.map(\.standardizedFileURL) where !contains(url) {
            items.append(Item(url: url))
            added = true
        }
        return added
    }

    public func contains(_ url: URL) -> Bool {
        let url = url.standardizedFileURL
        return items.contains { $0.url == url }
    }

    public mutating func remove(id: Item.ID) {
        items.removeAll { $0.id == id }
    }

    /// Empties the playlist except for the given videos (what is selected or
    /// playing stays).
    public mutating func clear(keeping kept: [URL?]) {
        let kept = Set(kept.compactMap { $0?.standardizedFileURL })
        items.removeAll { !kept.contains($0.url) }
    }

    public mutating func setDuration(_ duration: Double, for url: URL) {
        let url = url.standardizedFileURL
        guard let index = items.firstIndex(where: { $0.url == url }) else { return }
        items[index].duration = duration
    }

    /// The first entry whose length has not been read yet.
    public var firstWithoutDuration: Item? {
        items.first { $0.duration == nil }
    }

    /// The entry after the given video; nil at the end, or when the video is
    /// not in the playlist.
    public func item(after url: URL?) -> Item? {
        guard let index = index(of: url), index + 1 < items.count else { return nil }
        return items[index + 1]
    }

    /// The entry before the given video; nil at the start, or when the video
    /// is not in the playlist.
    public func item(before url: URL?) -> Item? {
        guard let index = index(of: url), index > 0 else { return nil }
        return items[index - 1]
    }

    private func index(of url: URL?) -> Int? {
        guard let url = url?.standardizedFileURL else { return nil }
        return items.firstIndex { $0.url == url }
    }
}
