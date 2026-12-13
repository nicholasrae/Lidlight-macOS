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

    func hint(delay: Int) -> String {
        if self == .steady { return "Bright until you respond" }
        let action = self == .pulse ? "Pulses" : "Flashes"
        return delay == 0 ? action + " immediately" : "\(action) after \(delay) s away"
    }

    func level(at time: TimeInterval, idle: TimeInterval, age: TimeInterval, delay: Int) -> Double {
        guard self != .steady, delay == 0 || (idle >= Double(delay) && age >= 2) else { return 1 }
        let phase = time.truncatingRemainder(dividingBy: 2)
        switch self {
        case .double: return (phase < 0.25 || (phase > 0.45 && phase < 0.7)) ? 1 : 0
        case .single: return phase < 0.3 ? 1 : 0
        case .pulse: return 0.55 + 0.45 * cos(.pi * phase)
        case .steady: return 1
        }
    }
}
