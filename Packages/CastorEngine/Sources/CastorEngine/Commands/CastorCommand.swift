import Foundation

/// What Castor can be asked to do from outside: the `castor://` URL scheme
/// (Shortcuts, Raycast, the `castor` command) and files opened with it.
public enum CastorCommand: Sendable, Equatable {
    /// Pick a video, and cast it to the named device if one is given.
    case cast(file: URL, device: String?)
    case toggle
    case stop
    case resumeLast

    /// - `castor://cast?path=/abs/film.mkv&device=Living%20Room`
    /// - `castor://toggle`, `castor://stop`, `castor://resume-last`
    /// - `file:///abs/film.mkv` (Open With, drag onto the app)
    public init?(url: URL) {
        if url.isFileURL {
            self = .cast(file: url, device: nil)
            return
        }
        guard url.scheme?.lowercased() == "castor" else { return nil }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            query.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 }
        }

        switch url.host?.lowercased() {
        case "cast":
            guard let path = value("path") else { return nil }
            self = .cast(file: URL(fileURLWithPath: path), device: value("device"))
        case "toggle":
            self = .toggle
        case "stop":
            self = .stop
        case "resume-last":
            self = .resumeLast
        default:
            return nil
        }
    }
}
