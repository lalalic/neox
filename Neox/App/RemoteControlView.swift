import SwiftUI

/// The master selected on the home screen owns both Desktop and Commands.
struct RemoteControlView: View {
    @EnvironmentObject private var bridge: ServerController
    @EnvironmentObject private var remote: RemoteMCPClient
    @StateObject private var desktopViewer = VNCViewerController()
    @StateObject private var desktopResources = RemoteDesktopResources()
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var address = ""
    @State private var account = ""
    @State private var password = ""
    @State private var command = ""
    @State private var tab = 0
    @State private var showSettings = false
    @State private var showAdvanced = false
    @State private var commandsOpened = false
    // Desktop presentation owns its own lifecycle; only the credential broker
    // and selected Mac are shared with background review/chat synchronization.
    @State private var connectionReady = false
    @State private var connecting = false
    @State private var connectionError: String?
    @State private var connectionAttempt = UUID()
    @State private var pairingInProgress = false
    @State private var pairingVerificationCode = ""
    @State private var pairingTask: Task<Void, Never>?
    var candidateMasterName: String? = nil
    var onAuthenticated: (() -> Void)? = nil

    static func configurationRequired(hasAddress: Bool, hasAccessCode: Bool, hasMacLogin: Bool) -> Bool {
        !hasAddress || !hasAccessCode || !hasMacLogin
    }

