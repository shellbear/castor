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

    /// For tests that seek past what has been converted: the conversion gets
    /// twelve seconds of the film at once, then keeps to real time. Whatever
    /// the machine's speed, a spot forty seconds in is not converted yet when
    /// it is asked for straight away, and two segments after a restart arrive
    /// at once.
    static let pacing = FFmpegArgs.Pacing(rate: 1, burst: 12)
}
