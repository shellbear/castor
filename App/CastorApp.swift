import SwiftUI
import CastorEngine

@main
struct CastorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra("Castor", image: "MenuIcon") {
            MenuContent()
                .environment(delegate.appState)
        }
        .menuBarExtraStyle(.window)
    }
}
