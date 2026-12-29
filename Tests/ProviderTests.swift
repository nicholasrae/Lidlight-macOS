import Foundation

/// Round-trip the providers through the actual settings reader, installer and
/// state reader. Every client and every executed command gets a disposable HOME.
@main
enum ProviderTests {
    typealias Object = [String: Any]
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func check(_ ok: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !ok() { throw Failure(description: message) }
    }

    static func permissions(_ file: URL, _ mode: Int) throws {
        let bits = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        try check(bits?.intValue == mode, "Unexpected permissions on \(file.lastPathComponent)")
    }

    struct Fixture {
        let provider: AgentProvider
        let home: URL
        let file: URL
        let original: Data
        var backup: URL { file.appendingPathExtension("lidlight-backup") }

        init(_ provider: AgentProvider, root: URL) throws {
            self.provider = provider
            home = root.appendingPathComponent(provider.title, isDirectory: true)
            file = home.appendingPathComponent([.codex, .gemini].contains(provider) ? "hooks.json" : "settings.json")
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
            let variable = "LIDLIGHT_\(provider.rawValue.uppercased())_SETTINGS"
            guard setenv(variable, file.path, 1) == 0, AgentHooks.file(provider).path == file.path else {
                throw Failure(description: "Fixture isolation failed for \(provider)")
            }
            let foreign = ["type": "command", "command": "exit 97 # lidlight-hook"]
            let document: Object
            if provider == .gemini {
                document = ["custom": ["Stop": [foreign]]]
            } else {
                let event = provider == .geminiCLI ? "Notification" : "Stop"
                document = ["hooks": [event: [["hooks": [foreign]]]], "description": "Keep me"]
            }
            original = try JSONSerialization.data(withJSONObject: document)
            try original.write(to: file)
        }

        func connect() throws {
            try check(AgentHooks.link(provider) == .off, "\(provider) misidentified a foreign hook")
            let before = try Data(contentsOf: file)
            try AgentHooks.connect(provider)
            try check(AgentHooks.link(provider) == .installed, "\(provider) installation wasn't recognized")
            try check(AgentHooks.readState(provider) == nil, "\(provider) reused a previous installation")
            let installed = try Data(contentsOf: file)
            try AgentHooks.connect(provider)
            try check(try Data(contentsOf: file) == installed, "\(provider) duplicate connection")
            try check(try Data(contentsOf: backup) == before, "\(provider) lost original backup")
            try permissions(file, 0o600)
            try permissions(backup, 0o600)
        }

        func disconnect() throws {
            let installed = try Data(contentsOf: file)
            try AgentHooks.disconnect(provider)
            try check(AgentHooks.link(provider) == .off && AgentHooks.readState(provider) == nil,
                      "\(provider) still active after disconnect")
            try check(try Data(contentsOf: backup) == installed, "\(provider) lost pre-disconnect backup")
            try permissions(file, 0o600)
            try permissions(backup, 0o600)
            let restored = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? NSDictionary
            try check(try restored == JSONSerialization.jsonObject(with: original) as? NSDictionary,
                      "\(provider) changed unrelated hooks or settings")
        }

        func command(_ event: String) throws -> String {
            guard let id = try AgentHooks.Settings(provider).installation,
                  let doc = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? Object,
                  let entries = doc[provider == .gemini ? "lidlight-" + id : "hooks"] as? Object,
                  let groups = entries[event] as? [Object] else {
                throw Failure(description: "Missing \(provider) event \(event)")
            }
            let owned = groups.flatMap { $0["hooks"] as? [Object] ?? [$0] }.filter {
                ($0["command"] as? String)?.hasPrefix("lid=\(id);") == true
            }
            guard owned.count == 1, let cmd = owned[0]["command"] as? String, owned[0]["type"] as? String == "command" else {
                throw Failure(description: "Not exactly one newly generated \(provider) hook for \(event)")
            }
            if provider == .codex { try check(owned[0]["timeout"] as? Int == 2, "Codex timeout") }
            return cmd
        }

