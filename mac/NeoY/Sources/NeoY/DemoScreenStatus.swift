import Foundation
import CoreGraphics

/// Read-only physical display/lock preflight for native Demo recording.
/// Do not trust Chrome's frontmost-tab automation when macOS is locked.
enum DemoScreenStatus {
    static func snapshot(session: [String: Any]?, activeDisplays: UInt32, cgResult: CGError) -> [String: Any] {
        let locked = (session?["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue
        // CGSessionCopyCurrentDictionary uses kCGSSessionOnConsoleKey (two S's)
        // and omits CGSSessionScreenIsLocked when the normal user desktop is
        // unlocked. Requiring an explicit false incorrectly rejects that case.
        let onConsole = (session?["kCGSSessionOnConsoleKey"] as? NSNumber)?.boolValue
        let loginDone = (session?["kCGSessionLoginDoneKey"] as? NSNumber)?.boolValue
        let ready = locked != true && onConsole == true && loginDone == true
            && cgResult == .success && activeDisplays > 0
        return [
            "ready": ready,
            "unlocked": ready,
            "screen_locked": locked.map { $0 as Any } ?? NSNull(),
            "on_console": onConsole.map { $0 as Any } ?? NSNull(),
            "active_displays": Int(activeDisplays),
            "provider": "CoreGraphics/CGSession",
        ]
    }

    static func current() -> [String: Any] {
        var displays: UInt32 = 0
        let result = CGGetActiveDisplayList(0, nil, &displays)
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return snapshot(session: session, activeDisplays: displays, cgResult: result)
    }

    static func json() -> String {
        let value = current()
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else {
            return "{\"ready\":false,\"unlocked\":false,\"error\":\"Could not inspect console\"}"
        }
        return String(decoding: data, as: UTF8.self)
    }
}
