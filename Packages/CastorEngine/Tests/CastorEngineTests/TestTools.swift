import Foundation
@testable import CastorEngine

/// Integration tests use two ffmpegs that are usually the same program:
enum TestTools {
    /// The one under test: whatever the app would pick. Run the suite with
    /// `CASTOR_FFMPEG_DIR=build/ffmpeg/bin` to test the build Castor ships.
    static let subject = FFTools.locate()
    /// A full-featured one (Homebrew's), used only to make test clips and to
    /// read results back. The shipped build has no test sources, no x264 and
    /// no raw-video output, and does not need them.
    static let generator = FFTools.locate(bundle: nil, environment: [:])

    static var available: Bool { subject != nil && generator != nil }
}
