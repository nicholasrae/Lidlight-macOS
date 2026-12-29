import AppKit
import SwiftUI

@MainActor
private final class Light: LightDriver {
    var isAvailable = true
    var lastWrittenNits = -1.0
    var isOn = true
    var canPrepare = true
    var canWrite = true
    var canReadRoom = true
    var roomMinimum = 10.0
    var failure: String?
    var canSwitch = true
    var canRestore = true
    var attempts = 0
    var switches = 0
    var restores = 0
    var reads = 0
    var preparations = 0
    func prepare() throws {
        preparations += 1
        if !canPrepare { throw CocoaError(.fileReadCorruptFile) }
    }
    func readOn() throws -> Bool { isOn }
    func state() -> LogoLight.State? {
        reads += 1
        guard canReadRoom else { return nil }
        return .init(appliedNits: 27, minNits: roomMinimum, maxNits: 160, lux: 1)
    }
    func setOn(_ on: Bool) throws {
        switches += 1
        guard canSwitch else { throw CocoaError(.fileWriteUnknown) }
        isOn = on
    }
    func setNits(_ nits: Double) throws {
        attempts += 1
        if let failure { throw NSError(domain: "Test light", code: 1, userInfo: [NSLocalizedDescriptionKey: failure]) }
        guard canWrite else { throw CocoaError(.fileWriteUnknown) }
        lastWrittenNits = nits
    }
    func restoreAppleBehaviour(turnOn: Bool) throws {
        restores += 1
        guard canRestore else { throw CocoaError(.fileWriteUnknown) }
        lastWrittenNits = -1
        if turnOn { isOn = true }
    }
}

@MainActor
private final class Audio: MusicDriver {
    var requests: [@MainActor @Sendable (String?) -> Void] = []
    var stops = 0
    func startAsync(done: @escaping @MainActor @Sendable (String?) -> Void) { requests.append(done) }
    func stopAsync() { stops += 1 }
    func level() -> Double { 0.8 }
}

@MainActor
private final class Rig {
    let light = Light(), audio = Audio()
    var event: (AgentState, Date)?
    var connected = true
    var upgrade = false
    var reads = 0
    var additional: [AgentProvider: (AgentState, Date)] = [:]
    var links: [AgentProvider: AgentLink] = [:]
    var agentFailure: String?
    var charge: Double? = 0.67
    var idle: TimeInterval = 0
    var shortcut = true

    // Implicit ticks (launch, settings changes, wake) use real elapsed time.
    // A simulated poll must advance beyond both those ticks and the prior poll,
    // even when the display server takes several seconds to render a frame.
    private let start = ProcessInfo.processInfo.systemUptime
    private var instant: TimeInterval = 0
    func advance(_ controller: Controller, by seconds: TimeInterval = 1) {
        instant = max(instant, ProcessInfo.processInfo.systemUptime - start) + seconds
        controller.tick(at: instant)
    }

    let domain = "LidlightTests." + UUID().uuidString
    let defaults: UserDefaults
    init(musicIntroAccepted: Bool = true) {
        defaults = UserDefaults(suiteName: domain)!
        if musicIntroAccepted { defaults.set(true, forKey: "musicIntroAccepted") }
    }
    // Omit the mode on relaunch to exercise the actual persisted startup choice.
    func launch(_ mode: GlowMode? = nil) -> Controller {
        if let mode { defaults.set(mode.rawValue, forKey: "mode") }
        let agents = AgentClient(status: { provider in
            if let link = self.links[provider] { return link }
            if provider == .claude { return self.connected ? (self.upgrade ? .update : .installed) : .off }
            return self.additional[provider] != nil ? .installed : .off
        }, read: { provider in
            self.reads += 1
            return provider == .claude ? self.event : self.additional[provider]
        }, connect: { provider in
            if let failure = self.agentFailure { throw AgentHooks.HookError(failure) }
            if provider == .claude { self.connected = true; self.upgrade = false; self.event = nil }
            else { self.additional[provider] = (.unknown, Date()) }
        }, disconnect: { provider in
            if provider == .claude { self.connected = false }
            else { self.additional.removeValue(forKey: provider) }
        })
        let c = Controller(light: light, music: audio, agents: agents, defaults: defaults,
                           batteryReader: { self.charge }, shortcutAvailable: shortcut, idleReader: { self.idle })
        c.launch(observeSystem: false)
        return c
    }

    func cleanup() { defaults.removePersistentDomain(forName: domain) }
}

