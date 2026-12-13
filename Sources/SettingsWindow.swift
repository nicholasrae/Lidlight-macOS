import AppKit
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, lighting, agents, advanced
    var id: Self { self }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .lighting: "sun.max"
        case .agents: "sparkles"
        case .advanced: "slider.horizontal.3"
        }
    }
}

@MainActor
final class SettingsNavigation: ObservableObject {
    @Published var tab: SettingsTab
    init(_ tab: SettingsTab) { self.tab = tab }
}

/// A menu-bar-only app has no main window to bring forward. Keep a single
/// settings window and explicitly activate it after the popover dismisses.
@MainActor
final class SettingsWindow: NSWindow {
    private static var instance: SettingsWindow?
    private static var lastTab = SettingsTab.general
    private let controller: Controller
    let navigation: SettingsNavigation

    init(controller: Controller, tab: SettingsTab = .general) {
        self.controller = controller
        self.navigation = SettingsNavigation(tab)
        super.init(contentRect: NSRect(x: 0, y: 0, width: SettingsView.width, height: SettingsView.height),
                   styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        title = "Lidlight Settings"
        isReleasedWhenClosed = false
        isRestorable = false
        tabbingMode = .disallowed
        contentView = NSHostingView(rootView: SettingsView(navigation: navigation).environmentObject(controller))
        center()
    }

    static func present(for controller: Controller, tab: SettingsTab? = nil) {
        let window = instance ?? SettingsWindow(controller: controller, tab: tab ?? lastTab)
        instance = window
        if let tab { window.navigation.tab = tab }
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
    }

    override func close() {
        super.close()
        // Release the SwiftUI observers while the effects continue in the background.
        if self === Self.instance {
            Self.lastTab = navigation.tab
            Self.instance = nil
        }
    }

    override func becomeKey() {
        super.becomeKey()
        controller.settingsOpened()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if attachedSheet == nil && event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "w": performClose(nil)
            case "q": controller.quit()
            case ",": makeKeyAndOrderFront(nil)
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
enum SystemPane {
    static func audio() { open("com.apple.preference.security?Privacy_ScreenCapture") }
    static func notifications() { open("com.apple.Notifications-Settings.extension") }

    private static func open(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:" + pane), NSWorkspace.shared.open(url) { return }
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
            NSWorkspace.shared.open(app)
        }
    }
}
