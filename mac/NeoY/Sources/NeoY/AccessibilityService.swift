import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ScreenCaptureKit

struct AccessibilityNodeSnapshot: Codable, Equatable, Sendable {
    var path: String
    var role: String?
    var title: String?
    var value: String?
    var frame: CGRect?
    var children: [AccessibilityNodeSnapshot] = []
}


struct ComputerRect: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(_ rect: CGRect) {
        x = rect.origin.x
        y = rect.origin.y
        width = rect.size.width
        height = rect.size.height
    }

    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

struct ComputerElementSnapshot: Codable, Equatable, Sendable {
    var index: String
    var role: String?
    var title: String?
    var value: String?
    var bounds: ComputerRect?
    var actions: [String]
    var settable: Bool
}

struct ComputerWindowSnapshot: Codable, Equatable, Sendable {
    var title: String?
    var bounds: ComputerRect?
    var screenshotWidth: Int?
    var screenshotHeight: Int?
}

struct ComputerCoordinateSpace: Codable, Equatable, Sendable {
    var elementBounds: String = "screen-points"
    var screenshot: String = "window-pixels"
    var scaleX: Double?
    var scaleY: Double?
}

struct ComputerAppSnapshot: Codable, Equatable, Sendable {
    var stateID: String
    var appName: String
    var bundleID: String
    var pid: Int32
    var window: ComputerWindowSnapshot
    var elements: [ComputerElementSnapshot]
    var focusedElementIndex: String?
    var coordinateSpace: ComputerCoordinateSpace
    var treeText: String
    var screenshotPNGBase64: String?
    var createdAt: Date
}

private struct ComputerWindowCapture {
    var base64: String
    var title: String?
    var bounds: CGRect
    var pixelWidth: Int
    var pixelHeight: Int
}

final class NeoYAccessibilityController: NeoYAccessibilityService, @unchecked Sendable {
    static let shared = NeoYAccessibilityController()

    private let cacheLock = NSLock()
    private var elementsByPath: [String: AXUIElement] = [:]
    private var computerElementsByIndex: [String: AXUIElement] = [:]
    /// Bounds at snapshot time. Chrome page elements stop reporting a frame
    /// once its page tree is turned off again, so clicks fall back to these.
    private var computerBoundsByIndex: [String: CGRect] = [:]
    private var currentComputerStateID: String?
    private var lastSnapshot: AccessibilityNodeSnapshot?