@main @MainActor
struct ControllerTests {
    static func main() throws {
        verifyLogoDetection()
        do {
            let r = Rig()
            defer { r.cleanup() }
            r.light.canPrepare = false
            let c = r.launch(.music)
            c.toggle()
            precondition(!c.prepared && c.lightError != nil && c.tickInterval == nil)
            precondition(r.light.attempts == 0 && r.light.switches == 0 && r.audio.requests.isEmpty)
            r.light.canPrepare = true
            c.retryLight()
            precondition(c.prepared && c.audio == .starting)
            r.light.canRestore = false
            precondition(!c.handBack(keepOff: false) && c.lightError != nil)
            r.audio.requests[0](nil)
            precondition(c.audio == .stopped && c.tickInterval == nil)
            r.light.canRestore = true
            precondition(c.handBack(keepOff: false) && c.handBack(keepOff: false) && r.light.restores == 2)
        }
        print("PASS failed preparation, retry, delayed completion after quit, retriable and idempotent restoration")
        do {
            let r = Rig()
            defer { r.cleanup() }
            r.light.canWrite = false
            let c = r.launch()
            precondition(c.targetNits == nil && c.lightError != nil && r.light.attempts == 1)
            r.advance(c)
            r.advance(c)
            r.advance(c)
            precondition(c.tickInterval == nil && r.light.attempts == 3)
            r.light.canWrite = true
            c.retryLight()
            precondition(c.lightError == nil && c.targetNits == 40 && r.light.attempts == 4)
            var changes = 0
            let sub = c.objectWillChange.sink { changes += 1 }
            for _ in 1...400 { r.advance(c, by: 0.05) }
            precondition(changes == 0 && c.tickInterval == 2 && r.light.attempts == 4)
            c.toggle()
            changes = 0
            let reads = r.light.reads
            for _ in 1...400 { r.advance(c, by: 0.05) }
            precondition(changes == 0 && c.tickInterval == nil && r.light.reads == reads)
            sub.cancel()
            c.systemChanged(lowPower: true)
            c.toggle()
            c.brightness = 1
            precondition(c.paused && !r.light.isOn && r.light.attempts == 4 && r.light.switches == 1)
            c.systemChanged(lowPower: false)
            precondition(c.enabled && r.light.isOn && c.targetNits == 160 && r.light.attempts == 5)
            for count in [1, 2] {
                c.systemChanged(displayAsleep: true)
                let attempts = r.light.attempts
                for _ in 0..<count { c.tick() }
                c.systemChanged(displayAsleep: false)
                precondition(r.light.attempts == attempts + 1)
            }
            c.toggle()
            precondition(c.handBack(keepOff: true) && !r.light.isOn)
        }
        print("PASS capped retries, unchanged Steady and Off publish zero changes, deferred power, wake and Keep It Off")
        do {
            let r = Rig()
            defer { r.cleanup() }
            r.light.isOn = false
            let c = r.launch(.music)
            precondition(r.audio.requests.isEmpty)
            c.toggle()
            precondition(c.audio == .starting && r.audio.requests.count == 1)
            c.systemChanged(screenLocked: true)
            r.audio.requests[0]("late failure")
            precondition(c.paused && c.audio == .stopped && r.audio.stops == 1)
            c.systemChanged(screenLocked: false)
            r.audio.requests[1]("Permission denied")
            precondition(c.audio == .failed("Permission denied") && c.tickInterval == nil)
            c.retryMusic()
            r.audio.requests[2](nil)
            precondition(c.tickInterval == 0.05 && c.audio == .running)
            c.systemChanged(displayAsleep: true)
            precondition(c.audio == .stopped && c.tickInterval == nil)
            c.systemChanged(lowPower: true)
            c.systemChanged(displayAsleep: false)
            precondition(r.audio.requests.count == 3)
            c.systemChanged(lowPower: false)
            r.audio.requests[3](nil)
            c.toggle()
            precondition(c.audio == .stopped && !c.enabled)
            c.mode = .steady
            r.audio.requests[3]("stale")
            precondition(c.audio == .stopped)
            c.mode = .music
            precondition(r.audio.requests.count == 4)
            c.toggle()
            r.audio.requests[4](nil)
            r.light.canSwitch = false
            c.toggle()
            precondition(c.audio == .stopped && c.lightError != nil && c.enabled)
            r.light.canSwitch = true
            c.retryLight()
            precondition(!c.enabled && c.lightError == nil && !r.light.isOn)
            precondition(c.handBack(keepOff: false) && r.light.isOn)
        }
        print("PASS audio gating, denial, retry, stale callbacks, failed switch and Turn It Back On")
        do {
            let r = Rig()
            defer { r.cleanup() }
            r.upgrade = true
            r.event = (.needs, Date())
            let c = r.launch(.agents)
            precondition(c.agentLinks[.claude] == .update && c.agentState == .unknown)
            c.changeAgent(.claude, connect: true)
            r.event = (.needs, Date(timeIntervalSinceNow: -901))
            r.advance(c)
            precondition(c.agentState == .unknown)
            r.event = (.working, Date())
            r.advance(c)
            precondition(c.agentState == .working && c.tickInterval == 0.1)
            c.systemChanged(screenLocked: true, lowPower: true)
            precondition(!c.paused)
            c.systemChanged(displayAsleep: true)
            precondition(c.paused && c.tickInterval == nil)
            c.systemChanged(displayAsleep: false)
            c.toggle()
            c.changeAgent(.claude, connect: false)
            let reads = r.reads
            r.event = (.needs, Date())
            c.toggle()
            r.advance(c)
            precondition(c.agentLinks[.claude] == .off && r.reads == reads && c.agentState == .unknown)
            c.changeAgent(.claude, connect: true)
            precondition(c.agentLinks[.claude] == .installed && c.agentState == .unknown)
        }
        print("PASS legacy hooks, stale alerts, Agents pause rules, disconnect while off and reconnect")
        do {
            let r = Rig()
            defer { r.cleanup() }
            let now = Date()
            r.event = (.working, now)
            r.additional = [.gemini: (.needs, now.addingTimeInterval(-10)),
                            .codex: (.needs, now.addingTimeInterval(-5)), .grokBot: (.waiting, now)]
            let c = r.launch(.agents)
            precondition(c.leadingAgent == .codex && c.agentState == .needs && c.agentStates.count == 4)
            r.links[.geminiCLI] = .installed
            c.settingsOpened()
            precondition(c.leadingAgent == .codex && c.agentState == .needs && c.agentStates.count == 4)
            c.changeAgent(.codex, connect: false)
            precondition(c.leadingAgent == .gemini && c.agentState == .needs)
            r.additional[.gemini] = (.waiting, now)
            r.advance(c)
            precondition(c.leadingAgent == .claude && c.agentState == .working)
            r.additional[.grokBot] = (.working, Date())
            r.event = (.waiting, now)
            r.advance(c)
            precondition(c.leadingAgent == .grokBot && c.agentState == .working)
            r.additional[.grokBot] = (.working, now.addingTimeInterval(-1000))
            r.advance(c)
            precondition(c.agentState == .waiting && c.agentStates[.grokBot] == nil)
            c.toggle()
            c.changeAgent(.gemini, connect: false)
            precondition(c.agentStates.isEmpty && c.agentLinks[.claude] == .installed)
        }
        print("PASS cross-agent priority, newest matching signal, independent disconnect, stale Grok Bot")
        do {
            let r = Rig()
            defer { r.cleanup() }
            r.event = (.needs, Date())
            let c = r.launch(.agents)
            r.light.failure = "Test /example/private/path and secret"
            c.brightness = 0.7
            r.advance(c)
            r.advance(c)
            precondition(c.agentStates.isEmpty && c.leadingAgent == nil && c.tickInterval == nil)
            precondition(!c.diagnostics.contains("secret") && !c.diagnostics.contains("/example/private/"))
            r.light.failure = nil
            c.retryLight()
            precondition(c.agentState == .needs)
            print("PASS agent activity cleared on terminal failure, diagnostics omit raw errors, retry resumes monitoring")
        }
        verifyMenuStates()
        verifyRequestFeedback()
        verifyMusicIntroduction()
        verifySettings()
        if CommandLine.arguments.count == 2 { try render(in: URL(fileURLWithPath: CommandLine.arguments[1])) }
    }

