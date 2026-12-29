import Foundation

/// Standalone, no live CoreBrightness calls or writes outside a temporary directory.
@main @MainActor
struct LogoTests {
    typealias Table = [[NSNumber]]
    static let original: Table = [[0, 0], [0.1, 12.5], [100, 150], [NSNumber(value: Float.greatestFiniteMagnitude), 1000]]
    static let newer: Table = [[0, 0], [1, 18], [500, 800]]
    static let flat: Table = [[0, 40], [NSNumber(value: Float.greatestFiniteMagnitude), 40]]

    final class Device: LogoDevice {
        var isAvailable = true
        var stateReadable = true
        var table: Table? = original
        var mode: NSNumber? = 2
        var state: [String: Any] = ["AppliedNits": "27.0", "MinNitsRestriction": 12.5, "MaxNitsRestriction": 180]
        var reject = false
        var ignoreWrite = false
        var canRefresh = true
        var writes = 0
        func copyProperty(_ key: String) -> Any? {
            switch key {
            case "LEPWMState": return stateReadable ? state : nil
            case "LEPWMBrightnessNitsMapping": return table
            case "LEBacklightMode": return mode
            default: fatalError("Unexpected property")
            }
        }
        func setProperty(_ value: Any, _ key: String) -> Bool {
            writes += 1
            if reject { return false }
            if ignoreWrite { return true }
            switch key {
            case "LEPWMBrightnessNitsMapping": table = value as? Table
            case "LEBacklightMode": mode = value as? NSNumber
            default: fatalError("Unexpected property")
            }
            return true
        }
        func refreshDisplay() -> Bool { canRefresh }
    }

    static func expectError(_ block: () throws -> Void, line: UInt = #line) {
        do { try block(); fatalError("Missing expected error at line \(line)") }
        catch {}
    }

    static func fixture(_ run: (Device, URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("test-logo-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try run(Device(), dir)
    }

    static func backup(_ dir: URL) -> URL { dir.appendingPathComponent("apple-original-mapping.plist") }
    static func marker(_ dir: URL) -> URL { dir.appendingPathComponent("active-override.plist") }
    static func xml(_ table: Table) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: table, format: .xml, options: 0)
    }
    static func readTable(_ url: URL) throws -> Table? {
        try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? Table
    }