    func inspect(maxDepth: Int = 8, maxNodes: Int = 400) async throws -> String {
        guard AXIsProcessTrusted() else {
            return Self.json([
                "trusted": false,
                "roots": [],
                "error": "Neo needs macOS Accessibility permission for semantic UI inspection/actions",
            ])
        }
        let gate = AccessibilityCompletionGate()
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let result = inspectSynchronously(maxDepth: maxDepth, maxNodes: maxNodes)
                if gate.claim() { continuation.resume(returning: result) }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) {
                if gate.claim() {
                    continuation.resume(returning: Self.json([
                        "trusted": true,
                        "roots": [],
                        "error": "Accessibility inspection timed out after 1 second",
                    ]))
                }
            }
        }
    }

    private func inspectSynchronously(maxDepth: Int, maxNodes: Int) -> String {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            return Self.json(["trusted": true, "roots": [], "error": "No frontmost macOS application is available"])
        }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.5)
        cacheLock.lock()
        elementsByPath.removeAll()
        cacheLock.unlock()
        let result = visit(root, path: "0", depth: max(0, maxDepth), remaining: max(1, maxNodes))
        let snapshot = AccessibilityNodeSnapshot(path: "", role: "application", title: app.localizedName, children: result.nodes)
        cacheLock.lock()
        lastSnapshot = snapshot
        cacheLock.unlock()
        return Self.json([
            "trusted": true,
            "application": app.localizedName ?? "",
            "pid": Int(app.processIdentifier),
            "roots": snapshot.children,
        ])
    }

    func resolve(_ target: DemoTarget) throws -> (frame: CGRect, element: AXUIElement?) {
        if let rect = target.rect { return (rect, nil) }
        if let elementIndex = target.elementIndex {
            guard let element = cachedComputerElement(index: elementIndex, stateID: target.stateID) else {
                throw DemoRecorderError.message("Computer state is stale or element_index \(elementIndex) is unavailable; call computer.get_app_state again")
            }
            let snapshotFrame = cacheLock.withLock { computerBoundsByIndex[elementIndex] }
            guard let frame = frame(for: element) ?? snapshotFrame else {
                throw DemoRecorderError.message("Computer element \(elementIndex) has no usable frame")
            }
            return (frame, element)
        }
        cacheLock.lock()
        let snapshot = lastSnapshot
        let cachedElements = elementsByPath
        cacheLock.unlock()
        if let path = target.path, let element = cachedElements[path] {
            guard let frame = frame(for: element) else { throw DemoRecorderError.message("Accessibility element has no usable frame") }
            return (frame, element)
        }
        guard let snapshot else { throw DemoRecorderError.message("Call computer get_app_state before resolving a labeled element") }
        let flattened = flatten(snapshot.children)
        let matches = flattened.filter { node in
            let roleMatches = target.role == nil || node.role?.caseInsensitiveCompare(target.role!) == .orderedSame
            let labelMatches = target.label.map { label in
                [node.title, node.value].compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains(label) }
            } ?? true
            return roleMatches && labelMatches && node.frame != nil
        }
        guard let node = matches.first, let frame = node.frame, let element = cachedElements[node.path] else {
            throw DemoRecorderError.message("No accessibility element matched the requested target")
        }
        return (frame, element)
    }

    @MainActor
    func click(_ target: DemoTarget) async throws -> String {
        try press(try resolve(target))
    }

    @MainActor
    func press(_ resolved: (frame: CGRect, element: AXUIElement?)) throws -> String {
        if let element = resolved.element, canPerformPress(element) {
            let error = AXUIElementPerformAction(element, kAXPressAction as CFString)
            guard error == .success else { throw accessibilityError(error) }
        } else {
            let point = CGPoint(x: resolved.frame.midX, y: resolved.frame.midY)
            postMouseEvent(.leftMouseDown, at: point)
            postMouseEvent(.leftMouseUp, at: point)
        }
        DemoRecorder.shared.recordDispatchedInput(kind: "click", frame: resolved.frame)
        return Self.json(["action": "click", "frame": resolved.frame])
    }

    func type(_ text: String, target: DemoTarget?, intervalMs: Int = 0) async throws -> String {
        if let target {
            let resolved = try resolve(target)
            if let element = resolved.element {
                _ = AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            }
        }
        for (offset, character) in text.enumerated() {
            if offset > 0, intervalMs > 0 { try await NeoYSleep.sleep(for: .milliseconds(intervalMs)) }
            if character == "\n" {
                postKeyEvent(36, flags: [])
            } else {
                postUnicode(character)
            }
            // One timeline event per keystroke, stamped when it is sent.
            await DemoRecorder.shared.recordDispatchedInput(kind: "type", frame: nil)
        }
        return Self.json(["action": "type", "characters": text.count])
    }

    func setValue(_ value: String, target: DemoTarget) async throws -> String {
        let resolved = try resolve(target)
        guard let element = resolved.element else {
            throw DemoRecorderError.message("set_value requires a resolvable accessibility element")
        }
        let error = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, value as CFTypeRef)
        guard error == .success else { throw accessibilityError(error) }
        return Self.json(["action": "set_value", "frame": resolved.frame])
    }

    func key(_ name: String, at target: DemoTarget?) async throws -> String {
        let normalized = name.lowercased()
        var flags: CGEventFlags = []
        var keyName = normalized
        if normalized.hasPrefix("cmd+") {
            flags = [.maskCommand]
            keyName = String(normalized.dropFirst(4))
        } else if normalized.hasPrefix("option+") {
            flags = [.maskAlternate]
            keyName = String(normalized.dropFirst(7))
        }
        let keyCode = Self.keyCodes[keyName] ?? { UInt16(0) }()
        guard Self.keyCodes[keyName] != nil else {
            throw DemoRecorderError.message("Unsupported key '\(name)'")
        }
        if let target {
            let frame = try resolve(target).frame
            postMouseEvent(.mouseMoved, at: CGPoint(x: frame.midX, y: frame.midY))
        }
        postKeyEvent(keyCode, flags: flags)
        await DemoRecorder.shared.recordDispatchedInput(kind: "type", frame: nil)
        return Self.json(["action": "key", "key": name])
    }

    func scroll(_ target: DemoTarget, deltaX: Double, deltaY: Double) async throws -> String {
        let frame = try resolve(target).frame
        let point = CGPoint(x: frame.midX, y: frame.midY)
        postMouseEvent(.scrollWheel, at: point)
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: Int32(deltaY), wheel2: Int32(deltaX), wheel3: 0)
        event?.post(tap: .cghidEventTap)
        return Self.json(["action": "scroll", "frame": frame])
    }

    func drag(from: DemoTarget, to: DemoTarget) async throws -> String {
        let start = try resolve(from).frame
        let end = try resolve(to).frame
        let startPoint = CGPoint(x: start.midX, y: start.midY)
        let endPoint = CGPoint(x: end.midX, y: end.midY)
        postMouseEvent(.leftMouseDown, at: startPoint)
        for step in 1...10 {
            let fraction = Double(step) / 10
            let point = CGPoint(
                x: startPoint.x + (endPoint.x - startPoint.x) * fraction,
                y: startPoint.y + (endPoint.y - startPoint.y) * fraction
            )
            CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        postMouseEvent(.leftMouseUp, at: endPoint)
        await DemoRecorder.shared.recordDispatchedInput(kind: "click", frame: end)
        return Self.json(["action": "drag", "from": start, "to": end])
    }

    private func visit(_ element: AXUIElement, path: String, depth: Int, remaining: Int) -> (nodes: [AccessibilityNodeSnapshot], consumed: Int) {
        guard depth >= 0, remaining > 0 else { return ([], remaining) }
        cacheLock.lock()
        elementsByPath[path] = element
        cacheLock.unlock()
        let role = Self.string(element, kAXRoleAttribute)
        let title = Self.string(element, kAXTitleAttribute)
        let value = Self.string(element, kAXValueAttribute)
        let frame = frame(for: element)
        let node = AccessibilityNodeSnapshot(path: path, role: role, title: title, value: value, frame: frame)
        var children: [AccessibilityNodeSnapshot] = []
        var left = remaining - 1
        if let childElements = Self.array(element, kAXChildrenAttribute) {
            for (index, child) in childElements.enumerated() where left > 0 {
                let result = visit(child, path: "\(path).\(index)", depth: depth - 1, remaining: left)
                children.append(contentsOf: result.nodes)
                left = result.consumed
            }
        }
        return ([AccessibilityNodeSnapshot(path: path, role: role, title: title, value: value, frame: frame, children: children)], left)
    }

    private func flatten(_ nodes: [AccessibilityNodeSnapshot]) -> [AccessibilityNodeSnapshot] {
        nodes.flatMap { [$0] + flatten($0.children) }
    }

    private func frame(for element: AXUIElement) -> CGRect? {
        var position: CFTypeRef?
        var size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
              let positionValue = position, let sizeValue = size,
              CFGetTypeID(positionValue) == AXValueGetTypeID(), CFGetTypeID(sizeValue) == AXValueGetTypeID() else {
            return nil
        }
        var point = CGPoint.zero
        var cgSize = CGSize.zero
        AXValueGetValue(positionValue as! AXValue, .cgPoint, &point)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &cgSize)
        return CGRect(origin: point, size: cgSize)
    }


    func listApps() -> String {
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .map { app in
                [
                    "name": app.localizedName ?? "",
                    "bundleId": app.bundleIdentifier ?? "",
                    "pid": Int(app.processIdentifier),
                    "active": app.isActive,
                ] as [String: Any]
            }
        return Self.json(["apps": apps])
    }

    func snapshot(appRef: String, page: Bool = false) async throws -> ComputerAppSnapshot {
        guard AXIsProcessTrusted() else {
            throw DemoRecorderError.message("Neo needs macOS Accessibility permission")
        }
        guard let app = runningApplication(appRef) else {
            throw DemoRecorderError.message("App not found: \(appRef)")
        }
        let stateID = UUID().uuidString
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        // page: include web page content. Chrome builds that tree only for an
        // assistive client, so turn it on, wait for a web area, read deeper,
        // and turn it back off.
        if page {
            AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            for _ in 0..<20 where !Self.hasWebArea(accessibilityRoot(for: app)) {
                try await NeoYSleep.sleep(for: .milliseconds(250))
            }
        }
        defer {
            if page { AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse) }
        }
        let maxNodes = page ? 3_000 : 500
        let maxDepth = page ? 48 : 14
        let root = accessibilityRoot(for: app)
        let focusedElement = Self.element(appElement, kAXFocusedUIElementAttribute)
        let focusedHash = focusedElement.map(CFHash)
        var focusedElementIndex: String?
        var visited = Set<CFHashCode>()
        var elements: [ComputerElementSnapshot] = []
        var lines: [String] = []
        var next = 0
        cacheLock.withLock {
            computerElementsByIndex.removeAll()
            computerBoundsByIndex.removeAll()
            currentComputerStateID = stateID
        }

        func walk(_ element: AXUIElement, depth: Int) {
            guard next < maxNodes, depth <= maxDepth else { return }
            let hash = CFHash(element)
            guard visited.insert(hash).inserted else { return }
            let role = Self.string(element, kAXRoleAttribute)
            let title = Self.displayTitle(element)
            let subrole = Self.string(element, kAXSubroleAttribute)
            let value = subrole == (kAXSecureTextFieldSubrole as String) ? nil : Self.string(element, kAXValueAttribute)
            let rect = frame(for: element)
            let id = String(next)
            next += 1
            if let focusedHash, focusedHash == hash { focusedElementIndex = id }
            cacheLock.withLock {
                computerElementsByIndex[id] = element
                computerBoundsByIndex[id] = rect
            }
            var actions: CFArray?
            let actionNames: [String]
            if AXUIElementCopyActionNames(element, &actions) == .success, let names = actions as? [String] {
                actionNames = names
            } else {
                actionNames = []
            }
            var settable = DarwinBoolean(false)
            let canSetValue = AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success && settable.boolValue
            elements.append(ComputerElementSnapshot(
                index: id,
                role: role,
                title: title,
                value: value,
                bounds: rect.map(ComputerRect.init),
                actions: actionNames,
                settable: canSetValue
            ))
            let label = title ?? value ?? ""
            lines.append("\(String(repeating: "\t", count: depth))\(id) \(role ?? "element") \(label)")
            for child in (Self.array(element, kAXChildrenAttribute) ?? []).prefix(160) {
                walk(child, depth: depth + 1)
                if next >= maxNodes { break }
            }
        }
        walk(root, depth: 0)
        if focusedElementIndex == nil, let focusedElement, next < maxNodes {
            let id = String(next)
            next += 1
            let role = Self.string(focusedElement, kAXRoleAttribute)
            let title = Self.string(focusedElement, kAXTitleAttribute)
            let subrole = Self.string(focusedElement, kAXSubroleAttribute)
            let value = subrole == (kAXSecureTextFieldSubrole as String) ? nil : Self.string(focusedElement, kAXValueAttribute)
            var actions: CFArray?
            let actionNames = AXUIElementCopyActionNames(focusedElement, &actions) == .success ? (actions as? [String] ?? []) : []
            var settable = DarwinBoolean(false)
            let canSet = AXUIElementIsAttributeSettable(focusedElement, kAXValueAttribute as CFString, &settable) == .success && settable.boolValue
            cacheLock.withLock { computerElementsByIndex[id] = focusedElement }
            elements.append(ComputerElementSnapshot(
                index: id, role: role, title: title, value: value,
                bounds: frame(for: focusedElement).map(ComputerRect.init), actions: actionNames, settable: canSet
            ))
            focusedElementIndex = id
            lines.append("\(id) \(role ?? "element") \(title ?? value ?? "") [focused]")
        }

        let capture = await captureWindowScreenshot(for: app)
        let windowBounds = capture?.bounds ?? frame(for: root)
        let scaleX: Double? = {
            guard let capture, capture.bounds.width > 0 else { return nil }
            return Double(capture.pixelWidth) / capture.bounds.width
        }()
        let scaleY: Double? = {
            guard let capture, capture.bounds.height > 0 else { return nil }
            return Double(capture.pixelHeight) / capture.bounds.height
        }()
        return ComputerAppSnapshot(
            stateID: stateID,
            appName: app.localizedName ?? "",
            bundleID: app.bundleIdentifier ?? "",
            pid: app.processIdentifier,
            window: ComputerWindowSnapshot(
                title: capture?.title ?? Self.string(root, kAXTitleAttribute),
                bounds: windowBounds.map(ComputerRect.init),
                screenshotWidth: capture?.pixelWidth,
                screenshotHeight: capture?.pixelHeight
            ),
            elements: elements,
            focusedElementIndex: focusedElementIndex,
            coordinateSpace: ComputerCoordinateSpace(scaleX: scaleX, scaleY: scaleY),
            treeText: lines.joined(separator: "\n"),
            screenshotPNGBase64: capture?.base64,
            createdAt: Date()
        )
    }

    static func hasWebArea(_ root: AXUIElement) -> Bool {
        var queue = [root]
        var next = 0
        while next < queue.count, next < 3_000 {
            if string(queue[next], kAXRoleAttribute) == "AXWebArea" { return true }
            queue.append(contentsOf: array(queue[next], kAXChildrenAttribute) ?? [])
            next += 1
        }
        return false
    }

    func getAppState(_ appRef: String, page: Bool = false) async throws -> String {
        let snapshot = try await snapshot(appRef: appRef, page: page)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let snapshotObject = try JSONSerialization.jsonObject(with: encoder.encode(snapshot)) as! [String: Any]
        var structured: [String: Any] = [
            "state_id": snapshot.stateID,
            "app": ["name": snapshot.appName, "bundleId": snapshot.bundleID, "pid": Int(snapshot.pid)],
            "window": snapshotObject["window"] ?? [:],
            "focused_element": snapshot.focusedElementIndex ?? NSNull(),
            "coordinate_space": snapshotObject["coordinateSpace"] ?? [:],
            "snapshot": [
                "elements": snapshotObject["elements"] ?? [],
                "text": snapshot.treeText,
                "created_at": snapshotObject["createdAt"] ?? "",
            ],
        ]
        if let screenshot = snapshot.screenshotPNGBase64 {
            structured["artifacts"] = ["screenshotMimeType": "image/png", "screenshotBase64": screenshot]
        }
        guard let safeStructured = Self.jsonSafe(structured) as? [String: Any] else {
            throw DemoRecorderError.message("Could not encode computer state")
        }
        var content: [[String: Any]] = [["type": "text", "text": Self.json(safeStructured)]]
        if let screenshot = snapshot.screenshotPNGBase64 {
            content.append(["type": "image", "data": screenshot, "mimeType": "image/png"])
        }
        let result: [String: Any] = ["content": content, "structuredContent": safeStructured, "isError": false]
        let data = try JSONSerialization.data(withJSONObject: result)
        return "mcpresult:" + data.base64EncodedString()
    }

    private func cachedComputerElement(index: String, stateID: String? = nil) -> AXUIElement? {
        cacheLock.withLock {
            if let stateID, stateID != currentComputerStateID { return nil }
            return computerElementsByIndex[index]
        }
    }

    func elementSnapshot(index: String, stateID: String? = nil) -> ComputerElementSnapshot? {
        guard let element = cachedComputerElement(index: index, stateID: stateID) else { return nil }
        var actions: CFArray?
        let names = AXUIElementCopyActionNames(element, &actions) == .success ? (actions as? [String] ?? []) : []
        var settable = DarwinBoolean(false)
        let canSet = AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success && settable.boolValue
        return ComputerElementSnapshot(
            index: index,
            role: Self.string(element, kAXRoleAttribute),
            title: Self.string(element, kAXTitleAttribute),
            value: Self.string(element, kAXSubroleAttribute) == (kAXSecureTextFieldSubrole as String) ? nil : Self.string(element, kAXValueAttribute),
            bounds: frame(for: element).map(ComputerRect.init),
            actions: names,
            settable: canSet
        )
    }

    func selectText(appRef: String, stateID: String?, elementIndex: String, text: String, prefix: String?, suffix: String?, selection: String) throws -> String {
        guard ["text", "cursor_before", "cursor_after"].contains(selection) else {
            throw DemoRecorderError.message("selection must be text, cursor_before, or cursor_after")
        }
        guard let element = cachedComputerElement(index: elementIndex, stateID: stateID) else {
            throw DemoRecorderError.message("Computer state is stale or element_index \(elementIndex) is unavailable; call computer.get_app_state again")
        }
        guard let current = Self.string(element, kAXValueAttribute) else {
            throw DemoRecorderError.message("Element has no selectable text value")
        }
        let source = current as NSString
        var search = NSRange(location: 0, length: source.length)
        var found: NSRange?
        while search.length > 0 {
            let candidate = source.range(of: text, options: [], range: search)
            if candidate.location == NSNotFound { break }
            let before = source.substring(to: candidate.location)
            let after = source.substring(from: candidate.location + candidate.length)
            if (prefix == nil || before.hasSuffix(prefix!)) && (suffix == nil || after.hasPrefix(suffix!)) {
                found = candidate; break
            }
            let next = candidate.location + 1
            guard next < source.length else { break }
            search = NSRange(location: next, length: source.length - next)
        }
        guard let found else { throw DemoRecorderError.message("Text not found in element") }
        var range = CFRange(location: selection == "cursor_after" ? found.location + found.length : found.location,
                            length: selection == "text" ? found.length : 0)
        guard let axRange = AXValueCreate(.cfRange, &range) else { throw DemoRecorderError.message("Could not create AX text range") }
        let error = AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, axRange)
        guard error == .success else { throw accessibilityError(error) }
        return Self.json(["action": "select_text", "element_index": elementIndex, "selection": selection])
    }

    func performSecondaryAction(stateID: String?, elementIndex: String, action: String) throws -> String {
        guard let element = cachedComputerElement(index: elementIndex, stateID: stateID) else {
            throw DemoRecorderError.message("Computer state is stale or element_index \(elementIndex) is unavailable; call computer.get_app_state again")
        }
        let name: String
        switch action.lowercased() {
        case "press": name = kAXPressAction
        case "showmenu": name = kAXShowMenuAction
        case "confirm": name = kAXConfirmAction
        case "cancel": name = kAXCancelAction
        case "raise": name = kAXRaiseAction
        default: name = action
        }
        let error = AXUIElementPerformAction(element, name as CFString)
        guard error == .success else { throw accessibilityError(error) }
        return Self.json(["action": "secondary_action", "element_index": elementIndex, "name": name])
    }

    // Chrome names tabs and tab groups through AXDescription when AXTitle is empty.
    private static func displayTitle(_ element: AXUIElement) -> String? {
        if let title = string(element, kAXTitleAttribute), !title.isEmpty { return title }
        return string(element, kAXDescriptionAttribute)
    }

    /// Bring an app forward so that typed text and pointer events reach it.
    @MainActor
    func activate(appRef: String) async throws -> NSRunningApplication {
        guard AXIsProcessTrusted() else {
            throw DemoRecorderError.message("Neo needs macOS Accessibility permission")
        }
        let candidates = runningApplications(appRef)
        guard let app = candidates.first else {
            throw DemoRecorderError.message("App not found: \(appRef)")
        }
        // Several instances may share a bundle ID; typing must not pick one by chance.
        guard candidates.count == 1 || app.isActive else {
            let pids = candidates.map { String($0.processIdentifier) }.joined(separator: ", ")
            throw DemoRecorderError.message("Several instances of \(appRef) have windows; pass one pid as app: \(pids)")
        }
        app.activate(options: [.activateIgnoringOtherApps])
        for _ in 0..<20 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { return app }
            try await NeoYSleep.sleep(for: .milliseconds(100))
        }
        throw DemoRecorderError.message("App did not come to the front: \(appRef)")
    }

    /// Find one native control (tab, tab group, toolbar button) by its title.
    /// Web page content is skipped, so a page cannot impersonate a tab.
    /// Searches every window of every matching instance; the match must be unique.
    func findControl(appRef: String, label: String, role: String?) throws -> (app: NSRunningApplication, frame: CGRect, element: AXUIElement) {
        var found: [(title: String, role: String?, app: NSRunningApplication, frame: CGRect, element: AXUIElement)] = []
        for app in runningApplications(appRef) {
            var queue = windows(of: app)
            var next = 0
            while next < queue.count, next < 2_000 {
                let element = queue[next]
                next += 1
                let elementRole = Self.string(element, kAXRoleAttribute)
                if elementRole == "AXWebArea" { continue }
                if let title = Self.displayTitle(element), let rect = frame(for: element) {
                    found.append((title, elementRole, app, rect, element))
                }
                queue.append(contentsOf: Self.array(element, kAXChildrenAttribute) ?? [])
            }
        }
        found = Self.innermost(found.map { ($0.title, $0.frame) }).map { found[$0] }
        let match = found[try Self.uniqueMatch(found.map { ($0.title, $0.role) }, label: label, role: role)]
        AXUIElementPerformAction(Self.element(match.element, kAXWindowAttribute) ?? match.element, kAXRaiseAction as CFString)
        return (match.app, match.frame, match.element)
    }

    /// Find one element inside web page content by its accessible name or
    /// placeholder. Chrome builds its page tree only for an assistive client
    /// (AXEnhancedUserInterface), so this turns it on for the lookup, waits up
    /// to five seconds for a unique match, then turns it back off.
    @MainActor
    func findPageControl(appRef: String, label: String, role: String?) async throws -> (app: NSRunningApplication, frame: CGRect, element: AXUIElement) {
        let apps = runningApplications(appRef)
        let roots = apps.map { AXUIElementCreateApplication($0.processIdentifier) }
        for root in roots {
            AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
        defer {
            for root in roots { AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse) }
        }
        var lastError: Error = DemoRecorderError.message("No page element matched '\(label)'")
        for attempt in 0..<20 {
            if attempt > 0 { try await NeoYSleep.sleep(for: .milliseconds(250)) }
            var found: [(title: String, role: String?, app: NSRunningApplication, frame: CGRect, element: AXUIElement)] = []
            for app in apps {
                var queue = windows(of: app).map { ($0, false) }
                var next = 0
                while next < queue.count, next < 8_000 {
                    let (element, inPage) = queue[next]
                    next += 1
                    let elementRole = Self.string(element, kAXRoleAttribute)
                    let page = inPage || elementRole == "AXWebArea"
                    if inPage, let rect = frame(for: element), rect.width > 0, rect.height > 0,
                       let title = Self.displayTitle(element) ?? Self.string(element, "AXPlaceholderValue") {
                        found.append((title, elementRole, app, rect, element))
                    }
                    queue.append(contentsOf: (Self.array(element, kAXChildrenAttribute) ?? []).map { ($0, page) })
                }
            }
            found = Self.innermost(found.map { ($0.title, $0.frame) }).map { found[$0] }
            do {
                let match = found[try Self.uniqueMatch(found.map { ($0.title, $0.role) }, label: label, role: role)]
                return (match.app, match.frame, match.element)
            } catch {
                lastError = error
                if case DemoRecorderError.message(let text) = error, !text.hasPrefix("No ") { throw error }
            }
        }
        throw lastError
    }

    /// Chrome repeats a control's title on a wrapper element. Among elements
    /// with the same title where one frame holds another, keep the inner one.
    static func innermost(_ candidates: [(title: String, frame: CGRect)]) -> [Int] {
        candidates.indices.filter { index in
            let me = candidates[index]
            let key = me.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !candidates.indices.contains { other in
                guard other != index else { return false }
                let them = candidates[other]
                guard them.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key,
                      me.frame.contains(them.frame) else { return false }
                return me.frame != them.frame || other < index
            }
        }
    }

    /// An exact title wins over a partial one; anything but one match fails.
    static func uniqueMatch(_ candidates: [(title: String, role: String?)], label: String, role: String?) throws -> Int {
        let wanted = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !wanted.isEmpty else { throw DemoRecorderError.message("A non-empty label is required") }
        let titles = candidates.enumerated().filter { role == nil || $0.element.role?.caseInsensitiveCompare(role!) == .orderedSame }
            .map { (index: $0.offset, title: $0.element.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
        var matches = titles.filter { $0.title == wanted }
        if matches.isEmpty { matches = titles.filter { $0.title.contains(wanted) } }
        guard matches.count == 1 else {
            throw DemoRecorderError.message(matches.isEmpty
                ? "No control matched '\(label)'"
                : "\(matches.count) controls matched '\(label)'; add a role or a longer title")
        }
        return matches[0].index
    }

    private func runningApplication(_ ref: String) -> NSRunningApplication? {
        runningApplications(ref).first
    }

    /// Matches by name, bundle ID or pid. Instances with windows come first,
    /// the active one leading; windowless (headless) ones are dropped if possible.
    private func runningApplications(_ ref: String) -> [NSRunningApplication] {
        let lower = ref.lowercased()
        let matches = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier?.lowercased() == lower || $0.localizedName?.lowercased() == lower
                || String($0.processIdentifier) == lower
        }
        let windowed = matches.filter { !windows(of: $0).isEmpty }.sorted { $0.isActive && !$1.isActive }
        return windowed.isEmpty ? matches : windowed
    }

    private func windows(of app: NSRunningApplication) -> [AXUIElement] {
        Self.array(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) ?? []
    }

    private func accessibilityRoot(for app: NSRunningApplication) -> AXUIElement {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        if let focused = Self.element(root, kAXFocusedWindowAttribute) { return focused }
        if let main = Self.element(root, kAXMainWindowAttribute) { return main }
        if let first = Self.array(root, kAXWindowsAttribute)?.first { return first }
        return root
    }

    private func captureWindowScreenshot(for app: NSRunningApplication) async -> ComputerWindowCapture? {
        guard #available(macOS 14.0, *) else { return nil }
        guard CGPreflightScreenCaptureAccess() else { return nil }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { return nil }
        let windows = content.windows.filter { $0.owningApplication?.processID == app.processIdentifier }
        guard let window = windows.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }),
              let display = content.displays.first(where: { $0.frame.intersects(window.frame) }) ?? content.displays.first else { return nil }
        let filter = SCContentFilter(display: display, including: [window])
        let config = SCStreamConfiguration()
        config.width = max(Int(window.frame.width.rounded(.up)), 1)
        config.height = max(Int(window.frame.height.rounded(.up)), 1)
        config.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return nil }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else { return nil }
        return ComputerWindowCapture(
            base64: data.base64EncodedString(),
            title: window.title,
            bounds: window.frame,
            pixelWidth: image.width,
            pixelHeight: image.height
        )
    }

    private func requestTrust() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    private func canPerformPress(_ element: AXUIElement) -> Bool {
        var actions: CFArray?
        guard AXUIElementCopyActionNames(element, &actions) == .success, let actions else { return false }
        return (actions as? [String])?.contains(kAXPressAction) ?? false
    }

    private func postMouseEvent(_ type: CGEventType, at point: CGPoint) {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    private func postKeyEvent(_ keyCode: UInt16, flags: CGEventFlags) {
        let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true)
        down?.flags = flags
        down?.post(tap: .cghidEventTap)
        let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false)
        up?.flags = flags
        up?.post(tap: .cghidEventTap)
    }

    private func postUnicode(_ character: Character) {
        let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)
        let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false)
        let characters = Array(String(character).utf16)
        characters.withUnsafeBufferPointer { buffer in
            if let baseAddress = buffer.baseAddress {
                down?.keyboardSetUnicodeString(stringLength: characters.count, unicodeString: baseAddress)
                up?.keyboardSetUnicodeString(stringLength: characters.count, unicodeString: baseAddress)
            }
        }
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    private func accessibilityError(_ code: AXError) -> Error {
        DemoRecorderError.message("Accessibility action failed with AXError \(code.rawValue)")
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success, let value else { return nil }
        return value as? String
    }

    private static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success, let value else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    private static func array(_ element: AXUIElement, _ name: String) -> [AXUIElement]? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success, let array = value as? [AXUIElement] else { return nil }
        return array
    }

    private static let keyCodes: [String: UInt16] = [
        "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "escape": 53,
        "left": 123, "right": 124, "down": 125, "up": 126, "a": 0, "c": 8, "v": 9, "x": 7,
    ]

    static func json(_ value: [String: Any]) -> String {
        let normalized = value.mapValues(jsonSafe)
        guard let data = try? JSONSerialization.data(withJSONObject: normalized, options: [.sortedKeys]) else { return "{}" }
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    private static func jsonSafe(_ value: Any) -> Any {
        if let rect = value as? CGRect {
            return ["x": rect.origin.x, "y": rect.origin.y, "width": rect.size.width, "height": rect.size.height]
        }
        if let snapshots = value as? [AccessibilityNodeSnapshot],
           let data = try? JSONEncoder().encode(snapshots),
           let object = try? JSONSerialization.jsonObject(with: data) {
            return object
        }
        if let dict = value as? [String: Any] { return dict.mapValues(jsonSafe) }
        if let array = value as? [Any] { return array.map(jsonSafe) }
        if value is String || value is NSNumber || value is NSNull { return value }
        return String(describing: value)
    }
}

