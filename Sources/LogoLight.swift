import CoreGraphics
import Foundation

/// Only this boundary calls the private macOS APIs. Tests supply an in-memory device.
@MainActor
protocol LogoDevice {
    var isAvailable: Bool { get }
    func copyProperty(_ key: String) -> Any?
    func setProperty(_ value: Any, _ key: String) -> Bool
    func refreshDisplay() -> Bool
}

private struct LightError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Another copy of Lidlight must never interpret a running session as a crash.
private final class ControlLease {
    private let fd: Int32

    init(in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let handle = open(directory.appendingPathComponent("control.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard handle >= 0 else { throw LightError("Cannot open the Lidlight recovery folder.") }
        guard flock(handle, LOCK_EX | LOCK_NB) == 0 else {
            close(handle)
            throw LightError("Another copy of Lidlight may be running. Quit it and retry.")
        }
        fd = handle
    }

    deinit { close(fd) }
}

/// Every flat-table override persists in corebrightnessd. Save and verify both the
/// baseline and a recovery record before writing. The record survives a crash.
@MainActor
final class LogoLight {
    static let shared = LogoLight(device: CoreBrightnessDevice(), directory: URL.applicationSupportDirectory
        .appendingPathComponent("Lidlight", isDirectory: true))

    private typealias Mapping = [[NSNumber]]
    private let device: any LogoDevice
    private let directory: URL
    private var backupURL: URL { directory.appendingPathComponent("apple-original-mapping.plist") }
    private var recoveryURL: URL { directory.appendingPathComponent("active-override.plist") }

    private let mappingKey = "LEPWMBrightnessNitsMapping"
    private let modeKey = "LEBacklightMode"
    private var lease: ControlLease?
    private var original: Mapping?
    private var ownsOverride = false
    private var previousNits: Double?
    private var pendingNits: Double?
    private var needsRefresh = false
    private var prepared = false
    private(set) var lastWrittenNits: Double = -1

    init(device: any LogoDevice, directory: URL) {
        self.device = device
        self.directory = directory
    }

    var isAvailable: Bool { device.isAvailable && copyProperty("LEPWMState") != nil }

    func copyProperty(_ key: String) -> Any? { device.copyProperty(key) }

    struct State {
        var appliedNits: Double
        var minNits: Double
        var maxNits: Double
        var lux: Double
    }

    private func number(_ value: Any?) -> Double? {
        let n: Double
        if let v = value as? NSNumber, CFGetTypeID(v) != CFBooleanGetTypeID() { n = v.doubleValue }
        else if let v = value as? String, let parsed = Double(v) { n = parsed }
        else { return nil }
        guard n.isFinite, n >= 0, n < Double(Int.max) else { return nil }
        return n
    }

    func state() -> State? {
        guard let d = copyProperty("LEPWMState") as? [String: Any],
              let applied = number(d["AppliedNits"]), let lo = number(d["MinNitsRestriction"]),
              let hi = number(d["MaxNitsRestriction"]), hi > 0, lo <= hi else { return nil }
        return State(appliedNits: applied, minNits: lo, maxNits: hi, lux: number(d["Lux"]) ?? 0)
    }

    var isOn: Bool { (try? readOn()) ?? false }

    func readOn() throws -> Bool {
        guard let mode = number(copyProperty(modeKey)), mode == 0 || mode == 2 else {
            throw LightError("Cannot read the logo switch. Retry before making changes.")
        }
        return mode == 2
    }

    // MARK: Validate live and saved tables

    private func isOriginal(_ table: Mapping) -> Bool {
        guard table.count > 2, table.first?.first?.doubleValue == 0 else { return false }
        var x = -1.0
        var y = 0.0
        for row in table {
            guard row.count == 2, CFGetTypeID(row[0]) != CFBooleanGetTypeID(),
                  row[0].doubleValue > x, row[0].floatValue.isFinite,
                  let value = number(row[1]), value >= y else { return false }
            x = row[0].doubleValue
            y = value
        }
        return y > table[0][1].doubleValue
    }

    /// Recognize exactly the two-point curve emitted by this app and its 1.0 predecessor.
    private func isFlat(_ t: Mapping) -> Bool {
        guard t.count == 2, t[0].count == 2, t[1].count == 2,
              number(t[0][0]) == 0, t[1][0].doubleValue == Double(Float.greatestFiniteMagnitude),
              let value = number(t[0][1]), value == number(t[1][1]) else { return false }
        return value == Double(Float(value))
    }

    private func liveMapping() throws -> Mapping {
        guard let table = copyProperty(mappingKey) as? Mapping, isOriginal(table) || isFlat(table) else {
            throw LightError("Cannot verify the current logo table. Lidlight will leave it alone.")
        }
        if prepared, isFlat(table) {
            let value = table[0][1].doubleValue
            guard ownsOverride, value == lastWrittenNits || value == pendingNits || value == previousNits else {
                throw LightError("The active brightness override did not come from this session.")
            }
        }
        return table
    }

    private func decode(_ data: Data) -> Mapping? {
        guard let table = try? PropertyListSerialization.propertyList(from: data, format: nil) as? Mapping,
              isOriginal(table) else { return nil }
        return table
    }

    /// Never replace a symbolic link or recursively remove an unexpected directory.
    private func hasFile(_ url: URL) throws -> Bool {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                throw LightError("Unexpected file at \(url.path). Check the recovery folder and retry.")
            }
            return true
        } catch CocoaError.fileReadNoSuchFile {
            return false
        }
    }

