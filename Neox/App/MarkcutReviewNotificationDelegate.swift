@preconcurrency import UIKit
@preconcurrency import UserNotifications

extension Notification.Name {
    static let neoEscalationNotification = Notification.Name("neoEscalationNotification")
    static let neoOrchestratorAPNsNotification = Notification.Name("neoOrchestratorAPNsNotification")
    static let markcutReviewNotificationTapped = Notification.Name("markcutReviewNotificationTapped")
}

final class MarkcutReviewNotificationDelegate: NSObject, UIApplicationDelegate, @preconcurrency UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Task { @MainActor in
            // The request authorization controls banners; device registration
            // is required independently to obtain an APNs device token.
            _ = try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .badge, .sound])
            application.registerForRemoteNotifications()
            await ReviewPushCoordinator.shared.recoverDeliveredNotifications()
            await Self.recoverDeliveredOrchestratorNotifications()
        }
        return true
    }

    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        Task { @MainActor in await ReviewPushCoordinator.shared.receivedDeviceToken(token) }
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Retry on the next active scene, without retaining stale device tokens.
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // The APNs payload contains only the request UUID, never the review template.
        if let id = notification.request.content.userInfo["neoReviewRequestId"] as? String,
           UUID(uuidString: id) != nil {
            await ReviewPushCoordinator.shared.syncPending(requestID: id)
        }
        if Self.isEscalation(notification.request.content.userInfo) {
            await MainActor.run {
                NotificationCenter.default.post(name: .neoEscalationNotification, object: false)
            }
        }
        if let id = Self.orchestratorNotificationID(notification.request.content.userInfo) {
            await Self.postOrchestratorAPNs(id, tapped: false)
        }
        return [.banner, .sound]
    }

    nonisolated static func isEscalation(_ info: [AnyHashable: Any]) -> Bool {
        guard let raw = info["escalationId"] as? String, let id = UUID(uuidString: raw),
              let notification = info["neoNotificationId"] as? String else { return false }
        return UUID(uuidString: notification) == id
    }

    /// Regular Models push payload carries a short SHA256 request digest.
    /// An escalation uses a UUID and is handled by the durable escalation
    /// inbox; Review push UUIDs remain exclusive to the Review tab.
    nonisolated static func orchestratorNotificationID(_ info: [AnyHashable: Any]) -> String? {
        guard !isEscalation(info), info["neoReviewRequestId"] == nil,
              let token = info["neoNotificationId"] as? String else { return nil }
        let normalized = token.lowercased()
        guard normalized.utf8.count == 16,
              normalized.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 || $0 >= 97 && $0 <= 102 }) else { return nil }
        return normalized
    }

    @MainActor
    private static func postOrchestratorAPNs(_ token: String, tapped: Bool) {
        NotificationCenter.default.post(name: .neoOrchestratorAPNsNotification,
            object: token, userInfo: ["tapped": tapped])
    }

    /// Apple may launch us from the icon rather than by tapping an APNs alert.
    /// Reconcile retained notifications without assuming they are all chat.
    static func recoverDeliveredOrchestratorNotifications() async {
        // Transfer only Sendable opaque IDs across the notification callback.
        // UNNotification objects and payload dictionaries are not Sendable.
        let tokens: [String] = await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getDeliveredNotifications { notifications in
                let ids = notifications.compactMap {
                    orchestratorNotificationID($0.request.content.userInfo)
                }
                continuation.resume(returning: ids)
            }
        }
        for id in tokens {
            await postOrchestratorAPNs(id, tapped: false)
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        if Self.isEscalation(info) {
            await MainActor.run {
                NotificationCenter.default.post(name: .neoEscalationNotification, object: true)
            }
            return
        }
        if let id = Self.orchestratorNotificationID(info) {
            await Self.postOrchestratorAPNs(id, tapped: true)
            return
        }
        let remote = ReviewPushCoordinator.reviewRequestID(info)
        let local = (info["reviewRequestId"] as? String)
            .flatMap { UUID(uuidString: $0) == nil ? nil : $0 }
        guard let id = remote ?? local else { return }
        // Save navigation intent before network I/O, including cold launches.
        await MainActor.run {
            ReviewPushCoordinator.shared.notificationTapped(id)
            NotificationCenter.default.post(name: .markcutReviewNotificationTapped, object: nil)
        }
        if let remote { await ReviewPushCoordinator.shared.syncPending(requestID: remote) }
    }
}
