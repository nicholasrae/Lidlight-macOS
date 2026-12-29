import AppKit
import Combine
import IOKit.ps
import ServiceManagement

enum GlowMode: String, CaseIterable, Identifiable {
    case steady, breathe, battery, music, agents
    var id: String { rawValue }
    var title: String {
        switch self {
        case .steady: "Steady"
        case .breathe: "Breathe"
        case .battery: "Battery"
        case .music: "Music"
        case .agents: "Agents"
        }
    }
    var symbol: String {
        switch self {
        case .steady: "sun.max.fill"
        case .breathe: "wind"
        case .battery: "battery.75percent"
        case .music: "music.note"
        case .agents: "sparkles"
        }
    }
}

@MainActor protocol LightDriver: AnyObject {
    var isAvailable: Bool { get }
    var lastWrittenNits: Double { get }
    func prepare() throws
    func readOn() throws -> Bool
    func state() -> LogoLight.State?
    func setOn(_ on: Bool) throws
    func setNits(_ nits: Double) throws
    func restoreAppleBehaviour(turnOn: Bool) throws
}
extension LogoLight: LightDriver {}

@MainActor protocol MusicDriver: AnyObject {
    func startAsync(done: @escaping @MainActor @Sendable (String?) -> Void)
    func stopAsync()
    func level() -> Double
}
extension MusicTap: MusicDriver {}

@MainActor struct AgentClient {
    var status: (AgentProvider) -> AgentLink
    var read: (AgentProvider) -> (AgentState, Date)?
    var connect: (AgentProvider) throws -> Void
    var disconnect: (AgentProvider) throws -> Void
    static let live = AgentClient(status: AgentHooks.link, read: AgentHooks.readState,
                                  connect: AgentHooks.connect, disconnect: AgentHooks.disconnect)
}

@MainActor
final class Controller: ObservableObject {
    static let shared = Controller(light: LogoLight.shared, music: MusicTap(), agents: .live, defaults: .standard)

    private let light: any LightDriver
    private let music: any MusicDriver
    private let agents: AgentClient
    private let defaults: UserDefaults
    private let batteryReader: (() -> Double?)?
    private let idleReader: () -> TimeInterval
    private let simulatedShortcutAvailable: Bool

    let shortcut: LogoShortcut
    let notifications: AgentNotifications
    private var shortcutChanges: AnyCancellable?
    private var resetting = false

    @Published var startupMode: GlowMode? {
        didSet {
            defaults.set(startupMode?.rawValue, forKey: "startupMode")
            if startupMode == nil { defaults.set(mode.rawValue, forKey: "mode") }
        }
    }
    @Published var menuIcon: MenuIcon {
        didSet { defaults.set(menuIcon.rawValue, forKey: "menuIcon") }
    }
    @Published var lowPowerPolicy: LowPowerPolicy {
        didSet {
            defaults.set(lowPowerPolicy.rawValue, forKey: "lowPowerPolicy")
            if lowPower && !resetting && oldValue != lowPowerPolicy { reconcile() }
        }
    }
    @Published private var brightnessLimit: Int?
    var maximumNits: Int? {
        get { brightnessLimit }
        set {
            let value = newValue.map { min(100_000, max(1, $0)) }
            guard value != brightnessLimit else { return }
            brightnessLimit = value
            defaults.set(value, forKey: "maximumNits")
            if !resetting { updateTarget() }
        }
    }
    @Published var flashPattern: FlashPattern {
        didSet {
            defaults.set(flashPattern.rawValue, forKey: "flashPattern")
            if mode == .agents && !resetting { updateTarget() }
        }
    }
    @Published private var delaySeconds: Int
    var flashDelay: Int {
        get { delaySeconds }
        set {
            let value = FlashPattern.delays.contains(newValue) ? newValue : 15
            guard delaySeconds != value else { return }
            delaySeconds = value
            defaults.set(value, forKey: "flashDelay")
            if mode == .agents && !resetting { updateTarget() }
        }
    }
    @Published private(set) var enabled = false
    @Published var mode: GlowMode {
        didSet {
            guard mode != oldValue else { return }
            defaults.set(mode.rawValue, forKey: "mode")
            dismissAgentMessage()
            if oldValue == .battery {
                hasBatteryReading = false
                batteryPercent = 1
            }
            if mode == .agents { refreshConnection() } else { clearAgentDisplay() }
            if !resetting { reconcile() }
        }
    }
    @Published var brightness: Double {
        didSet {
            defaults.set(brightness, forKey: "brightness")
            if brightness != oldValue && !resetting { updateTarget() }
        }
    }
    @Published var breatheSpeed: Double { didSet { defaults.set(breatheSpeed, forKey: "breatheSpeed") } }
    @Published var musicIntensity: Double { didSet { defaults.set(musicIntensity, forKey: "musicIntensity") } }
    @Published var strobe: Bool { didSet { defaults.set(strobe, forKey: "strobe") } }