    private static func verifyMusicIntroduction() {
        let r = Rig(musicIntroAccepted: false)
        defer { r.cleanup() }
        let c = r.launch(.music)
        precondition(!c.musicIntroAccepted && c.menuStatus.title == "Set up Music")
        precondition(c.tickInterval == nil && c.targetNits == nil && r.audio.requests.isEmpty)
        c.retryMusic()
        c.systemChanged(displayAsleep: true)
        c.confirmMusic()
        c.systemChanged(displayAsleep: false)
        c.toggle()
        c.confirmMusic()
        c.toggle()
        c.mode = .steady
        c.confirmMusic()
        c.mode = .music
        precondition(!c.musicIntroAccepted && r.audio.requests.isEmpty)
        c.confirmMusic()
        c.confirmMusic()
        precondition(c.musicIntroAccepted && c.audio == .starting && r.audio.requests.count == 1)
        r.audio.requests[0]("Permission denied")
        precondition(c.audioSummary == "Unavailable" && c.menuStatus.title == "Audio unavailable")
        c.retryMusic()
        r.audio.requests[1](nil)
        precondition(c.audio == .running && c.menuStatus.stableDetail == "Responding to playback")
        c.maximumNits = 10
        precondition(c.menuStatus.stableDetail == c.menuStatus.detail && c.menuStatus.detail.contains("minimum"))
        precondition(c.handBack(keepOff: false))
        let relaunched = r.launch()
        precondition(relaunched.musicIntroAccepted && relaunched.audio == .starting && r.audio.requests.count == 3)
        print("PASS Music first use gates launch, wake, retry and mode changes, persists only after Start Music")
    }

    private static func verifyRequestFeedback() {
        let r = Rig()
        defer { r.cleanup() }
        r.connected = false
        let c = r.launch(.agents)
        c.changeAgent(.codex, connect: true)
        precondition(!c.hasSeenCodexSignal && c.agentMessage == nil && c.agentLinks[.codex] == .installed)
        precondition(c.awaitingCodexSignal && c.menuStatus.title == "Waiting for Codex")
        r.additional[.codex] = (.needs, Date(timeIntervalSinceNow: -901))
        r.advance(c)
        precondition(!c.hasSeenCodexSignal)
        r.additional[.codex] = (.needs, Date(timeIntervalSinceNow: -10))
        r.advance(c)
        precondition(c.hasSeenCodexSignal && c.menuStatus.title == "Codex needs input")
        precondition(!c.awaitingCodexSignal)
        precondition(c.menuStatus.detail == "Bright until 15 s idle" && c.targetNits == c.topNits)
        let spokenTitle = c.menuStatus.spokenTitle
        r.idle = 15
        r.advance(c)
        precondition(c.menuStatus.detail == "Double flash" && c.menuStatus.spokenTitle == spokenTitle)
        for pattern in [FlashPattern.single, .pulse, .double] {
            c.flashPattern = pattern
            precondition(c.menuStatus.detail == pattern.title)
        }
        c.flashPattern = .steady
        precondition(c.menuStatus.detail == "Steady until you respond")
        c.flashPattern = .double
        for limit in [5, 10] {
            c.maximumNits = limit
            precondition(c.menuStatus.detail.contains("minimum") && c.menuStatus.icon == "bell.badge.fill")
            precondition(c.menuStatus.attention && c.brightnessHint != nil && c.targetNits == 10)
            precondition(c.brightnessControlValue.contains("%") && c.brightnessControlValue.contains("10 nits"))
            precondition(c.brightnessAccessibilityValue.contains("saved limit \(limit) nits"))
            let writes = r.light.attempts
            for _ in 0..<10 { r.advance(c, by: 0.1) }
            precondition(r.light.attempts == writes)
        }
        r.light.roomMinimum = 9.75
        r.advance(c, by: 3)
        precondition(c.menuStatus.detail.contains("little") && c.brightnessHint != nil)
        r.light.roomMinimum = 9.57
        r.advance(c, by: 3)
        precondition(c.menuStatus.detail == "Double flash")
        c.flashPattern = .pulse
        precondition(c.menuStatus.detail.contains("little"))
        c.flashPattern = .double
        c.maximumNits = 11
        precondition(c.menuStatus.detail == "Double flash" && c.brightnessHint == nil)
        r.light.canReadRoom = false
        r.advance(c, by: 3)
        precondition(c.menuStatus.attention && c.menuStatus.detail == "Brightness unavailable")
        c.systemChanged(displayAsleep: true)
        precondition(c.hasSeenCodexSignal && !c.menuStatus.attention)
        r.additional[.codex] = (.waiting, Date())
        c.systemChanged(displayAsleep: false)
        precondition(c.menuStatus.title == "Agents idle")
        r.additional[.codex] = (.needs, Date(timeIntervalSinceNow: -901))
        r.advance(c)
        precondition(c.hasSeenCodexSignal && c.menuStatus.detail == "No recent signal")
        c.changeAgent(.codex, connect: false)
        precondition(!c.hasSeenCodexSignal && c.agentLinks[.codex] == .off)
        c.changeAgent(.codex, connect: true)
        precondition(!c.hasSeenCodexSignal)
        print("PASS Codex first event, timing and pattern, flat and narrow ranges, missing readings, expiry and reconnect")
    }

