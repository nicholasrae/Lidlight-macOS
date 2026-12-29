import Darwin
import Foundation

enum AgentState: String {
    case unknown, waiting, working, needs

    var priority: Int {
        switch self {
        case .unknown: 0
        case .waiting: 1
        case .working: 2
        case .needs: 3
        }
    }
}

enum AgentProvider: String, CaseIterable, Identifiable {
    case claude, codex, gemini, grokBot, geminiCLI
    var id: Self { self }
    var title: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .gemini: "Gemini"
        case .geminiCLI: "Gemini CLI"
        case .grokBot: "Grok Bot"
        }
    }

    var setupHint: String {
        switch self {
        case .claude: "Start a new Claude Code session."
        case .codex: "Review Lidlight in Codex Settings → Hooks or use /hooks in the CLI. Start a new local session."
        case .gemini: "Start a new Antigravity app or agy session."
        case .geminiCLI: "Start a new Gemini CLI session."
        case .grokBot: "Local tools only. Cloud work and approval requests aren’t visible."
        }
    }
}

enum AgentLink: Equatable { case off, installed, update, disabled, unreadable }

enum AgentHooks {
    private static let marker = "# lidlight-hook"
    private static let support = "Library/Application Support/Lidlight"
    private static let sessions = "\(support)/agent-sessions"