    @Published private(set) var available = false
    @Published private(set) var prepared = false
    @Published private(set) var pauseReason: String?
    @Published private(set) var targetNits: Double?
    // The driver can retain fallback values through a missing sample. Only
    // report measurements in the menu after a successful read in this run.
    @Published private(set) var hasRoomReading = false
    @Published private(set) var hasBatteryReading = false
    @Published private(set) var range: (min: Double, max: Double) = (12.5, 180)
    @Published private(set) var batteryPercent: Double = 1
    @Published private(set) var agentLinks: [AgentProvider: AgentLink] = [:]
    @Published private(set) var agentStates: [AgentProvider: AgentState] = [:]
    @Published private(set) var hasSeenCodexSignal = false
    var awaitingCodexSignal: Bool { agentLinks[.codex] == .installed && !hasSeenCodexSignal }
    @Published private(set) var requestPhase: FlashPattern.Phase = .pattern
    @Published private(set) var leadingAgent: AgentProvider?
    var agentState: AgentState { leadingAgent.flatMap { agentStates[$0] } ?? .unknown }
    @Published private(set) var agentMessage: String?
    @Published private(set) var agentMessageIsError = false
    @Published private(set) var lightError: String?
    var hotKeyAvailable: Bool { shortcut.available }
    @Published private(set) var loginStatus: SMAppService.Status = .notRegistered
    @Published private(set) var loginError: String?

    enum AudioStatus: Equatable { case stopped, starting, running, failed(String) }
    @Published private(set) var audio: AudioStatus = .stopped
    // Local first-use explanation only. macOS manages recording permission.
    @Published private(set) var musicIntroAccepted: Bool
    private var audioGeneration = 0

    private var displayAsleep = false
    private var screenLocked = false
    private var lowPower = false
    private var pendingOn = false
    private var pendingRefresh = true
    private var failedWrites = 0
    private var nextRetry: TimeInterval = 0
    private var nextEnvironment: TimeInterval = 0
    private var nextAgent: TimeInterval = 0
    private var agentStateSince = Date()
    private var timer: Timer?
    private(set) var detectionRetry: Timer?
    private var live = false
    private var launched = false
    private var signalSources: [DispatchSourceSignal] = []
    private var stopping = false
    private var handedBack = false
    private var keepOffRequested: Bool?
    private var lastToggleRequest: Bool?
    private let start = ProcessInfo.processInfo.systemUptime
    private var time: TimeInterval { ProcessInfo.processInfo.systemUptime - start }

