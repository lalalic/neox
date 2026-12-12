#if NEO_RN_PILOT
import CryptoKit
import SwiftUI

/// React owns only the Review inbox presentation. The existing Swift inbox
/// remains the authority for previews, questionnaires, feedback and decisions.
public struct ReactReviewTab: View {
    public let requestedPreviewID: String?
    public let asTab: Bool
    public let isPilotActive: Bool

    @EnvironmentObject private var remote: RemoteMCPClient
    @ObservedObject private var runtime = NeoReactRuntime.shared
    @ObservedObject private var inbox = MarkcutReviewInboxStore.shared
    @ObservedObject private var reviewPush = ReviewPushCoordinator.shared
    @State private var session = UUID().uuidString
    @State private var usingFallback = false
    @State private var nativeRequest: NativeReviewRequest?
    @State private var syncing = false

    public init(requestedPreviewID: String? = nil, asTab: Bool = true, isPilotActive: Bool = true) {
        self.requestedPreviewID = requestedPreviewID
        self.asTab = asTab
        self.isPilotActive = isPilotActive
    }

    private var reviewGroups: [[String: Any]] {
        MarkcutReviewGrouping.groups(from: inbox.groupedSessions).map { group in
            let revisions = group.sessions.map { revision -> [String: Any] in
                let value = revision.value
                let decision = safeDecision(value)
                let status = MarkcutReviewGrouping.statusText(value)
                let actionable = value["reviewActionable"] as? Bool ?? true
                let pending = value["status"] as? String == "ready" && actionable && !(decision is String)
                return [
                    "id": revision.reviewSessionID,
                    "title": safeDisplayText(revision.title, fallback: "Revision"),
                    "status": safeDisplayText(status, fallback: "Review"),
                    "actionable": actionable,
                    "pending": pending,
                    "previewOnly": !actionable
                ]
            }
            let latest = group.sessions.first?.value ?? [:]
            let decision = safeDecision(latest)
            return [
                "id": publicGroupID(group),
                "title": safeDisplayText(group.title, fallback: "Review"),
                "subtitle": safeDisplayText(MarkcutReviewGrouping.rowSubtitle(latest), fallback: "Review"),
                "pendingCount": group.pendingCount,
                "decision": decision as Any? ?? NSNull(),
                "status": safeDisplayText(MarkcutReviewGrouping.statusText(latest), fallback: "Review"),
                "revisions": revisions
            ]
        }
    }

    private var props: [AnyHashable: Any] {
        [
            "session": session,
            "area": "review",
            "groups": reviewGroups,
            "syncError": reviewPush.syncError.map { safeDisplayText($0, fallback: "Review sync needs attention.") } as Any? ?? NSNull(),
            "syncErrorIcon": reviewPush.syncErrorIcon,
            "syncing": syncing,
            "inboxRevision": revision(for: reviewGroups),
            "lastSyncedAt": reviewPush.lastSyncedAt.map { ISO8601DateFormatter().string(from: $0) } as Any? ?? NSNull()
        ]
    }

    public var body: some View {
        Group {
            if requestedPreviewID != nil || usingFallback || runtime.failed {
                MarkcutReviewInboxView(
                    requestedPreviewID: requestedPreviewID,
                    asTab: asTab,
                    isPilotActive: isPilotActive
                )
                .environmentObject(remote)
            } else if runtime.ready {
                ReactJobsHost(module: "NeoReview", props: props, onUnsupported: { usingFallback = true })
            } else {
                ProgressView("Loading Review…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("NeoMobileReactAction"))) { event in
            handleAction(event)
        }
        .task(id: isPilotActive) {
            guard isPilotActive, requestedPreviewID == nil, !usingFallback, !runtime.failed else { return }
            runtime.start()
            await syncPending()
        }
        .fullScreenCover(item: $nativeRequest) { request in
            MarkcutReviewInboxView(
                requestedPreviewID: request.id,
                asTab: false,
                isPilotActive: isPilotActive
            )
            .environmentObject(remote)
        }
    }

    private func handleAction(_ event: NotificationCenter.Publisher.Output) {
        guard let info = event.userInfo,
              info["session"] as? String == session,
              info["area"] as? String == "review",
              let action = info["action"] as? String else { return }
        let payload = info["payload"] as? [String: Any] ?? [:]

        switch action {
        case "refresh", "retrySync":
            Task { await syncPending() }
        case "remove":
            guard let id = payload["id"] as? String else { return }
            removeReview(id: id)
        case "select", "selectReview", "openPreview", "approved", "approve",
             "requestChanges", "changesRequested":
            guard let id = payload["id"] as? String else { return }
            openNativeReview(id: id)
        default:
            break
        }
    }

    private func syncPending() async {
        guard !syncing else { return }
        syncing = true
        defer { syncing = false }
        await reviewPush.syncPending()
    }

    private func removeReview(id: String) {
        let groups = MarkcutReviewGrouping.groups(from: inbox.groupedSessions)
        guard let group = groups.first(where: { publicGroupID($0) == id || $0.sessions.contains(where: { $0.reviewSessionID == id }) }) else {
            return
        }
        guard !group.sessions.contains(where: { revision in
            inbox.feedbackQueue.contains(where: { $0.requestId == revision.reviewSessionID })
        }) else { return }

        let revisions = group.sessions.filter { id == publicGroupID(group) || $0.reviewSessionID == id }
        revisions.forEach { inbox.remove($0.reviewSessionID) }
    }

    private func openNativeReview(id: String) {
        let groups = MarkcutReviewGrouping.groups(from: inbox.groupedSessions)
        guard let group = groups.first(where: { group in
            publicGroupID(group) == id || group.sessions.contains(where: { $0.reviewSessionID == id })
        }) else { return }
        let requestID = group.sessions.first(where: { $0.reviewSessionID == id })?.reviewSessionID
            ?? group.sessions.first?.reviewSessionID
        guard let requestID else { return }
        presentNativeReview(requestID)
    }

    private func presentNativeReview(_ id: String) {
        guard UUID(uuidString: id) != nil else { return }
        nativeRequest = NativeReviewRequest(id: id)
    }

    private func publicGroupID(_ group: MarkcutReviewGroup) -> String {
        let identity = group.sessions.map(\.reviewSessionID).sorted().joined(separator: ":")
        let digest = SHA256.hash(data: Data(identity.utf8))
        return "review-" + digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private func safeDisplayText(_ value: String, fallback: String) -> String {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              !text.contains("/"), !text.contains("\\"),
              !text.localizedCaseInsensitiveContains("bearer "),
              !text.contains("://") else { return fallback }
        return text
    }

    private func safeDecision(_ item: [String: Any]) -> Any {
        guard let decision = (item["decision"] as? [String: Any])?["decision"] as? String,
              ["approved", "changes_requested"].contains(decision) else { return NSNull() }
        return decision
    }

    private func revision(for groups: [[String: Any]]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: groups, options: [.sortedKeys]) else { return "" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private struct NativeReviewRequest: Identifiable {
        let id: String
    }
}
#endif
