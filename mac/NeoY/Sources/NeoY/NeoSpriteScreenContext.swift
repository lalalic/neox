import AppKit
import ApplicationServices

/// Read-only, privacy-minimized foreground UI geography for Sprite.
/// No titles, text, user values, screenshots, URLs or exact screen coordinates
/// leave the Mac. Jev sees only transient IDs, role categories and coarse zones.
@available(macOS 14.0, *)
struct NeoSpriteScreenContext: Sendable {
    struct Target: Sendable {
        let id: String
        let kind: Kind
        let category: String
        let region: String
        /// Safe, fixed-vocabulary hint derived from local Computer Use AX.
        var semantic: String? = nil
        /// Cocoa desktop points. Never included in the remote payload.
        let bounds: CGRect
        enum Kind: Sendable { case region, control }
    }

    let targets: [Target]
    let visible: CGRect
    let appPID: Int32?
    let createdAt: Date
    /// Identity of the selected Chrome page's AXWebArea, never its URL/text.
    let chromeTabToken: CFHashCode?
    /// Browser page identity used only for local WebHelm correlation.
    var chromeTabURL: String? = nil

    private static let zones: [(String, CGFloat, CGFloat)] = [
        ("upper-left", 0.16, 0.84), ("upper-center", 0.50, 0.84), ("upper-right", 0.84, 0.84),
        ("middle-left", 0.16, 0.50), ("middle-center", 0.50, 0.50), ("middle-right", 0.84, 0.50),
        ("lower-left", 0.16, 0.16), ("lower-center", 0.50, 0.16), ("lower-right", 0.84, 0.16)
    ]

    /// Simple semantic, snapshot-local IDs. Rectangles never enter the payload.
    var choices: [String: String] {
        var values = ["wander": "Continue free movement without a target"]
        for target in targets {
            let subject = target.category.hasPrefix("web-") ? "Active Chrome tab" : "Foreground window"
            let detail = NeoSpriteTargetResolver.vettedMeaning(target.semantic)
                .map { " function \($0)" } ?? ""
            let summary = target.kind == .control ?
                "\(subject) \(target.category)\(detail) near \(target.region)" :
                "Screen position \(target.region)"
            values[target.id] = summary
        }
        return values
    }

    static func regions(visible: CGRect, pid: Int32? = nil, now: Date = Date()) -> Self {
        let targets = zones.enumerated().map { index, zone in
            Target(id: "r\(index)", kind: .region, category: "region", region: zone.0,
                   bounds: CGRect(x: visible.minX + visible.width * zone.1,
                                  y: visible.minY + visible.height * zone.2,
                                  width: 0, height: 0))
        }
        return Self(targets: targets, visible: visible, appPID: pid,
                    createdAt: now, chromeTabToken: nil)
    }

    /// Performs bounded AX reads on a utility thread, never on the animation timer.
    static func gather(frontmostPID: Int32?, visible: CGRect, primaryTop: CGFloat,
                       ownPID: Int32 = ProcessInfo.processInfo.processIdentifier) async -> Self {
        var context = regions(visible: visible, pid: frontmostPID)
        guard let pid = frontmostPID, pid != ownPID, AXIsProcessTrusted() else { return context }
        // This source only reads geometry and generic roles of the focused window.
        // macOS already gates it with Accessibility permission; never prompt here.
        let snapshot = await Task.detached(priority: .utility) {
            Self.collect(pid: pid, visible: visible, primaryTop: primaryTop)
        }.value
        context = Self(targets: context.targets + snapshot.targets, visible: visible,
                       appPID: pid, createdAt: Date(), chromeTabToken: snapshot.chromeTabToken,
                       chromeTabURL: snapshot.chromeTabURL)
        if let url = context.chromeTabURL, snapshot.chromeTabToken != nil {
            let labels = await Task.detached(priority: .utility) {
                NeoSpriteWebHelmSnapshot.readVerifiedLabels(
                    frontmostPID: pid, activeURL: url, primaryTop: primaryTop)
            }.value
            context = Self(targets: NeoSpriteTargetResolver.mergeWebHelm(labels, into: context.targets,
                                        activeTabVerified: !labels.isEmpty),
                           visible: context.visible, appPID: context.appPID,
                           createdAt: Date(), chromeTabToken: context.chromeTabToken,
                           chromeTabURL: url)
        }
        return context
    }

