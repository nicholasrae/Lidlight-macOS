import Darwin
import Foundation

/// Exercise the local heartbeat reader with a disposable home, never Grok Bot.
@main
enum GrokTests {
    static func main() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("Lidlight Grok \(UUID())", isDirectory: true)
        let directory = home.appendingPathComponent(".grokbot", isDirectory: true)
        let file = directory.appendingPathComponent("local-exec-daemon.json")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func read(_ age: TimeInterval = 0) -> (AgentState, Date)? {
            GrokBot.read(home: home, now: now.addingTimeInterval(age))
        }

        try fm.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: home) }
        precondition(read() == nil)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        let busy = Data(#"{"servingAt":1800000000000,"inflightCount":2,"future":{"any":true}}"#.utf8)
        let other = directory.appendingPathComponent("other.json")
        try busy.write(to: other)
        precondition(read() == nil)
        try busy.write(to: file)
        let result = read()
        precondition(result?.0 == .working && result?.1 == now)
        precondition(read(8)?.0 == .working && read(8.1) == nil)
        precondition(read(-2)?.0 == .working && read(-2.1) == nil)
        let after = try Data(contentsOf: file)
        precondition(after == busy)
        try Data(#"{"inflightCount":0,"servingAt":1799999999625}"#.utf8).write(to: file)
        let idle = read()
        precondition(idle?.0 == .waiting && idle?.1 == now.addingTimeInterval(-0.375))

        for bad in [
            "", "[]", "{}", "{", "invalid",
            #"{"servingAt":1800000000000}"#,
            #"{"inflightCount":1}"#,
            #"{"inflightCount":true,"servingAt":1800000000000}"#,
            #"{"inflightCount":"1","servingAt":1800000000000}"#,
            #"{"inflightCount":1.5,"servingAt":1800000000000}"#,
            #"{"inflightCount":-1,"servingAt":1800000000000}"#,
            #"{"inflightCount":0,"servingAt":"1800000000000"}"#,
            #"{"inflightCount":1,"servingAt":1800000000}"#,
            #"{"inflightCount":1,"servingAt":-1}"#
        ] {
            try Data(bad.utf8).write(to: file)
            precondition(read() == nil)
        }
        try (busy + Data(repeating: 32, count: 4096)).write(to: file)
        precondition(read() == nil)
        try fm.removeItem(at: file)
        try fm.createSymbolicLink(at: file, withDestinationURL: other)
        precondition(read() == nil)
        try fm.removeItem(at: file)
        try fm.linkItem(at: other, to: file)
        precondition(read() == nil)
        try fm.removeItem(at: file)
        try fm.createDirectory(at: file, withIntermediateDirectories: false)
        precondition(read() == nil)
        try fm.removeItem(at: file)
        precondition(mkfifo(file.path, 0o600) == 0)
        precondition(read() == nil)
        try fm.removeItem(at: file)
        try busy.write(to: file)
        let moved = home.appendingPathComponent("moved", isDirectory: true)
        try fm.moveItem(at: directory, to: moved)
        try fm.createSymbolicLink(at: directory, withDestinationURL: moved)
        precondition(read() == nil)
        print("Grok Bot tests passed: local activity, heartbeat expiry, malformed data, bounded reads and links.")
    }
}
