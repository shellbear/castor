import Foundation

/// Just enough MP4 reading to know when a file ffmpeg is writing is whole.
enum MP4Boxes {
    /// True when `data` is a run of complete top-level boxes that includes
    /// the movie header: an fMP4 init section that is finished, not one
    /// caught half-written.
    static func isCompleteInit(_ data: Data) -> Bool {
        var offset = 0
        var hasMovieHeader = false
        let bytes = [UInt8](data)
        while offset < bytes.count {
            guard offset + 8 <= bytes.count else { return false }
            var size = bytes[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
            let type = String(decoding: bytes[offset + 4..<offset + 8], as: UTF8.self)
            var header = 8
            if size == 1 {
                // 64-bit size follows the type.
                guard offset + 16 <= bytes.count else { return false }
                size = bytes[offset + 8..<offset + 16].reduce(0) { $0 << 8 | Int($1) }
                header = 16
            } else if size == 0 {
                // "To the end of the file": never used for an init section.
                return false
            }
            guard size >= header, offset + size <= bytes.count else { return false }
            if type == "moov" { hasMovieHeader = true }
            offset += size
        }
        return hasMovieHeader
    }
}
