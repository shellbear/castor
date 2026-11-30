import AppKit
import SwiftUI

/// The parts of the app that must work whether or not the menu is open:
/// commands arriving as URLs or opened files, and tidying up on quit.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appState = AppState()
    private var isShuttingDown = false

    #if DEBUG
    /// Development aid: `CASTOR_UI_SNAPSHOT=/tmp/menu.png` renders the menu
    /// with sample content to a picture and exits (`CASTOR_UI_SNAPSHOT_IDLE=1`
    /// for the nothing-playing state, `CASTOR_UI_SNAPSHOT_LIVE=1` for whatever
    /// the app really restored at launch, `CASTOR_UI_SNAPSHOT_SETTINGS=1` with
    /// the settings open).
    func applicationDidFinishLaunching(_ notification: Notification) {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["CASTOR_UI_SNAPSHOT"] else { return }
        let live = environment["CASTOR_UI_SNAPSHOT_LIVE"] != nil
        if !live {
            appState.loadSnapshotFixture(playing: environment["CASTOR_UI_SNAPSHOT_IDLE"] == nil)
        }
        let host = NSHostingView(
            rootView: MenuContent(showsSettings: environment["CASTOR_UI_SNAPSHOT_SETTINGS"] != nil)
                .environment(appState)
        )
        let size = host.fittingSize
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        // A fixed appearance and backdrop, so the picture reads the same
        // whatever the Mac is set to.
        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = .windowBackgroundColor
        window.contentView = host
        window.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + (live ? 3 : 1)) {
            host.layoutSubtreeIfNeeded()
            window.setContentSize(host.fittingSize)
            if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            exit(0)
        }
    }
    #endif

    /// `castor://` URLs and video files opened with Castor.
    func application(_ application: NSApplication, open urls: [URL]) {
        // Several files opened at once are one playlist, not competing picks.
        let files = urls.filter(\.isFileURL)
        if files.count > 1 {
            appState.open(files)
        }
        for url in urls where !url.isFileURL || files.count == 1 {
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