    private static func verifyLogoDetection() {
        enum Trigger: CaseIterable { case menu, wake, retry, delayed }
        for trigger in Trigger.allCases {
            let r = Rig()
            defer { r.cleanup() }
            r.light.isAvailable = false
            let c = r.launch(.steady)
            precondition(!c.available && !c.prepared && !c.hotKeyAvailable)
            guard let pending = c.detectionRetry else { fatalError("Missing startup recheck") }
            if trigger == .wake { c.systemChanged(displayAsleep: true) }
            r.light.isAvailable = true
            switch trigger {
            case .menu: c.menuOpened()
            case .wake: c.systemChanged(displayAsleep: false)
            case .retry: c.retryLight()
            case .delayed: pending.fire()
            }
            precondition(!pending.isValid && c.detectionRetry == nil)
            precondition(c.available && c.prepared && c.hotKeyAvailable && c.lightError == nil)
            precondition(c.enabled && c.targetNits == 40 && r.light.attempts == 1)
            c.launch(observeSystem: false)
            c.menuOpened()
            c.menuOpened()
            precondition(r.light.preparations == 1 && r.light.attempts == 1)
            precondition(c.handBack(keepOff: false) && r.light.restores == 1)
        }
        print("PASS one-shot timer, menu, wake and manual detection recover startup, prepare once and restore on quit")
        do {
            let r = Rig()
            defer { r.cleanup() }
            r.light.isAvailable = false
            let c = r.launch(.music)
            c.detectionRetry?.fire()
            precondition(c.detectionRetry == nil)
            c.menuOpened()
            c.retryLight()
            c.systemChanged(displayAsleep: true)
            c.systemChanged(displayAsleep: false)
            precondition(!c.available && !c.prepared && !c.hotKeyAvailable && c.tickInterval == nil)
            guard let pending = c.detectionRetry else { fatalError("Missing display wake recheck") }
            precondition(c.handBack(keepOff: false))
            r.light.isAvailable = true
            precondition(!pending.isValid && c.detectionRetry == nil)
            pending.fire()
            c.menuOpened()
            c.systemChanged(displayAsleep: false)
            precondition(r.light.preparations == 0 && r.light.restores == 0 && r.audio.requests.isEmpty)
            precondition(r.light.switches == 0 && r.light.attempts == 0)
        }
        print("PASS unsupported hardware and late events after quit leave the logo and audio untouched")
        do {
            let r = Rig()
            defer { r.cleanup() }
            r.light.isAvailable = false
            let c = r.launch(.music)
            r.light.isOn = false
            r.light.isAvailable = true
            c.menuOpened()
            precondition(c.prepared && !c.enabled && r.audio.requests.isEmpty && r.light.switches == 0)
            c.toggle()
            c.menuOpened()
            precondition(c.audio == .starting && r.audio.requests.count == 1)
            precondition(c.handBack(keepOff: false) && r.audio.stops == 1)
        }
        print("PASS delayed detection honors logo power and starts Music only once after switching on")
    }

