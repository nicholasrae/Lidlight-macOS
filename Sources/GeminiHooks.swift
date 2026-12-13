import Foundation

enum GeminiHooks {
    /// Antigravity App and agy share ~/.gemini/config/hooks.json. The caller
    /// owns one top-level "lidlight-<UUID>" entry, not the entire document.
    /// https://antigravity.google/docs/hooks/
    static func definition(id: String) -> [String: Any] {
        guard let id = UUID(uuidString: id)?.uuidString else { return [:] }
        func handler(_ action: Action) -> [String: Any] {
            ["type": "command", "command": command(id: id, action: action, cli: false), "timeout": 3]
        }
        // Only ask_question expressly requests input. A generic tool call
        // doesn't tell us whether Antigravity decided to ask for permission.
        return [
            "SessionStart": [handler(.waiting)],
            "PreInvocation": [handler(.working)],
            "PreToolUse": [["matcher": "ask_question", "hooks": [handler(.question)]]],
            "PostToolUse": [["matcher": "ask_question", "hooks": [handler(.working)]]],
            "Stop": [handler(.stop)]
        ]
    }

    /// Standalone Gemini CLI uses ~/.gemini/settings.json and a different
    /// schema, with matcher groups for every event and millisecond timeouts.
    /// https://geminicli.com/docs/hooks/reference/
    static func cliEvents(id: String) -> [String: [[String: Any]]] {
        guard let id = UUID(uuidString: id)?.uuidString else { return [:] }
        func group(_ action: Action, matching matcher: String? = nil) -> [[String: Any]] {
            let handler: [String: Any] = ["type": "command", "command": command(id: id, action: action, cli: true), "timeout": 3000]
            var entry: [String: Any] = ["hooks": [handler]]
            if let matcher { entry["matcher"] = matcher }
            return [entry]
        }
        return [
            "SessionStart": group(.waiting),
            "BeforeAgent": group(.working),
            "BeforeTool": group(.working, matching: "*"),
            "AfterTool": group(.working, matching: "*"),
            "Notification": group(.permission, matching: "ToolPermission"),
            "AfterAgent": group(.waiting),
            "SessionEnd": group(.end)
        ]
    }

    private enum Action {
        case waiting, working, question, stop, permission, end

        // Antigravity requires a decision for these two events. "allow"
        // defers to normal permission checks. It is distinct from auto_approve.
        var reply: String {
            switch self {
            case .question: #"{"decision":"allow"}"#
            case .stop: #"{"decision":"stop"}"#
            default: "{}"
            }
        }

        var state: String {
            switch self {
            case .waiting: #""waiting""#
            case .working: #""working""#
            case .permission, .question: #""needs""#
            case .stop: #"(defined($e->{fullyIdle}) && !$e->{fullyIdle} ? "working" : "waiting")"#
            case .end: #""end""#
            }
        }
    }

    /// macOS system Perl decodes stdin in memory and returns a fixed state and
    /// session digest. Keep the event body out of arguments, files and logs.
    /// A failed write or malformed payload must still return a passive reply.
    private static func command(id: String, action: Action, cli: Bool) -> String {
        let key = cli ? "session_id" : "conversationId"
        let filter = action == .permission ? #"exit 1 unless $e->{notification_type} eq "ToolPermission"; "# : ""
        let update = action == .end
            ? #"/bin/rm -f "$file""#
            : #"/bin/mkdir -p "$dir" && tmp=$(/usr/bin/mktemp "$dir/.tmp.XXXXXXXX") && printf %s "$state" > "$tmp" && /bin/mv -f "$tmp" "$file""#
        return """
        lid=\(id); (umask 077; [ -n "$HOME" ] || exit 0; \
        dir="$HOME/Library/Application Support/Lidlight/agent-sessions/$lid"; \
        event=$(/usr/bin/perl -MJSON::PP -MDigest::MD5=md5_hex -e 'local $/; my $e=decode_json(<STDIN>); \
        \(filter)my $id=$e->{\(key)}; exit 1 if ref($id) || !length($id) || encode_json($id) !~ /^"/; \
        utf8::encode($id); print(\(action.state), ":", md5_hex($id))') || exit 0; \
        state=${event%%:*}; file="$dir/${event#*:}.state"; \(update)) >/dev/null 2>&1 || :; \
        printf '%s\\n' '\(action.reply)' # lidlight-hook
        """
    }
}
