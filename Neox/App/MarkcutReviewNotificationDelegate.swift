@preconcurrency import UIKit
@preconcurrency import UserNotifications

extension Notification.Name {
    static let neoEscalationNotification = Notification.Name("neoEscalationNotification")
    static let markcutReviewNotificationTapped = Notification.Name("markcutReviewNotificationTapped")
}

final class MarkcutReviewNotificationDelegate: NSObject, UIApplicationDelegate, @preconcurrency UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        ReactKeyWindowFallback.install(on: application)
        UNUserNotificationCenter.current().delegate = self
        Task { @MainActor in
            // The request authorization controls banners; device registration
            // is required independently to obtain an APNs device token.
            _ = try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .badge, .sound])
            application.registerForRemoteNotifications()
            await ReviewPushCoordinator.shared.recoverDeliveredNotifications()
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
        return [.banner, .sound]
    }

    static func isEscalation(_ info: [AnyHashable: Any]) -> Bool {
        guard let raw = info["escalationId"] as? String, let id = UUID(uuidString: raw),
              let notification = info["neoNotificationId"] as? String else { return false }
        return UUID(uuidString: notification) == id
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
