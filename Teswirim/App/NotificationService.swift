import Foundation
import Observation
import UIKit
import UserNotifications
import BackgroundTasks

/// Notifications from both sites.
///
/// Neither site can push to an iOS app: Teswirler has no device-token endpoint, and Makalam's push is Web
/// Push for browsers (`/notifications/push/` with a service-worker subscription). So the app checks each
/// signed-in account itself — while it is open, and in the background whenever iOS grants an app-refresh
/// slot — and posts local notifications for what is new (`ActivityPlanner`). README → "Уведомления" lists
/// what the servers would need for real push.
@MainActor
@Observable
final class NotificationService: NSObject {
    static let refreshTaskID = "dev.pirnazar.teswirim.refresh"
    static let enabledKey = "notifications.enabled"
    /// Earliest next background check; iOS decides the real time.
    static let backgroundInterval: TimeInterval = 15 * 60
    /// Check interval while the app is open.
    static let foregroundInterval: TimeInterval = 60

    private let clients: [Site: SiteClient]
    private let stateStore: ActivityStateStore
    private var checking = false

    private(set) var enabled: Bool
    private(set) var authorization: UNAuthorizationStatus = .notDetermined
    private(set) var lastCheck: Date?
    private(set) var lastError: String?
    /// Unread notifications + chats per signed-in site, from the last check.
    private(set) var unread: [Site: Int] = [:]
    /// Called when the user taps a notification.
    var onOpen: ((LocalAlert.Target) -> Void)?

    init(clients: [Site: SiteClient], state: ActivityStateStore) {
        self.clients = clients
        self.stateStore = state
        self.enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        super.init()
        UNUserNotificationCenter.current().delegate = self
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
        content.userInfo = Self.userInfo(alert.target)
        let request = UNNotificationRequest(identifier: alert.id, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }

    nonisolated static func userInfo(_ target: LocalAlert.Target) -> [String: String] {
        switch target {
        case .chats(let site): return ["kind": "chats", "site": site.rawValue]
        case .site(let site): return ["kind": "site", "site": site.rawValue]
        case .web(let url): return ["kind": "web", "url": url.absoluteString]
        }
    }

    nonisolated static func target(from info: [AnyHashable: Any]) -> LocalAlert.Target? {
        let site = (info["site"] as? String).flatMap(Site.init(rawValue:))
        switch info["kind"] as? String {
        case "chats": return site.map { .chats($0) }
        case "site": return site.map { .site($0) }
        case "web": return (info["url"] as? String).flatMap(URL.init(string:)).map { .web($0) }
        default: return nil
        }
    }
}

extension NotificationService: UNUserNotificationCenterDelegate {
    /// Alerts also show while the app is open.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        guard let target = Self.target(from: response.notification.request.content.userInfo) else { return }
        await MainActor.run { self.onOpen?(target) }
    }
}
