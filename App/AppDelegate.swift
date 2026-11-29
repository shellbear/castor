import AppKit

/// The parts of the app that must work whether or not the menu is open:
/// commands arriving as URLs or opened files, and tidying up on quit.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appState = AppState()
    private var isShuttingDown = false

    /// `castor://` URLs and video files opened with Castor.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            appState.handle(url: url)
        }
    }

    /// Quitting mid-film: stop the device, ffmpeg and the server first, but
    /// never let a device that does not answer hold the quit hostage.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard appState.needsShutdown, !isShuttingDown else { return .terminateNow }
        isShuttingDown = true

        var replied = false
        func reply() {
            guard !replied else { return }
            replied = true
            sender.reply(toApplicationShouldTerminate: true)
        }
        Task {
            await appState.shutdown()
            reply()
        }
        Task {
            try? await Task.sleep(for: .seconds(4))
            reply()
        }
        return .terminateLater
    }
}
