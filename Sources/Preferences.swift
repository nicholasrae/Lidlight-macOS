import Foundation

enum MenuIcon: String, CaseIterable, Identifiable {
    case sun, bulb, dot
    var id: Self { self }
    var title: String { rawValue.capitalized }
    func symbol(on: Bool) -> String {
        let base = switch self {
        case .sun: "sun.max"
        case .bulb: "lightbulb"
        case .dot: "circle"
        }
        return base + (on ? ".fill" : "")
    }
}

enum LowPowerPolicy: String, CaseIterable, Identifiable {
    case exceptAgents, pauseAll, keepRunning
    var id: Self { self }
    var title: String {
        switch self {
        case .exceptAgents: "Pause except Agents"
        case .pauseAll: "Pause all effects"
        case .keepRunning: "Keep effects running"
        }
    }
}

enum FlashPattern: String, CaseIterable, Identifiable {
    case double, single, pulse, steady
    var id: Self { self }
    var title: String {
        switch self {
        case .double: "Double flash"
        case .single: "Single flash"
        case .pulse: "Slow pulse"
        case .steady: "Steady light"
        }
    }

    static let delays = [0, 5, 15, 30, 60]
    static let pulseAmplitude = 0.45

    // Share the decision between the logo and its preview. Only phase changes
    // need a new label, even if two phases happen to have the same brightness.
    enum Phase { case waitingForIdle, initialHold, pattern }

    func phase(idle: TimeInterval, age: TimeInterval, delay: Int) -> Phase {
        guard self != .steady, delay > 0 else { return .pattern }
        if idle < Double(delay) { return .waitingForIdle }
        return age < 2 ? .initialHold : .pattern
    }

    func level(at time: TimeInterval, phase: Phase) -> Double {
        guard phase == .pattern else { return 1 }
        let position = time.truncatingRemainder(dividingBy: 2)
        switch self {
        case .double: return (position < 0.25 || (position > 0.45 && position < 0.7)) ? 1 : 0
        case .single: return position < 0.3 ? 1 : 0
        case .pulse: return 0.55 + Self.pulseAmplitude * cos(.pi * position)
        case .steady: return 1
        }
    }
}