    private static func verifySettings() {
        do {
            let r = Rig()
            defer { r.cleanup() }
            let first = r.launch()
            precondition(first.startupMode == nil && first.mode == .steady)
            precondition(first.maximumNits == nil && first.lowPowerPolicy == .exceptAgents)
            precondition(first.menuIcon == .sun && first.flashPattern == .double && first.flashDelay == 15)
            first.mode = .breathe
            precondition(first.handBack(keepOff: false))
            let lastUsed = r.launch()
            precondition(lastUsed.mode == .breathe)
            lastUsed.startupMode = .battery
            lastUsed.maximumNits = 30
            lastUsed.lowPowerPolicy = .pauseAll
            lastUsed.menuIcon = .bulb
            lastUsed.flashPattern = .pulse
            lastUsed.flashDelay = 30
            precondition(lastUsed.mode == .breathe && lastUsed.handBack(keepOff: false))
            let explicit = r.launch()
            precondition(explicit.mode == .battery && explicit.startupMode == .battery)
            precondition(explicit.maximumNits == 30 && explicit.lowPowerPolicy == .pauseAll)
            precondition(explicit.menuIcon == .bulb && explicit.flashPattern == .pulse && explicit.flashDelay == 30)
            explicit.startupMode = nil
            precondition(explicit.handBack(keepOff: false))
            let current = r.launch()
            precondition(current.mode == .battery && current.startupMode == nil)
            current.mode = .agents
            current.flashDelay = -3
            precondition(current.flashDelay == 15)
            current.flashDelay = 0
            precondition(current.handBack(keepOff: false))
            let resumed = r.launch()
            precondition(resumed.mode == .agents && resumed.startupMode == nil && resumed.flashDelay == 0)
            print("PASS last-used and explicit startup, persisted cap, power policy, icon, flash pattern and zero delay")
        }
        do {
            let r = Rig()
            defer { r.cleanup() }
            let c = r.launch()
            c.brightness = 1
            c.maximumNits = 25
            precondition(c.topNits == 25 && c.targetNits == 25 && c.brightness == 1)
            let spoken = c.brightnessAccessibilityValue
            let displayed = c.brightnessValue
            c.brightness = 0.9
            precondition(c.brightnessValue == displayed && c.brightnessAccessibilityValue != spoken)
            precondition(c.brightnessAccessibilityValue.contains(displayed))
            c.brightness = 1
            print("PASS capped brightness announces slider movement and the effective limit")
            c.maximumNits = Int.min
            precondition(c.maximumNits == 1)
            precondition(c.topNits == 10 && c.targetNits == 10)
            c.maximumNits = Int.max
            precondition(c.maximumNits == 100_000)
            precondition(c.topNits == 160 && c.targetNits == 160)
            c.systemChanged(lowPower: true)
            let writes = r.light.attempts
            c.maximumNits = 20
            precondition(c.paused && c.targetNits == nil && r.light.attempts == writes)
            c.lowPowerPolicy = .keepRunning
            precondition(!c.paused && c.targetNits == 20)
            c.systemChanged(screenLocked: true)
            precondition(c.paused)
            c.systemChanged(screenLocked: false)
            c.mode = .agents
            c.lowPowerPolicy = .pauseAll
            precondition(c.paused && c.tickInterval == nil)
            c.lowPowerPolicy = .exceptAgents
            precondition(!c.paused && c.tickInterval != nil)
            c.lowPowerPolicy = .keepRunning
            c.systemChanged(displayAsleep: true)
            precondition(c.paused && c.tickInterval == nil)
            c.systemChanged(displayAsleep: false, lowPower: false)
            for mode in GlowMode.allCases {
                c.mode = mode
                if mode == .music { r.audio.requests.last?(nil) }
                r.advance(c)
                precondition(c.topNits == 20 && (10...20).contains(c.targetNits ?? -1), mode.title)
            }
            c.mode = .steady
            c.maximumNits = nil
            precondition(c.brightness == 1 && c.targetNits == 160)
            print("PASS room floor and ceiling, cap across five modes, paused edits, Low Power policies, lock and sleep")
        }
        do {
            let r = Rig()
            defer { r.cleanup() }
            r.additional[.codex] = (.needs, Date())
            let c = r.launch(.steady)
            c.startupMode = .music
            c.settingsOpened()
            precondition(c.agentLinks[.codex] == .installed && c.agentLinks[.claude] == .installed)
            c.changeAgent(.gemini, connect: true)
            precondition(c.agentLinks[.gemini] == .installed && c.mode == .steady)
            r.additional.removeValue(forKey: .codex)
            c.settingsOpened()
            precondition(c.agentLinks[.codex] == .off && c.agentStates.isEmpty)
            precondition(c.audio == .stopped && r.audio.requests.isEmpty)
            c.toggle()
            precondition(c.handBack(keepOff: true))
            let off = r.launch()
            off.settingsOpened()
            precondition(off.mode == .music && !off.enabled && r.audio.requests.isEmpty)
            off.brightness = 0.9
            off.maximumNits = 12
            off.musicIntensity = 0.3
            off.breatheSpeed = 1
            off.strobe = true
            off.lowPowerPolicy = .keepRunning
            off.menuIcon = .dot
            off.flashPattern = .single
            off.flashDelay = 60
            let login = off.loginStatus
            let switches = r.light.switches
            let writes = r.light.attempts
            off.restoreDefaults()
            off.settingsOpened()
            precondition(off.mode == .steady && off.startupMode == nil && off.maximumNits == nil)
            precondition(off.brightness == 0.5 && off.breatheSpeed == 0.4 && off.musicIntensity == 0.6 && !off.strobe)
            precondition(off.lowPowerPolicy == .exceptAgents && off.menuIcon == .sun)
            precondition(off.flashPattern == .double && off.flashDelay == 15 && off.loginStatus == login)
            precondition(off.agentLinks[.gemini] == .installed && off.agentLinks[.claude] == .installed)
            precondition(!off.enabled && !r.light.isOn && r.light.switches == switches && r.light.attempts == writes)
            precondition(off.handBack(keepOff: true))
            let reset = r.launch()
            precondition(reset.mode == .steady && reset.startupMode == nil && reset.maximumNits == nil)
            precondition(!reset.enabled && r.audio.requests.isEmpty)
            print("PASS agent settings outside Agents, silent settings open, reset preserves power, links and simulated login state")
        }
        do {
            let r = Rig()
            defer { r.cleanup() }
            r.light.isAvailable = false
            let c = r.launch(.music)
            c.settingsOpened()
            c.restoreDefaults()
            precondition(!c.available && !c.prepared && !c.enabled && c.tickInterval == nil)
            precondition(r.audio.requests.isEmpty && r.light.switches == 0 && r.light.attempts == 0)
            print("PASS unsupported hardware settings and reset avoid audio and logo writes")
        }
        // Use synthetic idle time and request age. The real keyboard and
        // active session are not involved in checking the flash patterns.
        let pattern = FlashPattern.double
        let waiting = pattern.phase(idle: 14, age: 10, delay: 15)
        let initial = pattern.phase(idle: 15, age: 1, delay: 15)
        let active = pattern.phase(idle: 15, age: 2, delay: 15)
        precondition(waiting == .waitingForIdle && pattern.level(at: 0.4, phase: waiting) == 1)
        precondition(initial == .initialHold && pattern.level(at: 0.4, phase: initial) == 1)
        precondition(active == .pattern && pattern.level(at: 0.4, phase: active) == 0)
        precondition(pattern.level(at: 0.5, phase: active) == 1)
        let immediate = FlashPattern.single.phase(idle: 0, age: 0, delay: 0)
        precondition(FlashPattern.single.level(at: 0.5, phase: immediate) == 0)
        let trough = FlashPattern.pulse.level(at: 1, phase: FlashPattern.pulse.phase(idle: 60, age: 10, delay: 60))
        precondition(trough > 0 && trough < 1)
        precondition(FlashPattern.steady.level(at: 1, phase: .pattern) == 1)
        print("PASS immediate and delayed alerts, request grace period, single and double flash, pulse and steady")
    }