    private var needsConfiguration: Bool {
        Self.configurationRequired(hasAddress: remote.hasConfiguredAddress,
            hasAccessCode: remote.hasCredential,
            hasMacLogin: remote.hasSavedDesktopLogin)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                if !connectionReady && !showSettings {
                    VStack(spacing: 14) {
                        if connecting {
                            ProgressView("Connecting to your Mac…")
                        } else {
                            Text("Could not connect to your Mac.")
                            Button("Try again") { Task { await prepareConnection() } }
                            if let error = connectionError {
                                Text(error).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if connectionReady && !showSettings {
                    VStack(spacing: 0) {
                        Picker("Choose view", selection: $tab) {
                        Text("Desktop").tag(0)
                        Text("Commands").tag(1)
                    }
                    .pickerStyle(.segmented).padding()
                        ZStack {
                            VNCViewerView(remote: remote, viewer: desktopViewer,
                                          resources: desktopResources)
                            .id(remote.endpoint)
                            .opacity(tab == 0 ? 1 : 0)
                            .allowsHitTesting(tab == 0 && !showSettings)
                        if commandsOpened {
                            terminal
                                .opacity(tab == 1 ? 1 : 0)
                                .allowsHitTesting(tab == 1 && !showSettings)
                        }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                if showSettings { configuration }
            }
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack(spacing: 12) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Close")
                    Spacer(minLength: 4)
                    Text(remote.selectedMasterName)
                        .accessibilityIdentifier("neoDesktopMasterTitle")
                        .accessibilityValue("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?")")
                        .font(.headline)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        if showSettings {
                            if needsConfiguration {
                                connectionError = "Enter the access code and Mac sign-in for this Mac, then Save and connect."
                            } else {
                                showSettings = false
                            }
                        } else {
                            connectionAttempt = UUID()
                            connecting = false
                            connectionReady = false
                            showSettings = true
                        }
                    } label: {
                        Image(systemName: showSettings ? "checkmark" : "gearshape")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(showSettings ? "Done" : "Settings")
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
                .background(Color(.systemBackground))
            }
            .task(id: tab) {
                guard tab == 1 else { return }
                while !Task.isCancelled && tab == 1 {
                    if remote.isTerminalActive && remote.error == nil {
                        await remote.pollTerminal()
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            .task(id: candidateMasterName ?? bridge.preferredBridge ?? "") {
                connectionAttempt = UUID()
                connectionReady = false
                connecting = false
                connectionError = nil
                desktopViewer.disconnect()
                desktopResources.close()
                commandsOpened = false
                tab = 0
                await remote.closeTerminal()
                guard !Task.isCancelled else { return }
                syncSelectedMaster()
                showSettings = false
                await prepareConnection()
            }
            .onChange(of: showSettings) { _, showing in
                if !showing && !connectionReady && !connecting {
                    Task { await prepareConnection() }
                }
            }
            .onChange(of: tab) { _, newValue in
                if newValue == 1 { commandsOpened = true }
            }
            .onDisappear {
                pairingTask?.cancel()
                pairingTask = nil
                pairingInProgress = false
                connectionAttempt = UUID()
                connectionReady = false
                connecting = false
                desktopViewer.disconnect()
                desktopResources.close()
                Task { await remote.closeTerminal() }
            }
        }
    }

    /// Enrollment is approved on the selected Mac. The long-lived operator
    /// code never crosses Bonjour and is never copied into this field.
    private func beginMacApprovedPairing() {
        guard !pairingInProgress, remote.hasConfiguredAddress else { return }
        pairingInProgress = true
        pairingVerificationCode = ""
        connectionError = nil
        pairingTask = Task { @MainActor in
            defer {
                pairingTask = nil
                pairingInProgress = false
                pairingVerificationCode = ""
            }
            do {
                try await remote.pairWithMacApproval { code in
                    pairingVerificationCode = code
                }
                guard !Task.isCancelled else { return }
                token = ""
                // Desktop sign-in is independent of OAuth pairing. The
                // device is already authorized for Chat/Jobs at this point.
                if remote.connected { onAuthenticated?() }
                if remote.hasSavedDesktopLogin {
                    await prepareConnection()
                } else {
                    connectionError = "Neo Master paired. Mac sign-in is only needed for Desktop."
                }
            } catch is CancellationError {
                // User cancelled. Never claim that the device was approved.
            } catch {
                connectionError = error.localizedDescription
            }
        }
    }

    private func prepareConnection(login: (String, String)? = nil) async {
        guard !Task.isCancelled, !connecting else { return }
        guard remote.hasConfiguredAddress, remote.hasCredential else {
            showSettings = true
            connectionError = remote.hasConfiguredAddress ? "Enter this Mac’s access code." : "This Mac has no secure Neo address."
            return
        }
        let attempt = UUID()
        connectionAttempt = attempt
        let name = remote.selectedMasterName
        connecting = true
        connectionError = nil
        defer { if connectionAttempt == attempt { connecting = false } }
        do {
            try await remote.refreshNodeIdentity()
            guard !Task.isCancelled, connectionAttempt == attempt, remote.selectedMasterName == name else { return }
            address = remote.endpoint
            guard let key = remote.desktopCredentialKey else { throw RemoteError.nodeIdentityMismatch }
            if let login {
                try MacScreenCredentials.save(username: login.0, password: login.1, for: key)
            }
            account = remote.desktopLoginForSettings()?.username ?? ""
            guard MacScreenCredentials.load(for: key) != nil else {
                showSettings = true
                connectionError = "Enter your Mac account and password."
                return
            }
            let selected = remote.endpoint
            let success = await remote.connect()
            guard !Task.isCancelled, connectionAttempt == attempt, remote.endpoint == selected else { return }
            connectionReady = success
            if success {
                showSettings = false
                onAuthenticated?()
            } else { connectionError = remote.error ?? "Could not authenticate to your Mac." }
        } catch {
            guard !Task.isCancelled, connectionAttempt == attempt, remote.selectedMasterName == name else { return }
            address = remote.endpoint
            account = remote.desktopLoginForSettings()?.username ?? ""
            connectionError = error.localizedDescription
            showSettings = true
        }
    }

    private func syncSelectedMaster() {
        token = ""
        password = ""
        let name = candidateMasterName ?? bridge.preferredBridge
        let selected = bridge.discoveredBridges.first { $0.name == name }
            ?? (name == nil ? bridge.discoveredBridges.first : nil)
        if let selected {
            remote.selectMaster(name: selected.name, advertisedURL: selected.remoteURL, advertisedNodeID: selected.nodeID)
            // The saved origin, not an unauthenticated Bonjour IP, owns
            // the Desktop bearer and Mac sign-in.
            remote.useLocalEndpoint(ip: nil, port: nil)
            remote.preferPublicForDesktop()
        } else if let preferred = name {
            remote.selectMaster(name: preferred, advertisedURL: nil)
            remote.useLocalEndpoint(ip: nil, port: nil)
            remote.preferPublicForDesktop()
        }
        address = remote.endpoint
        if let saved = remote.desktopLoginForSettings() {
            account = saved.username
            password = ""
        } else {
            account = ""
            password = ""
        }
    }

    private var configuration: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    SecureField(remote.hasSavedCredential(for: address) ? "Access code saved" : "Access code", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("neoMasterAccessCodeField")
                    Button("获取") { beginMacApprovedPairing() }
                        .disabled(pairingInProgress || !remote.hasConfiguredAddress)
                        .accessibilityLabel("获取 Neo Master 访问授权")
                        .accessibilityIdentifier("neoMasterGetAccessCode")
                }
                if pairingInProgress {
                    HStack(spacing: 10) {
                        ProgressView()
                        VStack(alignment: .leading, spacing: 3) {
                            Text("请在 Neo Master 上点击允许")
                                .font(.subheadline)
                            if !pairingVerificationCode.isEmpty {
                                Text(pairingVerificationCode)
                                    .font(.title2.monospacedDigit().weight(.semibold))
                                    .accessibilityIdentifier("neoMasterPairVerificationCode")
                                Text("确认 Mac 与 iPhone 显示的数字一致，无需输入")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        Button("取消") { pairingTask?.cancel() }
                            .accessibilityIdentifier("neoMasterPairCancel")
                    }
                }
                TextField("Mac account", text: $account)
                    .textInputAutocapitalization(.never)
                SecureField(remote.hasSavedDesktopLogin ? "Mac password saved" : "Mac password", text: $password)
            }
            Section {
                Button(connecting ? "Connecting…" : "Save and connect") {
                    do {
                        try remote.saveConfiguration(url: address, token: token)
                        let login = !account.isEmpty && !password.isEmpty ? (account, password) : nil
                        token = ""
                        password = ""
                        Task { await prepareConnection(login: login) }
                    } catch {
                        connectionError = error.localizedDescription
                    }
                }
                .disabled(connecting)
            }
            if let error = connectionError {
                Text(error).foregroundStyle(.red)
            }
            Section {
                DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                    TextField("Secure address", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: address) { _, _ in
                            token = ""
                            password = ""
                        }
                    if remote.hasCredential && candidateMasterName == nil {
                        Button("Forget this Mac", role: .destructive) {
                            Task { await remote.forgetCredential(); address = remote.endpoint; account = "" }
                        }
                    }
                }
            }
        }
        .disabled(connecting)
    }

    private var terminal: some View {
        VStack(spacing: 8) {
            ScrollView {
                Text(!remote.hasTerminalTool ? "Commands are not available on this Mac." :
                     remote.terminalOutput.isEmpty ?
                     (remote.busy ? "Connecting to your Mac…" : "Ready for commands") :
                     remote.terminalOutput)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.green)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .textSelection(.enabled).padding(12)
            }
            .background(.black)
            .task {
                if !remote.isTerminalActive && remote.hasTerminalTool {
                    await remote.startTerminal()
                }
            }
            HStack {
                Button("Esc") { Task { await remote.sendTerminal("\u{001b}") } }
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                Button("Tab") { Task { await remote.sendTerminal("\t") } }
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                Button("Ctrl-C") { Task { await remote.sendTerminal("\u{0003}") } }
                    .frame(minWidth: 52, minHeight: 44).contentShape(Rectangle())
                Spacer()
            }
            .font(.caption).buttonStyle(.plain)
            .padding(.horizontal, 12)
            HStack {
                TextField("Type a command", text: $command)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(sendCommand)
                Button(action: sendCommand) {
                    Image(systemName: "return")
                }
                .accessibilityLabel("Send command")
                .disabled(!remote.isTerminalActive)
            }
            .textFieldStyle(.roundedBorder)
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            if let error = remote.error {
                Text(error).font(.caption).foregroundStyle(.red)
                Button("Try again") { Task { await remote.startTerminal() } }
                    .disabled(remote.busy)
            }
        }
    }

    private func sendCommand() {
        let value = command
        command = ""
        Task { await remote.sendTerminal(value + "\r") }
    }
}