    init(light: any LightDriver, music: any MusicDriver, agents: AgentClient, defaults: UserDefaults,
         batteryReader: (() -> Double?)? = nil, shortcutAvailable: Bool = false,
         idleReader: @escaping () -> TimeInterval = {
             CGEventType(rawValue: ~0).map {
                 CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
             } ?? 0
         }) {
        self.light = light
        self.music = music
        self.agents = agents
        self.defaults = defaults
        self.batteryReader = batteryReader
        self.idleReader = idleReader
        musicIntroAccepted = defaults.bool(forKey: "musicIntroAccepted")
        self.simulatedShortcutAvailable = shortcutAvailable
        func slider(_ key: String, _ fallback: Double) -> Double {
            guard let value = (defaults.object(forKey: key) as? NSNumber)?.doubleValue,
                  value.isFinite else { return fallback }
            return max(0, min(1, value))
        }
        shortcut = LogoShortcut(defaults: defaults)
        notifications = AgentNotifications(defaults: defaults)
        let startMode = defaults.string(forKey: "startupMode").flatMap(GlowMode.init(rawValue:))
        startupMode = startMode
        mode = startMode ?? defaults.string(forKey: "mode").flatMap(GlowMode.init(rawValue:)) ?? .steady
        menuIcon = defaults.string(forKey: "menuIcon").flatMap(MenuIcon.init(rawValue:)) ?? .sun
        lowPowerPolicy = defaults.string(forKey: "lowPowerPolicy").flatMap(LowPowerPolicy.init(rawValue:)) ?? .exceptAgents
        let cap = defaults.integer(forKey: "maximumNits")
        brightnessLimit = (1...100_000).contains(cap) ? cap : nil
        flashPattern = defaults.string(forKey: "flashPattern").flatMap(FlashPattern.init(rawValue:)) ?? .double
        let delay = defaults.object(forKey: "flashDelay") as? Int
        delaySeconds = delay.flatMap { FlashPattern.delays.contains($0) ? $0 : nil } ?? 15
        brightness = slider("brightness", 0.5)
        breatheSpeed = slider("breatheSpeed", 0.4)
        musicIntensity = slider("musicIntensity", 0.6)
        strobe = defaults.bool(forKey: "strobe")
        shortcutChanges = shortcut.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    // MARK: Lifecycle

    func launch(observeSystem: Bool = true) {
        guard !launched, !stopping else { return }
        launched = true
        live = observeSystem
        if live {
            refreshLogin()
            installSignalHandlers()
            registerSystemObservers()
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            // A login launch can happen while the user session is already locked.
            if let session = CGSessionCopyCurrentDictionary() as? [String: Any] {
                screenLocked = session["CGSSessionScreenIsLocked"] as? Bool == true
            }
            displayAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        }
        if mode == .agents { refreshConnection() }
        detectLightAfterWakeOrLaunch()
    }

    // CoreBrightness can start answering a little after login or display wake.
    // Try once more, without polling Macs that have no illuminated logo.
    private func detectLightAfterWakeOrLaunch() {
        detectLight()
        guard !available, !stopping, !displayAsleep else { return }
        detectionRetry?.invalidate()
        let retry = Timer(fire: Date(timeIntervalSinceNow: 2), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.detectionRetry = nil
                if !self.displayAsleep { self.detectLight() }
            }
        }
        detectionRetry = retry
        if live { RunLoop.main.add(retry, forMode: .common) }
    }

    private func detectLight() {
        guard launched, !stopping, !available, light.isAvailable else { return }
        detectionRetry?.invalidate()
        detectionRetry = nil
        available = true
        shortcut.start(live: live, simulatedAvailable: simulatedShortcutAvailable) { [weak self] in self?.toggle() }
        notifications.start(live: live)
        prepareLight()
    }

    private func prepareLight() {
        do {
            try light.prepare()
            enabled = try light.readOn()
            prepared = true
            lightError = nil
            failedWrites = 0
            nextRetry = 0
            pendingOn = false
            reconcile()
        } catch {
            prepared = false
            lightError = "Logo control paused. " + error.localizedDescription
            reconcile()
        }
    }

    var quitting: Bool { stopping }
    var paused: Bool { pauseReason != nil }

    func retryLight() {
        if stopping { quit(); return }
        if !available { detectLight(); return }
        if !prepared { prepareLight(); return }
        if let desired = lastToggleRequest { setEnabled(desired); return }
        failedWrites = 0
        nextRetry = 0
        lightError = nil
        reconcile()
    }

