import AVFoundation
import AppKit
import SwiftUI

@main
struct NeoYApp: App {
    @NSApplicationDelegateAdaptor(NeoYAppDelegate.self) private var appDelegate

    // SceneBuilder cannot conditionally construct MenuBarExtra with macOS 11
    // as the deployment target. The AppKit NSStatusItem below is the shared
    // menu bar surface on all supported releases.
    var body: some Scene {
        Settings { EmptyView() }
    }

}

struct NeoYMenuVisibility {
    let showsVoice: Bool

    init(capabilities: NeoYCapabilityConfiguration) {
        // Native Listen & Talk is independent of the retired voice.reply MCP tool.
        showsVoice = !capabilities.disabledTools.contains("voice.session")
    }
}

@MainActor
final class NeoYAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private struct MobilePairPrompt {
        let id: String
        let deviceID: String
        let verificationCode: String
        let externalClient: Bool
        let completion: @Sendable (Bool) -> Void
    }

    private var legacyStatusItem: NSStatusItem?
    private lazy var spriteController = NeoSpriteController(voice: voiceController,
        onOpenSetup: { [weak self] in self?.showSetupWindow() },
        onListen: { [weak self] in self?.startSpriteListening() },
        appearanceStore: .shared)

    private let services = NeoYServiceRegistry.shared
    private let store = CaptureTourStore.shared
    private let runner = CaptureRunner()
    private var server: MCPServer?
    private var window: NSWindow?
    private var setupWindow: NSWindow?
    // A single model is shared by the setup window and menu action so the
    // user sees the actual progress/results of the initiated connection.
    private lazy var setupModel = NeoYSetupModel()
    private var voiceWindow: NSWindow?
    private var voiceAvatarWindow: NSPanel?
    private let voiceController = VoiceSessionController()
    private var runtimeControl: NeoYRuntimeControl?
    private let coreNodes = NeoYNodeService()
    private var observers: [NSObjectProtocol] = []
    private var mobilePairPrompts: [MobilePairPrompt] = []
    private var showingMobilePairPrompt = false

    private func configureLegacyStatusMenu() {
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let image = NSImage(named: "NeoStatusBadge") {
            image.size = NSSize(width: 26, height: 16)
            status.button?.image = image
            status.button?.imagePosition = .imageOnly
        } else {
            status.button?.title = "Neo"
        }
        status.menu = makeStatusMenu()
        legacyStatusItem = status
    }

    // Keep Sprite configuration in its own right-click menu. The menu-bar
    // entry is a one-way recovery action after the owner hides the Sprite.
    func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Setup…", action: #selector(showSetupFromMenu), keyEquivalent: ""))
        // /setup is the only setup entry. The actual installed Official
        // Actions catalog and verified statuses are handed to its UI by Neo.
        menu.addItem(NSMenuItem(title: "Connect Neo to…",
                                action: #selector(connectNeoViaWebsiteFromMenu(_:)),
                                keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Get A Sign-In Code",
                                action: #selector(copyPersonalCodeFromMenu), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Show Sprite", action: #selector(showSpriteFromMenu), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(quitFromMenu), keyEquivalent: ""))
        for item in menu.items { item.target = self }
        return menu
    }

    @objc private func copyPersonalCodeFromMenu() {
        if !NeoPersonalCodeClipboard.copy(mint: { server?.mintPersonalCodeFromLocalMenu() }) {
            NSSound.beep()
        }
    }

    @objc private func showSetupFromMenu() { showSetupWindow() }

    /// The first Connect Neo to item always starts the public /setup selector.
    /// Neo.app retains the local readiness, remote MCP consent and WebHelm
    /// session ownership; the website never receives local credentials.
    @objc private func connectNeoViaWebsiteFromMenu(_ sender: NSMenuItem) {
        if setupModel.isConnectingAI {
            setupModel.cancelAIConnection()
            sender.title = "Cancelling Neo connection…"
            return
        }
        guard !setupModel.isBusy else { return }
        sender.title = "Cancel Neo connection…"
        setupModel.connectAI { message, needsAttention, setupStage in
            sender.title = "Connect Neo to…"
            guard needsAttention else { return }
            let alert = NSAlert()
            switch setupStage {
            case "authorization_required":
                alert.messageText = "Authorize the Neo connector in ChatGPT"
            case "permissions_required":
                alert.messageText = "Review Neo connector permissions"
            default:
                alert.messageText = "Neo connector requires your approval"
            }
            alert.informativeText = message
            alert.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    @objc private func quitFromMenu() { NSApp.terminate(nil) }
    @objc private func showSpriteFromMenu() { spriteController.setEnabled(true) }

    private func startSpriteListening() {
        guard #available(macOS 14.0, *) else { showVoiceWindow(); return }
        let availableVoice = (try? NeoYFileControlPlaneStore(directory: NeoYPaths.supportDirectory)
            .loadOrCreate().document.configuration.capabilities).map(NeoYMenuVisibility.init)
        guard availableVoice?.showsVoice != false else { showSetupWindow(); return }
        if voiceController.isSpeaking { voiceController.cancelAudio() }
        if voiceController.muted { voiceController.setMuted(false) }
        if !voiceController.handsFreeEnabled {
            Task { await voiceController.setHandsFree(true) }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let isFirstInstall = !FileManager.default.fileExists(atPath: NeoYDeploymentSettingsStore.file.path)
            && !UserDefaults.standard.bool(forKey: "NeoConnectAIWelcomeShown")
        NSApp.setActivationPolicy(.accessory)
        configureLegacyStatusMenu()
        spriteController.onVisibilityChanged = { [weak self] _ in
            self?.updateVoiceAvatar()
        }
        // Configure an installed Neo-managed Relay without exposing provider keys.
        do { try NeoYPaths.prepare() }
        catch { NSLog("Neo managed decision setup unavailable: %@", error.localizedDescription) }
        spriteController.start()
        // Seed Core synchronously, then validate it without blocking the UI.
        do { try NeoYManagedRustCoreRuntime.bootstrapIfMissing() }
        catch { NSLog("Neo Core bootstrap failed: %@", error.localizedDescription) }
        Task.detached {
            let previous = NeoYManagedRustCoreRuntime.active()?.path
            do {
                _ = try NeoYManagedRustCoreRuntime.reconcileStartup()
                if NeoYManagedRustCoreRuntime.active()?.path != previous {
                    NotificationCenter.default.post(name: Notification.Name("neoYCoreRuntimeChanged"), object: nil)
                }
            } catch {
                NSLog("Neo Core startup reconciliation failed: %@", error.localizedDescription)
            }
            // Reconcile only from the installed, signed app seed. Upgrades
            // from an external artifact require explicit `core upgrade`.
        }
        // Prepare the user-owned project workspace without touching existing Git repositories.
        do { try NeoWorkspaceConfiguration.prepareIfNeeded() }
        catch { NSLog("Neo Workspace setup failed: %@", error.localizedDescription) }
        // Install/reconcile the mandatory Harness and required shared Skills automatically.
        Task.detached {
            do {
                let inventory = try NeoCLISetup.installedGlobalSkillNames()
                NeoCLISetup.migrateOptionalSkillPreferencesIfNeeded(installed: inventory)
            } catch { NSLog("Neo optional Skills inventory unavailable: %@", error.localizedDescription) }
            do {
                let outcome = try NeoCLISetup.installIfMissing()
                if outcome.contains("needs setup") || outcome.contains("failed") {
                    NSLog("Neo Harness installation needs recovery: %@", outcome)
                }
            } catch { NSLog("Neo Harness startup recovery failed: %@", error.localizedDescription) }
            do { try NeoCLISetup.reconcileDesiredOptionalSkills() }
            catch { NSLog("Neo optional Skills startup recovery failed: %@", error.localizedDescription) }
            // Required Skills and their service daemons are Neo-owned infrastructure.
            // Keep them healthy while the app remains open, without user-facing toggles.
            while !Task.isCancelled {
                if NeoCLISetup.cliPath() == nil {
                    do { NSLog("Neo Harness recovery: %@", try NeoCLISetup.installIfMissing()) }
                    catch { NSLog("Neo Harness recovery failed: %@", error.localizedDescription) }
                }
                do { _ = try NeoCLISetup.setupMissingGlobalSkills() }
                catch { NSLog("Neo required Skills recovery failed: %@", error.localizedDescription) }
                let optional = NeoCLISetup.desiredOptionalSkills()
                do { try NeoRequiredSkillServices.reconcile(optionalEnabled: optional) }
                catch { NSLog("Neo required Skill service recovery failed: %@", error.localizedDescription) }
                do { try NeoProjectLifecycleServices.reconcile() }
                catch { NSLog("Neo Project lifecycle configuration unavailable: %@", error.localizedDescription) }
                NeoCLISetup.autoUpdateIfDue()
                do { try await NeoYSleep.sleep(for: .seconds(5 * 60)) }
                catch { break }
            }
        }
        startNativePhoneServices()
        startServer()
        if isFirstInstall {
            UserDefaults.standard.set(true, forKey: "NeoConnectAIWelcomeShown")
            showSetupWindow()
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: .captureTourStarted, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.showTourWindow() }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .captureTourCompleted, object: nil, queue: .main
        ) { [weak self] note in
            let sessionID = note.userInfo?["session_id"] as? String
            Task { @MainActor in
                try? await NeoYSleep.sleep(for: .seconds(3))
                guard let self,
                      self.store.session?.sessionID == sessionID,
                      self.store.session?.state == "completed" else { return }
                self.window?.orderOut(nil)
                self.runner.releaseCapture()
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .captureTourCancelled, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.window?.orderOut(nil)
                self?.runner.releaseCapture()
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .neoYDeploymentSettingsChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.restartPrimaryMCPServer() }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: Notification.Name("neoYCoreRuntimeChanged"), object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, let runtimeControl = self.runtimeControl else { return }
                await runtimeControl.reloadCore()
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .neoYFeaturesChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let capabilities = (try? NeoYFileControlPlaneStore(directory: NeoYPaths.supportDirectory)
                    .loadOrCreate().document.configuration.capabilities) ?? NeoYCapabilityConfiguration()
                if !NeoYMenuVisibility(capabilities: capabilities).showsVoice {
                    await self.voiceController.stop()
                    self.voiceController.cancelAudio()
                    self.voiceWindow?.orderOut(nil)
                }
                self.restartPrimaryMCPServer()
            }
        })
    }

    func applicationWillTerminate(_ notification: Notification) {
        spriteController.stop()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        services.phone.stopDiscovery()
        services.handoff.stop()
        runtimeControl?.stop()
    }

    func showTourWindow() {
        if window == nil {
            let root = CaptureTourView(runner: runner).environmentObject(store)
            let controller = NSHostingController(rootView: root)
            let value = NSWindow(contentViewController: controller)
            value.title = "Neo Capture Tour"
            value.setContentSize(NSSize(width: 860, height: 700))
            value.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            value.isReleasedWhenClosed = false
            value.delegate = self
            value.center()
            window = value
        }
        runner.configure()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow,
              closingWindow === window else { return }
        runner.releaseCapture()
    }

    func showSetupWindow() {
        if setupWindow == nil {
            let controller = NSHostingController(rootView: NeoYSetupView(model: setupModel))
            let value = NSWindow(contentViewController: controller)
            value.title = "Neo Setup"
            value.styleMask = [.titled, .closable, .miniaturizable]
            value.isReleasedWhenClosed = false
            value.center()
            setupWindow = value
        }
        setupWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func showVoiceWindow() {
        guard #available(macOS 14.0, *) else {
            let alert = NSAlert()
            alert.messageText = "Listen & Talk needs macOS 14 or newer"
            alert.runModal()
            return
        }
        if voiceWindow == nil {
            let controller = NSHostingController(rootView: VoiceSessionView(
                controller: voiceController,
                onHandsFreeChanged: { [weak self] in self?.updateVoiceAvatar() }))
            let value = NSWindow(contentViewController: controller)
            value.title = "Neo Listen & Talk"
            value.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            value.isReleasedWhenClosed = false
            value.center()
            voiceWindow = value
        }
        voiceWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func updateVoiceAvatar() {
        guard #available(macOS 14.0, *) else { return }
        // One companion overlay, not a second voice avatar on top of Neo Sprite.
        if spriteController.isEnabled {
            voiceAvatarWindow?.orderOut(nil)
            return
        }
        guard voiceController.handsFreeEnabled else {
            voiceAvatarWindow?.orderOut(nil)
            return
        }
        if voiceAvatarWindow == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 84, height: 86),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.contentView = NSHostingView(rootView: VoiceAvatarView(
                controller: voiceController, openWindow: { [weak self] in self?.showVoiceWindow() }))
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = true
            panel.isReleasedWhenClosed = false
            panel.isMovableByWindowBackground = true
            if let screen = NSScreen.main {
                panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.maxX - 108,
                                             y: screen.visibleFrame.maxY - 110))
            }
            voiceAvatarWindow = panel
        }
        voiceAvatarWindow?.orderFrontRegardless()
    }

    private func restartPrimaryMCPServer() {
        runtimeControl?.stop()
        server?.stop()
        runtimeControl = nil
        server = nil
        startServer()
    }

    private func enqueueMobilePairPrompt(id: String, deviceID: String, verificationCode: String,
                                         externalClient: Bool = false, completion: @escaping @Sendable (Bool) -> Void) {
        mobilePairPrompts.append(MobilePairPrompt(id: id, deviceID: deviceID,
            verificationCode: verificationCode, externalClient: externalClient, completion: completion))
        showNextMobilePairPrompt()
    }

    private func showNextMobilePairPrompt() {
        guard !showingMobilePairPrompt, !mobilePairPrompts.isEmpty else { return }
        if setupWindow == nil && window == nil { showSetupWindow() }
        guard let window = setupWindow ?? self.window else {
            // A visible native consent surface is required; otherwise fail closed.
            let failed = mobilePairPrompts.removeFirst()
            failed.completion(false)
            showNextMobilePairPrompt()
            return
        }
        let prompt = mobilePairPrompts.removeFirst()
        showingMobilePairPrompt = true
        window.makeKeyAndOrderFront(nil)
        let alert = NSAlert()
        if prompt.externalClient {
            alert.messageText = "External MCP client requests access"
            alert.informativeText = "Client: \(prompt.deviceID)\nVerification code: \(prompt.verificationCode)\nCompare the code in your AI chat. Allow only a trusted, private client. This authorizes enabled remote MCP tools and a renewable credential (30 days of inactivity). Deny unexpected requests."
        } else if prompt.id.hasPrefix("personal-code-") {
            alert.messageText = "Allow Neo Mobile to get browser sign-in codes?"
            alert.informativeText = "Verification code: \(prompt.verificationCode)\nAllow only if it matches the confirmation number shown on your iPhone. This adds sign-in code access to the existing connection without pairing again."
        } else {
            alert.messageText = "Neo Mobile wants to pair"
            alert.informativeText = "Device: \(prompt.deviceID)\nVerification code: \(prompt.verificationCode)\nCompare this code with the one shown on your iPhone before allowing."
        }
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Deny")
        NSApp.activate(ignoringOtherApps: true)
        alert.beginSheetModal(for: window) { [weak self] response in
            // The completion is bound to this exact pairing ID; another sheet
            // cannot accidentally approve a newer request.
            prompt.completion(response == .alertFirstButtonReturn)
            self?.showingMobilePairPrompt = false
            self?.showNextMobilePairPrompt()
        }
    }

    private func startServer() {
        let deployment = NeoYDeploymentSettingsStore.load()
        let value = MCPServer(name: "Neo", version: NeoYCoreRuntime.version, port: deployment.mcpPort,
                              bonjourName: "NeoY")
        let coreToken = NeoYCoreAuth.token()
        value.setPrivilegedAccessToken(coreToken)
        let oauthCredentials = NeoYMCPPluginCredentials.current()
        value.configureOAuth(
            clientID: oauthCredentials.clientID,
            consentToken: coreToken,
            stateURL: NeoYPaths.supportDirectory.appendingPathComponent("native-oauth-state.json"),
            gatewayStateURL: NeoYPaths.supportDirectory.appendingPathComponent("oauth-state.json"),
            mobilePairingApproval: { [weak self] id, deviceID, code, completion in
                guard let self else { completion(false); return }
                self.enqueueMobilePairPrompt(id: id, deviceID: deviceID,
                    verificationCode: code, completion: completion)
            },
            externalPairingApproval: { [weak self] id, clientID, code, completion in
                guard let self else { completion(false); return }
                self.enqueueMobilePairPrompt(id: id, deviceID: clientID,
                    verificationCode: code, externalClient: true, completion: completion)
            }
        )
        value.setRemoteAllowedTools(NeoYRemoteToolCatalog.remoteTools(for: deployment.enabledRemoteTools))
        value.setRemoteAllowedProviders(deployment.enabledRemoteProviders)
        NeoYMobileDeviceNotifications.register(on: value)
        NativeUISmoke.register(on: value)
        let featureConfiguration = (try? NeoYFileControlPlaneStore(directory: NeoYPaths.supportDirectory).loadOrCreate().document.configuration)
            ?? NeoYControlPlaneConfiguration()
        value.setDisabledFeatureTools(featureConfiguration.capabilities.disabledTools
            .subtracting(["voice.reply", "voice.session"]))
        if featureConfiguration.capabilities.isEnabled(.askQuestions) {
            AskQuestions.register(on: value)
        }
        voiceController.setCommandExecutor { [weak value] sessionID, correlationID, text in
            guard let value else { throw NeoYRuntimeControlError.event("Neo MCP server is unavailable") }
            if VoiceCommandRouting.isGatewayStatus(text) {
                // This is a completed, read-only NeoY command, not a chat submission.
                let result = try await value.invokeRegisteredTool("status", arguments: .object([:]))
                guard !result.isEmpty else { throw NeoYRuntimeControlError.event("Neo status returned no result") }
                return .completed(result)
            }
            guard #available(macOS 14.0, *) else {
                throw NSError(domain: "NeoVoice", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Sprite Orchestrator voice requires macOS 14 or later."])
            }
            let client = NeoOrchestratorClient()
            let requestID = try await client.submit(text: text, correlationID: correlationID)
            NotificationCenter.default.post(name: .neoSpriteOrchestratorActivity, object: nil,
                                             userInfo: ["state": "working"])
            Task { @MainActor [weak self] in
                do {
                    let answer = try await client.awaitAnswer(requestID: requestID)
                    NotificationCenter.default.post(name: .neoSpriteOrchestratorActivity, object: nil,
                                                     userInfo: ["state": "completed"])
                    if let self {
                        _ = try await self.voiceController.completeSubmittedReply(
                            sessionID: sessionID, correlationID: correlationID, answer: answer.text)
                        try await client.acknowledge(answer.deliveryID)
                    }
                } catch {
                    NotificationCenter.default.post(name: .neoSpriteOrchestratorActivity, object: nil,
                                                     userInfo: ["state": "attention"])
                    NSLog("Neo Sprite Orchestrator delivery unavailable: %@", error.localizedDescription)
                }
            }
            // Durable 202 acceptance is not a completed reply.
            return .submitted
        }

        // The agent-facing Sprite facade includes speech via sprite.act(say:).
        // It reuses native TTS; the retired voice.reply is never registered.
        NeoSpriteTools.register(on: value, controller: spriteController, voice: voiceController,
                                speechAllowed: !featureConfiguration.capabilities.disabledTools.contains("voice.session"))

        let configuration = (try? NeoYFileControlPlaneStore(directory: NeoYPaths.supportDirectory)
            .loadOrCreate().document.configuration) ?? NeoYControlPlaneConfiguration()
        let phone = services.phone as! NeoXPhoneClient
        let runtimeControl = NeoYRuntimeControl(server: value, phone: phone)
        let setup = NeoYSetupService(
            makeStatus: { [weak value] in
                await MainActor.run { NeoYAppDelegate.runtimeStatus(server: value) }
            },
            runtime: runtimeControl,
            onDeploymentChanged: { [weak self] in
                await MainActor.run { self?.restartPrimaryMCPServer() }
            },
            onCapabilitiesChanged: { [weak self] _ in
                await MainActor.run { self?.restartPrimaryMCPServer() }
            }
        )
        self.runtimeControl = runtimeControl
        Task {
            await NeoYFeatureManager.shared.reconcileEnabledOnStartup()
            await runtimeControl.reconcile(await setup.currentConfiguration())
        }

        NeoYCoreRuntime.register(
            on: value,
            setup: setup,
            node: coreNodes
        )

        if configuration.capabilities.isEnabled(.captureTour) {
            value.register(tools: CaptureTourTools.tools())
        }
        if configuration.capabilities.isEnabled(.demoRecording) {
            value.register(tools: DemoRecorderTools.tools())
        }
        if configuration.capabilities.isEnabled(.accessibilityComputer) {
            value.register(tools: AccessibilityTools.tools())
        }
        if configuration.capabilities.isEnabled(.phoneIntegration) {
            value.register(tools: NeoXPhoneTools.tools(client: phone,
                                                       handoff: services.handoff as! NativeNeoYPhoneHandoffReceiver))
        }

        (services.handoff as? NativeNeoYPhoneHandoffReceiver)?.registerRoutes(on: value)
        NeoYXChatBootstrapRoute.register(on: value)
        try? services.files.prepare()
        value.setStaticFileRoot(services.files.root)
        try? value.start()
        server = value
    }

    @MainActor
    private static func runtimeStatus(server: MCPServer?) -> NeoYRuntimeStatus {
        let services = NeoYServiceRegistry.shared
        let serverIsRunning = server?.isRunning == true
        let handoff = services.handoff as? NativeNeoYPhoneHandoffReceiver
        let handoffError: String?
        if let handoff, handoff.isRunning {
            handoffError = nil
        } else if handoff == nil {
            handoffError = "handoff service is unavailable"
        } else {
            handoffError = "handoff listener is not running"
        }

        return NeoYRuntimeStatus(
            state: serverIsRunning && handoffError == nil ? .ready : .degraded,
            version: NeoYCoreRuntime.version,
            bundleIdentifier: Bundle.main.bundleIdentifier ?? "com.neox.neoy",
            startupMode: "launch-agent-keepalive",
            mcp: NeoYRuntimeEndpoint(
                name: "NeoY",
                url: NeoYDeploymentSettingsStore.load().localMCPURL,
                isRunning: serverIsRunning,
                error: serverIsRunning ? nil : "MCP listener is not running"
            ),
            neoXPairing: (services.phone as? NeoXPhoneClient)?.pairingSelection ?? .unavailable,
            handoff: NeoYRuntimeEndpoint(
                name: "_neoy._tcp",
                url: "http://127.0.0.1:\(NeoYDeploymentSettingsStore.load().mcpPort)/agent",
                isRunning: services.handoff.isRunning,
                error: handoffError
            ),
            capabilities: Self.runtimeCapabilities()
        )
    }

    private static func runtimeCapabilities() -> [String] {
        let config = (try? NeoYFileControlPlaneStore(directory: NeoYPaths.supportDirectory)
            .loadOrCreate().document.configuration) ?? NeoYControlPlaneConfiguration()
        var result = ["core_setup", "permissions", "mcp_federation", "stdio_federation", "neox_events"]
        if config.capabilities.isEnabled(.captureTour) { result.append("capture_tour") }
        if config.capabilities.isEnabled(.demoRecording) { result.append("demo") }
        if config.capabilities.isEnabled(.accessibilityComputer) { result.append("accessibility") }
        if config.capabilities.isEnabled(.phoneIntegration) { result.append("phone_media") }
        if config.capabilities.isEnabled(.publicTunnel) { result.append("public_tunnel") }
        return result
    }

    private func startNativePhoneServices() {
        services.phone.startDiscovery()
        do { try services.handoff.start() }
        catch { NSLog("Neo handoff Bonjour registration failed: %@", error.localizedDescription) }
    }
}