    // Each test override uses the enclosing directory as its isolated HOME.
    private static func override(_ provider: AgentProvider) -> URL? {
        let key = "LIDLIGHT_\(provider.rawValue.uppercased())_SETTINGS"
        guard let path = ProcessInfo.processInfo.environment[key], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path)
    }

    static var settingsURL: URL { file(.claude) }
    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    static func file(_ provider: AgentProvider) -> URL {
        if let alternate = override(provider) { return alternate }
        switch provider {
        case .claude: return home.appendingPathComponent(".claude/settings.json")
        case .codex:
            if let custom = ProcessInfo.processInfo.environment["CODEX_HOME"], custom.hasPrefix("/") {
                return URL(fileURLWithPath: custom).appendingPathComponent("hooks.json")
            }
            return home.appendingPathComponent(".codex/hooks.json")
        case .gemini: return home.appendingPathComponent(".gemini/config/hooks.json")
        case .geminiCLI: return home.appendingPathComponent(".gemini/settings.json")
        case .grokBot: return home.appendingPathComponent(".grokbot/local-exec-daemon.json")
        }
    }

    private struct Event {
        let name: String
        let state: AgentState
        let matcher: String?

        init(_ name: String, _ state: AgentState, _ matcher: String? = nil) {
            self.name = name
            self.state = state
            self.matcher = matcher
        }

        var legacyCommand: String {
            let dir = "$HOME/\(support)"
            return "mkdir -p \"\(dir)\" && printf \(state.rawValue) > \"\(dir)/agent-state\" \(marker)"
        }

        // plutil reads the hook JSON on stdin. Only a session identifier digest
        // and one fixed word reach disk. Atomic replacement avoids partial reads.
        func command(id: String, passive: Bool) -> String {
            let action = name == "SessionEnd"
                ? #"/bin/rm -f "$file""#
                : #"/bin/mkdir -p "$dir" && tmp=$(/usr/bin/mktemp "$dir/.tmp.XXXXXXXX") && printf \#(state.rawValue) > "$tmp" && /bin/mv -f "$tmp" "$file""#
            let write = passive ? "(\(action)) >/dev/null 2>&1 || :" : action
            return """
            lid=\(id); umask 077; dir="$HOME/\(sessions)/$lid"; \
            sid=$(/usr/bin/plutil -extract session_id raw -expect string -o - - 2>/dev/null) || exit 0; \
            [ -n "$sid" ] || exit 0; key=$(printf %s "$sid" | /sbin/md5 -q) || exit 0; \
            file="$dir/$key.state"; \(write) \(marker)
            """
        }
    }

    private static let claudeEvents: [Event] = [
        Event("SessionStart", .waiting),
        Event("UserPromptSubmit", .working),
        Event("PreToolUse", .working, "*"),
        Event("PostToolUse", .working, "*"),
        Event("Notification", .needs, "permission_prompt|agent_needs_input|elicitation_dialog|elicitation_url_dialog"),
        Event("Stop", .waiting),
        Event("SessionEnd", .waiting)
    ]

    // PermissionRequest is observational. Empty stdout makes no approval
    // decision. PostToolUse clears the request when execution resumes.
    private static let codexEvents: [Event] = [
        Event("PreModelRequest", .working),
        Event("PermissionRequest", .needs),
        Event("PostToolUse", .working),
        Event("Stop", .waiting),
        Event("Interrupt", .waiting),
        Event("SessionEnd", .waiting)
    ]

    static var codexHookCount: Int { codexEvents.count }

    private typealias Groups = [String: [[String: Any]]]
    private static func definitions(_ source: AgentProvider, id: String) -> Groups {
        if source == .geminiCLI { return GeminiHooks.cliEvents(id: id) }
        let events = source == .codex ? codexEvents : claudeEvents
        var result: Groups = [:]
        for event in events {
            var handler: [String: Any] = ["type": "command", "command": event.command(id: id, passive: source == .codex)]
            if source == .codex { handler["timeout"] = 2 }
            var group: [String: Any] = ["hooks": [handler]]
            if let matcher = event.matcher { group["matcher"] = matcher }
            result[event.name] = [group]
        }
        return result
    }

    static func link(_ source: AgentProvider) -> AgentLink {
        if source == .grokBot { return UserDefaults.standard.bool(forKey: "grokBotEnabled") ? .installed : .off }
        guard let settings = try? Settings(source) else { return .unreadable }
        guard settings.hasHooks else { return .off }
        if settings.disabled { return .disabled }
        return settings.installation == nil ? .update : .installed
    }

    static func isConnected() -> Bool { (try? Settings().hasHooks) == true }
    static var needsUpgrade: Bool { link(.claude) == .update }

    static func connect(_ source: AgentProvider = .claude) throws {
        if source == .grokBot { UserDefaults.standard.set(true, forKey: "grokBotEnabled"); return }
        var settings = try Settings(source)
        guard !settings.disabled else { throw HookError("Hooks are disabled in \(source.title). Enable them there first.") }
        if settings.installation != nil { return }
        let id = UUID().uuidString
        if source == .gemini {
            settings.remaining["lidlight-" + id] = GeminiHooks.definition(id: id)
        } else {
            for (name, definitions) in definitions(source, id: id) {
                var groups = settings.remaining[name] as? [[String: Any]] ?? []
                groups.append(contentsOf: definitions)
                settings.remaining[name] = groups
            }
        }
        try settings.save()
    }

    static func disconnect(_ source: AgentProvider = .claude) throws {
        if source == .grokBot { UserDefaults.standard.set(false, forKey: "grokBotEnabled"); return }
        let settings = try Settings(source)
        if settings.hasHooks { try settings.save() }
    }

    /// Ignore old installations and stale sessions, even after a relaunch.
    /// One session finishing must not hide another session's request for input.
    static func readState(_ source: AgentProvider = .claude) -> (AgentState, Date)? {
        if source == .grokBot {
            guard link(source) == .installed else { return nil }
            return GrokBot.read(home: home)
        }
        guard let settings = try? Settings(source), !settings.disabled, let id = settings.installation else { return nil }
        let home = override(source)?.deletingLastPathComponent() ?? self.home
        let directory = home.appendingPathComponent("\(sessions)/\(id)", isDirectory: true)
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
        ) else { return nil }
        let now = Date()
        var best: (state: AgentState, date: Date)?
        for file in files where file.pathExtension == "state" {
            guard let attrs = try? file.resourceValues(forKeys: keys),
                  attrs.isRegularFile == true, attrs.isSymbolicLink == false, (attrs.fileSize ?? 0) <= 7,
                  let date = attrs.contentModificationDate, (0...900).contains(now.timeIntervalSince(date)),
                  let text = try? String(contentsOf: file, encoding: .utf8),
                  let state = AgentState(rawValue: text), state != .unknown else { continue }
            if let best, (best.state.priority, best.date) >= (state.priority, date) { continue }
            best = (state, date)
        }
        return best
    }

    struct HookError: LocalizedError {
        let errorDescription: String?
        init(_ reason: String) { errorDescription = reason }
    }

    /// Snapshot of the document before editing. Only exact Lidlight commands in
    /// their original events are removed. Unknown structures stop the edit.
    struct Settings {
        private let url: URL
        private let original: Data?
        private let root: [String: Any]
        var remaining: [String: Any]
        private(set) var hasHooks = false
        private(set) var installation: String?

        private let source: AgentProvider
        private(set) var disabled = false

        init(_ source: AgentProvider = .claude) throws {
            guard source != .grokBot else { throw HookError("Grok Bot has no editable hooks.") }
            self.source = source
            url = file(source)
            original = try Self.readFile(url)
            if let original {
                guard let object = try? JSONSerialization.jsonObject(with: original) as? [String: Any] else {
                    throw HookError("\(source.title) settings aren't a JSON object. The file was left alone.")
                }
                root = object
            } else { root = [:] }
            let invalid = HookError("Unrecognized \(source.title) hooks format. The file was left alone.")
            if source == .gemini {
                // Antigravity uses top-level named definitions, not a hooks wrapper.
                remaining = root
                for (name, value) in root where name.hasPrefix("lidlight-") {
                    guard let uuid = UUID(uuidString: String(name.dropFirst("lidlight-".count))),
                          var entry = value as? [String: Any] else { continue }
                    let enabled = entry.removeValue(forKey: "enabled") as? Bool ?? true
                    guard NSDictionary(dictionary: entry) == NSDictionary(dictionary: GeminiHooks.definition(id: uuid.uuidString))
                    else { throw invalid }
                    if !enabled { disabled = true }
                    installation = hasHooks ? nil : uuid.uuidString
                    hasHooks = true
                    remaining.removeValue(forKey: name)
                }
                return
            }
            guard let hooks = (root["hooks"] ?? [String: Any]()) as? [String: Any] else { throw invalid }
            remaining = hooks
            if source == .claude { disabled = root["disableAllHooks"] as? Bool == true }
            if source == .geminiCLI {
                disabled = (root["hooksConfig"] as? [String: Any])?["enabled"] as? Bool == false
            }
            var matched = Set<String>()
            var ids = Set<String>()
            var count = 0
            let names = definitions(source, id: "00000000-0000-0000-0000-000000000000").keys
            var known: [String: Groups] = [:]
            for name in names {
                guard let value = hooks[name] else { continue }
                guard let groups = value as? [[String: Any]] else { throw invalid }
                var kept: [[String: Any]] = []
                for var group in groups {
                    guard let list = group["hooks"] as? [[String: Any]] else { throw invalid }
                    let others = list.filter { hook in
                        guard hook["type"] as? String == "command", let cmd = hook["command"] as? String else { return true }
                        if source == .claude && claudeEvents.contains(where: { $0.name == name && $0.legacyCommand == cmd }) {
                            count += 1
                            return false
                        }
                        guard cmd.hasPrefix("lid="), let end = cmd.firstIndex(of: ";"),
                              let id = UUID(uuidString: String(cmd[..<end].dropFirst(4)))?.uuidString else { return true }
                        if known[id] == nil { known[id] = definitions(source, id: id) }
                        guard let expected = known[id]?[name]?.first,
                              let handlers = expected["hooks"] as? [[String: Any]],
                              handlers.first?["command"] as? String == cmd else { return true }
                        count += 1
                        ids.insert(id)
                        if group["matcher"] as? String == expected["matcher"] as? String { matched.insert(name) }
                        return false
                    }
                    if others.isEmpty && !list.isEmpty { continue }
                    group["hooks"] = others
                    kept.append(group)
                }
                if kept.isEmpty && !groups.isEmpty { remaining.removeValue(forKey: name) }
                else { remaining[name] = kept }
            }
            hasHooks = count > 0
            if ids.count == 1, count == names.count, matched.count == names.count { installation = ids.first }
        }

        func save() throws {
            var result = root
            if source == .gemini { result = remaining }
            else if remaining.isEmpty && source != .codex { result.removeValue(forKey: "hooks") }
            else { result["hooks"] = remaining }
            let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // Serialize competing Lidlight writers. Also check for outside edits
            // immediately before replacing the file, including after backup I/O.
            let lock = open(dir.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard lock >= 0 else { throw HookError("Couldn't open the agent settings folder.") }
            defer { close(lock) }
            guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw HookError("agent settings are busy. Try again.") }
            try checkUnchanged()
            if let original {
                let backup = dir.appendingPathComponent(url.lastPathComponent + ".lidlight-backup")
                guard backup != url else { throw HookError("The settings and backup paths must be different.") }
                _ = try Self.readFile(backup)
                try Self.write(original, to: backup)
            }
            try Self.write(data, to: url, exclusive: original == nil, beforeReplace: checkUnchanged)
        }

        private func checkUnchanged() throws {
            guard try Self.readFile(url) == original else {
                throw HookError("Agent settings changed during this edit. Try again.")
            }
        }

        private static func readFile(_ url: URL) throws -> Data? {
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else {
                if errno == ENOENT { return nil }
                if errno == ELOOP { throw HookError("Lidlight won't replace a symbolic link at \(url.lastPathComponent).") }
                throw HookError("Couldn't inspect \(url.lastPathComponent). The file was left alone.")
            }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
                throw HookError("Lidlight won't replace a linked or special file at \(url.lastPathComponent).")
            }
            guard info.st_mode & 0o222 != 0 else { throw HookError("\(url.lastPathComponent) is read-only.") }
            return try FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd() ?? Data()
        }

        // Create both the rolling backup and settings with owner-only permissions.
        private static func write(_ data: Data, to url: URL, exclusive: Bool = false, beforeReplace: () throws -> Void = {}) throws {
            var template = url.deletingLastPathComponent().appendingPathComponent(".lidlight.XXXXXX").path.utf8CString
            let fd = template.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
            guard fd >= 0 else { throw HookError("Couldn't create a temporary agent settings file.") }
            let path = String(decoding: template.dropLast().map { UInt8(bitPattern: $0) }, as: UTF8.self)
            defer { close(fd); unlink(path) }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            try file.write(contentsOf: data)
            try file.synchronize()
            try beforeReplace()
            guard renamex_np(path, url.path, exclusive ? UInt32(RENAME_EXCL) : 0) == 0 else {
                throw HookError("Couldn't replace \(url.lastPathComponent). The file was left alone.")
            }
        }
    }
}
