import AppKit
import Foundation
import Network
import UserNotifications

/// Observes macOS network path availability on a dedicated utility queue and notifies `@MainActor` on state transitions.
@MainActor
final class NetworkPathMonitor {
    private final class MonitorBox: @unchecked Sendable {
        private let lock = NSLock()
        private var monitor: NWPathMonitor?

        func replace(with next: NWPathMonitor?) {
            let previous: NWPathMonitor? = lock.withLock {
                let old = monitor
                monitor = next
                return old
            }
            previous?.cancel()
        }

        func cancel() {
            replace(with: nil)
        }
    }

    private let queue = DispatchQueue(
        label: "io.github.miohalationm.bilidropwatch.network-monitor",
        qos: .utility
    )
    private let box = MonitorBox()
    private var isStarted = false
    private var onChange: (@MainActor (Bool) -> Void)?

    private(set) var isConnected: Bool = true

    func start(onChange: @escaping @MainActor (Bool) -> Void) {
        self.onChange = onChange
        isStarted = true

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let connected = path.status == .satisfied
            Task { @MainActor [weak self] in
                self?.handlePathUpdate(connected: connected)
            }
        }
        box.replace(with: monitor)
        monitor.start(queue: queue)
    }

    func stop() {
        isStarted = false
        onChange = nil
        box.cancel()
    }

    private func handlePathUpdate(connected: Bool) {
        guard isStarted else { return }
        guard connected != isConnected else { return }
        isConnected = connected
        onChange?(connected)
    }

    deinit {
        box.cancel()
    }
}

/// Observes `NSWorkspace` macOS sleep and wake notifications and forwards them to `@MainActor` callbacks.
@MainActor
final class SystemWakeObserver {
    private final class TokenBox: @unchecked Sendable {
        private let lock = NSLock()
        private var center: NotificationCenter?
        private var tokens: [NSObjectProtocol] = []

        func replace(center: NotificationCenter, tokens nextTokens: [NSObjectProtocol]) {
            let previous: (NotificationCenter?, [NSObjectProtocol]) = lock.withLock {
                let old = (self.center, self.tokens)
                self.center = center
                self.tokens = nextTokens
                return old
            }
            if let oldCenter = previous.0 {
                for token in previous.1 {
                    oldCenter.removeObserver(token)
                }
            }
        }

        func clear() {
            let previous: (NotificationCenter?, [NSObjectProtocol]) = lock.withLock {
                let old = (self.center, self.tokens)
                self.center = nil
                self.tokens = []
                return old
            }
            if let oldCenter = previous.0 {
                for token in previous.1 {
                    oldCenter.removeObserver(token)
                }
            }
        }
    }

    private let box = TokenBox()
    private var isStarted = false
    private var onWake: (@MainActor () -> Void)?
    private var onSleep: (@MainActor () -> Void)?

    func start(
        onWake: @escaping @MainActor () -> Void,
        onSleep: (@MainActor () -> Void)? = nil
    ) {
        self.onWake = onWake
        self.onSleep = onSleep
        isStarted = true

        let center = NSWorkspace.shared.notificationCenter
        let wakeToken = center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted else { return }
                self.onWake?()
            }
        }
        let sleepToken = center.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted else { return }
                self.onSleep?()
            }
        }
        box.replace(center: center, tokens: [wakeToken, sleepToken])
    }

    func stop() {
        isStarted = false
        onWake = nil
        onSleep = nil
        box.clear()
    }

    deinit {
        box.clear()
    }
}

/// Handles macOS `UNUserNotificationCenter` presentation and click-to-activate forwarding.
final class NotificationCenterDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var onActivateMainWindow: (@MainActor @Sendable () -> Void)?

    func setOnActivateMainWindow(_ handler: (@MainActor @Sendable () -> Void)?) {
        lock.withLock {
            onActivateMainWindow = handler
        }
    }

    func install() {
        UNUserNotificationCenter.current().delegate = self
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let callback = lock.withLock { onActivateMainWindow }
        if let callback {
            await callback()
        }
    }
}

enum NotificationKind: Sendable {
    case liveStart
    case reward
    case accountIssue
    case general
}

struct NotificationPreferences: Codable, Equatable, Sendable {
    static let storageKey = "notificationPreferences"
    static let legacyEnabledKey = "localNotifications"

    var enabled: Bool
    var onLiveStart: Bool
    var onRewardClaimed: Bool
    var onAccountIssue: Bool

    init(
        enabled: Bool = false,
        onLiveStart: Bool = true,
        onRewardClaimed: Bool = true,
        onAccountIssue: Bool = true
    ) {
        self.enabled = enabled
        self.onLiveStart = onLiveStart
        self.onRewardClaimed = onRewardClaimed
        self.onAccountIssue = onAccountIssue
    }

    func shouldNotify(_ kind: NotificationKind) -> Bool {
        guard enabled else { return false }
        switch kind {
        case .liveStart:
            return onLiveStart
        case .reward:
            return onRewardClaimed
        case .accountIssue:
            return onAccountIssue
        case .general:
            return true
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> NotificationPreferences {
        if let data = defaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode(NotificationPreferences.self, from: data) {
            return decoded
        }
        return NotificationPreferences(
            enabled: defaults.bool(forKey: legacyEnabledKey),
            onLiveStart: true,
            onRewardClaimed: true,
            onAccountIssue: true
        )
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: Self.legacyEnabledKey)
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}

struct RoomActivityProfile: Codable, Equatable, Sendable {
    static let storageKey = "roomActivityProfiles"

    var roomID: String
    var activityURL: String
    var taskIDs: String
    var manualStageLabel: String?
    var alias: String?
    var pinned: Bool

    init(
        roomID: String,
        activityURL: String = "",
        taskIDs: String = "",
        manualStageLabel: String? = nil,
        alias: String? = nil,
        pinned: Bool = false
    ) {
        self.roomID = roomID
        self.activityURL = activityURL
        self.taskIDs = taskIDs
        self.manualStageLabel = manualStageLabel
        self.alias = alias
        self.pinned = pinned
    }

    var hasCustomConfig: Bool {
        !activityURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !taskIDs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isDefaultEmpty: Bool {
        !hasCustomConfig
            && manualStageLabel == nil
            && (alias?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            && !pinned
    }

    static func loadAll(from defaults: UserDefaults = .standard) -> [String: RoomActivityProfile] {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([String: RoomActivityProfile].self, from: data) else {
            return [:]
        }
        return decoded
    }

    static func saveAll(_ profiles: [String: RoomActivityProfile], to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(profiles) {
            defaults.set(data, forKey: storageKey)
        }
    }
}
