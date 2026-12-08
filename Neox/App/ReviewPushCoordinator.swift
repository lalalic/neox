import Foundation
import UIKit
import UserNotifications
import Combine

/// Neo Master persists review requests; APNs is only a wake-up notification.
/// The phone mirrors previews and pending reviews; APNs is a pointer, not the inbox.
@MainActor
final class ReviewPushCoordinator: ObservableObject {
    static let shared = ReviewPushCoordinator()
    @Published private(set) var tappedRequestID: String?
    @Published private(set) var syncError: String?
    @Published private(set) var syncErrorIcon = "exclamationmark.circle"
    private var syncInFlight = false
    @Published private(set) var lastSyncedAt: Date?

    func notificationTapped(_ id: String) { tappedRequestID = id }

    /// A notification opens its preview once. Inbox refreshes and decision
    /// acknowledgements must not replay the same tap.
    func consumeTappedRequest(_ id: String) {
        if tappedRequestID == id { tappedRequestID = nil }
    }

    static func apnsEnvironment(from provisioning: Data?) -> String {
        guard let provisioning else { return "production" } // App Store / TestFlight
        // CMS profile contains the embedded XML entitlement plist. Only its
        // non-secret aps-environment string is read; no signature is replaced.
        let text = String(decoding: provisioning, as: UTF8.self)
        guard let range = text.range(of: "<key>aps-environment</key>") else { return "production" }
        let value = text[range.upperBound...].prefix(200)
        return value.contains("<string>development</string>") ? "sandbox" : "production"
    }
    private var deviceToken: String?
    private var registrationInFlight = false
    private var lastRegistration: (token: String, master: String)?

    func receivedDeviceToken(_ data: Data) async {
        deviceToken = data.map { String(format: "%02x", $0) }.joined()
        await retryRegistration()
    }

    func retryRegistration() async {
        // Re-read the latest Master Access Code; first pairing may happen after
        // this coordinator was initialized when the app launched.
        let master = RemoteMCPClient.shared
        guard let token = deviceToken, !registrationInFlight,
              master.hasCredential, master.hasConfiguredAddress else { return }
        let address = master.endpoint
        guard lastRegistration?.token != token || lastRegistration?.master != address else { return }
        registrationInFlight = true
        defer { registrationInFlight = false }
        // A Release-built app installed via Xcode can carry a development
        // entitlement. Infer APNs environment from its signed provisioning
        // profile, not from the DEBUG compilation flag.
        let profile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
            .flatMap { try? Data(contentsOf: $0) }
        let environment = Self.apnsEnvironment(from: profile)
        do {
            try await master.registerDevice(token: token, environment: environment)
            if master.endpoint == address { lastRegistration = (token, address) }
        } catch {
            // No token is stored in UserDefaults or logs. Try again on next
            // foreground connection / authenticated Master status check.
        }
    }

    func syncPending(requestID: String? = nil) async {
        guard !syncInFlight else { return }
        syncInFlight = true
        defer { syncInFlight = false }
        let master = RemoteMCPClient.shared
        guard master.hasCredential, master.hasConfiguredAddress else {
            syncErrorIcon = "lock.circle"
            syncError = "Connect to Neo Master with its Master Access Code to load previews."
            return
        }
        let address = master.endpoint
        do {
            func storeAndAck(_ requests: [MarkcutReviewRequest]) async throws {
                guard master.endpoint == address else { throw RemoteError.missingCredential }
                var ackIDs: [String] = []
                for request in requests.reversed() {
                    _ = MarkcutReviewInboxStore.shared.accept(request, notify: false)
                    if MarkcutReviewInboxStore.shared.hasSavedOrDismissed(request.id) {
                        ackIDs.append(request.id)
                    }
                }
                try await master.acknowledgeAcquiredReviews(ackIDs)
            }
            if let requestID {
                let requested = try await master.acquireMarkcutReviews(requestID: requestID)
                try await storeAndAck(requested)
            }
            // APNs is lossy; fetch all unacknowledged pages on each foreground.
            // Each page is acknowledged after local persistence so the next
            // acquire advances. Never clear the phone history on an empty page.
            for _ in 0..<100 {
                let requests = try await master.acquireMarkcutReviews()
                if requests.isEmpty { break }
                try await storeAndAck(requests)
                if requests.count < 100 { break }
            }
            lastSyncedAt = Date()
            syncError = nil
        } catch {
            syncErrorIcon = Self.errorIcon(error)
            syncError = "Cannot acquire Neo Master previews: " + error.localizedDescription
        }
    }

    static func errorIcon(_ error: Error) -> String {
        if let remote = error as? RemoteError {
            switch remote {
            case .missingCredential, .credentialSave, .http(401), .http(403),
                 .rpcFault(-32001, _), .rpcFault(-32003, _):
                return "lock.circle"
            default: return "exclamationmark.circle"
            }
        }
        if let oauth = error as? NeoMobileOAuthError, case .http(let status) = oauth, [400, 401, 403].contains(status) {
            return "lock.circle"
        }
        if let network = error as? URLError,
           [.notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost,
            .cannotFindHost, .dnsLookupFailed, .timedOut].contains(network.code) {
            return "wifi.exclamationmark"
        }
        return "exclamationmark.circle"
    }

    static func reviewRequestID(_ userInfo: [AnyHashable: Any]) -> String? {
        guard let id = userInfo["neoReviewRequestId"] as? String,
              UUID(uuidString: id) != nil else { return nil }
        return id
    }

    /// Import delivered APNs alerts even when the user opens Neo from its icon
    /// instead of tapping the notification. Apple does not promise background
    /// execution for ordinary alert pushes.
    func clearDeliveredReview(_ id: String) async {
        let matching: [String] = await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getDeliveredNotifications { notifications in
                let ids = notifications.filter { notification in
                    notification.request.content.userInfo["neoReviewRequestId"] as? String == id
                }.map { $0.request.identifier }
                continuation.resume(returning: ids)
            }
        }
        if !matching.isEmpty {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: matching)
        }
    }

    /// APNs may be missed or cleared, so the authenticated Master inbox is
    /// authoritative on every app foreground, not only notification taps.
    func recoverDeliveredNotifications() async {
        await syncPending()
    }
}