    /// Testable coordinate conversion: AX is top-left, AppKit is bottom-left.
    static func cocoaRect(ax: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: ax.minX, y: primaryTop - ax.maxY, width: ax.width, height: ax.height)
    }

    /// Resolve on the Mac only; chooses a *nearby* point, not a position over a button.
    func destination(for id: String, from current: CGPoint, sprite: CGSize,
                     currentPID: Int32?, now: Date = Date()) -> CGPoint? {
        guard now.timeIntervalSince(createdAt) >= 0,
              now.timeIntervalSince(createdAt) < 25,
              let target = targets.first(where: { $0.id == id }),
              sprite.width > 0, sprite.height > 0 else { return nil }
        let safe = visible.insetBy(dx: 12, dy: 12)
        guard safe.width > sprite.width, safe.height > sprite.height else { return nil }
        let point: CGPoint
        if target.kind == .control {
            guard let pid = appPID, currentPID == pid else { return nil }
            let b = target.bounds
            let proposed: [CGPoint] = [
                CGPoint(x: b.maxX + 20, y: b.midY - sprite.height / 2),
                CGPoint(x: b.minX - sprite.width - 20, y: b.midY - sprite.height / 2),
                CGPoint(x: b.midX - sprite.width / 2, y: b.maxY + 20),
                CGPoint(x: b.midX - sprite.width / 2, y: b.minY - sprite.height - 20)
            ]
            let allowed = proposed.filter { p in
                let window = CGRect(origin: p, size: sprite)
                return safe.contains(window) && !window.intersects(b.insetBy(dx: -12, dy: -12))
            }
            guard let closest = allowed.min(by: {
                hypot($0.x - current.x, $0.y - current.y) < hypot($1.x - current.x, $1.y - current.y)
            }) else { return nil }
            point = closest
        } else {
            point = CGPoint(x: target.bounds.midX - sprite.width / 2,
                            y: target.bounds.midY - sprite.height / 2)
        }
        return CGPoint(x: min(max(point.x, safe.minX), safe.maxX - sprite.width),
                       y: min(max(point.y, safe.minY), safe.maxY - sprite.height))
    }

    /// Keep only recognizable control roles; explicitly excludes text fields,
    /// secure input, document body, web content and all text/value attributes.
    static func roleCategory(_ role: String) -> String? {
        switch role {
        case "AXButton": "button"
        case "AXLink": "link"
        case "AXCheckBox": "checkbox"
        case "AXRadioButton": "radio-control"
        case "AXPopUpButton", "AXMenuButton": "menu-control"
        case "AXTab": "tab"
        case "AXTextField", "AXTextArea", "AXComboBox": "input"
        case "AXImage": "image"
        case "AXHeading": "heading"
        default: nil
        }
    }

    struct Snapshot {
        let targets: [Target]
        let chromeTabToken: CFHashCode?
        let chromeTabURL: String?
    }

    static func isChrome(_ bundleID: String?) -> Bool {
        guard let id = bundleID else { return false }
        return id == "com.google.Chrome" || id == "com.google.Chrome.beta" ||
               id == "com.google.Chrome.canary" || id == "org.chromium.Chromium"
    }

    private static func collect(pid: Int32, visible: CGRect, primaryTop: CGFloat) -> Snapshot {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.10)
        guard let root = axElement(app, kAXFocusedWindowAttribute) ??
                         axElement(app, kAXMainWindowAttribute) else {
            return Snapshot(targets: [], chromeTabToken: nil, chromeTabURL: nil)
        }
        AXUIElementSetMessagingTimeout(root, 0.10)
        let chrome = isChrome(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier)
        let start = ProcessInfo.processInfo.systemUptime
        // Only the focused browser window and its active page, not other tabs.
        // Find AXWebArea first; the generic 3-level scanner cannot reach page UI.
        let page = chrome ? activeChromeWebArea(root, visible: visible,
                                               primaryTop: primaryTop,
                                               deadline: start + 1.1) : nil
        let native = collectControls(root, visible: visible, primaryTop: primaryTop,
                                     prefix: "e", categoryPrefix: "", maxNodes: 36,
                                     maxDepth: 3, maxTargets: chrome ? 3 : 8,
                                     deadline: start + 1.5)
        let web = page.map { collectControls($0, visible: visible, primaryTop: primaryTop,
                                             prefix: "c", categoryPrefix: "web-",
                                             maxNodes: 220, maxDepth: 18,
                                             maxTargets: 12, deadline: start + 1.8) } ?? []
        return Snapshot(targets: native + web,
                        chromeTabToken: page.map { CFHash($0) },
                        chromeTabURL: page.flatMap { axURL($0) })
    }

    /// Selected AX tab children are preferred to exclude inactive tab content.
    /// For Chrome, accessible page DOM is rooted at AXWebArea (sometimes >8
    /// levels below the active window). Never access page text/value/URL.
    private static func activeChromeWebArea(_ root: AXUIElement, visible: CGRect,
                                            primaryTop: CGFloat, deadline: TimeInterval) -> AXUIElement? {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var visited = 0
        var best: (AXUIElement, CGFloat)?
        while !queue.isEmpty && visited < 240 &&
              ProcessInfo.processInfo.systemUptime < deadline {
            let (node, depth) = queue.removeFirst()
            visited += 1
            AXUIElementSetMessagingTimeout(node, 0.10)
            if axHidden(node) { continue }
            let role = axString(node, kAXRoleAttribute) ?? ""
            if role == "AXWebArea",
               let rect = axFrame(node).map({ cocoaRect(ax: $0, primaryTop: primaryTop) }),
               rect.width > 160, rect.height > 120 {
                let region = visible.intersection(rect)
                let area = max(region.width, 0) * max(region.height, 0)
                if area > (best?.1 ?? 0) { best = (node, area) }
                continue // Do not traverse the page until active WebArea is selected.
            }
            if depth < 15 && role != "AXMenu" && role != "AXMenuBar" &&
               role != "AXMenuItem" {
                let children = axNavigableChildren(node, role: role)
                for child in children.prefix(24) where queue.count < 270 {
                    queue.append((child, depth + 1))
                }
            }
        }
        return best?.0
    }

    /// Chrome has AXSelectedChildren under tab groups; following the full list
    /// could expose inactive tab controls as placement targets.
    private static func axNavigableChildren(_ node: AXUIElement, role: String) -> [AXUIElement] {
        if role == "AXTabGroup" || role == "AXTabBar" {
            var selection: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXSelectedChildrenAttribute as CFString,
                                              &selection) == .success,
               let selected = selection as? [AXUIElement], !selected.isEmpty { return selected }
        }
        return axChildren(node) ?? []
    }

    private static func collectControls(_ root: AXUIElement, visible: CGRect,
                                        primaryTop: CGFloat, prefix: String,
                                        categoryPrefix: String, maxNodes: Int, maxDepth: Int,
                                        maxTargets: Int, deadline: TimeInterval) -> [Target] {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var result: [Target] = []
        var count = 0
        while !queue.isEmpty && count < maxNodes && result.count < maxTargets &&
              ProcessInfo.processInfo.systemUptime < deadline {
            let (node, depth) = queue.removeFirst()
            count += 1
            AXUIElementSetMessagingTimeout(node, 0.10)
            if axHidden(node) { continue }
            let role = axString(node, kAXRoleAttribute) ?? ""
            if let category = roleCategory(role),
               let rect = axFrame(node).map({ cocoaRect(ax: $0, primaryTop: primaryTop) }),
               rect.width >= 16, rect.height >= 14, rect.width <= 700, rect.height <= 250,
               visible.intersection(rect).width >= rect.width * 0.8,
               visible.intersection(rect).height >= rect.height * 0.8 {
                let x = (rect.midX - visible.minX) / max(visible.width, 1)
                let y = (rect.midY - visible.minY) / max(visible.height, 1)
                let h = x < 0.34 ? "left" : (x > 0.66 ? "right" : "center")
                let v = y < 0.34 ? "lower" : (y > 0.66 ? "upper" : "middle")
                // Reuse Computer Use's read-only AX title/help semantics.
                // AXValue is never read; unknown content never leaves the Mac.
                let title = axString(node, kAXTitleAttribute)
                let help = axString(node, kAXHelpAttribute)
                let axDescription = axString(node, "AXDescription")
                let semantic = NeoSpriteTargetResolver.description(
                    role: role, title: title, help: help,
                    accessibilityDescription: axDescription)
                result.append(Target(id: "\(prefix)\(result.count)", kind: .control,
                                     category: categoryPrefix + category,
                                     region: "\(v)-\(h)", semantic: semantic,
                                     bounds: rect))
            }
            if depth < maxDepth && role != "AXMenu" && role != "AXMenuBar" &&
               role != "AXMenuItem" {
                for child in axNavigableChildren(node, role: role).prefix(24)
                    where queue.count < maxNodes {
                    queue.append((child, depth + 1))
                }
            }
        }
        return result
    }

    /// On a later active tab change, the AXWebArea identity differs. This
    /// read never reaches the renderer or the remote Jev request.
    static func activeChromeTabToken(pid: Int32, visible: CGRect,
                                     primaryTop: CGFloat) -> CFHashCode? {
        guard isChrome(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier),
              AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.10)
        guard let root = axElement(app, kAXFocusedWindowAttribute) ??
                         axElement(app, kAXMainWindowAttribute) else { return nil }
        return activeChromeWebArea(root, visible: visible, primaryTop: primaryTop,
                                   deadline: ProcessInfo.processInfo.systemUptime + 0.9)
            .map { CFHash($0) }
    }

    private static func axURL(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXURL" as CFString, &value) == .success,
              let value else { return nil }
        if let url = value as? URL { return url.absoluteString }
        return value as? String
    }

    private static func axHidden(_ element: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXHidden" as CFString, &value) == .success else {
            return false
        }
        return value as? Bool == true
    }

    private static func axString(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }
    private static func axElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }
    private static func axChildren(_ element: AXUIElement) -> [AXUIElement]? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else { return nil }
        return value as? [AXUIElement]
    }
    private static func axFrame(_ element: AXUIElement) -> CGRect? {
        var posValue: CFTypeRef?, sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let posValue, let sizeValue,
              CFGetTypeID(posValue) == AXValueGetTypeID(), CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posValue as! AXValue, .cgPoint, &origin),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }
}