        func emit(_ event: String, _ session: String, _ expected: AgentState?, using old: String? = nil) throws {
            let command = try old ?? self.command(event)
            let task = Process()
            let input = Pipe(), output = Pipe(), errors = Pipe()
            task.executableURL = URL(fileURLWithPath: "/bin/sh")
            task.arguments = ["-c", command]
            task.environment = ["HOME": home.path]
            task.currentDirectoryURL = home
            task.standardInput = input
            task.standardOutput = output
            task.standardError = errors
            let payload = [provider == .gemini ? "conversationId" : "session_id": session,
                           "notification_type": "ToolPermission", "hook_event_name": event,
                           "prompt": "synthetic private body", "tool_input": "unrelated input"]
            try task.run()
            try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: payload))
            try input.fileHandleForWriting.close()
            task.waitUntilExit()
            let reply: String
            switch (provider, event) {
            case (.gemini, "PreToolUse"): reply = "{\"decision\":\"allow\"}\n"
            case (.gemini, "Stop"): reply = "{\"decision\":\"stop\"}\n"
            case (.gemini, _), (.geminiCLI, _): reply = "{}\n"
            default: reply = ""
            }
            let out = try output.fileHandleForReading.readToEnd() ?? Data()
            let err = try errors.fileHandleForReading.readToEnd() ?? Data()
            try check(task.terminationStatus == 0 && err.isEmpty && out == Data(reply.utf8),
                      "\(provider) \(event) returned an unexpected response")
            try check(AgentHooks.readState(provider)?.0 == expected, "\(provider) wrong state after \(event)")
        }

        func verifyFiles(count: Int) throws {
            let dir = home.appendingPathComponent("Library/Application Support/Lidlight/agent-sessions")
            let files = try FileManager.default.subpathsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".state") }
            try check(files.count == count, "\(provider) wrong number of sessions")
            for path in files {
                let state = dir.appendingPathComponent(path)
                try permissions(state, 0o600)
                try permissions(state.deletingLastPathComponent(), 0o700)
                let word = try String(contentsOf: state, encoding: .utf8)
                try check(["waiting", "working", "needs"].contains(word) && !path.contains("session-"),
                          "\(provider) persisted the payload or session name")
            }
        }
    }

    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("Lidlight providers \(UUID())", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let claude = try Fixture(.claude, root: root)
        let codex = try Fixture(.codex, root: root)
        let app = try Fixture(.gemini, root: root)
        let cli = try Fixture(.geminiCLI, root: root)
        for fx in [claude, codex, app, cli] { try fx.connect() }
        let codexConfig = try JSONSerialization.jsonObject(with: Data(contentsOf: codex.file)) as? Object
        let eventGroups = codexConfig?["hooks"] as? [String: [Object]]
        try check(eventGroups?.count == AgentHooks.codexHookCount && AgentHooks.codexHookCount == 6,
                  "Codex connection must disclose all six installed hook events")

        let a = "session-A", b = "session-B"
        try claude.emit("UserPromptSubmit", a, .working)
        try codex.emit("PreModelRequest", a, .working)
        try codex.emit("PermissionRequest", a, .needs)
        try codex.emit("PreModelRequest", b, .needs)
        try codex.emit("PostToolUse", a, .working)
        try codex.emit("Interrupt", a, .working)
        try codex.emit("Stop", b, .waiting)
        try codex.emit("SessionEnd", b, .waiting)
        try codex.emit("SessionEnd", a, nil)
        try codex.emit("PermissionRequest", a, .needs)
        try codex.verifyFiles(count: 1)

        try app.emit("PreInvocation", a, .working)
        try app.emit("PreToolUse", b, .needs)
        try app.emit("Stop", a, .needs)
        try app.emit("PostToolUse", b, .working)
        try app.verifyFiles(count: 2)
        try cli.emit("BeforeAgent", a, .working)
        try cli.emit("Notification", b, .needs)
        try cli.emit("AfterAgent", a, .needs)
        try cli.emit("AfterTool", b, .working)
        try cli.emit("SessionEnd", b, .waiting)
        try cli.verifyFiles(count: 1)

        let previous = try codex.command("PermissionRequest")
        try codex.disconnect()
        try check(AgentHooks.readState(.gemini)?.0 == .working && AgentHooks.readState(.geminiCLI)?.0 == .waiting,
                  "Disconnecting Codex affected Gemini")
        try codex.connect()
        try codex.emit("PermissionRequest", a, nil, using: previous)
        try codex.emit("PreModelRequest", a, .working)
        try app.disconnect()
        try check(AgentHooks.readState(.geminiCLI)?.0 == .waiting, "Disconnecting Gemini affected Gemini CLI")
        try cli.disconnect()
        try check(AgentHooks.readState(.codex)?.0 == .working, "Disconnecting Gemini CLI affected Codex")
        try codex.disconnect()
        try check(AgentHooks.readState(.claude)?.0 == .working, "Provider disconnect affected Claude")
        try claude.disconnect()
        print("Providers passed: isolated settings, passive replies, concurrent sessions, private state, backups and independent disconnects")
    }
}
