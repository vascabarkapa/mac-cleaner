// Mac Cleaner – scans with mac-cleaner.sh --app, shows a checklist, deletes only what is checked.

import SwiftUI
import AppKit

@main
struct MacCleanerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Window("Mac Cleaner", id: "main") {
            ContentView(cleaner: Cleaner.shared)
                .frame(minWidth: 560, idealWidth: 640, minHeight: 560, idealHeight: 740)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 640, height: 740)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN)   // writing to a script that has already exited must not kill the app
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard Cleaner.shared.phase == .cleaning else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Cleaning is still running"
        alert.informativeText = "If you quit now, the remaining items stay on your Mac."
        alert.addButton(withTitle: "Keep Cleaning")
        alert.addButton(withTitle: "Quit")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) { Cleaner.shared.stop() }
}