    private func saveAndVerify(_ table: Mapping, at url: URL) throws {
        _ = try hasFile(url)
        let data = try PropertyListSerialization.data(fromPropertyList: table, format: .binary, options: 0)
        try data.write(to: url, options: .atomic)
        guard decode(try Data(contentsOf: url)) == table else {
            throw LightError("Cannot verify the saved logo table. Check the Lidlight recovery folder.")
        }
    }

    /// A valid live system table always takes priority over an old backup.
    private func saveBaseline(_ table: Mapping) throws {
        if try hasFile(backupURL) {
            let data = try Data(contentsOf: backupURL)
            if decode(data) == table {
                if data.starts(with: Data("bplist".utf8)) { return }
            } else {
                let archive = directory.appendingPathComponent("previous-mapping-\(UUID().uuidString).plist")
                try data.write(to: archive, options: .withoutOverwriting)
            }
        }
        try saveAndVerify(table, at: backupURL)
    }

    private func clearRecovery() throws {
        if try hasFile(recoveryURL) {
            try FileManager.default.removeItem(at: recoveryURL)
        }
        ownsOverride = false
        previousNits = nil
        pendingNits = nil
        needsRefresh = false
        lastWrittenNits = -1
    }

    /// Retryable after a failed read, backup, or interrupted restoration.
    func prepare() throws {
        if prepared { return }
        guard device.isAvailable, state() != nil else { throw LightError("Cannot read the logo brightness range.") }
        _ = try readOn()
        if lease == nil { lease = try ControlLease(in: directory) }
        let live = try liveMapping()
        let baseline: Mapping
        if isOriginal(live) {
            if needsRefresh { try refresh() }
            baseline = live
        } else {
            let recorded = try hasFile(recoveryURL)
            let source = recorded ? recoveryURL : backupURL
            guard try hasFile(source) else { throw LightError("Missing the saved logo table. The override was left unchanged.") }
            let data = try Data(contentsOf: source)
            // Version 1.0 made XML backups without an ownership record. Once
            // migrated to binary we never adopt an unmarked two-row table again.
            guard let saved = decode(data), recorded || data.starts(with: Data("<?xml".utf8)) else {
                throw LightError("Cannot identify a safe backup for the active logo override.")
            }
            if !recorded { try saveAndVerify(saved, at: recoveryURL) }
            try restoreMapping(saved)
            baseline = try liveMapping()
            guard isOriginal(baseline) else { throw LightError("Could not confirm recovery. Retry.") }
        }
        try saveBaseline(baseline)
        try clearRecovery()
        original = baseline
        prepared = true
    }

    // MARK: Checked writes

    private func writeMapping(_ table: Mapping) throws {
        guard device.setProperty(table, mappingKey) else {
            throw LightError("macOS rejected the logo brightness change. Retry.")
        }
        needsRefresh = true
        guard try liveMapping() == table else {
            throw LightError("macOS did not confirm the logo brightness change. Retry.")
        }
        try refresh()
    }

    private func refresh() throws {
        guard device.refreshDisplay() else {
            throw LightError("Could not refresh the built-in display. Open the lid and retry.")
        }
        needsRefresh = false
    }

