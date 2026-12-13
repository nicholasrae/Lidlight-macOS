import Carbon.HIToolbox
import Combine
import Foundation

@MainActor
final class LogoShortcut: ObservableObject {
    enum Option: String, CaseIterable, Identifiable {
        case standard = "B", glow = "G", light = "L", pulse = "P", off
        var id: Self { self }
        var title: String { self == .off ? "Off" : "⌃⌘" + rawValue }

        fileprivate var keyCode: Int? {
            switch self {
            case .standard: kVK_ANSI_B
            case .glow: kVK_ANSI_G
            case .light: kVK_ANSI_L
            case .pulse: kVK_ANSI_P
            case .off: nil
            }
        }
    }

    @Published private(set) var selection: Option
    @Published private(set) var available = false
    @Published private(set) var error: String?

    typealias Release = @MainActor () -> Bool
    typealias Register = @MainActor (Option, @escaping @MainActor () -> Void) -> Release?
    private static let key = "logoShortcut"
    private let defaults: UserDefaults
    private var register: Register?
    private var release: Release?
    private var action: (@MainActor () -> Void)?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        selection = Option(rawValue: defaults.string(forKey: Self.key) ?? "") ?? .standard
    }

    isolated deinit { _ = release?() }

    func start(live: Bool, simulatedAvailable: Bool, action: @escaping @MainActor () -> Void) {
        if live {
            start(register: Self.registerCarbon, action: action)
        } else {
            start(register: { _, _ in
                guard simulatedAvailable else { return nil }
                return { true }
            }, action: action)
        }
    }

    func start(register: @escaping Register, action: @escaping @MainActor () -> Void) {
        self.register = register
        self.action = action
        select(selection)
    }

    func reset() { select(.standard) }

    func select(_ value: Option) {
        error = nil
        if value == selection && available { return }
        var candidate: Release?
        if value != .off, let register {
            candidate = register(value) { [weak self] in
                guard let self, self.available, self.selection == value else { return }
                self.action?()
            }
            guard candidate != nil else {
                let next = available ? "\(selection.title) is still active." : "Choose another shortcut or use the switch."
                error = "\(value.title) is unavailable. \(next)"
                return
            }
        }
        // Reserve the new key before releasing the working shortcut. Failed
        // changes must leave both the active binding and saved preference intact.
        if release?() == false {
            _ = candidate?()
            error = "Couldn’t release \(selection.title). Try again."
            return
        }
        release = candidate
        available = candidate != nil
        if selection != value {
            selection = value
            defaults.set(value.rawValue, forKey: Self.key)
        }
    }

    // The app owns a single Carbon event handler. Dispatch by registration ID
    // so queued events from a previous binding cannot toggle the light.
    private static var handlerInstalled = false
    private static var nextID: UInt32 = 0
    private static var actions: [UInt32: @MainActor () -> Void] = [:]
    private static let modifiers = UInt32(controlKey | cmdKey)

    private static func registerCarbon(_ option: Option, fire: @escaping @MainActor () -> Void) -> Release? {
        guard let code = option.keyCode, !systemUses(code) else { return nil }
        if !handlerInstalled {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var id = EventHotKeyID()
                guard let event, GetEventParameter(event, EventParamName(kEventParamDirectObject),
                      EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size,
                      nil, &id) == noErr, id.signature == 0x4C49_444C else { return OSStatus(eventNotHandledErr) }
                let key = id.id
                DispatchQueue.main.async { LogoShortcut.actions[key]?() }
                return noErr
            }, 1, &spec, nil, nil)
            guard status == noErr else { return nil }
            handlerInstalled = true
        }
        nextID &+= 1
        let id = EventHotKeyID(signature: 0x4C49_444C, id: nextID)
        var ref: EventHotKeyRef?
        guard RegisterEventHotKey(UInt32(code), modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr,
              let ref else { return nil }
        actions[id.id] = fire
        return {
            guard UnregisterEventHotKey(ref) == noErr else { return false }
            actions.removeValue(forKey: id.id)
            return true
        }
    }

    private static func systemUses(_ code: Int) -> Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr,
              let keys = list?.takeRetainedValue() as? [[String: Any]] else { return true }
        return keys.contains { entry in
            entry[kHISymbolicHotKeyEnabled] as? Bool == true &&
            entry[kHISymbolicHotKeyCode] as? Int == code &&
            entry[kHISymbolicHotKeyModifiers] as? UInt32 == modifiers
        }
    }
}
