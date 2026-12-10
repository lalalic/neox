import AppKit

/// Native overlay belongs to Neo.app's macOS lifecycle; agent work stays with its existing owner.
@MainActor
final class NeoSpriteController {
    static let enabledKey = "NeoSpriteEnabled"
    private static let positionXKey = "NeoSpritePositionX"
    private static let positionYKey = "NeoSpritePositionY"
    private static let panelSize = NSSize(width: 176, height: 196)

    var onVisibilityChanged: ((Bool) -> Void)?
    private let onOpenSetup: () -> Void
    private var panel: NSPanel?
    private var renderer: NeoSpriteRenderer?
    private var bubble: NSTextField?
    private var observers: [NSObjectProtocol] = []
    private var pendingReset: DispatchWorkItem?
    private var activity = NeoSpriteActivity()
    private(set) var isEnabled: Bool

    init(onOpenSetup: @escaping () -> Void) {
        self.onOpenSetup = onOpenSetup
        UserDefaults.standard.register(defaults: [Self.enabledKey: true])
        isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
    }

    func start() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .neoSpriteToolActivity, object: nil, queue: .main) { [weak self] note in
            guard let id = note.userInfo?["callID"] as? UUID,
                  let name = note.userInfo?["toolName"] as? String,
                  let raw = note.userInfo?["status"] as? String,
                  let status = ToolCallAudit.Status(rawValue: raw) else { return }
            Task { @MainActor in
                guard let self else { return }
                self.activity.record(callID: id, name: name, status: status)
                self.renderActivity()
            }
        })
        observers.append(center.addObserver(forName: .captureTourStarted, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.activity.setCapturing(true); self?.renderActivity() }
        })
        observers.append(center.addObserver(forName: .captureTourCompleted, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.activity.setCapturing(false, finished: true); self?.renderActivity() }
        })
        observers.append(center.addObserver(forName: .captureTourCancelled, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.activity.setCapturing(false); self?.renderActivity() }
        })
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.restoreVisiblePosition() }
        })
        if isEnabled { show() }
    }

    func stop() {
        pendingReset?.cancel()
        pendingReset = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        renderer?.isPlaying = false
        panel?.orderOut(nil)
        panel = nil
        renderer = nil
        bubble = nil
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        onVisibilityChanged?(enabled)
        if enabled { show() } else { hide() }
    }

    func resetPosition() {
        UserDefaults.standard.removeObject(forKey: Self.positionXKey)
        UserDefaults.standard.removeObject(forKey: Self.positionYKey)
        guard let panel else { return }
        panel.setFrameOrigin(Self.defaultPosition())
    }

    private func show() {
        if panel == nil { makePanel() }
        renderer?.isPlaying = true
        panel?.orderFrontRegardless()
        renderActivity()
    }

    private func hide() {
        renderer?.isPlaying = false
        panel?.orderOut(nil)
    }

    private func makePanel() {
        let size = Self.panelSize
        let frame = NSRect(origin: Self.savedPosition(), size: size)
        let window = NeoSpritePanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
        window.identifier = NSUserInterfaceItemIdentifier("NeoSpritePanel")
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces]
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none

        let root = NSView(frame: NSRect(origin: .zero, size: size))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.clear.cgColor
        let robot = NeoSpriteRenderer(frame: NSRect(x: 0, y: 0, width: size.width, height: 176))
        robot.autoresizingMask = [.width]
        robot.toolTip = "Neo — double-click for Setup, drag to move, right-click for options"
        robot.onClick = { [weak self] in self?.showBubble(temporarily: true) }
        robot.onDoubleClick = { [weak self] in self?.onOpenSetup() }
        robot.onDragFinished = { [weak self] in self?.persistPosition() }
        robot.onRightClick = { [weak self, weak robot] event in
            guard let self, let robot else { return }
            NSMenu.popUpContextMenu(self.contextMenu(), with: event, for: robot)
        }
        root.addSubview(robot)

        let label = NSTextField(labelWithString: "Neo is ready")
        label.frame = NSRect(x: 6, y: 174, width: size.width - 12, height: 20)
        label.alignment = .center
        label.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        label.wantsLayer = true
        label.layer?.backgroundColor = NSColor(calibratedWhite: 0.1, alpha: 0.83).cgColor
        label.layer?.cornerRadius = 10
        label.isHidden = true
        root.addSubview(label)

        window.contentView = root
        panel = window
        renderer = robot
        bubble = label
    }

    private func renderActivity() {
        let snapshot = activity.snapshot
        renderer?.preferredFramesPerSecond = snapshot.mood == .idle ? 15 : 24
        renderer?.apply(snapshot.mood)
        renderer?.toolTip = snapshot.message + " — double-click for Neo Setup; drag to move"
        pendingReset?.cancel()
        pendingReset = nil
        guard snapshot.mood != .idle else {
            bubble?.isHidden = true
            return
        }
        bubble?.stringValue = snapshot.message
        bubble?.isHidden = false
        if snapshot.mood == .completed || snapshot.mood == .attention {
            let reset = DispatchWorkItem { [weak self] in
                guard let self, self.activity.snapshot.activeCount == 0 else { return }
                self.activity.clearTerminal()
                self.renderActivity()
            }
            pendingReset = reset
            DispatchQueue.main.asyncAfter(deadline: .now() + (snapshot.mood == .attention ? 9 : 4), execute: reset)
        }
    }

    private func showBubble(temporarily: Bool) {
        bubble?.stringValue = activity.snapshot.message
        bubble?.isHidden = false
        guard temporarily && activity.snapshot.mood == .idle else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.activity.snapshot.mood == .idle else { return }
            self.bubble?.isHidden = true
        }
    }

    private func contextMenu() -> NSMenu {
        let menu = NSMenu()
        let open = NSMenuItem(title: "Open Neo Setup…", action: #selector(openSetupFromSprite), keyEquivalent: "")
        let reset = NSMenuItem(title: "Reset Sprite Position", action: #selector(resetFromSprite), keyEquivalent: "")
        let hide = NSMenuItem(title: "Hide Neo Sprite", action: #selector(hideFromSprite), keyEquivalent: "")
        for item in [open, reset, hide] { item.target = self; menu.addItem(item) }
        return menu
    }

    @objc private func openSetupFromSprite() { onOpenSetup() }
    @objc private func resetFromSprite() { resetPosition() }
    @objc private func hideFromSprite() { setEnabled(false) }

    private func persistPosition() {
        guard let origin = panel?.frame.origin else { return }
        UserDefaults.standard.set(Double(origin.x), forKey: Self.positionXKey)
        UserDefaults.standard.set(Double(origin.y), forKey: Self.positionYKey)
    }

    private static func defaultPosition() -> NSPoint {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let frame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        return NSPoint(x: frame.maxX - panelSize.width - 24,
                       y: frame.minY + 48)
    }

    private static func savedPosition() -> NSPoint {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: positionXKey) != nil,
              defaults.object(forKey: positionYKey) != nil else { return defaultPosition() }
        let point = NSPoint(x: defaults.double(forKey: positionXKey),
                            y: defaults.double(forKey: positionYKey))
        return clampedPosition(point)
    }

    private static func clampedPosition(_ point: NSPoint) -> NSPoint {
        guard let visible = NSScreen.screens.map(\.visibleFrame).first(where: {
            $0.insetBy(dx: -panelSize.width / 2, dy: -panelSize.height / 2).contains(point)
        }) ?? NSScreen.main?.visibleFrame else { return defaultPosition() }
        return NSPoint(x: min(max(point.x, visible.minX), visible.maxX - panelSize.width),
                       y: min(max(point.y, visible.minY), visible.maxY - panelSize.height))
    }

    private func restoreVisiblePosition() {
        guard let panel else { return }
        panel.setFrameOrigin(Self.clampedPosition(panel.frame.origin))
        persistPosition()
    }
}

private final class NeoSpritePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