    func setNits(_ nits: Double) throws {
        guard prepared, let baseline = original, nits.isFinite, let range = state() else {
            throw LightError("Cannot set brightness until the logo and its backup are ready.")
        }
        let live = try liveMapping()
        if isOriginal(live), live != baseline {
            try saveBaseline(live)
            original = live
            ownsOverride = false
        }
        if !ownsOverride {
            guard try hasFile(backupURL), let saved = decode(try Data(contentsOf: backupURL)), saved == original else {
                throw LightError("The logo backup changed. Reopen Lidlight to verify it.")
            }
            try saveAndVerify(saved, at: recoveryURL)
            guard try liveMapping() == live else {
                throw LightError("The logo table changed during backup. Retry.")
            }
            ownsOverride = true
        }
        let value = Float(min(range.maxNits, max(range.minNits, nits)))
        let n = NSNumber(value: value)
        previousNits = isFlat(live) ? live[0][1].doubleValue : nil
        pendingNits = Double(value)
        try writeMapping([[0, n], [NSNumber(value: Float.greatestFiniteMagnitude), n]])
        lastWrittenNits = Double(value)
        previousNits = nil
        pendingNits = nil
    }

    func setOn(_ on: Bool) throws {
        guard prepared else { throw LightError("The logo controls are not ready. Retry.") }
        if try readOn() == on { return }
        guard device.setProperty(NSNumber(value: on ? 2 : 0), modeKey), try readOn() == on else {
            throw LightError("macOS did not confirm the logo switch change. Retry.")
        }
    }

    private func restoreMapping(_ saved: Mapping) throws {
        let live = try liveMapping()
        if isFlat(live) {
            try writeMapping(saved)
        } else if live == saved, needsRefresh {
            // A previous restore may have committed the mapping but failed its refresh.
            try refresh()
        }
        // If a different valid table appeared, it belongs to macOS. Never replace it.
    }

    func restoreAppleBehaviour(turnOn: Bool) throws {
        guard prepared else { return }
        if ownsOverride, let original {
            try restoreMapping(original)
            try clearRecovery()
        }
        if turnOn { try setOn(true) }
    }
}

@MainActor
private final class CoreBrightnessDevice: LogoDevice {
    private typealias CopyFn = @convention(c) (AnyObject, Selector, NSString) -> Unmanaged<AnyObject>?
    private typealias SetFn = @convention(c) (AnyObject, Selector, AnyObject, NSString) -> Bool
    private typealias GetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private let client: AnyObject?
    private var copyImp: CopyFn?
    private var setImp: SetFn?
    private var getBrightness: GetBrightnessFn?
    private var setBrightness: SetBrightnessFn?

    var isAvailable: Bool { client != nil && copyImp != nil && setImp != nil }

    init() {
        dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
        if let ds = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW) {
            if let g = dlsym(ds, "DisplayServicesGetBrightness") { getBrightness = unsafeBitCast(g, to: GetBrightnessFn.self) }
            if let s = dlsym(ds, "DisplayServicesSetBrightness") { setBrightness = unsafeBitCast(s, to: SetBrightnessFn.self) }
        }
        guard let cls = NSClassFromString("BrightnessSystemClient") as? NSObject.Type else { client = nil; return }
        let c = cls.init()
        client = c
        let copySel = NSSelectorFromString("copyPropertyForKey:")
        let setSel = NSSelectorFromString("setProperty:forKey:")
        // Fail closed if a future private framework changes the arm64 ABI.
        if let m = class_getInstanceMethod(cls, copySel), let encoding = method_getTypeEncoding(m),
           String(cString: encoding) == "@24@0:8@16" {
            copyImp = unsafeBitCast(method_getImplementation(m), to: CopyFn.self)
        }
        if let m = class_getInstanceMethod(cls, setSel), let encoding = method_getTypeEncoding(m),
           String(cString: encoding) == "B32@0:8@16@24" {
            setImp = unsafeBitCast(method_getImplementation(m), to: SetFn.self)
        }
    }

    func copyProperty(_ key: String) -> Any? {
        guard let client, let copyImp else { return nil }
        return copyImp(client, NSSelectorFromString("copyPropertyForKey:"), key as NSString)?.takeRetainedValue()
    }

    func setProperty(_ value: Any, _ key: String) -> Bool {
        guard let client, let setImp else { return false }
        return setImp(client, NSSelectorFromString("setProperty:forKey:"), value as AnyObject, key as NSString)
    }

    /// Only re-send an unchanged, valid brightness to the built-in panel.
    func refreshDisplay() -> Bool {
        guard let getBrightness, let setBrightness else { return false }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success,
              let display = ids.prefix(Int(count)).first(where: { CGDisplayIsBuiltin($0) != 0 }) else { return false }
        var b: Float = 0
        guard getBrightness(display, &b) == 0, (0...1).contains(b) else { return false }
        return setBrightness(display, b) == 0
    }
}
