import Foundation

/// One description drives the menu bar, preview and accessibility labels.
/// The icon and spoken title stay stable as the requested brightness changes.
struct MenuStatus {
    let title: String
    var detail: String
    var icon = "sun.max.fill"
    var previewSymbol: String?
    var attention = false
    // Music's target changes up to 20 times a second. Use a stable description
    // for speech and Reduce Motion, without hiding warnings or recovery text.
    var stableDetail: String?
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
        if topNits <= range.min { return nits(topNits) + " · minimum" }
        return topNits < requestedPeak ? nits(topNits) + " · capped" : nits(topNits)
    }

    var brightnessControlValue: String {
        guard hasRoomReading, lightError == nil, topNits < requestedPeak || topNits <= range.min else {
            return brightnessValue
        }
        return brightness.formatted(.percent.precision(.fractionLength(0))) + " · " + brightnessValue
    }

    var brightnessHint: String? {
        guard lightError == nil, hasRoomReading else { return nil }
        if topNits <= range.min {
            if let maximumNits, Double(maximumNits) <= range.min {
                return "The room minimum takes priority over your \(maximumNits)-nit limit. Effects stay at one brightness."
            }
            return "At the room minimum, effects stay at one brightness."
        }
        if rangeWarning != nil {
            return "This range is too small for the logo to vary reliably."
        }
        return nil
    }

    private var rangeWarning: String? {
        if topNits <= range.min { return "Room minimum · no variation" }
        var span = topNits - range.min
        // Working and Slow pulse only use part of the available range.
        if mode == .agents && agentState == .working { span *= Self.workingSpan }
        if mode == .agents && agentState == .needs && flashPattern == .pulse { span *= 2 * FlashPattern.pulseAmplitude }
        if span <= Self.minimumWriteChange { return "Very little brightness range" }
        return nil
    }

    var cycleDuration: String {
        String(format: "%.1f s per cycle", breathePeriod)
    }

    // The slider can move while a brightness cap keeps the output constant.
    var brightnessAccessibilityValue: String {
        guard hasRoomReading, lightError == nil else { return brightnessValue }
        let value = brightness.formatted(.percent.precision(.fractionLength(0))) + ", " + brightnessValue
        if let maximumNits, Double(maximumNits) <= range.min {
            return value + ", saved limit \(maximumNits) nits"
        }
        return value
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
                         detail: quitting ? "Keep recovery files and retry" : "Retry logo control",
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
            if !musicIntroAccepted {
                return .init(title: "Set up Music", detail: "Use system playback",
                             icon: "music.note", previewSymbol: "music.note")
            }
            switch audio {
            case .failed:
                return .init(title: "Audio unavailable", detail: "Check access or output",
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
                if agentState == .needs || agentState == .working {
                    status.detail = "Brightness unavailable"
                }
                status.previewSymbol = "questionmark.circle"
                return status
            }
            return .init(title: mode.title, detail: "Brightness unavailable",
                         icon: "questionmark.circle", previewSymbol: "questionmark.circle")
        }
        switch mode {
        case .steady:
            return .init(title: "Steady glow", detail: "Target " + nits(targetNits))
        case .breathe:
            return .init(title: "Breathing", detail: rangeWarning ?? cycleDuration)
        case .battery:
            guard hasBatteryReading else {
                return .init(title: "Battery", detail: "Charge unavailable",
                             icon: "questionmark.circle", previewSymbol: "questionmark.circle")
            }
            return .init(title: "\(Int((batteryPercent * 100).rounded()))% charged",
                         detail: rangeWarning ?? ("Target " + nits(targetNits)))
        case .music:
            return .init(title: "Following the bass", detail: rangeWarning ?? ("Target " + nits(targetNits)),
                         stableDetail: rangeWarning ?? "Responding to playback")
        case .agents: return agentStatus
        }
    }

    private var requestDetail: String {
        if let rangeWarning { return rangeWarning }
        if flashPattern == .steady { return "Steady until you respond" }
        switch requestPhase {
        case .waitingForIdle: return "Bright until \(flashDelay) s idle"
        case .initialHold: return "Bright before \(flashPattern.title.lowercased())"
        case .pattern: return flashPattern.title
        }
    }

    private var agentStatus: MenuStatus {
        if let leader = leadingAgent, agentState == .needs {
            return .init(title: "\(leader.title) needs input", detail: requestDetail,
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
            let title = leader == .grokBot ? "Grok Bot local tools" : "\(leader.title) is working"
            return .init(title: title, detail: rangeWarning ?? "Pulsing while active")
        }
        if agentState == .waiting {
            return .init(title: "Agents idle", detail: "Waiting for activity")
        }
        if awaitingCodexSignal {
            return .init(title: "Waiting for Codex", detail: "Check hooks and start a session")
        }
        return .init(title: "Waiting for agents", detail: "No recent signal")
    }
}
