import OSLog
import ServiceManagement

/// Opening Castor at login, through the system's own login items list (the
/// one shown in System Settings ▸ General ▸ Login Items).
@MainActor
enum LoginItem {
    private static let wantedKey = "openAtLogin"
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.shellbear.Castor", category: "login-item")

    /// What the person asked for. The system's own status can lag behind it:
    /// an update that moves the app (Homebrew does) drops the registration.
    static var isWanted: Bool {
        UserDefaults.standard.bool(forKey: wantedKey)
    }

    /// - Returns: an explanation when the system refused.
    @discardableResult
    static func set(_ enabled: Bool) -> String? {
        UserDefaults.standard.set(enabled, forKey: wantedKey)
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
            return nil
        } catch {
            log.error("Could not change the login item: \(error.localizedDescription, privacy: .public)")
            return "macOS did not let Castor change its login item. You can add it in System Settings ▸ General ▸ Login Items."
        }
    }

    /// Registers again if it was asked for but the system no longer has it.
    static func restoreIfNeeded() {
        guard isWanted, SMAppService.mainApp.status != .enabled else { return }
        log.info("Login item was dropped by the system; registering again")
        set(true)
    }
}