enum AccessibilityTools {
    static func tools() -> [ToolDefinition] {
        let commands: [ToolDefinition] = [
            ToolDefinition(name: "computer.list_apps", description: "List running macOS apps.", parameters: schema([:] )) { _ in
                NeoYAccessibilityController.shared.listApps()
            },
            ToolDefinition(name: "computer.get_app_state", description: "Get app screenshot, accessibility state, element indexes, and element bounds. page: true also reads web page content (up to 3000 elements).", parameters: schema([
                "app": string("App name or bundle identifier"),
                "page": .object(["type": .string("boolean"), "description": .string("Include web page content (Chrome builds it on request)")]),
            ], required: ["app"])) { args in
                var page = false
                if case .object(let object) = args, case .bool(let value)? = object["page"] { page = value }
                return try await NeoYAccessibilityController.shared.getAppState(try requiredString(args, "app"), page: page)
            },
            ToolDefinition(name: "computer.select_text", description: "Select text or place cursor in a cached text element from computer.get_app_state.", parameters: schema([
                "app": string("App name or bundle identifier"),
                "state_id": string("State ID from get_app_state; rejects stale element indexes"),
                "element_index": string("Element index from get_app_state"),
                "text": string("Exact text to select"),
                "prefix": string("Optional prefix for disambiguation"),
                "suffix": string("Optional suffix for disambiguation"),
                "selection": string("text, cursor_before, or cursor_after"),
            ], required: ["app", "element_index", "text"])) { args in
                try NeoYAccessibilityController.shared.selectText(
                    appRef: try requiredString(args, "app"),
                    stateID: optionalString(args, "state_id"),
                    elementIndex: try requiredString(args, "element_index"),
                    text: try requiredString(args, "text"),
                    prefix: optionalString(args, "prefix"),
                    suffix: optionalString(args, "suffix"),
                    selection: optionalString(args, "selection") ?? "text"
                )
            },
            ToolDefinition(name: "computer.perform_secondary_action", description: "Perform an AX secondary action on a cached element.", parameters: schema([
                "state_id": string("State ID from get_app_state; rejects stale element indexes"),
                "element_index": string("Element index from get_app_state"),
                "action": string("AX action name"),
            ], required: ["element_index", "action"])) { args in
                try NeoYAccessibilityController.shared.performSecondaryAction(
                    stateID: optionalString(args, "state_id"),
                    elementIndex: try requiredString(args, "element_index"),
                    action: try requiredString(args, "action")
                )
            },
            ToolDefinition(name: "computer.click", description: "Press or click a resolved macOS UI target.", parameters: targetSchema()) { args in
                try await NeoYAccessibilityController.shared.click(try target(from: args))
            },
            ToolDefinition(name: "computer.type", description: "Type text into the focused or specified element.", parameters: schema([
                "text": string("Text to type"),
                "target": targetObjectSchema(),
            ], required: ["text"])) { args in
                let text = try requiredString(args, "text")
                let parsedTarget = try optionalTarget(from: args)
                return try await NeoYAccessibilityController.shared.type(text, target: parsedTarget)
            },
            ToolDefinition(name: "computer.set_value", description: "Set the accessibility value of an element.", parameters: schema([
                "value": string("New value"),
                "target": targetObjectSchema(),
            ], required: ["value", "target"])) { args in
                try await NeoYAccessibilityController.shared.setValue(try requiredString(args, "value"), target: try target(from: args))
            },
            ToolDefinition(name: "computer.key", description: "Press a supported key or cmd/option key combination.", parameters: schema([
                "key": string("return, tab, space, delete, escape, arrow names, or cmd+c"),
                "target": targetObjectSchema(),
            ], required: ["key"])) { args in
                try await NeoYAccessibilityController.shared.key(try requiredString(args, "key"), at: try optionalTarget(from: args))
            },
            ToolDefinition(name: "computer.scroll", description: "Scroll at a resolved target.", parameters: schema([
                "target": targetObjectSchema(),
                "delta_x": .object(["type": .string("number")]),
                "delta_y": .object(["type": .string("number")]),
            ], required: ["target"])) { args in
                try await NeoYAccessibilityController.shared.scroll(
                    try target(from: args),
                    deltaX: double(args, "delta_x"),
                    deltaY: double(args, "delta_y")
                )
            },
            ToolDefinition(name: "computer.drag", description: "Drag from one resolved target to another.", parameters: schema([
                "from": targetObjectSchema(),
                "to": targetObjectSchema(),
            ], required: ["from", "to"])) { args in
                try await NeoYAccessibilityController.shared.drag(from: try target(from: args), to: try target(from: args, key: "to"))
            },
        ]
        return [CommandTool.facade(
            name: "computer",
            description: "Inspect and control native macOS applications through Neo Computer Use.",
            commands: commands,
            commandName: CommandTool.stripPrefix("computer.")
        )]
    }