    private static func verifyMenuStates() {
        let r = Rig()
        defer { r.cleanup() }
        r.light.isOn = false
        let c = r.launch(.battery)
        precondition(!c.hasBatteryReading && !c.hasRoomReading && c.targetNits == nil)
        precondition(c.menuStatus.previewSymbol == "power" && c.hotKeyAvailable)
        r.charge = nil
        c.toggle()
        precondition(c.hasRoomReading && !c.hasBatteryReading)
        precondition(!(c.menuStatus.title + c.menuStatus.detail).contains("100%"))
        r.charge = 0.5
        r.advance(c, by: 3)
        precondition(c.hasBatteryReading && c.batteryPercent == 0.5 && c.targetNits == 25)
        r.charge = .nan
        r.light.canReadRoom = false
        r.advance(c, by: 3)
        precondition(!c.hasBatteryReading && !c.hasRoomReading)
        r.charge = 0.5
        r.light.canReadRoom = true
        r.advance(c, by: 3)
        precondition(c.hasBatteryReading && c.hasRoomReading)
        c.systemChanged(lowPower: true)
        precondition(c.menuStatus.previewSymbol == "pause.circle" && c.targetNits == nil && c.glow == 0)
        precondition(!c.hasBatteryReading && !c.hasRoomReading)
        c.systemChanged(lowPower: false)
        c.mode = .breathe
        for (speed, seconds) in [(0.0, 8.0), (0.5, 5.0), (1.0, 2.0)] {
            c.breatheSpeed = speed
            precondition(c.breathePeriod == seconds)
            c.tick(at: 0)
            // The driver skips changes of at most 0.4 nits, including a
            // first frame very close to the minimum as the mode starts.
            precondition(abs((c.targetNits ?? 0) - 10) <= 0.4)
            c.tick(at: seconds / 2)
            precondition(abs((c.targetNits ?? 0) - 40) <= 0.4)
        }
        c.mode = .music
        c.musicIntensity = 0.1
        r.audio.requests.last?(nil)
        precondition(c.topNits == 40 && abs((c.targetNits ?? 0) - 22.48) < 0.001)
        c.retryMusic()
        r.audio.requests.last?("Unavailable audio source")
        precondition(c.targetNits == nil && c.glow == 0 && c.menuStatus.previewSymbol == "speaker.slash.fill")
        print("PASS cold battery, unavailable and restored readings, pause, speed endpoints, music limit vs target and failure")

        r.additional[.codex] = (.needs, Date())
        c.mode = .agents
        precondition(c.menuStatus.attention && c.menuStatus.title.contains("Codex"))
        r.additional[.codex] = (.needs, Date(timeIntervalSinceNow: -901))
        r.advance(c)
        precondition(c.agentLinks[.codex] == .installed && c.agentStates[.codex] == nil && !c.menuStatus.attention)
        r.agentFailure = "Cannot read settings. Check file access."
        c.changeAgent(.gemini, connect: true)
        precondition(c.agentMessageIsError && c.agentMessage?.contains("Check file access") == true)
        c.dismissAgentMessage()
        precondition(c.agentMessage == nil && !c.agentMessageIsError)
        r.agentFailure = nil
        c.changeAgent(.gemini, connect: true)
        precondition(c.agentMessage != nil && !c.agentMessageIsError && c.agentLinks[.gemini] == .installed)
        c.toggle()
        precondition(c.agentStates.isEmpty && c.menuStatus.previewSymbol == "power" && !c.menuStatus.attention)
        print("PASS agent attention, expired signal with installation intact, dismissible failure, success and off")
    }

