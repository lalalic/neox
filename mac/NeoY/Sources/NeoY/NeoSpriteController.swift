import AppKit

/// Native overlay belongs to Neo.app's macOS lifecycle; agent work stays with its existing owner.
@MainActor
final class NeoSpriteController {
    static let enabledKey = "NeoSpriteEnabled"
    static let roamingKey = "NeoSpriteRoamingEnabled"
    static let screenTargetsKey = "NeoSpriteScreenTargetsEnabled"
    private static let positionXKey = "NeoSpritePositionX"
    private static let positionYKey = "NeoSpritePositionY"
    private static let panelSize = NSSize(width: 176, height: 196)

    var onVisibilityChanged: ((Bool) -> Void)?
    var onRoamingChanged: ((Bool) -> Void)?
    private let onOpenSetup: () -> Void
    private let onListen: () -> Void
    private let onOpenVoice: () -> Void
    private let voice: VoiceSessionController
    private var motion = NeoSpriteMotion()
    private var motionTimer: Timer?
    private var lastMotionTick = Date()
    private var pauseMovementUntil = Date.distantPast
    private var celebrationStarted: Date?
    private var priorMood: NeoSpriteMood?
    private var jevTask: Task<Void, Never>?
    private var orchestratorEventsTask: Task<Void, Never>?
    private var jevPose: NeoSpritePose?
    private var jevMood: NeoSpriteMood?
    private var jevUpdated = Date.distantPast
    private var jevDestination: NSPoint?
    private var jevArrivalPose: NeoSpritePose?
    private var jevDestinationIsControl = false
    private var jevDestinationPID: Int32?
    private var jevDestinationExpires = Date.distantPast
    private var jevDestinationVisible: NSRect?
    private var jevChromeTabToken: CFHashCode?
    private var jevChromeTabPID: Int32?
    private var jevChromeTabCheckedAt = Date.distantPast
    private var jevChromeTabCheckTask: Task<Void, Never>?
    private(set) var isRoamingEnabled: Bool
    private(set) var isScreenTargetsEnabled: Bool
    private var panel: NSPanel?
    private var renderer: NeoSpriteRenderer?
    private var observers: [NSObjectProtocol] = []
    private var pendingReset: DispatchWorkItem?
    private var activity = NeoSpriteActivity()
    private(set) var isEnabled: Bool

