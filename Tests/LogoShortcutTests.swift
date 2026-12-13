import Foundation

/// A purely in-memory preference store and registration table keep these
/// tests independent of the user's keyboard shortcuts and app settings.
private final class Preferences: UserDefaults {
    var values: [String: String] = [:]
    override func string(forKey key: String) -> String? { values[key] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value as? String }
}

@main @MainActor
enum LogoShortcutTests {
    typealias Option = LogoShortcut.Option

    @MainActor final class Keyboard {
        var pressed: [Option: @MainActor () -> Void] = [:]
        var conflict: Option?
        var stuck: Option?
        var attempts = 0

        func register(_ option: Option, fire: @escaping @MainActor () -> Void) -> LogoShortcut.Release? {
            precondition(option != .off)
            attempts += 1
            guard option != conflict, pressed[option] == nil else { return nil }
            pressed[option] = fire
            return {
                guard self.stuck != option else { return false }
                self.pressed.removeValue(forKey: option)
                return true
            }
        }
    }

    static func main() {
        let preferences = Preferences()
        let keyboard = Keyboard()
        let shortcut = LogoShortcut(defaults: preferences)
        var count = 0
        precondition(shortcut.selection == .standard && !shortcut.available && shortcut.error == nil)
        precondition(Option.standard.title == "⌃⌘B" && Option.off.title == "Off")
        precondition(Set(Option.allCases.map(\.title)).count == Option.allCases.count)
        shortcut.start(register: keyboard.register) { count += 1 }
        shortcut.start(register: keyboard.register) { count += 1 }
        precondition(shortcut.available && keyboard.attempts == 1 && keyboard.pressed.count == 1)
        let old = keyboard.pressed[.standard]!
        old()
        shortcut.select(.glow)
        old()
        keyboard.pressed[.glow]?()
        precondition(count == 2 && keyboard.pressed.count == 1 && shortcut.selection == .glow)
        precondition(LogoShortcut(defaults: preferences).selection == .glow)

        keyboard.conflict = .light
        shortcut.select(.light)
        precondition(shortcut.available && shortcut.error?.contains(Option.glow.title) == true)
        precondition(LogoShortcut(defaults: preferences).selection == .glow && keyboard.pressed.count == 1)
        keyboard.conflict = .standard
        shortcut.reset()
        keyboard.pressed[.glow]?()
        precondition(count == 3 && shortcut.selection == .glow && shortcut.error != nil)

        keyboard.stuck = .glow
        shortcut.select(.pulse)
        precondition(keyboard.pressed.count == 1 && keyboard.pressed[.glow] != nil && shortcut.error != nil)
        shortcut.select(.off)
        precondition(shortcut.available && shortcut.selection == .glow && shortcut.error != nil)
        keyboard.stuck = nil
        let queued = keyboard.pressed[.glow]!
        shortcut.select(.off)
        queued()
        precondition(keyboard.pressed.isEmpty && count == 3 && !shortcut.available && shortcut.error == nil)
        precondition(LogoShortcut(defaults: preferences).selection == .off)
        shortcut.reset()
        precondition(!shortcut.available && shortcut.selection == .off && shortcut.error != nil)
        keyboard.conflict = nil
        shortcut.reset()
        precondition(shortcut.available && shortcut.selection == .standard && shortcut.error == nil)
        precondition(LogoShortcut(defaults: preferences).selection == .standard)

        let other = LogoShortcut(defaults: preferences)
        other.start(live: false, simulatedAvailable: false) { fatalError("Unexpected event") }
        precondition(!other.available && other.error != nil)
        other.start(live: false, simulatedAvailable: true) { fatalError("Unexpected event") }
        precondition(other.available && other.error == nil)
        for option in Option.allCases {
            other.select(option)
            precondition(other.selection == option && other.available == (option != .off))
            precondition(LogoShortcut(defaults: preferences).selection == option)
        }
        let disabled = LogoShortcut(defaults: preferences)
        disabled.start(live: false, simulatedAvailable: false) { fatalError("Unexpected event") }
        precondition(disabled.selection == .off && !disabled.available && disabled.error == nil)
        preferences.values = preferences.values.mapValues { _ in "unknown" }
        precondition(LogoShortcut(defaults: preferences).selection == .standard)
        print("PASS shortcut selection, persistence, reset, duplicate starts, conflicts, rollback, disabled and stale events")
    }
}
