import Combine
import Foundation
import UserNotifications

@MainActor
protocol AgentNotificationService: AnyObject {
    func authorization() async -> UNAuthorizationStatus
    func requestPermission() async throws -> Bool
    func send(id: String, title: String, completion: @escaping @MainActor @Sendable (Bool) -> Void)
    func remove(ids: [String])
}

@MainActor
final class AgentNotifications: ObservableObject {
    @Published private(set) var enabled: Bool
    @Published private(set) var message: String?
    @Published private(set) var busy = false

    private static let key = "agentNotificationsEnabled"
    private let defaults: UserDefaults
    private var service: (any AgentNotificationService)?
    private let now: () -> Date
    private var live = false
    private var generation = 0
    private var authorizedSince: Date?
    private var watchingSince: Date?
    private var latest: [AgentProvider: Date] = [:]
    private var shown: [AgentProvider: Date] = [:]

    init(defaults: UserDefaults, service: (any AgentNotificationService)? = nil,
         now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.service = service
        self.now = now
        enabled = defaults.bool(forKey: Self.key)
    }

    func start(live: Bool) {
        generation += 1
        busy = false
        self.live = live
        authorizedSince = nil
        pause()
        if live && enabled { refreshAuthorization() }
    }

    func setEnabled(_ on: Bool) {
        if on {
            guard !enabled else { return }
            checkPermission(allowPrompt: true)
        } else {
            generation += 1
            busy = false
            enabled = false
            authorizedSince = nil
            defaults.removeObject(forKey: Self.key)
            message = nil
            pause()
        }
    }

    func reset() { setEnabled(false) }

    func refreshAuthorization() {
        guard live, enabled || message != nil else { return }
        checkPermission(allowPrompt: false)
    }

    private func checkPermission(allowPrompt: Bool) {
        guard !busy else { return }
        if live && service == nil { service = MacAgentNotifications(bundle: .main) }
        guard live, let service else {
            if live { enabled = false }
            message = "Open the Lidlight app to enable notifications."
            return
        }
        busy = true
        let ticket = generation
        Task { [weak self] in
            guard self?.generation == ticket else { return }
            let status = await service.authorization()
            guard self?.generation == ticket else { return }
            let granted: Bool
            do {
                switch status {
                case .authorized, .provisional:
                    granted = true
                case .notDetermined where allowPrompt:
                    granted = try await service.requestPermission()
                default:
                    granted = false
                }
            } catch {
                guard let self, self.generation == ticket else { return }
                self.reset()
                self.message = "Couldn’t request notifications. Try turning alerts on again."
                return
            }
            guard let self, self.generation == ticket else { return }
            self.busy = false
            guard granted else {
                self.reset()
                self.message = status == .notDetermined && !allowPrompt
                    ? "Turn alerts on again to request permission."
                    : "Allow notifications for Lidlight in System Settings, then turn alerts on."
                return
            }
            self.message = nil
            guard self.enabled || allowPrompt else { return }
            if self.authorizedSince == nil { self.authorizedSince = self.now() }
            if !self.enabled {
                self.enabled = true
                self.defaults.set(true, forKey: Self.key)
            }
        }
    }

    private func identifier(_ provider: AgentProvider) -> String {
        "lidlight.agent." + provider.rawValue
    }

    /// The first snapshot after launch or resume is a baseline. A hook can
    /// temporarily disappear or reveal an older session when a newer one ends.
    func update(_ requests: [AgentProvider: Date]) {
        guard live else { return }
        let date = now()
        guard let watchingSince else {
            self.watchingSince = date
            // A filesystem timestamp can be slightly ahead of the wall clock.
            latest = requests.filter { (-5...900).contains(date.timeIntervalSince($0.value)) }
            return
        }
        guard let authorizedSince, enabled, let service else { return }

        let resolved = shown.keys.filter { requests[$0] != shown[$0] }
        if !resolved.isEmpty {
            service.remove(ids: resolved.map(identifier))
            for provider in resolved { shown[provider] = nil }
        }
        for provider in AgentProvider.allCases {
            guard let event = requests[provider], event > max(watchingSince, authorizedSince),
                  event > (latest[provider] ?? .distantPast), (0...900).contains(date.timeIntervalSince(event)) else { continue }
            latest[provider] = event
            shown[provider] = event
            let id = identifier(provider)
            service.send(id: id, title: "\(provider.title) needs your input") { [weak self] success in
                guard let self else { return }
                if success && self.shown[provider] == nil {
                    // The request resolved while macOS was accepting the alert.
                    self.service?.remove(ids: [id])
                } else if !success && self.shown[provider] == event {
                    self.message = "Couldn’t send an alert. Check Lidlight in Notifications."
                }
            }
        }
    }

    func pause() {
        watchingSince = nil
        latest.removeAll()
        if !shown.isEmpty {
            service?.remove(ids: shown.keys.map(identifier))
            shown.removeAll()
        }
    }
}

@MainActor
private final class MacAgentNotifications: NSObject, AgentNotificationService, UNUserNotificationCenterDelegate {
    private let center: UNUserNotificationCenter

    init?(bundle: Bundle) {
        // UNUserNotificationCenter.current() can raise an exception in a CLI.
        guard bundle.bundleURL.pathExtension == "app", bundle.bundleIdentifier != nil else { return nil }
        center = .current()
        super.init()
        center.delegate = self
    }

    func authorization() async -> UNAuthorizationStatus {
        await withCheckedContinuation { result in
            center.getNotificationSettings { result.resume(returning: $0.authorizationStatus) }
        }
    }

    func requestPermission() async throws -> Bool {
        try await center.requestAuthorization(options: [.alert])
    }

    func send(id: String, title: String, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        let content = UNMutableNotificationContent()
        content.title = title
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        center.add(request) { error in
            let success = error == nil
            DispatchQueue.main.async { completion(success) }
        }
    }

    func remove(ids: [String]) {
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }
}
