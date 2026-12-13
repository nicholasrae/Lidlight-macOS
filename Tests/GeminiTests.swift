import Foundation

/// Execute only hooks generated from these fixtures. Never launch a client,
/// inspect its installed settings, or pass the real HOME to a command.
@main
enum GeminiTests {
    struct Failure: Error { let message: String }
    typealias Object = [String: Any]

    static func check(_ test: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !test() { throw Failure(message: message) }
    }

    static func run(_ command: String, input: Data, home: URL, response: String) throws {
        let process = Process()
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.environment = ["HOME": home.path]
        process.currentDirectoryURL = home
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        try stdin.fileHandleForWriting.write(contentsOf: input)
        try stdin.fileHandleForWriting.close()
        process.waitUntilExit()
        try check(process.terminationStatus == 0, "The hook failed its caller")
        try check(try stderr.fileHandleForReading.readToEnd()?.isEmpty != false, "Event details leaked to stderr")
        try check(try stdout.fileHandleForReading.readToEnd() == Data((response + "\n").utf8), "Unexpected hook reply")
    }

    static func main() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("Gemini fixture \(UUID())")
        try fm.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: home) }
        let id = UUID().uuidString
        let path = home.appendingPathComponent("Library/Application Support/Lidlight/agent-sessions/\(id)")
        let digest = "2c1743a391305fbf367df8e4f069f9f9" // MD5 of alpha, matching the other providers
        let state = path.appendingPathComponent("\(digest).state")
        let app = GeminiHooks.definition(id: id)
        let cli = GeminiHooks.cliEvents(id: id)
        try check(GeminiHooks.definition(id: "../bad").isEmpty && GeminiHooks.cliEvents(id: "../bad").isEmpty, "Invalid install ID")
        try check(JSONSerialization.isValidJSONObject(app) && JSONSerialization.isValidJSONObject(cli), "Not JSON")
        try check(Set(app.keys) == ["SessionStart", "PreInvocation", "PreToolUse", "PostToolUse", "Stop"], "Unexpected App events")
        try check(Set(cli.keys) == ["SessionStart", "BeforeAgent", "BeforeTool", "AfterTool", "Notification", "AfterAgent", "SessionEnd"], "Unexpected CLI events")

        func command(_ name: String, legacy: Bool = false, matcher: String? = nil) throws -> String {
            let groups = legacy ? cli[name] : app[name] as? [Object]
            guard let group = groups?.first, groups?.count == 1 else { throw Failure(message: name) }
            let nested = legacy || matcher != nil
            let handler = nested ? (group["hooks"] as? [Object])?.first : group
            guard group["matcher"] as? String == matcher, handler?["type"] as? String == "command",
                  handler?["timeout"] as? Int == (legacy ? 3000 : 3),
                  let command = handler?["command"] as? String, command.hasPrefix("lid=\(id);") else {
                throw Failure(message: "Unexpected command schema for \(name)")
            }
            return command
        }

        func send(_ cmd: String, _ payload: Object, expected: String?, response: String = "{}") throws {
            var message = payload
            message["lastUserInput"] = "do not persist this $(touch leaked)"
            message["transcriptPath"] = "/private/path"
            try run(cmd, input: JSONSerialization.data(withJSONObject: message), home: home, response: response)
            if let expected {
                try check(try String(contentsOf: state, encoding: .utf8) == expected, "Unexpected state, wanted \(expected)")
                try check(try fm.contentsOfDirectory(atPath: path.path) == [state.lastPathComponent], "Leaked event data or temp files")
            } else {
                try check(!fm.fileExists(atPath: state.path), "Unexpected state after removal")
            }
        }

        let conversation = ["conversationId": "alpha"]
        let ask = try command("PreToolUse", matcher: "ask_question")
        let answer = try command("PostToolUse", matcher: "ask_question")
        let allow = #"{"decision":"allow"}"#
        let stop = try command("Stop")
        let passive = #"{"decision":"stop"}"#
        try run(ask, input: Data("bad json".utf8), home: home, response: allow)
        try run(stop, input: Data("null".utf8), home: home, response: passive)
        try send(ask, ["session_id": "alpha"], expected: nil, response: allow)
        try send(ask, ["conversationId": 42], expected: nil, response: allow)
        try check(!fm.fileExists(atPath: path.path), "Bad input created a directory")
        try send(command("SessionStart"), conversation, expected: "waiting")
        try send(command("PreInvocation"), conversation, expected: "working")
        try send(ask, conversation, expected: "needs", response: allow)
        try send(answer, conversation, expected: "working")
        try send(stop, ["conversationId": "alpha", "fullyIdle": true], expected: "waiting", response: passive)
        try send(stop, ["conversationId": "alpha", "fullyIdle": false], expected: "working", response: passive)
        try send(stop, conversation, expected: "waiting", response: passive)
        try fm.removeItem(at: state)
        let session = ["session_id": "alpha"]
        let notify = try command("Notification", legacy: true, matcher: "ToolPermission")
        try send(command("SessionStart", legacy: true), session, expected: "waiting")
        try send(command("BeforeAgent", legacy: true), session, expected: "working")
        try send(notify, ["session_id": "alpha", "notification_type": "General"], expected: "working")
        try send(notify, ["session_id": "alpha", "notification_type": "ToolPermission"], expected: "needs")
        try send(command("BeforeTool", legacy: true, matcher: "*"), session, expected: "working")
        try send(command("AfterTool", legacy: true, matcher: "*"), session, expected: "working")
        try send(command("AfterAgent", legacy: true), session, expected: "waiting")
        try send(command("SessionEnd", legacy: true), session, expected: nil)
        try check(!fm.fileExists(atPath: home.appendingPathComponent("leaked").path), "Input was evaluated by the shell")

        // Simulate an unwritable destination without changing any user permissions.
        try fm.removeItem(at: path)
        try Data("keep".utf8).write(to: path)
        let input = try JSONSerialization.data(withJSONObject: conversation)
        try run(ask, input: input, home: home, response: allow)
        try run(stop, input: input, home: home, response: passive)
        try check(try Data(contentsOf: path) == Data("keep".utf8), "Replaced a foreign file")
        print("Gemini passed: Antigravity and Gemini CLI schemas, passive replies, status transitions, bad input and failed writes")
    }
}