    init(voice: VoiceSessionController, onOpenSetup: @escaping () -> Void,
         onListen: @escaping () -> Void, onOpenVoice: @escaping () -> Void) {
        self.voice = voice
        self.onOpenSetup = onOpenSetup
        self.onListen = onListen
        self.onOpenVoice = onOpenVoice
        UserDefaults.standard.register(defaults: [Self.enabledKey: true,
                                                   Self.roamingKey: true,
                                                   Self.screenTargetsKey: true])
        isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        if #available(macOS 14.0, *) {
            isRoamingEnabled = UserDefaults.standard.bool(forKey: Self.roamingKey)
            isScreenTargetsEnabled = UserDefaults.standard.bool(forKey: Self.screenTargetsKey)
        } else {
            isRoamingEnabled = false
            isScreenTargetsEnabled = false
        }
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
        observers.append(center.addObserver(forName: .neoSpriteOrchestratorActivity, object: nil, queue: .main) { [weak self] note in
            guard let state = note.userInfo?["state"] as? String else { return }
            Task { @MainActor in
                guard let self else { return }
                let mood: NeoSpriteMood = (state == "working" || state == "processing")
                    ? .working : (state == "completed" ? .completed : .attention)
                self.activity.setOrchestratorMood(mood)
                self.renderActivity()
            }
        })
        observers.append(center.addObserver(forName: .neoSpriteVoiceChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.renderActivity() }
        })
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.restoreVisiblePosition() }
        })
        if isEnabled { show() }
    }

    func stop() {
        jevTask?.cancel()
        jevTask = nil
        jevChromeTabCheckTask?.cancel()
        jevChromeTabCheckTask = nil
        orchestratorEventsTask?.cancel()
        orchestratorEventsTask = nil
        motionTimer?.invalidate()
        motionTimer = nil
        pendingReset?.cancel()
        pendingReset = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        renderer?.isPlaying = false
        panel?.orderOut(nil)
        panel = nil
        renderer = nil
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        onVisibilityChanged?(enabled)
        if enabled { show() } else { hide() }
    }

    func setRoamingEnabled(_ enabled: Bool) {
        guard #available(macOS 14.0, *) else { return }
        isRoamingEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.roamingKey)
        onRoamingChanged?(enabled)
        pauseMovementUntil = .distantPast
        lastMotionTick = Date()
        motion.resetRoute()
        clearJevDestination()
        renderActivity()
    }

    func setScreenTargetsEnabled(_ enabled: Bool) {
        guard #available(macOS 14.0, *) else { return }
        isScreenTargetsEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.screenTargetsKey)
        jevTask?.cancel()
        clearJevDestination()
        jevUpdated = .distantPast
    }

    func resetPosition() {
        UserDefaults.standard.removeObject(forKey: Self.positionXKey)
        UserDefaults.standard.removeObject(forKey: Self.positionYKey)
        guard let panel else { return }
        motion.resetRoute()
        clearJevDestination()
        panel.setFrameOrigin(Self.defaultPosition())
    }

    private func show() {
        if panel == nil { makePanel() }
        renderer?.isPlaying = true
        panel?.orderFrontRegardless()
        if orchestratorEventsTask == nil, #available(macOS 14.0, *) {
            orchestratorEventsTask = Task.detached(priority: .utility) {
                await NeoOrchestratorClient().watchEvents { status in
                    Task { @MainActor in
                        NotificationCenter.default.post(name: .neoSpriteOrchestratorActivity,
                                                         object: nil, userInfo: ["state": status])
                    }
                }
            }
        }
        if motionTimer == nil, #available(macOS 14.0, *) {
            lastMotionTick = Date()
            motionTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.advanceMotion() }
            }
        }
        renderActivity()
    }

    private func hide() {
        orchestratorEventsTask?.cancel()
        orchestratorEventsTask = nil
        jevTask?.cancel()
        jevTask = nil
        motionTimer?.invalidate()
        motionTimer = nil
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
        robot.toolTip = nil
        robot.onClick = { [weak self] in
            guard let self else { return }
            self.pauseMovementUntil = Date().addingTimeInterval(8)
            self.onListen()
        }
        robot.onDoubleClick = { [weak self] in self?.onOpenSetup() }
        robot.onDragStarted = { [weak self] in
            // The owner, not the route engine, controls position while dragging.
            self?.pauseMovementUntil = .distantFuture
            self?.motion.resetRoute()
            self?.jevTask?.cancel()
            self?.clearJevDestination()
        }
        robot.onDragFinished = { [weak self] in
            self?.persistPosition()
            self?.motion.resetRoute()
            self?.clearJevDestination()
            self?.pauseMovementUntil = Date().addingTimeInterval(20)
        }
        robot.onRightClick = { [weak self, weak robot] event in
            guard let self, let robot else { return }
            NSMenu.popUpContextMenu(self.contextMenu(), with: event, for: robot)
        }
        root.addSubview(robot)

        window.contentView = root
        panel = window
        renderer = robot
    }

    private func renderActivity() {
        let snapshot = activity.snapshot
        if snapshot.mood != priorMood {
            celebrationStarted = snapshot.mood == .completed ? Date() : nil
            priorMood = snapshot.mood
            jevTask?.cancel()
            jevPose = nil
            jevMood = nil
            clearJevDestination()
            renderer?.apply(snapshot.mood)
            chooseGesture(for: snapshot.mood)
        }
        renderer?.preferredFramesPerSecond = snapshot.mood == .idle ? 15 : 24
        renderer?.setPose(currentPose())
        // Only character color, gesture, and motion indicate activity.
        // No floating status bubbles or textual tooltips (including voice state).
        pendingReset?.cancel()
        pendingReset = nil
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

    private func contextMenu() -> NSMenu {
        let menu = NSMenu()
        let open = NSMenuItem(title: "Open Neo Setup…", action: #selector(openSetupFromSprite), keyEquivalent: "")
        let voiceItem = NSMenuItem(title: "Listen & Talk…", action: #selector(openVoiceFromSprite), keyEquivalent: "")
        let listenItem = NSMenuItem(title: voice.handsFreeEnabled ? "Stop Listening" : "Start Listening",
                                    action: #selector(toggleListeningFromSprite), keyEquivalent: "")
        let roaming = NSMenuItem(title: "Autonomous Roaming", action: #selector(toggleRoamingFromSprite), keyEquivalent: "")
        roaming.state = isRoamingEnabled ? .on : .off
        if #unavailable(macOS 14.0) { roaming.isEnabled = false; listenItem.isEnabled = false }
        let targets = NSMenuItem(title: "Screen-Aware Targets", action: #selector(toggleScreenTargetsFromSprite), keyEquivalent: "")
        targets.state = isScreenTargetsEnabled ? .on : .off
        if #unavailable(macOS 14.0) { targets.isEnabled = false }
        let reset = NSMenuItem(title: "Reset Sprite Position", action: #selector(resetFromSprite), keyEquivalent: "")
        let hide = NSMenuItem(title: "Hide Neo Sprite", action: #selector(hideFromSprite), keyEquivalent: "")
        for item in [voiceItem, listenItem, roaming, targets, open, reset, hide] { item.target = self; menu.addItem(item) }
        return menu
    }

    @objc private func openSetupFromSprite() { onOpenSetup() }
    @objc private func openVoiceFromSprite() { onOpenVoice() }
    @objc private func toggleListeningFromSprite() {
        if voice.handsFreeEnabled {
            Task { await voice.setHandsFree(false) }
        } else { onListen() }
    }
    @objc private func toggleRoamingFromSprite() { setRoamingEnabled(!isRoamingEnabled) }
    @objc private func toggleScreenTargetsFromSprite() { setScreenTargetsEnabled(!isScreenTargetsEnabled) }
    @objc private func resetFromSprite() { resetPosition() }
    @objc private func hideFromSprite() { setEnabled(false) }

    private func clearJevDestination() {
        jevDestination = nil
        jevArrivalPose = nil
        jevDestinationIsControl = false
        jevDestinationPID = nil
        jevDestinationExpires = .distantPast
        jevDestinationVisible = nil
        jevChromeTabToken = nil
        jevChromeTabPID = nil
        jevChromeTabCheckedAt = .distantPast
        jevChromeTabCheckTask?.cancel()
        jevChromeTabCheckTask = nil
    }

    private func chooseGesture(for mood: NeoSpriteMood) {
        guard #available(macOS 14.0, *), isEnabled,
              Date().timeIntervalSince(jevUpdated) >= 8,
              let panel,
              let screen = NSScreen.screens.first(where: { $0.frame.intersects(panel.frame) }) else { return }
        jevTask?.cancel()
        jevUpdated = Date()
        let fallback = currentPose()
        // Owner can disable reading foreground accessibility elements without
        // disabling harmless screen-region positions or Jev gestures.
        let candidatePID = isRoamingEnabled && isScreenTargetsEnabled
            ? NSWorkspace.shared.frontmostApplication?.processIdentifier : nil
        let visible = screen.visibleFrame
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
        jevTask = Task { @MainActor [weak self] in
            let context = await NeoSpriteScreenContext.gather(frontmostPID: candidatePID,
                                                                visible: visible, primaryTop: primaryTop)
            guard !Task.isCancelled else { return }
            let decision = await NeoSpriteJev().choose(mood: mood, prior: fallback, context: context)
            guard let self, !Task.isCancelled, self.isEnabled,
                  self.activity.snapshot.mood == mood,
                  let currentPanel = self.panel,
                  NSScreen.screens.contains(where: { $0.visibleFrame == visible && $0.frame.intersects(currentPanel.frame) }) else { return }
            self.jevPose = decision?.pose
            self.jevMood = decision == nil ? nil : mood
            self.clearJevDestination()
            if self.isRoamingEnabled, let id = decision?.targetID,
               let target = context.targets.first(where: { $0.id == id }) {
                let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
                if target.category.hasPrefix("web-") {
                    guard let pid = context.appPID, frontPID == pid,
                          let token = context.chromeTabToken else { return }
                    let currentToken = await Task.detached(priority: .utility) {
                        NeoSpriteScreenContext.activeChromeTabToken(pid: pid, visible: visible,
                                                                    primaryTop: primaryTop)
                    }.value
                    guard !Task.isCancelled, currentToken == token else { return }
                    self.jevChromeTabToken = token
                    self.jevChromeTabPID = pid
                    self.jevChromeTabCheckedAt = Date()
                }
                if let point = context.destination(for: id, from: currentPanel.frame.origin,
                                                   sprite: currentPanel.frame.size,
                                                   currentPID: frontPID) {
                    self.jevDestination = point
                    self.jevArrivalPose = decision?.arrival ?? .observe
                    self.jevDestinationIsControl = target.kind == .control
                    self.jevDestinationPID = context.appPID
                    self.jevDestinationVisible = visible
                    self.jevDestinationExpires = Date().addingTimeInterval(20)
                }
            }
        }
    }

    private func currentPose() -> NeoSpritePose {
        if voice.isSpeaking { return .speaking }
        if voice.state == .listening || voice.state == .starting { return .listening }
        let status = activity.snapshot.mood
        if jevMood == status, let jevPose { return jevPose }
        switch status {
        case .idle: return isRoamingEnabled ? .walk : .idle
        case .working: return .working
        case .healing: return .recovering
        case .attention: return .run
        case .completed:
            let elapsed = Date().timeIntervalSince(celebrationStarted ?? Date())
            return elapsed >= 1.3 && elapsed < 1.9 ? .jump : .run
        }
    }

    private func advanceMotion() {
        guard isEnabled, let panel, let renderer else { return }
        let now = Date()
        let elapsed = min(max(now.timeIntervalSince(lastMotionTick), 0), 0.15)
        lastMotionTick = now
        // Long idle periods may vary the gesture without repeatedly charging
        // the model on every animation frame. Event changes still react promptly.
        if activity.snapshot.mood == .idle, isRoamingEnabled,
           !voice.isSpeaking, voice.state != .listening,
           now.timeIntervalSince(jevUpdated) >= 60 {
            chooseGesture(for: .idle)
        }
        let pose = currentPose()
        if jevDestination != nil,
           (now >= jevDestinationExpires ||
            (jevDestinationIsControl && NSWorkspace.shared.frontmostApplication?.processIdentifier != jevDestinationPID) ||
            !NSScreen.screens.contains(where: { $0.visibleFrame == jevDestinationVisible && $0.frame.intersects(panel.frame) })) {
            clearJevDestination()
        }
        if #available(macOS 14.0, *), let token = jevChromeTabToken,
           let pid = jevChromeTabPID,
           jevChromeTabCheckTask == nil,
           now.timeIntervalSince(jevChromeTabCheckedAt) >= 1.5 {
            jevChromeTabCheckedAt = now
            let currentVisible = jevDestinationVisible ?? NSRect.zero
            let top = NSScreen.screens.first?.frame.maxY ?? currentVisible.maxY
            jevChromeTabCheckTask = Task { @MainActor [weak self] in
                let current = await Task.detached(priority: .utility) {
                    NeoSpriteScreenContext.activeChromeTabToken(pid: pid,
                                                                visible: currentVisible,
                                                                primaryTop: top)
                }.value
                guard let self else { return }
                self.jevChromeTabCheckTask = nil
                if !Task.isCancelled, self.jevChromeTabToken == token, current != token {
                    self.clearJevDestination()
                }
            }
        }
        let destination = isRoamingEnabled ? jevDestination : nil
        let movingToDestination = destination.map { hypot($0.x - panel.frame.origin.x,
                                                           $0.y - panel.frame.origin.y) > 3 } ?? false
        // First move, then settle into a real pose beside the object. The
        // arrival pose does not modify other apps or click their controls.
        if pose == .speaking || pose == .listening {
            renderer.setPose(pose)
        } else if movingToDestination {
            renderer.setPose(.glide)
        } else if destination != nil {
            renderer.setPose(jevArrivalPose ?? .observe)
        } else {
            renderer.setPose(pose)
        }
        if destination != nil && !movingToDestination { return }
        guard isRoamingEnabled, now >= pauseMovementUntil,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let screen = NSScreen.screens.first(where: { $0.frame.intersects(panel.frame) }) else { return }
        let next = motion.advance(position: panel.frame.origin, size: panel.frame.size,
                                  visible: screen.visibleFrame, cursor: NSEvent.mouseLocation,
                                  seconds: elapsed, pose: pose, destination: destination)
        if next != panel.frame.origin { panel.setFrameOrigin(next) }
    }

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
        clearJevDestination()
        motion.resetRoute()
        persistPosition()
    }
}

private final class NeoSpritePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
