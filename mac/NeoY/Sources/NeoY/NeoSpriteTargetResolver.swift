import Foundation

/// Use the native Computer Use AX semantics and optionally WebHelm-owned
/// browser snapshot labels, without sharing arbitrary screen/user content.
/// The only output sent to Jev is a tiny, fixed-vocabulary meaning.
@available(macOS 14.0, *)
enum NeoSpriteTargetResolver {
    /// Deliberately finite, reviewed vocabulary. User content, URLs, chats,
    /// document titles, typed text, account names, and unknown labels are not
    /// sent to the remote decision engine.
    private static let terms: [String: String] = [
        "play": "play", "play video": "play video", "play media": "play media",
        "pause": "pause", "pause video": "pause video", "pause media": "pause media",
        "stop": "stop", "mute": "mute", "unmute": "unmute",
        "volume": "volume", "volume up": "increase volume", "volume down": "decrease volume",
        "next": "next", "previous": "previous", "skip": "skip",
        "search": "search", "search button": "search", "find": "find",
        "back": "back", "forward": "forward", "refresh": "refresh", "reload": "reload",
        "home": "home", "settings": "settings", "preferences": "settings",
        "close": "close", "minimize": "minimize", "maximize": "maximize",
        "fullscreen": "fullscreen", "full screen": "fullscreen", "exit full screen": "exit fullscreen",
        "save": "save", "cancel": "cancel", "done": "done", "confirm": "confirm",
        "send": "send", "send message": "send", "reply": "reply",
        "share": "share", "open": "open", "download": "download", "upload": "upload",
        "new tab": "new tab", "new window": "new window", "menu": "menu",
        "record": "record", "recording": "record", "camera": "camera",
        "like": "like", "subscribe": "subscribe", "more": "more options",
        "播放": "play", "播放视频": "play video", "暂停": "pause", "停止": "stop",
        "搜索": "search", "查找": "find", "返回": "back", "前进": "forward",
        "刷新": "refresh", "设置": "settings", "关闭": "close", "最小化": "minimize",
        "最大化": "maximize", "保存": "save", "取消": "cancel", "确认": "confirm",
        "发送": "send", "回复": "reply", "分享": "share", "下载": "download",
        "上传": "upload", "下一步": "next", "上一步": "previous",
        "静音": "mute", "取消静音": "unmute", "收藏": "save"
    ]

    /// A safe semantic hint for a native Computer Use accessibility element.
    /// Reuse that element's title/help only as input to *allowlist* matching.
    static func description(role: String, title: String?, help: String?,
                            accessibilityDescription: String? = nil) -> String? {
        guard role != "AXSecureTextField" && role != "AXTextArea" &&
              role != "AXStaticText" && role != "AXWebArea" else { return nil }
        for candidate in [title, help, accessibilityDescription] {
            guard let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty, value.count <= 40 else { continue }
            // No numbers, identifiers, URL delimiters, emails, or markup.
            guard !value.unicodeScalars.contains(where: {
                CharacterSet.decimalDigits.contains($0) ||
                "@:/\\\\<>#?=\n\r\t".unicodeScalars.contains($0)
            }) else { continue }
            let key = value.lowercased().replacingOccurrences(of: "…", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let safe = terms[key] { return safe }
        }
        return nil
    }

    /// Defense in depth: the Jev serialization boundary rejects any raw
    /// future caller-provided descriptions, even if Target was mispopulated.
    static func vettedMeaning(_ value: String?) -> String? {
        guard let value, Set(terms.values).contains(value) else { return nil }
        return value
    }

    struct WebHelmLabel: Equatable {
        let role: String
        let description: String
        /// Browser DOM geometry converted to local Cocoa screen points.
        var bounds: CGRect? = nil
    }

    /// WebHelm's Session snapshot is text with roles and JSON-quoted names,
    /// such as `- button "Play video" [ref=d...]`. Never read [value=...].
    /// This pure parser cannot issue an Action or acquire a browser Session.
    static func parseWebHelmSnapshot(_ text: String) -> [WebHelmLabel] {
        guard text.utf8.count < 32_000 else { return [] }
        return text.split(separator: "\n").prefix(160).compactMap { line in
            let s = String(line)
            guard s.hasPrefix("- "), let quote = s.firstIndex(of: "\""),
                  let refMarker = s.range(of: " [ref=", range: quote..<s.endIndex) else { return nil }
            let role = String(s[s.index(s.startIndex, offsetBy: 2)..<quote])
                .trimmingCharacters(in: .whitespaces)
            guard ["button", "link", "tab", "image", "checkbox", "radio", "menuitem", "switch"].contains(role) else { return nil }
            let rawName = String(s[quote..<refMarker.lowerBound])
            guard let data = rawName.data(using: .utf8),
                  let parsed = try? JSONSerialization.jsonObject(with: Data("[".utf8) + data + Data("]".utf8)) as? [String],
                  let name = parsed.first,
                  let semantic = description(role: "AXButton", title: name, help: nil) else { return nil }
            return WebHelmLabel(role: role, description: semantic)
        }
    }

    /// A matching AX/DOM role is insufficient: several buttons may share
    /// their role, and either provider may return a truncated element list.
    /// Geometry must point to the *same* control in the same foreground Tab.
    static func mergeWebHelm(_ labels: [WebHelmLabel], into targets: [NeoSpriteScreenContext.Target],
                             activeTabVerified: Bool) -> [NeoSpriteScreenContext.Target] {
        guard activeTabVerified else { return targets }
        return targets.map { target in
            guard target.category.hasPrefix("web-") else { return target }
            var updated = target
            let role = String(target.category.dropFirst(4))
            let matching = labels.filter { label in
                guard label.role == role, let bound = label.bounds else { return false }
                let dx = abs(bound.midX - target.bounds.midX)
                let dy = abs(bound.midY - target.bounds.midY)
                let dw = abs(bound.width - target.bounds.width)
                let dh = abs(bound.height - target.bounds.height)
                return dx <= 22 && dy <= 22 && dw <= 30 && dh <= 30
            }
            guard matching.count == 1, let acceptedBounds = matching[0].bounds else { return target }
            let samePositionCount = targets.filter { candidate in
                guard candidate.category == target.category else { return false }
                return abs(candidate.bounds.midX - acceptedBounds.midX) <= 22 &&
                       abs(candidate.bounds.midY - acceptedBounds.midY) <= 22 &&
                       abs(candidate.bounds.width - acceptedBounds.width) <= 30 &&
                       abs(candidate.bounds.height - acceptedBounds.height) <= 30
            }.count
            guard samePositionCount == 1 else { return target }
            if let current = target.semantic {
                // Keep local AX meaning if providers disagree.
                if current == matching[0].description { updated.semantic = current }
            } else {
                updated.semantic = matching[0].description
            }
            return updated
        }
    }
}
