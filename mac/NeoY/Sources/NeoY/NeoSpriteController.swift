import AppKit

/// Native overlay belongs to Neo.app's macOS lifecycle; agent work stays with its existing owner.
@MainActor
final class NeoSpriteController {
    static let enabledKey = "NeoSpriteEnabled"
    static let roamingKey = "NeoSpriteRoamingEnabled"
    static let screenTargetsKey = "NeoSpriteScreenTargetsEnabled"
    private static let positionXKey = "NeoSpritePositionX"
    private static let positionYKey = "NeoSpritePositionY"
    static let zoomKey = "NeoSpriteZoom"
    static let zoomLevels: [CGFloat] = [0.75, 1, 1.25, 1.5, 1.75, 2]
    private static let basePanelSize = NSSize(width: 176, height: 196)
    private static let baseRendererHeight: CGFloat = 176

    /// User-chosen sprite size, persisted across launches; snaps to a known level.
    static var zoom: CGFloat {
        guard UserDefaults.standard.object(forKey: zoomKey) != nil else { return 1 }
        let stored = CGFloat(UserDefaults.standard.double(forKey: zoomKey))
        return zoomLevels.min(by: { abs($0 - stored) < abs($1 - stored) }) ?? 1
    }
    private static var panelSize: NSSize {
        NSSize(width: (basePanelSize.width * zoom).rounded(), height: (basePanelSize.height * zoom).rounded())
    }

    var onVisibilityChanged: ((Bool) -> Void)?
    var onRoamingChanged: ((Bool) -> Void)?
    private let onOpenSetup: () -> Void
    private let onListen: () -> Void
    private let voice: VoiceSessionController
    private let appearance: NeoSpriteRenderer.Appearance
    private let appearanceStore: NeoSpriteAppearanceStore?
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
    // Explicit MCP direction wins over automated Jev decisions for a bounded
    // interval. User drag, hide, reduced-motion and cursor protection still win.
    private var directedPose: NeoSpritePose?
    private var directedRegion: String?
    private var directedDestination: NSPoint?
    private var directedUntil = Date.distantPast
    private(set) var isRoamingEnabled: Bool
    private(set) var isScreenTargetsEnabled: Bool
    private var panel: NSPanel?
    private var renderer: NeoSpriteRenderer?
    private var observers: [NSObjectProtocol] = []
    private var pendingReset: DispatchWorkItem?
    private var activity = NeoSpriteActivity()
    private(set) var isEnabled: Bool

