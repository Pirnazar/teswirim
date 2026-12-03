import Foundation
import Observation
import UIKit
import UserNotifications
import BackgroundTasks

/// Non-`@MainActor` `UNUserNotificationCenterDelegate` bridge registered during `application(_:didFinishLaunchingWithOptions:)`.
/// Uses classic completion-handler callbacks (avoiding Swift concurrency async-delegate executor traps)
/// and buffers cold-start taps in `NotificationTapQueue` until SwiftUI navigation explicitly marks itself ready.
final class NotificationCenterBridge: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = NotificationCenterBridge()
    let queue = NotificationTapQueue()

    func install() {
        UNUserNotificationCenter.current().delegate = self
    }

    /// Alerts also show while the app is open.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    /// Delivers a system notification tap once on `@MainActor`, buffering if navigation is not mounted yet.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else {
            DispatchQueue.main.async { completionHandler() }
            return
        }
        let request = response.notification.request
        let eventID = "\(request.identifier)|\(response.notification.date.timeIntervalSince1970)"
        let destination = NotificationPayload.decodeDestination(from: request.content.userInfo)
        Task { @MainActor in
            if let destination {
                self.queue.enqueue(.init(id: eventID, destination: destination))
            }
            completionHandler()
        }
    }
}

/// Notifications from both sites.
///
/// Neither site can push to an iOS app: Teswirler has no device-token endpoint, and Makalam's push is Web
/// Push for browsers (`/notifications/push/` with a service-worker subscription). So the app checks each
/// signed-in account itself — while it is open, and in the background whenever iOS grants an app-refresh
/// slot — and posts local notifications for what is new (`ActivityPlanner`). README → "Уведомления" lists
/// what the servers would need for real push.
@MainActor
@Observable
final class NotificationService {
    static let refreshTaskID = "dev.pirnazar.teswirim.refresh"
    static let enabledKey = "notifications.enabled"
    /// Earliest next background check; iOS decides the real time.
    static let backgroundInterval: TimeInterval = 15 * 60
    /// Check interval while the app is open.
    static let foregroundInterval: TimeInterval = 60

    private let clients: [Site: SiteClient]
    private let stateStore: ActivityStateStore
    private let bridge: NotificationCenterBridge
    private var checking = false

    private(set) var enabled: Bool
    private(set) var authorization: UNAuthorizationStatus = .notDetermined
    private(set) var lastCheck: Date?
    private(set) var lastError: String?
    /// Unread notifications + chats per signed-in site, from the last check.
    private(set) var unread: [Site: Int] = [:]

    init(clients: [Site: SiteClient], state: ActivityStateStore, bridge: NotificationCenterBridge = .shared) {
        self.clients = clients
        self.stateStore = state
        self.bridge = bridge
        self.enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        bridge.install()
    }

    /// Explicitly marks the UI navigation stack ready and drains any cold-start tap on `@MainActor` once.
    func markNavigationReady(_ open: @escaping @MainActor (NotificationDestination) -> Void) {
        bridge.queue.markReady { destination in
            if Thread.isMainThread {
                MainActor.assumeIsolated { open(destination) }
            } else {
                Task { @MainActor in open(destination) }
            }
        }
    }

    // MARK: Settings

    func refreshAuthorization() async {
        authorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// Turning on asks iOS for permission, records a baseline (nothing old is announced) and schedules
    /// background checks.
    func setEnabled(_ on: Bool) async {
        if on {
            let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])) ?? false
            await refreshAuthorization()
            enabled = granted
        } else {
            enabled = false
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshTaskID)
            try? await UNUserNotificationCenter.current().setBadgeCount(0)
        }
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        if enabled {
            scheduleBackgroundCheck()
            await check()
        }
    }

    func forget(_ site: Site) {
        stateStore.clear(site)
        unread[site] = nil
    }

    // MARK: Checking

    func scheduleBackgroundCheck() {
        guard enabled else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: Self.backgroundInterval)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// Asks every signed-in account what is new and posts local notifications for it.
    func check() async {
        guard enabled, !checking else { return }
        checking = true
        defer { checking = false }
        await refreshAuthorization()
        guard authorization == .authorized || authorization == .provisional || authorization == .ephemeral else { return }

        var state = stateStore.load()
        var alerts: [LocalAlert] = []
        var errors: [String] = []
        for site in Site.allCases {
            guard let client = clients[site] else { continue }
            do {
                let summary = try await client.activity()
                alerts += ActivityPlanner.plan(summary, state: &state)
                unread[site] = (summary.unreadNotifications ?? 0) + (summary.unreadChats ?? 0)
            } catch APIError.signInRequired {
                unread[site] = nil
            } catch APIError.notSupported {
                unread[site] = nil
            } catch {
                errors.append("\(site.displayName): \(APIError.from(error).userMessage)")
            }
        }
        stateStore.save(state)
        for alert in alerts { await post(alert) }
        try? await UNUserNotificationCenter.current().setBadgeCount(unread.values.reduce(0, +))
        lastCheck = Date()
        lastError = errors.isEmpty ? nil : errors.joined(separator: "\n")
    }

    /// Background app-refresh slot granted by iOS.
    func backgroundCheck() async {
        scheduleBackgroundCheck()
        await check()
    }

    private func post(_ alert: LocalAlert) async {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = .default
        content.threadIdentifier = alert.site.rawValue
        content.userInfo = NotificationPayload.encode(alert.target, site: alert.site)
        let request = UNNotificationRequest(identifier: alert.id, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}
