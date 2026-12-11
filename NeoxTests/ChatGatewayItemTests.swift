import XCTest
import CryptoKit
@testable import NeoxApp

final class ChatGatewayItemTests: XCTestCase {
    @MainActor
    func testLocalChatClearPersistsWithoutDeletingQueuedWork() throws {
        let suite = "NeoChatClear.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let outbox = ChatGatewayOutbox(file: directory.appendingPathComponent("outbox.json"))
        try outbox.enqueue("Unsent message", at: Date(timeIntervalSince1970: 1762900000))
        // Unit tests must never read/write the owner's real on-phone chat history.
        let fixtureHistory = directory.appendingPathComponent("history.json")
        let store = ChatGatewayStore(outbox: outbox, preferences: preferences,
                                     history: ChatGatewayHistory(file: fixtureHistory))
        XCTAssertEqual(store.visibleItems.count, 1)
        store.clearVisibleHistory(at: Date(timeIntervalSince1970: 1762900050))
        XCTAssertTrue(store.visibleItems.isEmpty)
        XCTAssertEqual(store.queued.count, 1, "Clear must not discard unsent work")
        let restored = ChatGatewayStore(outbox: ChatGatewayOutbox(file: directory.appendingPathComponent("outbox.json")),
                                        preferences: preferences,
                                        history: ChatGatewayHistory(file: fixtureHistory))
        XCTAssertTrue(restored.visibleItems.isEmpty)
        XCTAssertEqual(restored.queued.count, 1)
    }

    @MainActor
    func testChatAndTaskRequestsQueueTheirOriginalTextForAutoRouting() throws {
        let suite = "NeoAutoMission.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { preferences.removePersistentDomain(forName:suite) }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("neo-auto-mission-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let outbox = ChatGatewayOutbox(file:directory.appendingPathComponent("outbox.json"))
        let history = ChatGatewayHistory(file:directory.appendingPathComponent("history.json"))
        let store = ChatGatewayStore(outbox:outbox,preferences:preferences,history:history)
        let master = RemoteMCPClient()
        // Not connected: durable outbox stays intact and needs no preselected
        // mode or special slash prefix. The same path is used for voice input.
        for text in ["你好，今天怎么样？", "帮我研究 WebMCP 的架构", "把登录 bug 修好", "请开发新的连接器"] {
            store.draft = text
            XCTAssertTrue(store.send(using:master))
        }
        XCTAssertEqual(outbox.messages.map(\.text),
            ["你好，今天怎么样？", "帮我研究 WebMCP 的架构", "把登录 bug 修好", "请开发新的连接器"])
        let persisted = ChatGatewayOutbox(file:directory.appendingPathComponent("outbox.json"))
        XCTAssertEqual(persisted.messages.map(\.text),outbox.messages.map(\.text))
    }

    func testJobEventVisibleWithoutRawPrompt() throws {
        let item = try ChatGatewayItem(wire: [
            "id": "job:123:COMPLETED:now", "kind": "job",
            "text": "Test job", "at": "2026-11-08T15:00:00.000Z",
            "status": "COMPLETED", "jobId": "123", "repository": "example/neo"
        ])
        XCTAssertEqual(item.title, "Job 123 COMPLETED")
        XCTAssertEqual(item.text, "Test job")
    }

    func testAPNsEscalationsMarkedButOrdinaryChatAndJobsAreNot() throws {
        let timestamp = "2026-12-10T23:11:00.000Z"
        func item(_ id: String, kind: String) throws -> ChatGatewayItem {
            try ChatGatewayItem(wire: ["id":id, "kind":kind,
                "text":"Message", "at":timestamp])
        }
        let apn = try item("escalation:00000000-0000-4000-8000-000000000001",kind:"report")
        XCTAssertTrue(apn.isPushNotification)
        XCTAssertFalse(try item("report:ordinary",kind:"report").isPushNotification)
        XCTAssertFalse(try item("job:1:RUNNING:now",kind:"job").isPushNotification)
        XCTAssertFalse(try item("owner:hello",kind:"owner").isPushNotification)
        XCTAssertFalse(try item("escalation:something",kind:"owner").isPushNotification)
    }