    /// Measure public AppKit key-view bounds in top-left menu coordinates.
    /// This checks layout only. It does not synthesize clicks or keyboard input.
    private static func keyFrames(in root: NSView, window: NSWindow) -> [CGRect] {
        window.recalculateKeyViewLoop()
        var seen = Set<ObjectIdentifier>()
        var frames: [CGRect] = []
        var next = root.nextKeyView
        while let key = next, seen.insert(ObjectIdentifier(key)).inserted {
            next = key.nextKeyView
            guard key !== root, key.isDescendant(of: root), !key.isHiddenOrHasHiddenAncestor else { continue }
            var frame = root.convert(key.bounds, from: key)
            if !root.isFlipped { frame.origin.y = root.bounds.height - frame.maxY }
            if !frame.isEmpty && !frames.contains(frame) { frames.append(frame) }
        }
        return frames
    }

    private static func render(in folder: URL) throws {
        _ = NSApplication.shared
        let prompt = Controller.logoOffAlert()
        precondition(prompt.buttons.map(\.title) == ["Keep It Off", "Turn It Back On", "Cancel"])
        precondition(prompt.buttons.map(\.keyEquivalent) == ["\r", "t", "\u{1b}"])
        precondition(prompt.buttons[1].keyEquivalentModifierMask == .command)
        print("PASS logo-off prompt offers Return, Command-T and Escape")
        var referenceModes: [CGRect]?
        var referenceBrightness: CGRect?
        func prepare(_ view: NSView, dark: Bool, highContrast: Bool = false) -> NSWindow {
            view.appearance = NSAppearance(named: highContrast
                ? (dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua)
                : (dark ? .darkAqua : .aqua))
            view.setFrameSize(view.fittingSize)
            let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: true)
            window.appearance = view.appearance
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.12))
            window.setContentSize(view.fittingSize)
            view.layoutSubtreeIfNeeded()
            return window
        }
        func save(_ view: NSView, file: String) throws {
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(file))
        }
        func captureSettings(_ tab: SettingsTab, _ c: Controller, name: String? = nil) throws {
            c.settingsOpened()
            for dark in [false, true] {
                let file = "settings-" + (name ?? tab.rawValue) + (dark ? "-dark.png" : "-light.png")
                let view = NSHostingView(rootView: SettingsView(initialTab: tab).environmentObject(c)
                    .environment(\.controlActiveState, .key)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .environment(\.colorScheme, dark ? .dark : .light))
                let window = prepare(view, dark: dark)
                defer { window.contentView = nil }
                let size = view.bounds.size
                precondition(size.width == 560 && (460...600).contains(size.height), "\(file): \(size)")
                let frames = keyFrames(in: view, window: window)
                try save(view, file: file)
                print("PASS", file, size, "key frames", frames.count)
            }
        }
        func capture(_ name: String, _ c: Controller, limit: CGFloat = 600,
                     reduced: Bool = false, checkControls: Bool = false, accent: Color? = nil,
                     highContrast: Bool = false) throws {
            for dark in [false, true] {
                let file = name + (dark ? "-dark.png" : "-light.png")
                let view = NSHostingView(rootView: MenuView(heightLimit: limit, reduceMotionOverride: reduced)
                    .environmentObject(c)
                    .accentColor(accent)
                    .environment(\.controlActiveState, .key)
                    .background(dark ? Color(white: 0.13) : Color(white: 0.94))
                    .environment(\.colorScheme, dark ? .dark : .light))
                let window = prepare(view, dark: dark, highContrast: highContrast)
                defer { window.contentView = nil }
                let size = view.bounds.size
                precondition(size.width == 320 && size.height > 0 && size.height <= limit + 0.5, "\(file) exceeds limit: \(size)")
                let keys = keyFrames(in: view, window: window)
                let shown = keys.filter { view.bounds.insetBy(dx: -1, dy: -1).contains($0) }
                // Both full-width commands must fit even without a light or
                // when a long failure message forces the middle to scroll.
                guard let quit = shown.last(where: {
                    $0.width >= 240 && (16...44).contains($0.height) && $0.maxY >= size.height - 20
                }) else { preconditionFailure("\(file): missing visible Quit, \(keys)") }
                guard let settings = shown.last(where: {
                    $0.width >= 240 && abs($0.height - 27) <= 1
                    && $0.maxY <= quit.minY + 1 && $0.maxY >= quit.minY - 16
                }) else { preconditionFailure("\(file): missing visible Settings, \(keys)") }
                if checkControls {
                    let candidates = shown.filter { (35...77).contains($0.width) && (30...90).contains($0.height) }
                    let rows = candidates.map { cell in
                        candidates.filter { abs($0.midY - cell.midY) <= 1 }.sorted { $0.minX < $1.minX }
                    }
                    guard let row = rows.first(where: { $0.count == GlowMode.allCases.count }),
                          let bottom = row.map(\.maxY).max(),
                          let brightness = shown.first(where: { $0.width > 180 && $0.height <= 24 && $0.minY >= bottom }) else {
                        preconditionFailure("\(file): expected five aligned mode buttons above brightness, \(keys)")
                    }
                    if let referenceModes, let referenceBrightness {
                        for (expected, actual) in zip(referenceModes + [referenceBrightness], row + [brightness]) {
                            precondition(abs(expected.midX - actual.midX) <= 1 && abs(expected.midY - actual.midY) <= 1,
                                         "\(file): control moved from \(expected) to \(actual)")
                        }
                    } else {
                        referenceModes = row
                        referenceBrightness = brightness
                    }
                    print("LAYOUT", file, "modes", row, "brightness", brightness)
                }
                try save(view, file: file)
                print("PASS", file, size, "Settings", settings, "Quit", quit)
            }
        }

        let r = Rig()
        defer { r.cleanup() }
        r.event = (.working, Date())
        r.additional = [.codex: (.needs, Date()), .gemini: (.waiting, Date()), .grokBot: (.waiting, Date())]
        let c = r.launch()
        for tab in SettingsTab.allCases { try captureSettings(tab, c) }
        c.maximumNits = 5
        try captureSettings(.lighting, c, name: "cap")
        c.maximumNits = nil
        precondition(c.mode == .steady && r.audio.requests.isEmpty)
        c.musicIntensity = 0.1
        for mode in GlowMode.allCases {
            c.mode = mode
            if mode == .breathe { c.tick(at: c.breathePeriod / 2) }
            if mode == .music { r.audio.requests.last?(nil) }
            try capture(mode.rawValue, c, checkControls: true)
        }
        try capture("accent", c, checkControls: true, accent: .yellow)
        try capture("contrast", c, checkControls: true, accent: .yellow, highContrast: true)
        r.additional[.codex] = (.needs, Date(timeIntervalSinceNow: -30))
        r.idle = 20
        r.advance(c)
        precondition(c.menuStatus.detail == "Double flash")
        c.tick(at: 0.1) // Capture the bright part of a pair regardless of render duration.
        try capture("double", c, checkControls: true)
        c.maximumNits = 5
        try capture("minimum", c, reduced: true)
        c.maximumNits = nil
        r.event = (.waiting, Date())
        r.additional[.codex] = (.waiting, Date())
        r.advance(c)
        precondition(c.agentStates[.codex] == .waiting)
        try capture("idle", c)
        r.additional[.codex] = (.needs, Date(timeIntervalSinceNow: -901))
        r.advance(c)
        precondition(c.agentLinks[.codex] == .installed && c.agentStates[.codex] == nil)
        try capture("expired", c)
        c.toggle()
        try capture("off", c)
        c.toggle()
        c.mode = .breathe
        c.tick(at: 0)
        try capture("dim", c)
        c.mode = .music
        r.audio.requests.last?(nil)
        try capture("reduced", c, reduced: true)
        c.systemChanged(lowPower: true)
        try capture("paused", c)
        c.systemChanged(lowPower: false)
        r.audio.requests.last?("Allow Lidlight under System Settings > Privacy & Security > Screen & System Audio Recording.")
        try capture("denied", c)
        c.retryMusic()
        r.audio.requests.last?("The selected audio output is no longer available. Code 561.")
        try capture("audio-error", c)

        let cold = Rig()
        defer { cold.cleanup() }
        cold.light.isOn = false
        cold.charge = nil
        cold.shortcut = false
        let battery = cold.launch(.battery)
        try capture("cold", battery)
        battery.toggle()
        try capture("unknown", battery)

        let empty = Rig()
        defer { empty.cleanup() }
        empty.connected = false
        let first = empty.launch(.agents)
        try capture("empty", first)
        try captureSettings(.agents, first, name: "connections")
        first.changeAgent(.codex, connect: true)
        try capture("codex-review", first)
        try captureSettings(.agents, first, name: "codex-review")
        first.toggle()
        try capture("codex-off", first)

        let intro = Rig(musicIntroAccepted: false)
        defer { intro.cleanup() }
        let music = intro.launch(.music)
        try capture("music-intro", music, checkControls: true)
        precondition(intro.audio.requests.isEmpty)

        let mixed = Rig()
        defer { mixed.cleanup() }
        mixed.shortcut = false
        mixed.links = [.claude: .update, .gemini: .unreadable, .geminiCLI: .disabled]
        mixed.additional = [.codex: (.waiting, Date()), .grokBot: (.working, Date())]
        let agents = mixed.launch(.agents)
        try capture("setup", agents)
        mixed.agentFailure = "The settings file changed during the update. Check the current file and try connecting again."
        agents.changeAgent(.claude, connect: true)
        try capture("error", agents)
        try captureSettings(.agents, agents, name: "agent-error")
        mixed.light.failure = "The logo mapping could not be verified. Check that the original table is present and try restoring it again."
        agents.brightness = 0.7
        mixed.advance(agents)
        mixed.advance(agents)
        precondition(agents.lightError != nil && agents.agentMessageIsError && !agents.hotKeyAvailable)
        try capture("stacked", agents)
        try capture("limited", agents, limit: 480)

        let hardware = Rig()
        defer { hardware.cleanup() }
        hardware.light.canPrepare = false
        try capture("recovery", hardware.launch())
        hardware.light.isAvailable = false
        let unavailable = hardware.launch()
        precondition(!unavailable.available && hardware.light.attempts == 0)
        try capture("unavailable", unavailable)
        let quitRig = Rig()
        defer { quitRig.cleanup() }
        let failedQuit = quitRig.launch()
        quitRig.light.canRestore = false
        precondition(!failedQuit.handBack(keepOff: false))
        try capture("quit-error", failedQuit)
    }
}