    init(voice: VoiceSessionController, onOpenSetup: @escaping () -> Void,
         onListen: @escaping () -> Void, appearance: NeoSpriteRenderer.Appearance = .robot,
         appearanceStore: NeoSpriteAppearanceStore? = nil) {
        self.voice = voice
        self.appearanceStore = appearanceStore
        self.appearance = appearance
        self.onOpenSetup = onOpenSetup
        self.onListen = onListen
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

    /// Called only by Neo's authenticated native MCP tool on the main actor.
    func direct(_ command: NeoSpriteTools.Directive) throws -> [String: String] {
        guard isEnabled, let panel else {
            throw NeoSpriteTools.Failure.invalid("Sprite is hidden; call sprite show first")
        }
        if command.gesture != nil || command.region != nil {
            guard #available(macOS 14.0, *) else {
                throw NeoSpriteTools.Failure.invalid("Direct Sprite motion requires macOS 14 or newer")
            }
        }
        let now = Date()
        if command.region != nil && now < pauseMovementUntil {
            throw NeoSpriteTools.Failure.invalid("Owner is interacting with Sprite; route movement is paused")
        }
        var destination: NSPoint?
        if let region = command.region {
            guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(panel.frame) }) else {
                throw NeoSpriteTools.Failure.invalid("Sprite is not on a visible display")
            }
            if #available(macOS 14.0, *) {
                let context = NeoSpriteScreenContext.regions(visible: screen.visibleFrame)
                guard let target = context.targets.first(where: { $0.region == region }),
                      let resolved = context.destination(for: target.id, from: panel.frame.origin,
                                                        sprite: panel.frame.size, currentPID: nil) else {
                    throw NeoSpriteTools.Failure.invalid("Cannot resolve screen region safely")
                }
                destination = resolved
            }
        }
        if command.gesture != nil || destination != nil {
            jevTask?.cancel()
            clearJevDestination()
            motion.resetRoute()
            directedPose = command.gesture ?? .glide
            directedDestination = destination
            directedRegion = command.region
            directedUntil = now.addingTimeInterval(command.seconds)
        }
        renderActivity()
        return ["state":"accepted", "gesture":command.gesture.map { String(describing:$0) } ?? (destination == nil ? "unchanged" : "glide"),
                "region":command.region ?? "unchanged", "duration_seconds":String(command.seconds),
                "result":"animation_started_or_queued"]
    }

    func directStatus() -> [String: String] {
        let active = Date() < directedUntil && directedPose != nil
        return ["visible":isEnabled ? "true" : "false",
                "roaming":isRoamingEnabled ? "true" : "false",
                "agent_control":active ? "active" : "idle",
                "gesture":active ? String(describing: directedPose!) : "none",
                "region":active ? directedRegion ?? "none" : "none",
                "speaking":voice.isSpeaking ? "true" : "false"]
    }

    func stopDirect() {
        directedPose = nil
        directedRegion = nil
        directedDestination = nil
        directedUntil = .distantPast
        motion.resetRoute()
        pauseMovementUntil = Date().addingTimeInterval(4)
        renderActivity()
    }

    func stop() {
        directedPose = nil
        directedDestination = nil
        directedRegion = nil
        directedUntil = .distantPast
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
        if enabled { show() } else {
            directedPose = nil
            directedDestination = nil
            directedRegion = nil
            directedUntil = .distantPast
            hide()
        }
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
        let robot = NeoSpriteRenderer(frame: NSRect(x: 0, y: 0, width: size.width,
                                                    height: (Self.baseRendererHeight * Self.zoom).rounded()),
                                      appearance: appearance)
        robot.autoresizingMask = []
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
            self?.directedPose = nil
            self?.directedRegion = nil
            self?.directedDestination = nil
            self?.directedUntil = .distantPast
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
        appearanceStore?.attach(robot)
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
        renderer?.setTalkingOverlay(voice.isSpeaking)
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

    func contextMenu() -> NSMenu {
        let menu = NSMenu()
        let open = NSMenuItem(title: "Open Neo Setup…", action: #selector(openSetupFromSprite), keyEquivalent: "")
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
        for item in [listenItem, roaming, targets, open] { item.target = self; menu.addItem(item) }
        menu.addItem(sizeMenuItem())
        for item in [reset, hide] { item.target = self; menu.addItem(item) }
        return menu
    }

    private func sizeMenuItem() -> NSMenuItem {
        let zoom = Self.zoom
        let item = NSMenuItem(title: "Sprite Size (\(Int((zoom * 100).rounded()))%)", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        let zoomIn = NSMenuItem(title: "Zoom In", action: #selector(zoomInFromSprite), keyEquivalent: "+")
        zoomIn.isEnabled = zoom < Self.zoomLevels.last!
        let zoomOut = NSMenuItem(title: "Zoom Out", action: #selector(zoomOutFromSprite), keyEquivalent: "-")
        zoomOut.isEnabled = zoom > Self.zoomLevels.first!
        let actual = NSMenuItem(title: "Actual Size", action: #selector(actualSizeFromSprite), keyEquivalent: "0")
        actual.isEnabled = zoom != 1
        for entry in [zoomIn, zoomOut, actual] { entry.target = self; submenu.addItem(entry) }
        submenu.autoenablesItems = false
        item.submenu = submenu
        return item
    }

    /// Steps the sprite one size level up (+1) or down (-1).
    func stepZoom(_ direction: Int) {
        let levels = Self.zoomLevels
        let index = levels.firstIndex(of: Self.zoom) ?? 1
        setZoom(levels[min(max(index + direction, 0), levels.count - 1)])
    }

    func setZoom(_ value: CGFloat) {
        UserDefaults.standard.set(Double(value), forKey: Self.zoomKey)
        guard let panel else { return }
        let old = panel.frame
        let size = Self.panelSize
        guard size != old.size else { return }
        // Keep the feet planted: anchor the bottom-centre of the sprite.
        let origin = Self.clampedPosition(NSPoint(x: old.midX - size.width / 2, y: old.minY))
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        // The renderer keeps the base aspect (square, headroom above), scaled.
        renderer?.frame = NSRect(x: 0, y: 0, width: size.width,
                                 height: (Self.baseRendererHeight * Self.zoom).rounded())
        motion.resetRoute()
        clearJevDestination()
        persistPosition()
    }

    @objc private func openSetupFromSprite() { onOpenSetup() }
    @objc private func toggleListeningFromSprite() {
        if voice.handsFreeEnabled {
            Task { await voice.setHandsFree(false) }
        } else { onListen() }
    }
    @objc private func toggleRoamingFromSprite() { setRoamingEnabled(!isRoamingEnabled) }
    @objc private func toggleScreenTargetsFromSprite() { setScreenTargetsEnabled(!isScreenTargetsEnabled) }
    @objc private func resetFromSprite() { resetPosition() }
    @objc private func zoomInFromSprite() { stepZoom(1) }
    @objc private func zoomOutFromSprite() { stepZoom(-1) }
    @objc private func actualSizeFromSprite() { setZoom(1) }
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
        // While speaking on an explicit agent command, keep its gesture/route
        // and let the renderer animate the mouth independently of the limbs.
        if Date() < directedUntil, let directedPose,
           (voice.state != .listening || voice.isSpeaking) { return directedPose }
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
           directedPose == nil || now >= directedUntil,
           !voice.isSpeaking, voice.state != .listening,
           now.timeIntervalSince(jevUpdated) >= 60 {
            chooseGesture(for: .idle)
        }
        if now >= directedUntil, directedPose != nil {
            directedPose = nil
            directedRegion = nil
            directedDestination = nil
            directedUntil = .distantPast
            motion.resetRoute()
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
        let directed = directedPose != nil && now < directedUntil
        let destination = directed ? directedDestination : (isRoamingEnabled ? jevDestination : nil)
        let movingToDestination = destination.map { hypot($0.x - panel.frame.origin.x,
                                                           $0.y - panel.frame.origin.y) > 3 } ?? false
        // First move, then settle into a real pose beside the object. The
        // arrival pose does not modify other apps or click their controls.
        if pose == .speaking || pose == .listening {
            renderer.setPose(pose)
        } else if movingToDestination {
            renderer.setPose(.glide)
        } else if destination != nil && !directed {
            renderer.setPose(jevArrivalPose ?? .observe)
        } else {
            renderer.setPose(pose)
        }
        renderer.setTalkingOverlay(voice.isSpeaking)
        if destination != nil && !movingToDestination { return }
        guard (isRoamingEnabled || directed), now >= pauseMovementUntil,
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