    private static func target(from args: JSONValue, key: String = "target") throws -> DemoTarget {
        guard case .object(let object) = args, let raw = object[key] else {
            throw DemoRecorderError.message("\(key) is required")
        }
        return try JSONDecoder().decode(DemoTarget.self, from: JSONEncoder().encode(raw))
    }

    private static func optionalTarget(from args: JSONValue) throws -> DemoTarget? {
        guard case .object(let object) = args, let raw = object["target"] else { return nil }
        return try JSONDecoder().decode(DemoTarget.self, from: JSONEncoder().encode(raw))
    }

    private static func requiredString(_ args: JSONValue, _ key: String) throws -> String {
        guard case .object(let object) = args, case .string(let value)? = object[key] else {
            throw DemoRecorderError.message("\(key) is required")
        }
        return value
    }

    private static func optionalString(_ args: JSONValue, _ key: String) -> String? {
        guard case .object(let object) = args, case .string(let value)? = object[key] else { return nil }
        return value
    }

    private static func int(_ args: JSONValue, _ key: String, _ fallback: Int) -> Int {
        guard case .object(let object) = args, case .int(let value)? = object[key] else { return fallback }
        return value
    }

    private static func double(_ args: JSONValue, _ key: String) -> Double {
        guard case .object(let object) = args else { return 0 }
        switch object[key] {
        case .int(let value): return Double(value)
        case .double(let value): return value
        default: return 0
        }
    }