    @discardableResult
    func handBack(keepOff: Bool) -> Bool {
        guard !handedBack else { return true }
        stopping = true
        keepOffRequested = keepOff
        detectionRetry?.invalidate()
        detectionRetry = nil
        timer?.invalidate()
        timer = nil
        stopAudio()
        notifications.pause()
        invalidateReadings()
        if prepared {
            do {
                try light.restoreAppleBehaviour(turnOn: !keepOff)
                if keepOff, try light.readOn() { try light.setOn(false) }
            } catch {
                lightError = "Couldn’t restore the logo. " + error.localizedDescription
                return false
            }
        }
        handedBack = true
        lightError = nil
        return true
    }

    // Normal app termination can be cancelled if restoring the original table failed.
    func shouldTerminate() -> Bool {
        let keepOff = keepOffRequested ?? !(lastToggleRequest ?? enabled)
        if handBack(keepOff: keepOff) { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Lidlight couldn’t restore the logo"
        alert.informativeText = (lightError ?? "") + "\nThe recovery copy will be kept. Quitting now may leave the last brightness in place."
        alert.addButton(withTitle: "Retry")
        alert.addButton(withTitle: "Stay Open").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Quit Anyway").hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn: return handBack(keepOff: keepOff)
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    func finishTermination() {
        for _ in 0..<3 {
            if handBack(keepOff: keepOffRequested ?? !(lastToggleRequest ?? enabled)) { return }
        }
        NSLog("Lidlight: %@", lightError ?? "Restore failed. Recovery copy retained.")
    }

    static func logoOffAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Keep the logo off?"
        alert.informativeText = "Press Return to leave the logo off, ⌘T to turn it back on, or Escape to keep using Lidlight."
        alert.addButton(withTitle: "Keep It Off")
        let turnOn = alert.addButton(withTitle: "Turn It Back On")
        turnOn.keyEquivalent = "t"
        turnOn.keyEquivalentModifierMask = .command
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        return alert
    }

    func quit() {
        if prepared && !(lastToggleRequest ?? enabled) && keepOffRequested == nil {
            NSApp.activate(ignoringOtherApps: true)
            switch Self.logoOffAlert().runModal() {
            case .alertFirstButtonReturn: keepOffRequested = true
            case .alertSecondButtonReturn: keepOffRequested = false
            default: return
            }
        }
        NSApp.terminate(nil)
    }

    // MARK: Power, capture and scheduling

    func systemChanged(displayAsleep: Bool? = nil, screenLocked: Bool? = nil, lowPower: Bool? = nil) {
        if let displayAsleep { self.displayAsleep = displayAsleep }
        if let screenLocked { self.screenLocked = screenLocked }
        if let lowPower { self.lowPower = lowPower }
        if displayAsleep == false && !available {
            detectLightAfterWakeOrLaunch()
            return
        }
        reconcile()
    }

    private var pause: String? {
        if displayAsleep { return "Display is asleep" }
        if screenLocked && mode != .agents { return "Screen is locked" }
        if lowPower && (lowPowerPolicy == .pauseAll || (lowPowerPolicy == .exceptAgents && mode != .agents)) {
            return "Low Power Mode is on"
        }
        return nil
    }

    private var active: Bool {
        prepared && enabled && !paused && !stopping && failedWrites < 3 && lastToggleRequest == nil
    }

    func toggle() { setEnabled(!enabled) }

    func setEnabled(_ on: Bool) {
        guard prepared, !stopping else { return }
        // Turning off always stops capture immediately, even if the switch write fails.
        if !on { stopAudio() }
        do {
            pendingOn = on && pause != nil
            if !pendingOn { try light.setOn(on) }
            enabled = on
            lastToggleRequest = nil
            failedWrites = 0
            nextRetry = 0
            lightError = nil
        } catch {
            lastToggleRequest = on
            lightError = "Couldn’t switch the logo " + (on ? "on. " : "off. ") + error.localizedDescription
        }
        reconcile()
    }

    private func reconcile() {
        let reason = enabled ? pause : nil
        if pauseReason != reason { pauseReason = reason }
        pendingRefresh = true
        if active && pendingOn {
            do {
                try light.setOn(true)
                pendingOn = false
            } catch {
                pendingOn = false
                enabled = false
                lastToggleRequest = true
                lightError = "Couldn’t switch the logo on. " + error.localizedDescription
            }
        }
        if active && mode == .music {
            if audio == .stopped { startAudio() }
        } else {
            stopAudio()
        }
        if active {
            nextEnvironment = 0
            nextAgent = 0
            tick()
        } else {
            if targetNits != nil { targetNits = nil }
            invalidateReadings()
            clearAgentDisplay()
            schedule()
        }
    }

    func confirmMusic() {
        guard !musicIntroAccepted, active, mode == .music else { return }
        defaults.set(true, forKey: "musicIntroAccepted")
        musicIntroAccepted = true
        reconcile()
    }

    private func startAudio() {
        guard musicIntroAccepted else { return }
        audioGeneration += 1
        let generation = audioGeneration
        audio = .starting
        music.startAsync { [weak self] error in
            guard let self, self.audioGeneration == generation, self.active, self.mode == .music else { return }
            self.audio = error.map(AudioStatus.failed) ?? .running
            self.pendingRefresh = true
            self.tick()
        }
    }

    private func stopAudio() {
        guard audio != .stopped else { return }
        audioGeneration += 1
        music.stopAsync()
        audio = .stopped
    }

    func retryMusic() {
        guard active, mode == .music else { return }
        stopAudio()
        startAudio()
    }

    var tickInterval: TimeInterval? {
        guard active else { return nil }
        if mode == .music && audio != .running { return nil }
        if failedWrites > 0 { return 0.5 }
        switch mode {
        case .steady, .battery: return 2
        case .breathe: return 0.1
        case .agents:
            if !agentLinks.values.contains(.installed) { return 2 }
            return agentState == .working || agentState == .needs ? 0.1 : 0.5
        case .music: return 0.05
        }
    }

    private func schedule() {
        guard live else { return }
        let interval = tickInterval
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate()
        timer = nil
        guard let interval else { return }
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = interval * 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func tick(at instant: TimeInterval? = nil) {
        defer { schedule() }
        guard active else { return }
        let now = instant ?? time
        if now >= nextEnvironment {
            refreshEnvironment()
            nextEnvironment = now + 2
        }
        if mode == .agents && now >= nextAgent {
            refreshAgentState()
            nextAgent = now + 0.5
        }
        drive(at: now)
    }

    private func updateTarget() {
        pendingRefresh = true
        guard active else { return }
        drive(at: time)
        schedule()
    }

    static let minimumWriteChange = 0.4
    static let workingSpan = 0.65

    private func drive(at now: TimeInterval) {
        guard now >= nextRetry else { return }
        guard mode != .music || audio == .running else {
            if targetNits != nil { targetNits = nil }
            return
        }
        let fraction = max(0, min(1, targetFraction(at: now)))
        let nits = range.min + (topNits - range.min) * fraction
        guard pendingRefresh || abs(nits - light.lastWrittenNits) > Self.minimumWriteChange else { return }
        do {
            try light.setNits(nits)
            failedWrites = 0
            nextRetry = 0
            pendingRefresh = false
            if lightError != nil { lightError = nil }
            if targetNits != nits { targetNits = nits }
        } catch {
            pendingRefresh = true
            failedWrites += 1
            nextRetry = now + 0.5
            if targetNits != nil { targetNits = nil }
            lightError = (failedWrites < 3 ? "Retrying brightness. " : "Brightness paused. ") + error.localizedDescription
            if failedWrites >= 3 {
                stopAudio()
                invalidateReadings()
                clearAgentDisplay()
            }
        }
    }

    var requestedPeak: Double {
        let lo = max(range.min, 0.01), hi = max(range.max, lo)
        return min(hi, max(range.min, lo * pow(hi / lo, brightness)))
    }

    var topNits: Double {
        guard let maximumNits else { return requestedPeak }
        return min(requestedPeak, max(range.min, Double(maximumNits)))
    }

    var glow: Double {
        guard let targetNits else { return 0 }
        let lo = max(range.min, 0.01)
        guard range.max > lo else { return 1 }
        return min(1, max(0, log(max(targetNits, lo) / lo) / log(range.max / lo)))
    }

    var breathePeriod: Double { 8 - 6 * breatheSpeed }

    private func targetFraction(at now: TimeInterval) -> Double {
        switch mode {
        case .steady: return 1
        case .breathe:
            return pow(0.5 - 0.5 * cos(2 * .pi * now / breathePeriod), 1.6)
        case .battery: return max(0.03, batteryPercent)
        case .music:
            let level = music.level()
            if strobe && level > 0.85 { return Int(now * 20).isMultiple(of: 2) ? 1 : 0 }
            return level * (0.4 + 1.2 * musicIntensity)
        case .agents:
            switch agentState {
            case .working:
                return 0.35 + Self.workingSpan * (0.5 - 0.5 * cos(2 * .pi * now / 1.6))
            case .needs:
                let phase = flashPattern.phase(idle: idleReader(), age: Date().timeIntervalSince(agentStateSince),
                                               delay: flashDelay)
                if requestPhase != phase { requestPhase = phase }
                return flashPattern.level(at: now, phase: phase)
            case .waiting, .unknown: return 0.3
            }
        }
    }

    // MARK: Inputs

    private func invalidateReadings() {
        if hasRoomReading { hasRoomReading = false }
        if hasBatteryReading { hasBatteryReading = false }
    }

    private func refreshEnvironment() {
        if let s = light.state(), s.minNits.isFinite, s.maxNits.isFinite,
           s.minNits >= 0, s.maxNits >= s.minNits, s.maxNits > 0, s.maxNits <= 100_000 {
            if range.min != s.minNits || range.max != s.maxNits {
                range = (s.minNits, s.maxNits)
            }
            if !hasRoomReading { hasRoomReading = true }
        } else if hasRoomReading {
            hasRoomReading = false
        }
        guard mode == .battery else { return }
        guard let fraction = readBattery(), fraction.isFinite, (0...1).contains(fraction) else {
            if hasBatteryReading { hasBatteryReading = false }
            return
        }
        if fraction != batteryPercent { batteryPercent = fraction }
        if !hasBatteryReading { hasBatteryReading = true }
    }

    private func readBattery() -> Double? {
        if let batteryReader { return batteryReader() }
        guard live,
              let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let cur = d[kIOPSCurrentCapacityKey] as? Double, cur.isFinite,
                  let capacity = d[kIOPSMaxCapacityKey] as? Double, capacity.isFinite, capacity > 0 else { continue }
            return min(1, max(0, cur / capacity))
        }
        return nil
    }

    @discardableResult
    private func refreshConnection() -> Bool {
        let links = Dictionary(uniqueKeysWithValues: AgentProvider.allCases.map { ($0, agents.status($0)) })
        guard agentLinks != links else { return false }
        // Keep outstanding requests for other providers until the next poll
        // reconciles the complete set. Pausing here would dismiss their alerts.
        agentLinks = links
        if links[.codex] != .installed && hasSeenCodexSignal { hasSeenCodexSignal = false }
        nextAgent = 0
        return true
    }

    private func clearAgentDisplay() {
        notifications.pause()
        if !agentStates.isEmpty { agentStates = [:] }
        if leadingAgent != nil { leadingAgent = nil }
        agentStateSince = Date()
    }

    /// A new idle heartbeat must never obscure another provider's request.
    /// Break ties by event time, then by the stable order of AgentProvider.
    private func refreshAgentState() {
        var states: [AgentProvider: AgentState] = [:]
        var requests: [AgentProvider: Date] = [:]
        var leader: (provider: AgentProvider, state: AgentState, date: Date)?
        for provider in AgentProvider.allCases where agentLinks[provider] == .installed {
            guard let (state, date) = agents.read(provider), state != .unknown,
                  (-5...900).contains(Date().timeIntervalSince(date)) else { continue }
            states[provider] = state
            if provider == .codex && !hasSeenCodexSignal { hasSeenCodexSignal = true }
            if state == .needs { requests[provider] = date }
            if let leader, (leader.state.priority, leader.date) >= (state.priority, date) { continue }
            leader = (provider, state, date)
        }
        if let leader { agentStateSince = leader.date }
        notifications.update(requests)
        if states != agentStates { agentStates = states }
        if leadingAgent != leader?.provider { leadingAgent = leader?.provider }
    }

    func dismissAgentMessage() {
        if agentMessage != nil { agentMessage = nil }
        if agentMessageIsError { agentMessageIsError = false }
    }

    func changeAgent(_ provider: AgentProvider, connect: Bool) {
        do {
            if connect { try agents.connect(provider) } else { try agents.disconnect(provider) }
            refreshConnection()
            guard agentLinks[provider] == (connect ? .installed : .off) else {
                throw AgentHooks.HookError("Check \(provider.title) settings. The change couldn’t be verified.")
            }
            agentMessageIsError = false
            // Codex review instructions stay in its row until a real signal arrives.
            agentMessage = connect ? (provider == .codex ? nil : provider.setupHint) : "\(provider.title) disconnected."
            if mode == .agents { reconcile() }
        } catch {
            if refreshConnection(), mode == .agents && active { tick() }
            agentMessageIsError = true
            agentMessage = "\(provider.title) · \(error.localizedDescription)"
        }
    }

    func settingsOpened() {
        if live { refreshLogin() }
        if refreshConnection(), mode == .agents && active { tick() }
        notifications.refreshAuthorization()
    }

    /// One update at the end avoids resuming audio or writing intermediate
    /// brightness levels while the related settings are being reset.
    func restoreDefaults() {
        guard !stopping else { return }
        resetting = true
        startupMode = nil
        mode = .steady
        defaults.set(mode.rawValue, forKey: "mode")
        menuIcon = .sun
        brightness = 0.5
        maximumNits = nil
        breatheSpeed = 0.4
        musicIntensity = 0.6
        strobe = false
        lowPowerPolicy = .exceptAgents
        flashPattern = .double
        flashDelay = 15
        notifications.reset()
        shortcut.reset()
        dismissAgentMessage()
        resetting = false
        reconcile()
    }

    func menuOpened() {
        guard !stopping else { return }
        if live { refreshLogin() }
        if !available { detectLight(); return }
        guard live else { return }
        if mode == .agents {
            refreshConnection()
            if active {
                nextAgent = 0
                tick()
            }
        }
    }

    private func refreshLogin() {
        let status = SMAppService.mainApp.status
        if loginStatus != status { loginStatus = status }
    }

    func changeLogin() {
        guard live else { return }
        loginError = nil
        refreshLogin()
        do {
            switch loginStatus {
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            case .enabled: try SMAppService.mainApp.unregister()
            default: try SMAppService.mainApp.register()
            }
        } catch { loginError = "Couldn’t change Open at Login. " + error.localizedDescription }
        refreshLogin()
    }

    private func registerSystemObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemChanged(displayAsleep: true) } }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemChanged(displayAsleep: false) } }
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemChanged(screenLocked: true) } }
        dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemChanged(screenLocked: false) } }
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemChanged(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled) } }
    }

    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    self?.finishTermination()
                    exit(self?.handedBack == true ? 0 : 1)
                }
            }
            src.resume()
            signalSources.append(src)
        }
    }
}
