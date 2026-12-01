import Foundation
import Testing
@testable import CastorEngine

@Suite struct SubprocessTests {
    /// Reading a tool's output used to hold two of Swift concurrency's
    /// threads until the tool exited, and there is only one such thread per
    /// core. With a few tools running at once nothing else in Castor moved:
    /// on a three-core Mac a seek sat waiting while a subtitle was extracted.
    @Test(.timeLimit(.minutes(1)))
    func toolsRunningAtOnceLeaveEverythingElseRunning() async throws {
        let sleep = URL(fileURLWithPath: "/bin/sleep")
        let asked = ContinuousClock.now
        try await withThrowingTaskGroup(of: Void.self) { group in
            // As many tools as cores, each running for five seconds.
            for _ in 0..<ProcessInfo.processInfo.activeProcessorCount {
                group.addTask { _ = try await Subprocess.run(sleep, arguments: ["5"]) }
            }
            // Something short that needs a thread while they run.
            try await Task.sleep(for: .milliseconds(500))
            let waited = ContinuousClock.now - asked
            #expect(waited < .milliseconds(2500), "half a second's wait took \(waited) while the tools ran")
            try await group.waitForAll()
        }
    }

    @Test func outputLargerThanAPipeHoldsIsReadWhole() async throws {
        // 1 MB on each of stdout and stderr: far past the 64 KB a pipe
        // buffers, so the tool only finishes if both are being read.
        let output = try await Subprocess.run(URL(fileURLWithPath: "/bin/sh"), arguments: [
            "-c", "head -c 1048576 /dev/zero; head -c 1048576 /dev/zero >&2",
        ])
        #expect(output.count == 1_048_576)
    }
}
