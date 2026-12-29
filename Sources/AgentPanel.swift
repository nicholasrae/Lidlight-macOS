import SwiftUI

struct AgentPanel: View {
    @EnvironmentObject var c: Controller
    var manage: (() -> Void)? = nil

    private var connected: Int { c.agentLinks.values.filter { $0 == .installed }.count }
    private var setup: Bool { manage == nil || connected == 0 }
    private var paused: Bool { !c.enabled || !c.prepared || c.paused || c.lightError != nil || c.quitting }
    private var hasIssues: Bool { c.agentLinks.values.contains { $0 != .off && $0 != .installed } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let manage {
                HStack {
                    Text(setup ? "Agent setup" : paused ? "Monitoring paused" : "Agent activity")
                        .font(.body.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Manage…", action: manage).accessibilityLabel("Manage agents")
                        .revealOnFocus()
                }
                .frame(minHeight: 20)
            }

            if !setup && paused {
                Text(pauseMessage).font(.callout).fixedSize(horizontal: false, vertical: true)
                if c.awaitingCodexSignal { codexGuidance }
            }
            if let message = c.agentMessage {
                HStack(alignment: .top, spacing: 6) {
                    if c.agentMessageIsError { warning }
                    Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Dismiss", systemImage: "xmark.circle.fill", action: c.dismissAgentMessage)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Dismiss agent message")
                        .revealOnFocus()
                }
            }

            // Keep rows in provider order even when a new request takes priority.
            if setup || !paused || hasIssues {
                VStack(spacing: 0) {
                    ForEach(AgentProvider.allCases) { provider in
                        let link = c.agentLinks[provider] ?? .off
                        if setup || link == .update || link == .disabled || link == .unreadable {
                            connection(provider, link)
                        } else if link == .installed && !paused {
                            activity(provider, c.agentStates[provider] ?? .unknown)
                            if provider == .codex && c.awaitingCodexSignal {
                                codexGuidance.padding(.leading, 28).padding(.bottom, 4)
                            }
                        }
                    }
                }
            }
        }
        .controlSize(.small)
    }

    private var codexGuidance: some View {
        Text(AgentProvider.codex.setupHint)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var pauseMessage: String {
        let saved = connected == 1 ? "Your connection is saved." : "Your connections are saved."
        if !c.prepared || c.lightError != nil || c.quitting { return saved }
        if !c.enabled { return saved + " Turn on the logo to resume activity updates." }
        return saved + " Updates resume when the pause ends."
    }

    private func activity(_ provider: AgentProvider, _ state: AgentState) -> some View {
        let urgent = state == .needs
        return HStack(spacing: 8) {
            Group {
                if urgent {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                } else {
                    Circle()
                        .fill(state == .working ? Color.green : Color.secondary)
                        .frame(width: 7, height: 7)
                }
            }
            .frame(width: 14)
            .accessibilityHidden(true)
            Text(provider.title)
            Spacer(minLength: 0)
            Text(status(provider, state))
                .font(.callout)
                .foregroundStyle(Color.primary.opacity(urgent ? 1 : 0.78))
                .multilineTextAlignment(.trailing)
        }
        .font(.body)
        .fontWeight(urgent ? .semibold : .regular)
        .padding(.horizontal, 6)
        .frame(minHeight: 27)
        .background(.orange.opacity(urgent ? 0.15 : 0), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
    }

    private func status(_ provider: AgentProvider, _ state: AgentState) -> String {
        switch state {
        case .needs: "Needs input"
        case .working: provider == .grokBot ? "Local tools active" : "Working"
        case .waiting: provider == .grokBot ? "Local tools idle" : "Idle"
        case .unknown:
            if provider == .grokBot { "Local tools · no signal" }
            else if provider == .codex && c.awaitingCodexSignal { "Waiting for signal" }
            else { "No recent signal" }
        }
    }

    private var warning: some View {
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
    }

    private func connection(_ provider: AgentProvider, _ link: AgentLink) -> some View {
        let problem = link != .off && link != .installed
        return HStack(spacing: 6) {
            if hasIssues {
                warning.frame(width: 14).opacity(problem ? 1 : 0).padding(.leading, setup ? 0 : 8)
            }
            VStack(alignment: .leading, spacing: 3) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(provider.title).font(.callout.weight(.medium))
                    Text(instructions(provider, link)).font(.caption)
                        .foregroundStyle(problem ? .primary : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                if provider == .codex, link == .off || link == .update,
                   let guide = URL(string: "https://github.com/nicholasrae/Lidlight-macOS/blob/main/docs/GUIDE.md#agents") {
                    Link("Hooks and backups ↗", destination: guide)
                        .font(.caption)
                        .accessibilityLabel("Read about Codex hooks and backups on GitHub")
                        .help("Open the agent guide in your browser")
                        .revealOnFocus()
                }
            }
            Spacer(minLength: 0)
            if link == .unreadable || link == .disabled {
                Button(setup && link == .disabled ? "Recheck" : "Check Again") {
                    c.dismissAgentMessage()
                    c.settingsOpened()
                }
                .accessibilityLabel("Check \(provider.title) settings again")
                .revealOnFocus()
            }
            if link == .update { change("Update", provider, connect: true) }
            if setup && link != .unreadable {
                let connect = link == .off
                change(connect ? "Connect" : "Disconnect", provider, connect: connect)
            }
        }
        .padding(.vertical, manage == nil ? 2 : 4)
    }

    private func change(_ label: String, _ provider: AgentProvider, connect: Bool) -> some View {
        Button(label) {
            c.changeAgent(provider, connect: connect)
        }
        .accessibilityLabel("\(label) \(provider.title)")
        .accessibilityHint(provider == .codex && connect ? instructions(provider, c.agentLinks[provider] ?? .off) : "")
        .revealOnFocus()
    }

    private func instructions(_ provider: AgentProvider, _ link: AgentLink) -> String {
        switch link {
        case .update: return "Update hooks to resume"
        case .disabled: return provider == .gemini ? "Enable hooks in Antigravity" : "Enable hooks in the agent"
        case .unreadable: return "Check the settings file"
        case .off, .installed:
            switch provider {
            case .claude: return "Claude Code sessions"
            case .codex:
                if link == .off {
                    return "Adds \(AgentHooks.codexHookCount) local hooks. Disconnect in Settings → Agents."
                }
                if c.awaitingCodexSignal {
                    return provider.setupHint + (c.mode == .agents ? "" : " Select Agents in Lidlight.")
                }
                if c.mode != .agents { return "Choose Agents to monitor local threads." }
                if paused { return "Monitoring paused" }
                return status(provider, c.agentStates[provider] ?? .unknown)
            case .gemini: return "Antigravity app and agy"
            case .geminiCLI: return "Standalone command line"
            case .grokBot: return "Local tools only"
            }
        }
    }
}