    @MainActor
    func testAPNsMarkSurvivesNotificationInboxPersistenceAndRelaunch() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let file = directory.appendingPathComponent("history.json")
        let notificationID = "67C86EEA-6C77-4EAB-8E50-123456789ABC"
        let notification: [String:Any] = ["id":notificationID,
            "title":"Test notification", "body":"APNs-origin task alert",
            "at":"2026-12-10T23:11:00Z"]
        let history = ChatGatewayHistory(file:file)
        let parsedID = try history.escalation(notification)
        XCTAssertEqual(parsedID,notificationID.lowercased())
        XCTAssertEqual(history.items.count,1)
        XCTAssertTrue(try XCTUnwrap(history.items.first).isPushNotification)
        let restored = ChatGatewayHistory(file:file)
        XCTAssertTrue(try XCTUnwrap(restored.items.first).isPushNotification)
        XCTAssertEqual(restored.items.count,1)
    }

    @MainActor
    func testFirstAPNsReportBackfilledAfterAckWhileSecondOrdinaryReportIsNot() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("history.json")
        let h = ChatGatewayHistory(file: file)
        try h.update(requestID: "phone-request-first", status: "completed",
                     message: ["text":"First received push", "level":"attention"])
        try h.update(requestID: "phone-request-second", status: "completed",
                     message: ["text":"Second ordinary reply", "level":"info"])
        XCTAssertEqual(h.items.count, 2)
        XCTAssertFalse(h.items[0].isPushNotification)
        XCTAssertEqual(try h.markServerAcceptedAPNs(["phone-request-first"]), 1)
        XCTAssertTrue(h.items[0].isPushNotification, "actual first report needs APNs bell")
        XCTAssertFalse(h.items[1].isPushNotification, "ordinary report must stay unmarked")
        XCTAssertEqual(try h.markServerAcceptedAPNs(["phone-request-first"]), 0,
                       "repeated source synchronization must not alter history")
        let persisted = ChatGatewayHistory(file:file)
        XCTAssertTrue(persisted.items[0].isPushNotification)
        XCTAssertEqual(persisted.items[0].text, "First received push")
        // SSE repeat/ACK reconciliation cannot erase source after it was verified.
        try persisted.update(requestID:"phone-request-first",status:"completed",
                             message:["text":"First received push", "level":"attention"])
        XCTAssertTrue(persisted.items[0].isPushNotification)
    }

    @MainActor
    func testAPNsCallbackBeforeSSEIsBoundToMatchingRequestAndRetained() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = ChatGatewayHistory(file: directory.appendingPathComponent("history.json"))
        let request="apns-test-before-sse"
        let id = String(SHA256.hash(data: Data("orchestrator:\(request)".utf8))
            .map { String(format: "%02x", $0) }.joined().prefix(16))
        XCTAssertFalse(try history.markOrchestratorAPNs("not-a-hash"))
        XCTAssertTrue(try history.markOrchestratorAPNs(id))
        XCTAssertFalse(try history.markOrchestratorAPNs(id), "idempotent callback")
        try history.update(requestID:request,status:"completed",message:["text":"Native APNs received"])
        XCTAssertTrue(try XCTUnwrap(history.items.first).isPushNotification)
        XCTAssertTrue(try XCTUnwrap(ChatGatewayHistory(file:directory.appendingPathComponent("history.json")).items.first).isPushNotification)
        let other=try ChatGatewayItem(wire:["id":"report:other", "kind":"report", "source":"unknown",
                                             "text":"Ordinary", "at":"2026-12-10T20:00:00Z"])
        XCTAssertFalse(other.isPushNotification)
    }

    @MainActor
    func testAPNsPushPayloadNeverConfusesReviewsOrEscalationWithSol() {
        XCTAssertEqual(MarkcutReviewNotificationDelegate.orchestratorNotificationID(
            ["neoNotificationId":"A1B2C3D4E5F60708"]), "a1b2c3d4e5f60708")
        XCTAssertNil(MarkcutReviewNotificationDelegate.orchestratorNotificationID(
            ["neoNotificationId":"A1B2C3D4E5F60708", "neoReviewRequestId":"a-review-id"]))
        XCTAssertNil(MarkcutReviewNotificationDelegate.orchestratorNotificationID(
            ["neoNotificationId":"not-hex"] ))
        let uuid="67C86EEA-6C77-4EAB-8E50-123456789ABC"
        XCTAssertNil(MarkcutReviewNotificationDelegate.orchestratorNotificationID(
            ["neoNotificationId":uuid,"escalationId":uuid]))
    }

    func testReportAndOwnerAreDistinguished() throws {
        let report = try ChatGatewayItem(wire: [
            "id": "report:aaa", "kind": "report",
            "text": "Please check", "at": "2026-11-08T15:00:00.000Z",
            "level": "attention"
        ])
        XCTAssertEqual(report.title, "Orchestrator · Attention")
        let owner = try ChatGatewayItem(wire: [
            "id": "owner:bbb", "kind": "owner",
            "text": "Hello", "at": "2026-11-08T15:00:00.000Z",
            "status": "submitted"
        ])
        XCTAssertEqual(owner.title, "You")
        XCTAssertEqual(owner.status, "submitted")
    }

    func testSmartMessageTimesAndFractionalISO8601() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let locale = Locale(identifier: "en_US")
        let now = ISO8601DateFormatter().date(from: "2026-11-13T20:00:00Z")!
        func label(_ timestamp: String) throws -> String {
            let item = try ChatGatewayItem(wire: ["id":"owner:sample", "kind":"owner",
                "text":"Message", "at":timestamp])
            return item.smartDateLabel(relativeTo: now, calendar: calendar, locale: locale)
                .replacingOccurrences(of: "\u{202F}", with: " ")
        }
        XCTAssertEqual(try label("2026-11-13T19:01:00.000Z"), "7:01 PM")
        XCTAssertEqual(try label("2026-11-12T09:30:00Z"), "Yesterday · 9:30 AM")
        XCTAssertEqual(try label("2026-11-11T12:00:00Z"), "Wednesday · 12:00 PM")
        XCTAssertEqual(try label("2026-10-20T08:00:00Z"), "Oct 20 · 8:00 AM")
        XCTAssertEqual(try label("2025-11-13T08:00:00Z"), "Nov 13, 2025 · 8:00 AM")
    }

    func testMarkdownMermaidAndMarkcutMessageParts() {
        let hash = String(repeating: "a", count: 64)
        let body = """
        **Summary**

        ```mermaid
        flowchart TD
        A[Input] --> B[Output]
        ```

        [Open Markcut preview](markcut://preview/\(hash))
        """
        let parts = ChatMessageMarkup.parse(body)
        XCTAssertTrue(parts.contains(.mermaid("flowchart TD\nA[Input] --> B[Output]")))
        XCTAssertTrue(parts.contains(.markcut(hash)))
        XCTAssertTrue(parts.contains(where: {
            if case .markdown(let source) = $0 { return source.contains("**Summary**") }
            return false
        }))
        XCTAssertEqual(ChatMessageMarkup.parse("```markcut\ncontentHash: \(hash)\n```"), [.markcut(hash)])
        XCTAssertEqual(ChatMessageMarkup.parse("```markcut\nsource: video.md\n```"),
                       [.markdown("```markcut\nsource: video.md\n```")])
    }

    func testRejectMalformedGatewayHistory() {
        XCTAssertThrowsError(try ChatGatewayItem(wire: [
            "id": "x", "kind": "unknown", "text": "bad", "at": "2026-11-08"
        ]))
        XCTAssertThrowsError(try ChatGatewayItem(wire: [
            "id": "x", "kind": "job", "text": "missing time"
        ]))
    }
}