    private static func string(_ description: String) -> JSONValue {
        .object(["type": .string("string"), "description": .string(description)])
    }

    private static func integer(_ description: String, default defaultValue: Int) -> JSONValue {
        .object(["type": .string("integer"), "description": .string(description), "default": .int(defaultValue)])
    }

    private static func targetSchema() -> JSONValue {
        schema(["target": targetObjectSchema()], required: ["target"])
    }

    private static func targetObjectSchema() -> JSONValue {
        // Prefer the snapshot-scoped pair returned by computer.get_app_state.
        // Legacy rectangle, path and label targeting remain available for demos.
        .object([
            "type": .string("object"),
            "description": .string("Use state_id and element_index from computer.get_app_state. Refresh state after a stale-element error."),
            "properties": .object([
                "state_id": string("Snapshot ID from computer.get_app_state"),
                "element_index": string("Element index from computer.get_app_state"),
                "path": string("Legacy accessibility path from an inspected snapshot"),
                "label": string("Legacy accessibility title or value, resolved from a prior snapshot"),
                "role": string("Optional accessibility role narrowing a label match"),
                "rect": .object(["type": .string("object"), "description": .string("CGRect with origin {x,y} and size {width,height}")]),
            ]),
            "anyOf": .array([
                .object(["required": .array([.string("state_id"), .string("element_index")])]),
                .object(["required": .array([.string("rect")])]),
                .object(["required": .array([.string("path")])]),
                .object(["required": .array([.string("label")])]),
            ]),
            "additionalProperties": .bool(false),
        ])
    }

    private static func schema(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        var value: [String: JSONValue] = ["type": .string("object"), "properties": .object(properties)]
        if !required.isEmpty { value["required"] = .array(required.map(JSONValue.string)) }
        return .object(value)
    }
}

private final class AccessibilityCompletionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !completed else { return false }
        completed = true
        return true
    }
}
