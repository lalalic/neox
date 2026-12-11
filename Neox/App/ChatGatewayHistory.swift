import Foundation
import CryptoKit

/// The iPhone owns the display transcript. The Neo Models outbox stores only
/// pending operational request state, never a server-side chat_feed history.
@MainActor
final class ChatGatewayHistory {
    private struct Snapshot: Codable {
        var importedLegacy: Bool
        var items: [Record]
        // Only 16-hex transport IDs, no push payloads, personal text, or tokens.
        // Optional to decode the existing v1 chat histories without migration.
        var pendingOrchestratorAPNs: [String]? = nil
    }
    private struct Record: Codable {
        var id: String
        var kind: String
        var text: String
        var at: String
        var status: String?
        var level: String?
        var jobID: String?
        var repository: String?
        var source: String?
        var jobId: String? { jobID }
        var wire: [String: Any] {
            var result: [String: Any] = ["id":id,"kind":kind,"text":text,"at":at]
            if let status {result["status"]=status}
            if let level {result["level"]=level}
            if let jobID {result["jobId"]=jobID}
            if let repository {result["repository"]=repository}
            if let source {result["source"]=source}
            return result
        }
        init(_ item: ChatGatewayItem) {
            id=item.id;kind=item.kind;text=item.text;at=item.at;status=item.status
            level=item.level;jobID=item.jobID;repository=item.repository;source=item.source
        }
    }
    private let file: URL
    private var state: Snapshot
    var items: [ChatGatewayItem] { state.items.compactMap { try? ChatGatewayItem(wire:$0.wire) } }
    var hasImportedLegacy: Bool {state.importedLegacy}

    init(file: URL? = nil) {
        self.file=file ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("neo-orchestrator-history-v1.json")
        if let data=try? Data(contentsOf:self.file),let decoded=try? JSONDecoder().decode(Snapshot.self,from:data) {
            state=decoded
        }else {state=Snapshot(importedLegacy:false,items:[])}
    }
    private func persist() throws {
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        let data=try JSONEncoder().encode(state)
        try data.write(to:file,options:[.atomic,.completeFileProtectionUnlessOpen])
        try FileManager.default.setAttributes([.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication],ofItemAtPath:file.path)
    }
    private static func notificationID(forRequestID requestID: String) -> String {
        let bytes = SHA256.hash(data: Data("orchestrator:\(requestID)".utf8))
        return bytes.map { String(format: "%02x", $0) }.joined().prefix(16).description
    }

