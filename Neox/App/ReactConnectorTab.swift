import SwiftUI

/// React Native presentation for Connector; native services remain authoritative.
struct ReactConnectorTab: View {
    let isActive: Bool
    @EnvironmentObject private var bridge: ServerController
    @EnvironmentObject private var savedMaster: RemoteMCPClient
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var personalCode = PersonalSignInCodePresentation()
    @StateObject private var runtime = NeoReactRuntime.shared
    @StateObject private var tours = CaptureTourStore.shared
    @State private var session = UUID().uuidString
    @State private var restRevision = UUID().uuidString
    @State private var reactUnsupported = false
    @State private var showingRemote = false
    @State private var showingMasterPairing = false
    @State private var pendingMaster: StagedMasterDestination?
    @State private var showingVlogSubmission = false
    @State private var showingTourRunner = false
    @State private var showingPractice = false
    @State private var hasTemp = false
    @State private var clearingTemp = false
    @State private var remoteChecked = false

    private var canBindREST: Bool {
        isActive && runtime.ready && !runtime.failed && !reactUnsupported && scenePhase == .active
            && !showingRemote && !showingMasterPairing && pendingMaster == nil
            && !showingVlogSubmission && !showingTourRunner && !showingPractice
    }

    var body: some View {
        Group {
            if runtime.ready && !runtime.failed && !reactUnsupported {
                NeoReactHost(screen: .connector, props: reactProps,
                             onUnsupported: { reactUnsupported = true })
            } else if runtime.failed || reactUnsupported {
                NeoReactUnavailableView()
            } else {
                ProgressView("Starting Connector…")
            }
        }
        .sheet(isPresented: $showingRemote) { RemoteControlView() }
        .sheet(isPresented: $showingMasterPairing) {
            NeoMobileMasterReauthorization(master: savedMaster, onConnected: {
                remoteChecked = true
                // Do not present another setup or Desktop popup after 获取.
                showingMasterPairing = false
            })
        }
        .sheet(item: $pendingMaster) { candidate in
            StagedMasterPresentation(destination: candidate) { staged in
                guard pendingMaster?.id == candidate.id, staged.connected,
                      staged.selectedMasterName == candidate.name else { return }
                // Commit only after the candidate's own authenticated MCP
                // connection succeeds. The active Chat/Jobs/Review client was
                // never modified by opening a nearby Master's view or pairing.
                savedMaster.selectMaster(name: candidate.name,
                    advertisedURL: staged.endpoint, advertisedNodeID: candidate.nodeID)
                bridge.preferredBridge = candidate.name
                remoteChecked = true
                pendingMaster = nil
            }
            .environmentObject(bridge)
        }
        .sheet(isPresented: $showingVlogSubmission) { VlogSubmissionView() }
        .sheet(isPresented: $showingTourRunner) { CaptureTourRunnerView(tours: tours) }
        .fullScreenCover(isPresented: $showingPractice) {
            NavigationStack {
                ReactPracticeTab(isActive: showingPractice)
                    .navigationTitle("口播练习")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("关闭") { showingPractice = false }
                                .accessibilityIdentifier("practiceClose")
                        }
                    }
            }
        }
        .onDisappear { personalCode.clear(); NeoMobileRESTSession.unbind(session) }
        .onChange(of: canBindREST, initial: true) { _, enabled in
            if enabled { NeoMobileRESTSession.bind(session, master: savedMaster) }
            else { personalCode.clear(); NeoMobileRESTSession.unbind(session) }
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { personalCode.clear() } }
        .onChange(of: savedMaster.endpoint) { _, _ in resetREST() }
        .onChange(of: savedMaster.selectedMasterName) { _, _ in resetREST() }
        .onChange(of: savedMaster.connected) { _, connected in if !connected { resetREST() } }
        .onReceive(NotificationCenter.default.publisher(for: .init("NeoMobileReactAction"))) { event in
            handleReactAction(event)
        }
        .task(id: "\(runtime.ready)|\(runtime.failed)|\(reactUnsupported)") {
            runtime.start()
            guard runtime.ready && !runtime.failed && !reactUnsupported else { return }
            while !Task.isCancelled {
                if !clearingTemp { hasTemp = bridge.hasTemporaryFiles }
                do { try await Task.sleep(for: .seconds(2)) }
                catch { return }
            }
        }
        .task(id: "\(bridge.preferredBridge ?? "")|\(showingRemote)|\(showingMasterPairing)|\(pendingMaster != nil)|\(runtime.ready)|\(runtime.failed)|\(reactUnsupported)") {
            guard runtime.ready && !runtime.failed && !reactUnsupported else { return }
            guard !showingRemote && !showingMasterPairing && pendingMaster == nil else { return }
            while !Task.isCancelled {
                await checkSavedMaster()
                do { try await Task.sleep(for: .seconds(30)) }
                catch { return }
            }
        }
    }

    private func resetREST() {
        personalCode.clear()
        restRevision = UUID().uuidString
        NeoMobileRESTSession.unbind(session)
        if canBindREST { NeoMobileRESTSession.bind(session, master: savedMaster) }
    }

    private var reactProps: [AnyHashable: Any] {
        let preferred = bridge.preferredBridge.map(Self.safeDisplayName)
        let nearby = bridge.discoveredBridges.map { entry in
            [
                "name": entry.name,
                "displayName": Self.safeDisplayName(entry.displayName)
            ]
        }
        let toolNames = bridge.registeredTools.filter(Self.isSafeToolName)
        return [
            "session": session,
            "appVersion": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unavailable",
            "appBuild": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "Unavailable",
            "preferredBridge": preferred.map { $0 as Any } ?? NSNull(),
            "preferredMaster": preferred.map { ["name": $0] } as Any? ?? NSNull(),
            "discoveredNearby": nearby,
            "nearbyBridges": nearby,
            "credentialState": [
                "hasCredential": savedMaster.hasCredential,
                "checked": remoteChecked,
                "authenticated": savedMaster.connected
            ],
            "requestsLog": safeLogLines,
            "transaction": transactionProps,
            "captureTour": captureTourProps,
            "connected": savedMaster.connected,
            "remoteChecked": remoteChecked,
            "hasCredential": savedMaster.hasCredential,
            "remoteStatus": MasterConnectionStatus.value(
                nearby: bridge.discoveredBridges.contains { $0.name == bridge.preferredBridge },
                authenticated: savedMaster.connected,
                checked: remoteChecked,
                hasCredential: savedMaster.hasCredential
            ),
            "registeredTools": toolNames,
            "logLines": safeLogLines,
            "hasTemporaryFiles": hasTemp,
            "pairedREST": ["enabled": canBindREST, "revision": restRevision],
            "personalSignInCode": [
                "available": savedMaster.canRequestPersonalSignInCode,
                "busy": personalCode.busy,
                "trailing": personalCode.trailing
            ],
            "transactionState": bridge.transaction.map { Self.transactionState($0.state) } ?? "idle",
            "captureTourDescription": captureTourDescription,
            "toolSummaries": Self.toolSummaries,
            "siriSummaries": Self.siriSummaries
        ]
    }

    private var transactionProps: Any {
        guard let transaction = bridge.transaction, transaction.bannerRemaining() != 0 else {
            return NSNull()
        }
        return [
            "id": transaction.id.uuidString,
            "state": Self.transactionState(transaction.state),
            // The native work label/reason may include filesystem paths or
            // user data. The UI needs a status, not those private details.
            "label": "Phone work",
            "startedAt": ISO8601DateFormatter().string(from: transaction.startedAt),
            "expiresAt": ISO8601DateFormatter().string(from: transaction.expiresAt),
            "endedAt": transaction.endedAt.map { ISO8601DateFormatter().string(from: $0) } as Any? ?? NSNull()
        ] as [String: Any]
    }

    private var captureTourProps: [String: Any] {
        guard let current = tours.session else { return ["state": "none"] }
        let allowed = Set(["pending", "ready", "recording", "completed", "cancelled"])
        return [
            "state": allowed.contains(current.state) ? current.state : "none",
            "title": Self.safeDisplayName(current.manifest.title),
            "currentIndex": current.currentIndex,
            "shotCount": current.manifest.shots.count
        ]
    }

    /// Logs can include network addresses or error text. Export only recognized,
    /// fixed summaries, and keep the visible history small.
    private var safeLogLines: [String] {
        Array(bridge.logLines.suffix(120).compactMap { line in
            let time = Self.safeLogTime(line)
            let summary: String
            if line.contains("neox listening on") {
                summary = "Server listening"
            } else if line.contains("start failed:") {
                summary = "Server failed to start"
            } else if line.contains("caps:") {
                summary = "Device capabilities checked"
            } else if line.contains("exports cleared") {
                summary = "Temporary files cleared"
            } else if line.contains("exports clear failed") {
                summary = "Temporary file cleanup failed"
            } else if line.contains("photos access:") {
                summary = "Photos access updated"
            } else if let marker = line.range(of: "▸ ") {
                let name = String(line[marker.upperBound...]).split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
                guard bridge.registeredTools.contains(name), Self.isSafeToolName(name) else { return nil }
                summary = "Tool request: \(name)"
            } else {
                return nil
            }
            return String([time, summary].compactMap { $0 }.joined(separator: " ").prefix(120))
        }.suffix(24))
    }

    private var captureTourDescription: String {
        guard let tour = tours.session else { return "No active Capture Tour" }
        let state = ["pending", "ready", "completed"].contains(tour.state) ? tour.state : "in progress"
        return "\(state) · shot \(min(max(tour.currentIndex + 1, 1), tour.manifest.shots.count)) of \(tour.manifest.shots.count)"
    }

    private func checkSavedMaster() async {
        guard !showingRemote, !showingMasterPairing, pendingMaster == nil,
              !Task.isCancelled, let preferred = bridge.preferredBridge else { return }
        let advertised = bridge.discoveredBridges.first { $0.name == preferred }
        savedMaster.selectMaster(name: preferred, advertisedURL: advertised?.remoteURL, advertisedNodeID: advertised?.nodeID)
        guard savedMaster.hasCredential && savedMaster.hasConfiguredAddress else {
            remoteChecked = false
            return
        }
        do { try await savedMaster.refreshNodeIdentity() }
        catch {
            if case RemoteError.nodeIdentityMismatch = error {
                savedMaster.disconnect()
                remoteChecked = true
                return
            }
            if !savedMaster.hasCredential { remoteChecked = false; return }
        }
        guard !Task.isCancelled, !showingRemote, !showingMasterPairing,
              pendingMaster == nil, bridge.preferredBridge == preferred else { return }
        await savedMaster.connect()
        guard !Task.isCancelled, !showingRemote, !showingMasterPairing,
              pendingMaster == nil, bridge.preferredBridge == preferred else { return }
        if savedMaster.connected {
            await ReviewPushCoordinator.shared.retryRegistration()
            await ReviewPushCoordinator.shared.syncPending()
            if savedMaster.masterNeedsNewAuthorization {
                do {
                    try await savedMaster.verifyCanonicalBackendRoutes()
                    guard ReviewPushCoordinator.shared.syncError == nil else { return }
                    savedMaster.confirmCanonicalMasterRestored()
                } catch { }
            }
        }
        remoteChecked = true
    }

    private func handleReactAction(_ event: Notification) {
        guard runtime.ready, !runtime.failed, !reactUnsupported,
              let info = event.userInfo,
              info["session"] as? String == session,
              info["area"] as? String == "connector",
              info["payload"] as? [String: Any] != nil,
              let action = info["action"] as? String else { return }
        let payload = info["payload"] as? [String: Any] ?? [:]
        switch action {
        case "openRemoteSetup" where !showingRemote && pendingMaster == nil &&
            !showingVlogSubmission && !showingTourRunner && !showingMasterPairing:
            guard let name = payload["masterName"] as? String,
                  name == bridge.preferredBridge else { return }
            if savedMaster.connected && !savedMaster.masterNeedsNewAuthorization {
                showingRemote = true
            } else {
                showingMasterPairing = true
            }
        case "pairMaster" where !showingRemote && pendingMaster == nil &&
            !showingVlogSubmission && !showingTourRunner && !showingMasterPairing:
            guard let name = payload["masterName"] as? String,
                  let selected = bridge.discoveredBridges.first(where: { $0.name == name }) else { return }
            if selected.name == bridge.preferredBridge {
                showingMasterPairing = true
            } else {
                pendingMaster = StagedMasterDestination(entry: selected, mode: .pair)
            }
        case "selectMaster" where !showingRemote && pendingMaster == nil &&
            !showingVlogSubmission && !showingTourRunner:
            guard let name = payload["masterName"] as? String,
                  let selected = bridge.discoveredBridges.first(where: { $0.name == name }) else { return }
            if selected.name == bridge.preferredBridge {
                showingRemote = true
            } else {
                pendingMaster = StagedMasterDestination(entry: selected, mode: .remote)
            }
        case "showRemote" where !showingRemote && !showingVlogSubmission && !showingTourRunner:
            showingRemote = true
        case "reauthorizePersonalCode" where !showingRemote && !showingMasterPairing &&
            pendingMaster == nil && !showingVlogSubmission && !showingTourRunner:
            // A previously enrolled OAuth grant may lack explicit Mac-approved
            // device provenance. The repair requires a fresh Mac consent prompt.
            guard payload.isEmpty, savedMaster.endpoint == RemoteMCPClient.canonicalNeoEndpoint,
                  savedMaster.selectedMasterName == bridge.preferredBridge else { return }
            showingMasterPairing = true
        case "getPersonalSignInCode" where !showingRemote && !showingMasterPairing &&
            pendingMaster == nil && !showingVlogSubmission && !showingTourRunner:
            guard payload.isEmpty else { return }
            personalCode.request(from: savedMaster)
        case "createVlog" where !showingRemote && !showingVlogSubmission && !showingTourRunner:
            showingVlogSubmission = true
        case "openPractice" where !showingRemote && !showingVlogSubmission && !showingTourRunner && !showingPractice:
            showingPractice = true
        case "tour", "captureTourStart", "captureTourResume"
            where !showingRemote && !showingVlogSubmission && !showingTourRunner:
            guard tours.session != nil else { return }
            tours.begin()
            showingTourRunner = true
        case "captureTourCancel":
            guard tours.session != nil else { return }
            tours.cancel()
        case "clearTemp":
            guard hasTemp, !clearingTemp, bridge.hasTemporaryFiles else { return }
            clearingTemp = true
            Task { @MainActor in
                _ = bridge.clearExports()
                hasTemp = bridge.hasTemporaryFiles
                clearingTemp = false
            }
        default:
            return
        }
    }

    private static func safeDisplayName(_ value: String) -> String {
        String(value.filter { $0.isLetter || $0.isNumber || " _.-".contains($0) }.prefix(80))
    }

    private static func safeLogTime(_ line: String) -> String? {
        let prefix = String(line.prefix(10))
        let characters = Array(prefix)
        guard characters.count == 10, characters[0] == "[", characters[3] == ":",
              characters[6] == ":", characters[9] == "]",
              [1, 2, 4, 5, 7, 8].allSatisfy({ characters[$0].isNumber }) else { return nil }
        return prefix
    }

    private static func isSafeToolName(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 64 && value.allSatisfy {
            $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-"
        }
    }

    private static func transactionState(_ state: PhoneTransactionState) -> String {
        switch state {
        case .active: "active"
        case .completed: "completed"
        case .failed: "failed"
        case .cancelled: "cancelled"
        case .timeout: "timeout"
        }
    }

    private static let toolSummaries: [[String: String]] = [
        ["name": "media.search", "summary": "Search the photo and video library"],
        ["name": "media.export", "summary": "Export selected media"],
        ["name": "media.clear", "summary": "Clear temporary exports"],
        ["name": "vision.index", "summary": "Analyze the media library"],
        ["name": "tour.start", "summary": "Start a guided Capture Tour"]
    ]

    private static let siriSummaries: [[String: String]] = [
        ["intent": "Run Agent Task", "phrase": "create a vlog with Neox"],
        ["intent": "Run Agent Task", "phrase": "run my agent with Neox"],
        ["intent": "Analyze Media", "phrase": "analyze my media with Neox"],
        ["intent": "Analyze Media", "phrase": "index my photos with Neox"]
    ]
}