extension Notification.Name {
    static let captureTourStarted = Notification.Name("NeoY.captureTourStarted")
    static let captureTourCompleted = Notification.Name("NeoY.captureTourCompleted")
    static let captureTourCancelled = Notification.Name("NeoY.captureTourCancelled")
}

@MainActor
final class CaptureRunner: NSObject, ObservableObject, AVCaptureFileOutputRecordingDelegate {
    let session = AVCaptureSession()
    let movieOutput = AVCaptureMovieFileOutput()
    private let sessionQueue = DispatchQueue(label: "com.neox.capture.session")
    private var captureRequested = false
    @Published private(set) var isConfigured = false
    @Published private(set) var isRecording = false
    @Published private(set) var hasTake = false
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var previewError: String?
    private var recordingStartedAt: Date?
    private var completedDurationS: Double = 0
    private var temporaryURL: URL?

    override init() {
        super.init()
    }

    func configure() {
        captureRequested = true
        guard !isConfigured else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: configureSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor in
                    guard let self, self.captureRequested else { return }
                    if granted { self.configureSession() } else { self.previewError = "Camera access was denied." }
                }
            }
        default: previewError = "Camera access is unavailable. Enable it in System Settings."
        }
    }

    private func configureSession() {
        guard captureRequested else { return }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.captureRequested else { return }
                    self.configureSession()
                }
            }
            return
        }
        session.beginConfiguration()
        session.sessionPreset = .high
        defer { session.commitConfiguration() }
        guard let camera = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: camera),
              session.canAddInput(input), session.canAddOutput(movieOutput) else {
            previewError = "No usable camera was found."
            return
        }
        session.addInput(input)
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
           let microphone = AVCaptureDevice.default(for: .audio),
           let audioInput = try? AVCaptureDeviceInput(device: microphone),
           session.canAddInput(audioInput) {
            session.addInput(audioInput)
        }
        session.addOutput(movieOutput)
        isConfigured = true
        sessionQueue.async { [session] in session.startRunning() }
    }

    func releaseCapture() {
        captureRequested = false
        if isRecording { movieOutput.stopRecording() }
        sessionQueue.sync { [session] in
            if session.isRunning { session.stopRunning() }
        }
        for input in session.inputs { session.removeInput(input) }
        for output in session.outputs { session.removeOutput(output) }
        isConfigured = false
        previewError = nil
        retake()
    }

    func startRecording() {
        guard isConfigured, !isRecording else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("neox-tour-\(UUID().uuidString).mov")
        try? FileManager.default.removeItem(at: url)
        temporaryURL = url
        recordingStartedAt = Date()
        completedDurationS = 0
        elapsed = 0
        hasTake = false
        isRecording = true
        movieOutput.startRecording(to: url, recordingDelegate: self)
        Task { @MainActor [weak self] in
            while let self, self.isRecording {
                self.elapsed = Date().timeIntervalSince(self.recordingStartedAt ?? Date())
                try? await NeoYSleep.sleep(for: .milliseconds(100))
            }
        }
    }

    func stopRecording() {
        guard isRecording else { return }
        movieOutput.stopRecording()
    }

    func retake() {
        guard !isRecording else { return }
        if let temporaryURL { try? FileManager.default.removeItem(at: temporaryURL) }
        temporaryURL = nil
        recordingStartedAt = nil
        completedDurationS = 0
        elapsed = 0
        hasTake = false
    }

    func acceptCurrent() {
        guard let url = temporaryURL, let session = CaptureTourStore.shared.session,
              session.currentIndex < session.manifest.shots.count else { return }
        let shot = session.manifest.shots[session.currentIndex]
        let exports = NeoYPaths.exports
        let safeShotID = shot.id.replacingOccurrences(of: "/", with: "_")
        let takeNumber = session.results.filter { $0.shotID == shot.id }.count + 1
        let name = "\(session.sessionID)-\(safeShotID)-\(takeNumber).mov"
        let destination = exports.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: destination)
            appendResult(status: "accepted", duration: completedDurationS, reference: "/files/\(name)")
        } catch { previewError = "Could not save take: \(error.localizedDescription)" }
    }

    func skipCurrent() {
        guard !isRecording else { return }
        if let temporaryURL { try? FileManager.default.removeItem(at: temporaryURL) }
        appendResult(status: "skipped", duration: 0, reference: nil)
    }

    private func appendResult(status: String, duration: Double, reference: String?) {
        guard var value = CaptureTourStore.shared.session,
              value.currentIndex < value.manifest.shots.count else { return }
        let shotID = value.manifest.shots[value.currentIndex].id
        value.results.append(CaptureResult(shotID: shotID, status: status, takeCount: value.results.filter { $0.shotID == shotID }.count + 1,
                                           actualDurationS: duration, createdAt: Date(), mediaReference: reference, qualityWarnings: []))
        value.currentIndex += 1
        value.state = value.currentIndex >= value.manifest.shots.count ? "completed" : "ready"
        CaptureTourStore.shared.update(value)
        if value.state == "completed" {
            NotificationCenter.default.post(name: .captureTourCompleted, object: nil, userInfo: ["session_id": value.sessionID])
        }
        temporaryURL = nil
        recordingStartedAt = nil
        completedDurationS = 0
        elapsed = 0
        hasTake = false
    }

    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                                from connections: [AVCaptureConnection], error: Error?) {
        let recordedDuration = CMTimeGetSeconds(output.recordedDuration)
        Task { @MainActor in
            self.isRecording = false
            self.completedDurationS = recordedDuration.isFinite ? max(0, recordedDuration) : 0
            self.elapsed = self.completedDurationS
            if let error, (error as NSError).code != AVError.Code.maximumDurationReached.rawValue {
                self.previewError = "Recording failed: \(error.localizedDescription)"
                self.hasTake = false
            } else {
                self.hasTake = true
            }
        }
    }
}

struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.wantsLayer = true
        view.layer = layer
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.layer?.frame = nsView.bounds
    }
}

struct CaptureTourView: View {
    @EnvironmentObject private var store: CaptureTourStore
    @ObservedObject var runner: CaptureRunner

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Neo Capture Tour").font(.largeTitle.bold())
                Spacer()
                Circle().fill(runner.isConfigured ? .green : .orange).frame(width: 10, height: 10)
                Text(runner.isConfigured ? "Camera ready" : "Waiting for camera")
            }
            if let session = store.session {
                Text(session.manifest.title).font(.title2)
                if session.state == "completed" {
                    Label("Tour complete", systemImage: "checkmark.circle.fill").foregroundColor(.green)
                } else if session.currentIndex < session.manifest.shots.count {
                    let shot = session.manifest.shots[session.currentIndex]
                    Text("Shot \(session.currentIndex + 1) of \(session.manifest.shots.count): \(shot.title)").font(.headline)
                    if let instruction = shot.instruction { Text(instruction).foregroundColor(.secondary) }
                    CameraPreview(session: runner.session).clipShape(RoundedRectangle(cornerRadius: 12)).frame(minHeight: 360)
                    if let target = shot.targetDurationS {
                        ProgressView(value: min(runner.elapsed / max(target, 0.1), 1))
                            .accentColor(runner.elapsed >= target ? .green : .accentColor)
                        HStack {
                            Text("\(runner.elapsed, specifier: "%.1f") / \(target, specifier: "%.0f")s")
                                .font(.caption.monospacedDigit())
                            Spacer()
                            if runner.isRecording && runner.elapsed >= target {
                                Text("Target reached — keep recording or stop")
                                    .font(.caption.bold())
                                    .foregroundColor(.green)
                            } else if runner.isRecording {
                                Text("Recording")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    } else {
                        Text("\(runner.elapsed, specifier: "%.1f")s")
                            .font(.caption.monospacedDigit())
                    }
                    HStack {
                        Button(runner.isRecording ? "Stop recording" : "Record take") {
                            runner.isRecording ? runner.stopRecording() : runner.startRecording()
                        }.keyboardShortcut(.return).disabled(!runner.isConfigured)
                        Button("Retake") { runner.retake() }.disabled(runner.isRecording || runner.isConfigured == false)
                        Button("Accept") { runner.acceptCurrent() }.disabled(runner.isRecording || !runner.hasTake)
                        Button("Skip") { runner.skipCurrent() }.disabled(runner.isRecording)
                    }
                }
                Text("Accepted \(session.results.filter { $0.status == "accepted" }.count)  ·  Skipped \(session.results.filter { $0.status == "skipped" }.count)").foregroundColor(.secondary)
            } else {
                Text("Start a tour with tour.start from your MCP client.").foregroundColor(.secondary)
                Spacer()
            }
            if let error = runner.previewError { Text(error).foregroundColor(.red) }
        }
        .padding(24)
    }
}
