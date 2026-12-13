import Foundation
import UserNotifications

// No preferences are read from or written to disk.
private final class MemoryDefaults: UserDefaults {
    var flags: [String: Bool] = [:]
    override func bool(forKey key: String) -> Bool { flags[key] ?? false }
    override func set(_ value: Bool, forKey key: String) { flags[key] = value }
    override func removeObject(forKey key: String) { flags[key] = nil }
}

@MainActor
private final class FakeCenter: AgentNotificationService {
    var status = UNAuthorizationStatus.notDetermined
    var grant = true
    var failPrompt = false
    var delayPrompt = false
    var pending: CheckedContinuation<Bool, Never>?
    var delayedDelivery: (() -> Void)?
    var delayDelivery = false
    var canSend = true
    var checks = 0
    var prompts = 0
    var titles: [String] = []
    var visible: Set<String> = []
    var date = Date(timeIntervalSince1970: 1_800_000_000)

    func authorization() async -> UNAuthorizationStatus {
        checks += 1
        return status
    }
    func requestPermission() async throws -> Bool {
        prompts += 1
        if failPrompt { throw CocoaError(.userCancelled) }
        if delayPrompt { return await withCheckedContinuation { pending = $0 } }
        status = grant ? .authorized : .denied
        return grant
    }
    func send(id: String, title: String, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        titles.append(title)
        if delayDelivery {
            delayedDelivery = { [weak self] in
                self?.visible.insert(id)
                completion(true)
            }
            return
        }
        if canSend { visible.insert(id) }
        completion(canSend)
    }
    func remove(ids: [String]) { visible.subtract(ids) }
    func advance(_ seconds: TimeInterval = 1) -> Date {
        date.addTimeInterval(seconds)
        return date
    }
}

@main @MainActor
private struct AgentNotificationTests {
    static func waitUntil(_ done: () -> Bool) async {
        for _ in 0..<1000 {
            if done() { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        fatalError("Notification state did not settle")
    }

    static func main() async {
        let defaults = MemoryDefaults()
        let center = FakeCenter()
        func make() -> AgentNotifications {
            AgentNotifications(defaults: defaults, service: center, now: { center.date })
        }
        let alerts = make()
        alerts.start(live: false)
        alerts.setEnabled(true)
        alerts.refreshAuthorization()
        alerts.update([.claude: center.date])
        precondition(center.checks == 0 && !alerts.enabled && center.prompts == 0)
        alerts.reset()
        alerts.start(live: true)
        alerts.refreshAuthorization()
        alerts.update([.codex: center.date])
        precondition(center.checks == 0 && center.prompts == 0 && center.titles.isEmpty)
        alerts.setEnabled(true)
        alerts.setEnabled(true)
        precondition(alerts.busy)
        await waitUntil { !alerts.busy }
        precondition(alerts.enabled && center.prompts == 1 && alerts.message == nil)
        alerts.update([.codex: center.date])
        precondition(center.titles.isEmpty)

        let first = center.advance()
        let both: [AgentProvider: Date] = [.codex: first, .gemini: first]
        alerts.update(both)
        alerts.update(both)
        alerts.refreshAuthorization()
        await waitUntil { !alerts.busy }
        alerts.update(both)
        precondition(Set(center.titles) == ["Codex needs your input", "Gemini needs your input"])
        precondition(center.visible.count == 2 && center.titles.count == 2 && center.prompts == 1)
        alerts.update([.codex: first])
        precondition(center.visible.count == 1)
        alerts.update([:])
        alerts.update(both)
        precondition(center.visible.isEmpty && center.titles.count == 2)
        alerts.update([.codex: center.advance()])
        alerts.update([.codex: first])
        precondition(center.titles.count == 3)
        alerts.pause()
        precondition(alerts.enabled && center.visible.isEmpty)
        let away = center.advance()
        alerts.update([.gemini: away])
        alerts.update([.gemini: away])
        precondition(center.titles.count == 3)
        alerts.update([.claude: center.advance()])
        precondition(center.titles.last == "Claude Code needs your input")
        alerts.setEnabled(false)
        precondition(center.visible.isEmpty && !alerts.enabled)
        let disabled = center.advance()
        alerts.update([.codex: disabled])
        alerts.setEnabled(true)
        await waitUntil { !alerts.busy }
        alerts.update([.codex: disabled])
        precondition(center.titles.count == 4 && center.prompts == 1)

        let relaunched = make()
        relaunched.start(live: true)
        await waitUntil { !relaunched.busy }
        precondition(relaunched.enabled)
        let baseline = center.advance()
        let snapshot: [AgentProvider: Date] = [.codex: baseline, .claude: baseline.addingTimeInterval(1)]
        relaunched.update(snapshot)
        _ = center.advance(2)
        relaunched.update(snapshot)
        let stale = center.advance()
        _ = center.advance(901)
        relaunched.update([.codex: stale])
        precondition(center.titles.count == 4 && center.prompts == 1)
        center.canSend = false
        relaunched.update([.geminiCLI: center.advance()])
        precondition(relaunched.message != nil && center.titles.count == 5)
        center.delayDelivery = true
        relaunched.update([.codex: center.advance()])
        relaunched.pause()
        center.delayedDelivery?()
        precondition(center.visible.isEmpty)
        center.status = .denied
        relaunched.refreshAuthorization()
        await waitUntil { !relaunched.busy }
        precondition(!relaunched.enabled && relaunched.message != nil && center.prompts == 1)
        relaunched.setEnabled(true)
        await waitUntil { !relaunched.busy }
        precondition(!relaunched.enabled && center.prompts == 1)
        center.status = .authorized
        relaunched.refreshAuthorization()
        await waitUntil { !relaunched.busy }
        precondition(!relaunched.enabled && relaunched.message == nil)

        // macOS can lose a prior grant after signing changes. Never re-prompt on launch.
        center.status = .notDetermined
        defaults.set(true, forKey: "agentNotificationsEnabled")
        let lostGrant = make()
        lostGrant.start(live: true)
        await waitUntil { !lostGrant.busy }
        precondition(!lostGrant.enabled && lostGrant.message != nil && center.prompts == 1)
        center.grant = false
        lostGrant.setEnabled(true)
        await waitUntil { !lostGrant.busy }
        precondition(!lostGrant.enabled && lostGrant.message != nil && center.prompts == 2)
        center.status = .notDetermined
        center.failPrompt = true
        lostGrant.setEnabled(true)
        await waitUntil { !lostGrant.busy }
        precondition(!lostGrant.enabled && lostGrant.message != nil)
        center.failPrompt = false
        center.delayPrompt = true
        lostGrant.setEnabled(true)
        await waitUntil { center.pending != nil }
        lostGrant.reset()
        center.pending?.resume(returning: true)
        center.pending = nil
        await Task.yield()
        precondition(!lostGrant.enabled && !lostGrant.busy && lostGrant.message == nil && defaults.flags.isEmpty)
        if Bundle.main.bundleURL.pathExtension != "app" {
            let cli = AgentNotifications(defaults: defaults)
            cli.start(live: true)
            cli.setEnabled(true)
            precondition(cli.message != nil && !cli.busy && !cli.enabled)
        }
        print("PASS opt-in agent notifications, permission changes, simultaneous requests, deduplication and reset")
    }
}