    /// Records only a notification that is cryptographically correlated to a
    /// known Sol request. Unmatched IDs are bounded and may resolve after SSE.
    @discardableResult
    func markOrchestratorAPNs(_ raw: String) throws -> Bool {
        let id = raw.lowercased()
        guard id.count == 16, id.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 || $0 >= 97 && $0 <= 102 }) else {
            return false
        }
        let original=state
        var changed=false
        var matched=false
        for index in state.items.indices where state.items[index].kind == "report" {
            let recordID=state.items[index].id
            guard recordID.hasPrefix("report:") &&
                  Self.notificationID(forRequestID:String(recordID.dropFirst("report:".count))) == id else { continue }
            matched=true
            if state.items[index].source != "apns" {
                state.items[index].source="apns"
                changed=true
            }
        }
        if matched {
            let before=state.pendingOrchestratorAPNs ?? []
            let after=before.filter { $0 != id }
            if after != before { state.pendingOrchestratorAPNs=after;changed=true }
        } else {
            var queued=state.pendingOrchestratorAPNs ?? []
            if !queued.contains(id) {
                queued.append(id)
                if queued.count > 128 { queued.removeFirst(queued.count-128) }
                state.pendingOrchestratorAPNs=queued
                changed=true
            }
        }
        if changed {
            do { try persist() }
            catch { state=original;throw error }
        }
        return changed
    }

    /// A server-verified APNs submission may become visible only after the
    /// reply was already acknowledged (and cleared from pending/SSE). Mark
    /// the exact matching phone-owned report without touching its content.
    /// This must not create chat bubbles or alter the user's clear cutoff.
    @discardableResult
    func markServerAcceptedAPNs(_ requestIDs: [String]) throws -> Int {
        let known = Set(requestIDs.prefix(10_000))
        guard !known.isEmpty else { return 0 }
        let original = state
        var marked = 0
        for index in state.items.indices {
            let entry = state.items[index]
            guard entry.kind == "report", entry.id.hasPrefix("report:") &&
                  known.contains(String(entry.id.dropFirst("report:".count))) &&
                  entry.source != "apns" else { continue }
            state.items[index].source = "apns"
            marked += 1
        }
        guard marked > 0 else { return 0 }
        do { try persist() } catch { state = original; throw error }
        return marked
    }

    private func upsert(_ item:ChatGatewayItem) throws {
        let previous = state
        var record=Record(item)
        // SSE may race with APNs: preserve a previously verified source, and
        // apply a push that arrived while the reply was still queued.
        if let old=state.items.first(where:{$0.id==item.id}),old.source == "apns" {
            record.source="apns"
        }
        if record.kind == "report" && record.id.hasPrefix("report:") {
            let requestID=String(record.id.dropFirst("report:".count))
            let expected=Self.notificationID(forRequestID:requestID)
            if state.pendingOrchestratorAPNs?.contains(expected) == true {
                record.source="apns"
                state.pendingOrchestratorAPNs?.removeAll(where:{$0==expected})
            }
        }
        if let index=state.items.firstIndex(where:{$0.id==item.id}) {state.items[index]=record}
        else {state.items.append(record)}
        do { try persist() }
        catch { state = previous; throw error }
    }
    func escalation(_ message: [String: Any]) throws -> String {
        guard let raw = message["id"] as? String,
              let uuid = UUID(uuidString: raw),
              let title = message["title"] as? String, !title.isEmpty,
              let body = message["body"] as? String, !body.isEmpty,
              let at = message["at"] as? String,
              ISO8601DateFormatter().date(from: at) != nil else { throw ChatGatewayError.invalidItem }
        let id = uuid.uuidString.lowercased()
        let item = try ChatGatewayItem(wire: ["id": "escalation:" + id, "kind": "report",
            "text": title + "\n\n" + body, "at": at, "level": "attention"])
        try upsert(item)
        return id
    }

    func importLegacyOnce(_ legacy:[ChatGatewayItem]) throws {
        // Merge legacy reports by stable ID until REST cutover. Never remove
        // phone-owned messages when the legacy server returns a short page.
        for item in legacy {
            if let index = state.items.firstIndex(where: { $0.id == item.id }) {
                if state.items[index].kind != "owner" { state.items[index] = Record(item) }
            } else {
                state.items.append(Record(item))
            }
        }
        state.importedLegacy=true
        try persist()
    }
    func owner(_ message:QueuedChatMessage) throws {
        let at=ISO8601DateFormatter().string(from:message.createdAt)
        let display=message.text+(message.attachments ?? []).map{"\nAttachment: "+$0.name}.joined()
        let item=try ChatGatewayItem(wire:["id":"owner:"+message.id,"kind":"owner","text":display,"at":at,"status":"pending"])
        try upsert(item)
    }
    func markSubmitted(_ requestID:String) throws {
        guard let index=state.items.firstIndex(where:{$0.id=="owner:"+requestID}) else{return}
        if state.items[index].status=="submitted" {return}
        state.items[index].status="submitted"
        try persist()
    }
    func update(requestID:String,status:String,message:[String:Any]?) throws {
        let reportID="report:"+requestID
        let index=state.items.firstIndex(where:{$0.id==reportID})
        let existing=index.map{state.items[$0]}
        let terminal=["completed","failed"].contains(status)
        if let msg=message,let text=msg["text"] as? String {
            // A single durable Assistant bubble owns this stable request ID;
            // duplicate SSE/pending records update it, never append fragments.
            let at=existing?.at ?? ISO8601DateFormatter().string(from:Date())
            let item=try ChatGatewayItem(wire:["id":reportID,"kind":"report","text":text,"at":at,
               "status":status,"level":msg["level"] as? String ?? "info",
               "jobId":msg["jobId"] as? String ?? ""])
            try upsert(item)
            return
        }
        if terminal {
            // Control-only handoff has no owner-visible assistant text.
            // Remove its transient placeholder without displaying raw control.
            if let index,["processing","uncertain"].contains(existing?.status ?? "") {
                state.items.remove(at:index)
                try persist()
            }
            return
        }
        if (status=="processing" || status=="uncertain") &&
           !["completed","failed"].contains(existing?.status ?? "") {
            let text=status=="uncertain" ? "Waiting for confirmation…" : "Processing…"
            // No extra bubbles for a retransmitted cursor/status.
            let at=existing?.at ?? ISO8601DateFormatter().string(from:Date())
            let item=try ChatGatewayItem(wire:["id":reportID,"kind":"report",
                 "text":text,"at":at,"status":status,"level":"info"])
            try upsert(item)
        }
    }
}
