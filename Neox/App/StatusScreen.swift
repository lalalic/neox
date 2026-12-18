import Photos
import SwiftUI

/// Connector tab — phone bridge status and actions. Shows where to connect,
/// what the server is doing, and grants Photos permission once.
struct StatusView: View {
    @EnvironmentObject private var bridge: ServerController
    // Reference sections start collapsed; tap a header to expand.
    @State private var siriExpanded = false
    @State private var requestsExpanded = false
    @State private var showingTourRunner = false
    @State private var showingVlogSubmission = false
    @State private var showingRemote = false
    @State private var showingMasterPairing = false
    @State private var pendingMaster: StagedMasterDestination?
    @State private var hasTemp = false
    @State private var clearingTemp = false
    @StateObject private var tours = CaptureTourStore.shared
    // Bonjour is a *nearby* signal, not the authoritative online status.
    // Test the saved HTTPS address with its existing Keychain credential.
    @EnvironmentObject private var savedMaster: RemoteMCPClient
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var personalCode = PersonalSignInCodePresentation()
    @State private var remoteChecked = false

    var body: some View {
        VStack(spacing: 0) {
            if let transaction = bridge.transaction {
                if transaction.bannerRemaining() != 0 {
                    PhoneTransactionBanner(snapshot: transaction)
                        .overlay(alignment: .topTrailing) {
                            if transaction.state != .active {
                                Button { bridge.dismissReleasedTransaction(id: transaction.id) } label: {
                                    Image(systemName: "xmark.circle.fill").padding(12)
                                }
                                .foregroundStyle(.black)
                                .accessibilityLabel("Dismiss phone work status")
                            }
                        }
                }
                Color.clear.frame(height: 0)
                    .task(id: transaction) {
                        if let remaining = transaction.bannerRemaining() {
                            do { try await Task.sleep(for: .seconds(remaining)) }
                            catch { return }
                            bridge.dismissReleasedTransaction(id: transaction.id)
                        } else {
                            while !Task.isCancelled && bridge.transaction?.id == transaction.id &&
                                    bridge.transaction?.state == .active {
                                bridge.refreshTransaction()
                                do { try await Task.sleep(for: .seconds(1)) }
                                catch { return }
                            }
                        }
                    }
            }

            // Requests: tool list first, then every tool call
            ListView
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

        }
        .background(Color(.systemBackground))
        .sheet(isPresented: $showingTourRunner) { CaptureTourRunnerView(tours: tours) }
        .sheet(isPresented: $showingVlogSubmission) { VlogSubmissionView() }
        .sheet(isPresented: $showingRemote) { RemoteControlView() }
        .sheet(isPresented: $showingMasterPairing) {
            NeoMobileMasterReauthorization(master: savedMaster, onConnected: {
                remoteChecked = true
                showingMasterPairing = false
            })
        }
        .sheet(item: $pendingMaster) { candidate in
            StagedMasterPresentation(destination: candidate) { staged in
                guard pendingMaster?.id == candidate.id, staged.connected,
                      staged.selectedMasterName == candidate.name else { return }
                savedMaster.selectMaster(name: candidate.name,
                    advertisedURL: staged.endpoint, advertisedNodeID: candidate.nodeID)
                bridge.preferredBridge = candidate.name
                remoteChecked = true
                pendingMaster = nil
            }
            .environmentObject(bridge)
        }
        .onDisappear { personalCode.clear() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { personalCode.clear() } }
        .onChange(of: savedMaster.endpoint) { _, _ in personalCode.clear() }
        .onChange(of: savedMaster.selectedMasterName) { _, _ in personalCode.clear() }
        .onChange(of: savedMaster.connected) { _, connected in if !connected { personalCode.clear() } }
        .task {
            while !Task.isCancelled {
                if !clearingTemp { hasTemp = bridge.hasTemporaryFiles }
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    return
                }
            }
        }
        .task(id: "\(bridge.preferredBridge ?? "")|\(showingRemote)|\(showingMasterPairing)|\(pendingMaster != nil)") {
            guard !showingRemote && !showingMasterPairing && pendingMaster == nil else { return }
            while !Task.isCancelled {
                await checkSavedMaster()
                do { try await Task.sleep(for: .seconds(30)) }
                catch { return }
            }
        }
        // No .onAppear ensureRunning() here — NeoxApp's scenePhase(.active)
        // handler already restarts on every foreground. Keeping both would
        // restart twice at launch and log two 'listening' lines.
    }

    static func masterStatus(nearby: Bool, authenticated: Bool,
                             checked: Bool, hasCredential: Bool) -> String {
        if authenticated { return "Online" }
        if checked && hasCredential { return "Connection issue" }
        if nearby && !hasCredential { return "Pair needed" }
        if nearby { return "Nearby" }
        return "Remote"
    }

    private func checkSavedMaster() async {
        guard !showingRemote, !showingMasterPairing, pendingMaster == nil,
              !Task.isCancelled, let preferred = bridge.preferredBridge else { return }
        let advertised = bridge.discoveredBridges.first { $0.name == preferred }
        savedMaster.selectMaster(name: preferred, advertisedURL: advertised?.remoteURL, advertisedNodeID: advertised?.nodeID)
        // Missing credentials are a setup state, not proof that the Mac is offline.
        guard savedMaster.hasCredential && savedMaster.hasConfiguredAddress else {
            remoteChecked = false
            return
        }
        // A legacy server can still serve existing review/chat operations;
        // Desktop always requires the signed identity before sending its login.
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
                // Existing valid canonical Keychain authorization can recover
                // automatically without re-entry of the Master Access Code.
                do {
                    try await savedMaster.verifyCanonicalBackendRoutes()
                    guard ReviewPushCoordinator.shared.syncError == nil else { return }
                    savedMaster.confirmCanonicalMasterRestored()
                } catch {
                    // Keep Reconnect visible. Do not claim Chat/Jobs recovered.
                }
            }
        }
        remoteChecked = true
    }

    private var ListView: some View {
        List {
            Section("Neo Master") {
                if let preferred = bridge.preferredBridge {
                    HStack(spacing: 8) {
                        Button {
                            if savedMaster.connected && !savedMaster.masterNeedsNewAuthorization {
                                showingRemote = true
                            } else {
                                showingMasterPairing = true
                            }
                        } label: {
                            HStack {
                                Image(systemName: "checkmark.circle.fill")
                                Label(preferred, systemImage: "desktopcomputer")
                                Spacer(minLength: 4)
                                Text(Self.masterStatus(nearby: bridge.discoveredBridges.contains { $0.name == preferred },
                                                       authenticated: savedMaster.connected,
                                                       checked: remoteChecked,
                                                       hasCredential: savedMaster.hasCredential))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                } else if bridge.discoveredBridges.isEmpty {
                    Label("Looking for your Mac…", systemImage: "desktopcomputer")
                        .foregroundStyle(.secondary)
                }
                ForEach(bridge.discoveredBridges.filter { $0.name != bridge.preferredBridge }) { entry in
                    HStack {
                        Button {
                            pendingMaster = StagedMasterDestination(entry: entry, mode: .remote)
                        } label: {
                            HStack {
                            Image(systemName: "circle")
                            Label(entry.displayName, systemImage: "desktopcomputer")
                            Spacer()
                            Text("Nearby").font(.caption).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        // The single Master row opens a popup containing 获取.
                    }
                }
            }


            // Most-live information first.
            Section {
                DisclosureGroup("Requests (\(bridge.logLines.count))", isExpanded: $requestsExpanded) {
                    if bridge.logLines.isEmpty {
                        Text("No activity yet.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(bridge.logLines.enumerated().reversed()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 11, weight: .regular, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                }
            }

            Section("Actions") {
                Button { showingVlogSubmission = true } label: {
                    Label("Create Vlog", systemImage: "film.stack")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityIdentifier("connectorCreateVlog")

                Button { personalCode.request(from: savedMaster) } label: {
                    HStack {
                        Label("Get A Sign-In Code", systemImage: "key")
                        Spacer()
                        if personalCode.busy {
                            ProgressView().controlSize(.small)
                        } else if !personalCode.trailing.isEmpty {
                            Text(personalCode.trailing).monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(!savedMaster.canRequestPersonalSignInCode || personalCode.busy)
                .accessibilityIdentifier("connectorGetPersonalSignInCode")

                Button {
                    guard hasTemp && !clearingTemp else { return }
                    clearingTemp = true
                    Task {
                        try? await Task.sleep(for: .milliseconds(100))
                        bridge.clearExports()
                        hasTemp = bridge.hasTemporaryFiles
                        clearingTemp = false
                    }
                } label: {
                    Label("Clear Temp", systemImage:
                          clearingTemp ? "arrow.triangle.2.circlepath" : "trash")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled(!hasTemp || clearingTemp)
                .accessibilityIdentifier("connectorClearTemp")
            }

            CaptureTourCard(tours: tours, showingRunner: $showingTourRunner)

            // Collapsible reference sections, folded by default.
            Section {
                DisclosureGroup("Tools (\(bridge.registeredTools.count))") {
                    ForEach(toolRows, id: \.name) { row in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.name)
                                .font(.system(size: 13, weight: .medium, design: .monospaced))
                            Text(row.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            // Supported App Intents — what Siri/Shortcuts can run, with the
            // phrase for each. Free-form instruction text is edited in the
            // Shortcuts app (App Intents allows no free-form placeholders).
            Section {
                DisclosureGroup("Siri / Shortcuts", isExpanded: $siriExpanded) {
                    ForEach(intentRows) { row in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.intent)
                                .font(.system(size: 13, weight: .medium, design: .monospaced))
                            ForEach(row.phrases, id: \.self) { phrase in
                                Text("“Hey Siri, \(phrase)”")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private struct ToolRow {
        let name: String
        let summary: String
    }

    /// One row per supported App Intent: name + its Siri phrases (mirrors
    /// NeoxShortcuts.appShortcuts — keep in sync).
    private struct IntentRow: Identifiable {
        let id: String
        let intent: String
        let phrases: [String]
    }

    private var intentRows: [IntentRow] {
        [
            IntentRow(id: "run-agent", intent: "Run Agent Task", phrases: [
                "create a vlog with Neox",
                "make a vlog with Neox",
                "run my agent with Neox",
            ]),
            IntentRow(id: "analyze-media", intent: "Analyze Media", phrases: [
                "analyze my media with Neox",
                "index my photos with Neox",
            ]),
        ]
    }

    /// One-line description per registered tool (UI summary, kept in sync
    /// with the tool definitions).
    private var toolRows: [ToolRow] {
        let descriptions: [String: String] = [
            "media.search": "enumerate library; content filters (has_label/has_text/with_people)",
            "media.export": "stage originals at /files/ (720p/1080p transcode)",
            "media.meta": "EXIF + GPS + vision analysis for one asset",
            "media.thumbnail": "JPEG preview served at /files/",
            "vision.classify": "scene classification",
            "vision.ocr": "text recognition",
            "vision.detect_people": "faces + bodies",
            "vision.similarity": "visually similar assets",
            "vision.index": "batch-analyze library into the persistent index",
            "video.sample_frames": "JPEG frames from a video",
            "video.transcribe": "on-device speech → text",
            "media.clear": "delete staged exports",
            "agent.pilot": "remote UI automation of this app",
            "agent.demo": "spotlight/caption/TTS overlays",
            "agent.handoff": "self-test the phone→bridge handoff path",
            "tour.start": "start a guided, human-in-the-loop recording tour",
            "tour.status": "tour progress and accepted shot references",
            "tour.cancel": "cancel the active recording tour",
        ]
        return bridge.registeredTools.map { ToolRow(name: $0, summary: descriptions[$0] ?? "") }
    }

}

private struct PhoneTransactionBanner: View {
    let snapshot: PhoneTransactionSnapshot

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let isActive = snapshot.state == .active
            let now = context.date

            VStack(alignment: .leading, spacing: 6) {
                Label(
                    isActive ? "NeoX phone work active" : terminalTitle,
                    systemImage: isActive ? "iphone.radiowaves.left.and.right" : terminalIcon
                )
                .font(.headline)

                Text(
                    isActive
                        ? "Keep NeoX in the foreground while phone work is active."
                        : terminalMessage
                )
                .font(.subheadline.weight(.semibold))

                Text(snapshot.label)
                    .font(.subheadline)
                    .lineLimit(1)

                if let reason = snapshot.reason {
                    Text(reason)
                        .font(.caption)
                        .lineLimit(2)
                }

                if isActive {
                    Text("Elapsed \(format(now.timeIntervalSince(snapshot.startedAt))) · time left \(format(max(0, snapshot.expiresAt.timeIntervalSince(now))))")
                        .font(.caption.monospacedDigit())
                } else if let endedAt = snapshot.endedAt {
                    Text("Released at \(endedAt.formatted(date: .omitted, time: .shortened))")
                        .font(.caption.monospacedDigit())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .foregroundStyle(.black)
            .background(isActive ? .orange : terminalColor)
        }
    }

    private var terminalTitle: String {
        switch snapshot.state {
        case .completed: "Phone work complete"
        case .failed: "Phone work failed"
        case .cancelled: "Phone work cancelled"
        case .timeout: "Phone work timed out"
        case .active: "NeoX phone work active"
        }
    }

    private var terminalIcon: String {
        switch snapshot.state {
        case .completed: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .cancelled: "minus.circle.fill"
        case .timeout: "clock.badge.exclamationmark"
        case .active: "iphone.radiowaves.left.and.right"
        }
    }

    private var terminalMessage: String {
        switch snapshot.state {
        case .completed:
            "NeoX is released. You can use your phone normally; desktop processing may continue."
        case .failed:
            "NeoX is released after phone work failed. You can use your phone normally; desktop processing status is unchanged."
        case .cancelled:
            "NeoX is released after phone work was cancelled. You can use your phone normally; desktop processing status is unchanged."
        case .timeout:
            "NeoX is released after phone work timed out. You can use your phone normally; desktop processing status is unchanged."
        case .active:
            "Keep NeoX in the foreground while phone work is active."
        }
    }

    private var terminalColor: Color {
        switch snapshot.state {
        case .completed: .green
        case .failed: .red
        case .timeout: .orange
        case .cancelled: .gray
        case .active: .orange
        }
    }

    private func format(_ interval: TimeInterval) -> String {
        Duration.seconds(Int(interval.rounded())).formatted(.time(pattern: .minuteSecond))
    }
}
