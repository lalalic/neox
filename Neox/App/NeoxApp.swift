import AppCopilotKit
import SwiftUI

/// Neo Mobile: Chat, Relay Jobs, Markcut Review Inbox and phone Connector.
@main
struct NeoxApp: App {
    @UIApplicationDelegateAdaptor(MarkcutReviewNotificationDelegate.self) private var reviewNotifications
    @StateObject private var bridge = ServerController.shared
    @StateObject private var savedMaster = RemoteMCPClient.shared
    @StateObject private var reviewPush = ReviewPushCoordinator.shared
    @StateObject private var chatStore = ChatGatewayStore()
    @State private var selectedTab: MobileTab = .chat
    @State private var showingMasterReauthorization = false

    private enum MobileTab: Hashable {
        case chat, jobs, reviews, connector
    }
    @Environment(\.scenePhase) private var scenePhase
    @State private var enteredBackground = false

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 0) {
                topNavigation
                if savedMaster.masterNeedsNewAuthorization {
                    HStack(spacing: 10) {
                        Image(systemName: "lock.shield")
                        Text("Neo Master moved to a new secure address.")
                            .font(.footnote)
                        Spacer(minLength: 0)
                        Button("Pair") { showingMasterReauthorization = true }
                            .font(.footnote.weight(.semibold))
                            .accessibilityIdentifier("neoRetiredMasterReconnect")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color(uiColor: .secondarySystemBackground))
                }
                TabView(selection: $selectedTab) {
                Group {
                    #if NEO_RN_PILOT
                    ReactChatTab(master: savedMaster, isActive: selectedTab == .chat, store: chatStore)
                    #else
                    ChatGatewayView(master: savedMaster, isActive: selectedTab == .chat, store: chatStore)
                    #endif
                }
                    .tabItem { Label("Chat", systemImage: "bubble.left.and.bubble.right") }
                    .tag(MobileTab.chat)
                    .toolbar(.hidden, for: .tabBar)
                RelayJobsView(master: savedMaster, isActive: selectedTab == .jobs)
                    .tabItem { Label("Jobs", systemImage: "list.bullet.rectangle") }
                    .tag(MobileTab.jobs)
                    .toolbar(.hidden, for: .tabBar)
                Group {
                    #if NEO_RN_PILOT
                    ReactReviewTab(
                        requestedPreviewID: reviewPush.tappedRequestID, asTab: true,
                        isPilotActive: selectedTab == .reviews
                    )
                    #else
                    MarkcutReviewInboxView(
                        requestedPreviewID: reviewPush.tappedRequestID, asTab: true,
                        isPilotActive: selectedTab == .reviews
                    )
                    #endif
                }
                    .tabItem { Label("Review Inbox", systemImage: "checkmark.rectangle.stack") }
                    .tag(MobileTab.reviews)
                    .toolbar(.hidden, for: .tabBar)
                Group {
                    #if NEO_RN_PILOT
                    ReactConnectorTab(isActive: selectedTab == .connector)
                    #else
                    StatusView()
                    #endif
                }
                    .tabItem { Label("Connector", systemImage: "cable.connector") }
                    .tag(MobileTab.connector)
                    .toolbar(.hidden, for: .tabBar)
                }
                .toolbar(.hidden, for: .tabBar)
            }
                .environmentObject(savedMaster)
                .environmentObject(bridge)
                // Inject directly on the overlay: environmentObject on the
                // parent doesn't reach .overlay content on all iOS versions
                // and crashes DemoOverlayView's @EnvironmentObject lookup.
                .overlay { DemoOverlayView().environmentObject(bridge.agentKit.demoRuntime) }
                .sheet(isPresented: $showingMasterReauthorization) {
                    NeoMobileMasterReauthorization(master: savedMaster)
                }
                .onReceive(NotificationCenter.default.publisher(for: .markcutReviewNotificationTapped)) { _ in
                    selectedTab = .reviews
                }
                .onReceive(NotificationCenter.default.publisher(for: .neoEscalationNotification)) { notification in
                    if notification.object as? Bool == true { selectedTab = .chat }
                    Task { await chatStore.syncEscalations(from: savedMaster) }
                }
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
                    while !Task.isCancelled {
                        await chatStore.syncEscalations(from: savedMaster)
                        do { try await Task.sleep(for: .seconds(30)) } catch { return }
                    }
                }
                .onChange(of: reviewPush.tappedRequestID, initial: true) { _, id in
                    if id != nil { selectedTab = .reviews }
                }
                .task {
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("-markcut-notification-route-fixture") {
                        reviewPush.notificationTapped("fixture-standalone-preview")
                    }
                    #endif
                }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    switch phase {
                    case .background:
                        enteredBackground = true
                    case .active:
                        bridge.ensureRunning()
                        Task {
                            await ReviewPushCoordinator.shared.retryRegistration()
                            await ReviewPushCoordinator.shared.recoverDeliveredNotifications()
                        }
                        if enteredBackground {
                            enteredBackground = false
                            Task { await bridge.recoverAfterBackgroundIfNeeded() }
                        }
                    case .inactive:
                        break
                    @unknown default:
                        break
                    }
                }
        }
    }

    private var topNavigation: some View {
        HStack(spacing: 4) {
            topButton(.chat, "Chat", "bubble.left.and.bubble.right", "chat")
            topButton(.jobs, "Jobs", "list.bullet.rectangle", "jobs")
            topButton(.reviews, "Review", "checkmark.rectangle.stack", "reviews")
            topButton(.connector, "Connector", "cable.connector", "connector")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .bottom) { Divider() }
    }

    private func topButton(_ destination: MobileTab, _ title: String,
                           _ symbol: String, _ key: String) -> some View {
        let selected = selectedTab == destination
        let color = destination == .connector ? connectorStatusColor :
            (selected ? Color.accentColor : Color.secondary)
        return Button { selectedTab = destination } label: {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                Text(title).font(.system(size: 11, weight: selected ? .semibold : .medium))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(color)
            .frame(maxWidth: .infinity)
            .frame(height: 43)
            .background(selected ? color.opacity(0.10) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(destination == .connector ? connectorStatusLabel : "")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("neoTopTab" + key.capitalized)
        .appCopilotAction(id: "neox.tab." + key, label: title,
                          isVisible: true) { selectedTab = destination }
    }
    private var connectorStatusColor: Color {
        switch bridge.state {
        case .running: .green
        case .failed: .red
        case .starting, .idle: .orange
        }
    }

    private var connectorStatusLabel: String {
        switch bridge.state {
        case .running: "iPhone connector ready"
        case .failed: "iPhone connector failed"
        case .starting: "iPhone connector starting"
        case .idle: "iPhone connector idle"
        }
    }

}

/// One-time first-party hostname retirement: the old OAuth issuer was revoked.
/// Do not silently move credentials between origins. Explicitly re-enroll
/// through the canonical HTTPS host and verify read-only Chat + Jobs access.
struct NeoMobileMasterReauthorization: View {
    @ObservedObject var master: RemoteMCPClient
    var onConnected: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var accessCode = ""
    @State private var isConnecting = false
    @State private var isPairing = false
    @State private var verificationCode: String?
    @State private var showAdvanced = false
    @State private var pairingTask: Task<Void, Never>?
    @State private var pairingGeneration = UUID()
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if master.masterNeedsNewAuthorization {
                        Text("Neo Master now uses my.neo.qili2.com. Its previous address and OAuth authorization were retired.")
                    }
                    Text("Approve this iPhone from Neo.app on your Mac to connect to \(master.selectedMasterName).")
                        .foregroundStyle(.secondary)
                    Button {
                        startPairing()
                    } label: {
                        Label(isPairing ? "等待 Mac 批准…" : "获取",
                              systemImage: isPairing ? "hourglass" : "link")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .disabled(isPairing || isConnecting)
                    .accessibilityIdentifier("neoMobilePairWithMac")
                    if let verificationCode {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Match this number with the prompt on your Mac")
                                .font(.subheadline).foregroundStyle(.secondary)
                            Text(verificationCode)
                                .font(.system(size: 34, weight: .bold, design: .monospaced))
                                .accessibilityLabel("Verification number \(verificationCode)")
                            Label("Waiting for approval on Mac…", systemImage: "hourglass")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        .accessibilityIdentifier("neoMobilePairPending")
                    }
                    if isPairing {
                        Button("Cancel pairing", role: .cancel) { cancelPairing() }
                            .accessibilityIdentifier("neoMobilePairCancel")
                    }
                }
                Section {
                    DisclosureGroup("Advanced: Enter access code manually", isExpanded: $showAdvanced) {
                        Text("Use the Master Access Code shown in Neo.app on your Mac.")
                            .foregroundStyle(.secondary)
                        SecureField("Master Access Code", text: $accessCode)
                            .textContentType(.password)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("neoMasterReauthorizeCode")
                        Button(isConnecting ? "Verifying…" : "Connect with access code") {
                            Task { await reconnectManually() }
                        }
                        .disabled(isConnecting || isPairing || accessCode.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("neoMasterReauthorizeSubmit")
                    }
                }
                Section {
                    if let errorText {
                        Text(errorText).foregroundStyle(.red).font(.footnote)
                            .accessibilityIdentifier("neoMasterReauthorizeError")
                    }
                }
            }
            .navigationTitle(master.selectedMasterName)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { cancelPairing(); dismiss() }.disabled(isConnecting)
                }
            }
            .onDisappear { cancelPairing() }
        }
    }

    private func reconnectManually() async {
        guard !isConnecting else { return }
        isConnecting = true
        errorText = nil
        defer { isConnecting = false }
        let input = accessCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.count >= 32 else {
            errorText = "Enter your Neo Master Access Code."; return
        }
        do {
            try master.saveConfiguration(url: master.endpoint, token: input)
            let connected = await master.connect()
            guard connected else { throw RemoteError.missingCredential }
            if master.masterNeedsNewAuthorization { try await master.verifyCanonicalBackendRoutes() }
            if onConnected == nil {
                await ReviewPushCoordinator.shared.syncPending()
                guard ReviewPushCoordinator.shared.syncError == nil else { throw GatewayRESTError.invalidResponse }
            }
            master.confirmCanonicalMasterRestored()
            onConnected?()
            accessCode = ""
            dismiss()
        } catch {
            errorText = "Could not verify Neo Master. Check the access code and try again."
        }
    }

    private func startPairing() {
        guard !isPairing, !isConnecting else { return }
        isPairing = true
        let attempt = UUID()
        pairingGeneration = attempt
        verificationCode = nil
        errorText = nil
        let task = Task { @MainActor in
            defer {
                if pairingGeneration == attempt {
                    isPairing = false
                    pairingTask = nil
                }
            }
            do {
                try await master.pairWithMacApproval { code in
                    if pairingGeneration == attempt { verificationCode = code }
                }
                guard !Task.isCancelled, pairingGeneration == attempt else { return }
                // Authenticated MCP and canonical Chat/Jobs are already verified
                // inside RemoteMCPClient. Review sync is independent and must
                // not turn successful pairing into another code-entry request.
                if onConnected == nil {
                    await ReviewPushCoordinator.shared.retryRegistration()
                    await ReviewPushCoordinator.shared.syncPending()
                }
                guard !Task.isCancelled, pairingGeneration == attempt else { return }
                onConnected?()
                verificationCode = nil
                accessCode = ""
                dismiss()
            } catch is CancellationError {
                if pairingGeneration == attempt { verificationCode = nil }
            } catch {
                if pairingGeneration == attempt {
                    verificationCode = nil
                    errorText = error.localizedDescription
                }
            }
        }
        pairingTask = task
    }

    private func cancelPairing() {
        pairingGeneration = UUID()
        pairingTask?.cancel()
        pairingTask = nil
        isPairing = false
        verificationCode = nil
    }
}
