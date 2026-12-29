import Foundation

/// One description drives the menu bar, preview and accessibility labels.
/// The icon and spoken title stay stable as the requested brightness changes.
struct MenuStatus {
    let title: String
    let detail: String
    var icon = "sun.max.fill"
    var previewSymbol: String?
    var attention = false
    var spokenTitle: String { "Lidlight, " + title }
}

extension Controller {
    private func nits(_ value: Double) -> String {
        "\(Int(value.rounded())) nits"
    }

    var brightnessValue: String {
        guard hasRoomReading, lightError == nil else {
            return "Saved " + brightness.formatted(.percent.precision(.fractionLength(0)))
        }
        return topNits < requestedPeak ? nits(topNits) + " · capped" : nits(topNits)
    }

    // The slider can move while a brightness cap keeps the output constant.
    var brightnessAccessibilityValue: String {
        guard hasRoomReading, lightError == nil else { return brightnessValue }
        return brightness.formatted(.percent.precision(.fractionLength(0))) + ", " + brightnessValue
    }

    var menuStatus: MenuStatus {
        var status = currentStatus
        if status.icon == "sun.max.fill" || status.icon == "sun.max" {
            status.icon = menuIcon.symbol(on: enabled)
        }
        return status
    }

    private var currentStatus: MenuStatus {
        if !available {
            return .init(title: "No lit logo found", detail: "Check hardware support",
                         icon: "exclamationmark.triangle", previewSymbol: "laptopcomputer")
        }
        if quitting || lightError != nil {
            return .init(title: quitting ? "Restore incomplete" : "Logo control paused",
                         detail: quitting ? "Retry before quitting" : "Check the message below",
                         icon: "exclamationmark.triangle.fill", previewSymbol: "exclamationmark.triangle")
        }
        if !enabled {
            return .init(title: "Logo off", detail: hotKeyAvailable ? "Press \(shortcut.selection.title) to turn on" : "Use the switch to turn on",
                         icon: "sun.max", previewSymbol: "power")
        }
        if let reason = pauseReason {
            return .init(title: mode.title + " paused", detail: reason,
                         icon: "pause.circle", previewSymbol: "pause.circle")
        }
        if mode == .music {
            switch audio {
            case .failed:
                return .init(title: "Audio unavailable", detail: "Music is on hold",
                             icon: "speaker.slash.fill", previewSymbol: "speaker.slash.fill", attention: true)
            case .starting, .stopped:
                return .init(title: audio == .starting ? "Starting audio…" : "Audio stopped",
                             detail: "System audio", icon: "music.note", previewSymbol: "music.note")
            case .running: break
            }
        }
        guard hasRoomReading, let targetNits else {
            if mode == .agents {
                var status = agentStatus
                status.previewSymbol = "sparkles"
                return status
            }
            return .init(title: mode.title, detail: "Brightness unavailable",
                         icon: "questionmark.circle", previewSymbol: "questionmark.circle")
        }
        switch mode {
        case .steady:
            return .init(title: "Steady glow", detail: "Room range \(Int(range.min.rounded()))–\(nits(range.max))")
        case .breathe:
            return .init(title: "Breathing", detail: "Fades up from " + nits(range.min))
        case .battery:
            guard hasBatteryReading else {
                return .init(title: "Battery", detail: "Charge unavailable",
                             icon: "questionmark.circle", previewSymbol: "questionmark.circle")
            }
            return .init(title: "\(Int((batteryPercent * 100).rounded()))% charged", detail: "Target " + nits(targetNits))
        case .music:
            return .init(title: "Following audio", detail: "Target " + nits(targetNits))
        case .agents: return agentStatus
        }
    }

    private var agentStatus: MenuStatus {
        if let leader = leadingAgent, agentState == .needs {
            return .init(title: "\(leader.title) needs input", detail: flashPattern.hint(delay: flashDelay),
                         icon: "bell.badge.fill", attention: true)
        }
        if agentMessageIsError || agentLinks.values.contains(where: { $0 != .off && $0 != .installed }) {
            return .init(title: "Check agent setup", detail: "See the connection below",
                         icon: "exclamationmark.triangle.fill", attention: true)
        }
        guard agentLinks.values.contains(.installed) else {
            return .init(title: "Connect an agent", detail: "Choose a source below", previewSymbol: "sparkles")
        }
        if let leader = leadingAgent, agentState == .working {
            if leader == .grokBot { return .init(title: "Grok Bot", detail: "Local tools active") }
            return .init(title: "\(leader.title) is working", detail: "Pulsing while active")
        }
        if agentState == .waiting {
            return .init(title: "Agents idle", detail: "Waiting for activity")
        }
        return .init(title: "Waiting for agents", detail: "No recent activity")
    }
}
