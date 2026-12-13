import SwiftUI
import AppKit

@main
struct LidlightApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @ObservedObject private var controller = Controller.shared

    private static var menuHeight: CGFloat {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        return min(600, (screen?.visibleFrame.height ?? 624) - 24)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView(heightLimit: Self.menuHeight)
                .environmentObject(controller)
        } label: {
            let status = controller.menuStatus
            Image(systemName: status.icon)
                .accessibilityLabel(status.spokenTitle)
                .help(status.spokenTitle)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Controller.shared.launch()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Controller.shared.shouldTerminate() ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        Controller.shared.finishTermination()
    }
}
