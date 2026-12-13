import Foundation

/// Runs only against a temporary settings file and directory. The hook commands
/// executed here come from connect() in this fixture, never the user's settings.
@main
enum AgentTests {
    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ message: String) { description = message }
    }

    private static func check(_ condition: @autoclosure () throws -> Bool, _ detail: String) throws {
        if try !condition() { throw Failure(detail) }
    }

    private static func mustFail(_ operation: () throws -> Void) throws {
        do { try operation() }
        catch { return }
        throw Failure("Expected a refused edit")
    }

    private static func event(_ name: String) throws -> (command: String, matcher: String?) {
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: AgentHooks.settingsURL)) as? [String: Any]
        guard let hooks = root?["hooks"] as? [String: [[String: Any]]],
              let group = hooks[name]?.last, let list = group["hooks"] as? [[String: String]],
              let command = list.first?["command"], command.hasPrefix("lid=") else {
            throw Failure("Missing generated command for \(name)")
        }
        return (command, group["matcher"] as? String)
    }

    private static func send(_ command: String, session: String?, home: URL) throws {
        var payload = ["prompt": "private sample", "transcript_path": "/private/example"]
        payload["session_id"] = session
        let input = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.standardInput = input
        process.environment = ["HOME": home.path]
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: payload))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        try check(process.terminationStatus == 0, "Hook command failed")
    }

    static func main() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("Lidlight agents \(UUID())", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: home) }
        let file = home.appendingPathComponent("settings.json")
        let backup = home.appendingPathComponent("settings.json.lidlight-backup")
        guard setenv("LIDLIGHT_CLAUDE_SETTINGS", file.path, 1) == 0, file.path == AgentHooks.settingsURL.path else {
            throw Failure("Fixture isolation failed")
        }

        try AgentHooks.disconnect()
        try check(!fm.fileExists(atPath: file.path), "Disconnect created missing settings")
        try AgentHooks.connect()
        try check(AgentHooks.isConnected() && !AgentHooks.needsUpgrade, "Missing settings did not initialize")
        try AgentHooks.disconnect()

        for bad in ["", "invalid JSON", "[]", #"{"hooks":null}"#, #"{"hooks":{"Stop":{}}}"#,
                    #"{"hooks":{"Stop":[{"hooks":{"important":1}}]}}"#] {
            try Data(bad.utf8).write(to: file)
            try mustFail { try AgentHooks.connect() }
            try mustFail { try AgentHooks.disconnect() }
            try check(try Data(contentsOf: file) == Data(bad.utf8), "Changed malformed settings")
        }
        let target = home.appendingPathComponent("dotfiles")
        try Data("{}".utf8).write(to: target)
        try fm.removeItem(at: file)
        try fm.createSymbolicLink(at: file, withDestinationURL: target)
        try mustFail { try AgentHooks.connect() }
        try check(try fm.destinationOfSymbolicLink(atPath: file.path) == target.path, "Replaced symlink")
        try fm.removeItem(at: file)
        try fm.removeItem(at: backup)
        try fm.createSymbolicLink(at: backup, withDestinationURL: target)
        try Data("{}".utf8).write(to: file)
        try mustFail { try AgentHooks.connect() }
        try check(try Data(contentsOf: target) == Data("{}".utf8), "Followed backup link")
        try fm.removeItem(at: backup)

        let stale = try AgentHooks.Settings()
        let foreign = Data(#"{"note":"keep # lidlight-hook","hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo '# lidlight-hook'"}]}],"Other":[]}}"#.utf8)
        try foreign.write(to: file)
        try mustFail { try stale.save() }
        try check(!AgentHooks.isConnected() && !AgentHooks.needsUpgrade, "False marker match")
        try AgentHooks.disconnect()
        try check(try Data(contentsOf: file) == foreign, "Overwrote an outside edit")
        try AgentHooks.connect()
        let installed = try Data(contentsOf: file)
        try check(try Data(contentsOf: backup) == foreign, "Backup missed original settings")
        for path in [file, backup] {
            let permissions = try fm.attributesOfItem(atPath: path.path)[.posixPermissions] as? NSNumber
            try check(permissions?.intValue == 0o600, "Settings or backup permissions are too broad")
        }
        try AgentHooks.connect()
        try check(try Data(contentsOf: file) == installed, "Duplicate connection or unnecessary reinstall")
        try AgentHooks.disconnect()
        try check(try Data(contentsOf: backup) == installed, "Backup not refreshed")
        try check(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? NSDictionary ==
                     JSONSerialization.jsonObject(with: foreign) as? NSDictionary, "Lost foreign settings")

        let support = home.appendingPathComponent("Library/Application Support/Lidlight")
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        try Data("needs".utf8).write(to: support.appendingPathComponent("agent-state"))
        let legacy = #"mkdir -p "$HOME/Library/Application Support/Lidlight" && printf needs > "$HOME/Library/Application Support/Lidlight/agent-state" # lidlight-hook"#
        let old = ["hooks": ["Notification": [["hooks": [["type": "command", "command": legacy]]]]]]
        try JSONSerialization.data(withJSONObject: old).write(to: file)
        try check(AgentHooks.isConnected() && AgentHooks.needsUpgrade, "Legacy installation not recognized")
        try check(AgentHooks.readState() == nil, "Read a legacy alert")
        try AgentHooks.connect()
        try check(AgentHooks.isConnected() && !AgentHooks.needsUpgrade, "Upgrade failed")
        try check(AgentHooks.readState() == nil, "Stale legacy state after upgrade")
        try check(try !String(contentsOf: file, encoding: .utf8).contains("/agent-state"), "Legacy command remains")
        var incomplete = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: [String: Any]]
        incomplete?["hooks"]?.removeValue(forKey: "Stop")
        try JSONSerialization.data(withJSONObject: incomplete ?? [:]).write(to: file)
        try check(AgentHooks.isConnected() && AgentHooks.needsUpgrade, "Incomplete installation went unnoticed")
        try AgentHooks.connect()
        try check(AgentHooks.isConnected() && !AgentHooks.needsUpgrade, "Incomplete installation not repaired")
        let notify = try event("Notification")
        try check(notify.matcher == "permission_prompt|agent_needs_input|elicitation_dialog|elicitation_url_dialog", "Unexpected notification filter")
        try check(try event("PreToolUse").matcher == "*", "Missing tool hook")
        try send(notify.command, session: nil, home: home)
        try check(AgentHooks.readState() == nil, "Missing session created an alert")
        try send(try event("SessionStart").command, session: "alpha", home: home)
        try check(AgentHooks.readState()?.0 == .waiting, "SessionStart")
        try send(notify.command, session: "alpha", home: home)
        try send(try event("UserPromptSubmit").command, session: "beta", home: home)
        try send(try event("Stop").command, session: "gamma", home: home)
        try check(AgentHooks.readState()?.0 == .needs, "Another session hid an alert")
        try send(try event("SessionEnd").command, session: "alpha", home: home)
        try check(AgentHooks.readState()?.0 == .working, "Another session hid work")
        try send(try event("Stop").command, session: "beta", home: home)
        try check(AgentHooks.readState()?.0 == .waiting, "Stop did not clear busy state")
        try send(notify.command, session: "beta", home: home)
        let paths = try fm.subpathsOfDirectory(atPath: support.path).filter { $0.hasSuffix(".state") }
        try check(paths.count == 2, "Wrong session files after SessionEnd")
        for path in paths {
            let stateFile = support.appendingPathComponent(path)
            let word = try String(contentsOf: stateFile, encoding: .utf8)
            try check(["waiting", "needs"].contains(word) && !path.contains("beta"), "Unexpected session metadata")
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -901)], ofItemAtPath: stateFile.path)
        }
        try check(AgentHooks.readState() == nil, "Stale alert survived expiration")
        try send(notify.command, session: "beta", home: home)
        try AgentHooks.disconnect()
        try check(!AgentHooks.isConnected() && AgentHooks.readState() == nil, "Disconnected state leaked")
        try AgentHooks.connect()
        try send(notify.command, session: "beta", home: home)
        try check(AgentHooks.readState() == nil, "Old installation changed the new one")
        try send(try event("PostToolUse").command, session: "new", home: home)
        try check(AgentHooks.readState()?.0 == .working, "New session state missing")
        print("Agents passed: safe settings edits, backups, migration, filtering, concurrent sessions, expiration, reconnect")
    }
}