    static func main() throws {
        try fixture { dev, dir in
            let light = LogoLight(device: dev, directory: dir)
            dev.mode = 0
            expectError { try light.setOn(true) }
            try light.restoreAppleBehaviour(turnOn: true)
            for invalid: Table? in [nil, [[0, 1], [1, 1]], [[0], [1, 2], [2, 3]], [[0, 0], [1, 1], [1, 2]],
                                      [[0, 0], [1, NSNumber(value: Double.nan)], [2, 3]], [[0, 0], [1, true], [2, 3]]] {
                dev.table = invalid
                expectError { try light.prepare() }
                expectError { try light.setNits(40) }
                try light.restoreAppleBehaviour(turnOn: true)
            }
            precondition(dev.writes == 0)
            dev.table = original
            try light.prepare()
            try light.restoreAppleBehaviour(turnOn: false)
            precondition(dev.writes == 0 && !light.isOn)
            let snapshot = try readTable(backup(dir))
            precondition(snapshot == original)
        }
        print("PASS unsafe live tables, no writes before successful setup, setup retry")

        try fixture { dev, dir in
            let path = dir.appendingPathComponent("unusable")
            try Data().write(to: path)
            let light = LogoLight(device: dev, directory: path)
            expectError { try light.prepare() }
            expectError { try light.setNits(40) }
            precondition(dev.writes == 0)
        }
        try fixture { dev, dir in
            let light = LogoLight(device: dev, directory: dir)
            try Data("broken".utf8).write(to: backup(dir))
            try light.prepare()
            let saved = try readTable(backup(dir))
            precondition(saved == original)
            let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            precondition(files.contains { $0.hasPrefix("previous-mapping") })
            try xml(flat).write(to: backup(dir))
            expectError { try light.setNits(40) }
            precondition(dev.writes == 0)
        }
        print("PASS unusable storage, archived corrupt backup, changed backup refusal")

        try fixture { dev, dir in
            let light = LogoLight(device: dev, directory: dir)
            try light.prepare()
            try FileManager.default.createDirectory(at: marker(dir), withIntermediateDirectories: false)
            expectError { try light.setNits(40) }
            precondition(dev.writes == 0)
            try FileManager.default.removeItem(at: marker(dir))
            dev.reject = true
            expectError { try light.setNits(40) }
            precondition(light.lastWrittenNits == -1 && dev.table == original)
            dev.reject = false
            dev.ignoreWrite = true
            expectError { try light.setNits(40) }
            dev.ignoreWrite = false
            try light.setNits(40)
            precondition(dev.table == flat && light.lastWrittenNits == 40)
            let markerInode = try FileManager.default.attributesOfItem(atPath: marker(dir).path)[.systemFileNumber] as? NSNumber
            try light.setNits(1000)
            precondition(light.lastWrittenNits == 180 && light.state()?.appliedNits == 27)
            try light.setNits(-1)
            precondition(light.lastWrittenNits == 12.5)
            let after = try FileManager.default.attributesOfItem(atPath: marker(dir).path)[.systemFileNumber] as? NSNumber
            precondition(markerInode != nil && markerInode == after)
            dev.reject = true
            expectError { try light.restoreAppleBehaviour(turnOn: false) }
            precondition(FileManager.default.fileExists(atPath: marker(dir).path))
            dev.reject = false
            dev.canRefresh = false
            expectError { try light.restoreAppleBehaviour(turnOn: false) }
            dev.canRefresh = true
            try light.restoreAppleBehaviour(turnOn: false)
            precondition(dev.table == original && light.lastWrittenNits == -1)
            precondition(!FileManager.default.fileExists(atPath: marker(dir).path))
            let writes = dev.writes
            try light.restoreAppleBehaviour(turnOn: true)
            precondition(dev.writes == writes)
        }
        print("PASS ownership record, clamping, rejected and unconfirmed writes, failed refresh and restore retry")

        try fixture { dev, dir in
            var first: LogoLight? = LogoLight(device: dev, directory: dir)
            try first!.prepare()
            try first!.setNits(40)
            let next = LogoLight(device: dev, directory: dir)
            expectError { try next.prepare() }
            precondition(dev.table == flat)
            first = nil  // abrupt end without handback
            try Data().write(to: backup(dir))
            dev.reject = true
            expectError { try next.prepare() }
            let writes = dev.writes
            try next.restoreAppleBehaviour(turnOn: true)
            precondition(dev.writes == writes)
            dev.reject = false
            try next.prepare()
            let restored = try readTable(backup(dir))
            precondition(dev.table == original && restored == original)
        }
        print("PASS second instance refused, interrupted override recovered with damaged baseline")

        try fixture { dev, dir in
            // A crash left the flat table in place and its recovery marker on disk.
            dev.table = flat
            try xml(original).write(to: marker(dir))
            let light = LogoLight(device: dev, directory: dir)
            dev.stateReadable = false
            precondition(!light.isAvailable)
            expectError { try light.prepare() }
            let pending = try readTable(marker(dir))
            precondition(dev.writes == 0 && pending == original)
            dev.stateReadable = true
            precondition(light.isAvailable)
            try light.prepare()
            let baseline = try readTable(backup(dir))
            precondition(dev.table == original && baseline == original)
            precondition(!FileManager.default.fileExists(atPath: marker(dir).path))
            try light.setNits(40)
            try light.restoreAppleBehaviour(turnOn: false)
            precondition(dev.table == original && !FileManager.default.fileExists(atPath: marker(dir).path))
        }
        print("PASS transiently missing LEPWMState preserves pending recovery and restores the original table")

        try fixture { dev, dir in
            dev.table = flat
            let light = LogoLight(device: dev, directory: dir)
            expectError { try light.prepare() }
            try xml(flat).write(to: backup(dir))
            expectError { try light.prepare() }
            precondition(dev.writes == 0)
            try xml(original).write(to: backup(dir))
            try light.prepare()
            precondition(dev.table == original)
        }
        try fixture { dev, dir in
            var first: LogoLight? = LogoLight(device: dev, directory: dir)
            try first!.prepare()
            first = nil
            dev.table = flat
            let next = LogoLight(device: dev, directory: dir)
            expectError { try next.prepare() }
            precondition(dev.writes == 0)
        }
        print("PASS legacy recovery and unmarked modern override refusal")

        try fixture { dev, dir in
            dev.table = newer
            try xml(original).write(to: backup(dir))
            let light = LogoLight(device: dev, directory: dir)
            try light.prepare()
            try light.restoreAppleBehaviour(turnOn: true)
            precondition(dev.writes == 0 && dev.table == newer)
            try light.setNits(40)
            try light.restoreAppleBehaviour(turnOn: false)
            precondition(dev.table == newer)
            try light.setNits(40)
            dev.table = original
            let writes = dev.writes
            try light.restoreAppleBehaviour(turnOn: false)
            precondition(dev.writes == writes && dev.table == original)
            try light.setNits(60)
            try light.restoreAppleBehaviour(turnOn: false)
            precondition(dev.table == original)
        }
        print("PASS stale backup and external table reset preserved")

        try fixture { dev, dir in
            let light = LogoLight(device: dev, directory: dir)
            try light.prepare()
            dev.canRefresh = false
            expectError { try light.setNits(40) }
            dev.canRefresh = true
            dev.reject = true
            expectError { try light.setNits(41) }
            dev.reject = false
            try light.restoreAppleBehaviour(turnOn: false)
            precondition(dev.table == original)
            try light.setNits(40)
            dev.table = [[0, 52], [NSNumber(value: Float.greatestFiniteMagnitude), 52]]
            let writes = dev.writes
            expectError { try light.setNits(45) }
            expectError { try light.restoreAppleBehaviour(turnOn: false) }
            precondition(dev.writes == writes)
        }
        print("PASS failed refresh followed by a rejected write, external override refused")

        try fixture { dev, dir in
            let light = LogoLight(device: dev, directory: dir)
            dev.mode = nil
            expectError { try light.prepare() }
            dev.mode = 2
            try light.prepare()
            expectError { try light.setNits(.nan) }
            dev.state["MaxNitsRestriction"] = 10
            expectError { try light.setNits(40) }
            precondition(dev.writes == 0 && light.state() == nil)
            dev.ignoreWrite = true
            expectError { try light.setOn(false) }
            dev.ignoreWrite = false
            try light.setOn(false)
            try light.restoreAppleBehaviour(turnOn: false)
            precondition(!light.isOn)
            try light.restoreAppleBehaviour(turnOn: true)
            precondition(light.isOn)
        }
        print("PASS invalid inputs and verified on/off handling")
    }
}
