import FeedletKit
import SwiftUI

@main
struct FeedletApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif
    @State private var store: FeedStore
    /// Synchronizes the library through iCloud (UC-008).
    @State private var sync: CloudSync?

    init() {
        let store = FeedStore()
        _store = State(initialValue: store)
        // Started here and not with the window: iCloud may launch the app in the background to deliver changes.
        _sync = State(initialValue: Self.syncEnabled ? CloudSync(store: store) : nil)
    }

    /// App Store screenshots (Debug only) show the sample library, which must not reach iCloud.
    private static var syncEnabled: Bool {
        #if DEBUG
        !ScreenshotMode.isActive
        #else
        true
        #endif
    }

    var body: some Scene {
        #if os(macOS)
        Window("Feedlet", id: "main") {
            ContentView()
                .environment(store)
                .frame(minWidth: 900, minHeight: 500)
                .refreshSchedule(store)
        }
        .commands { FeedCommands(store: store) }
        #else
        WindowGroup {
            ContentView()
                .environment(store)
                .refreshSchedule(store)
        }
        #endif
    }
}

#if os(macOS)
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
#endif
