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

    static func configurationRequired(hasAddress: Bool, hasAccessCode: Bool, hasMacLogin: Bool) -> Bool {
        !hasAddress || !hasAccessCode || !hasMacLogin
    }

    private var needsConfiguration: Bool {
        Self.configurationRequired(hasAddress: remote.hasConfiguredAddress,
            hasAccessCode: remote.hasCredential,
            hasMacLogin: MacScreenCredentials.load(for: remote.endpoint) != nil)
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
            .task(id: bridge.preferredBridge) {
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
                if needsConfiguration {
                    showSettings = true
                    connectionError = !remote.hasConfiguredAddress ? "Enter this Mac’s secure address." :
                        !remote.hasCredential ? "Enter this Mac’s access code." :
                        "Enter this Mac’s account and password for Screen Sharing."
                } else {
                    showSettings = false
                    await prepareConnection()
                }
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
                connectionAttempt = UUID()
                connectionReady = false
                connecting = false
                desktopViewer.disconnect()
                desktopResources.close()
                Task { await remote.closeTerminal() }
            }
        }
    }

    private func prepareConnection() async {
        guard !Task.isCancelled, !connecting else { return }
        guard !needsConfiguration else {
            connectionReady = false
            showSettings = true
            connectionError = "Enter the access code and Mac sign-in for this Mac, then Save and connect."
            return
        }
        let attempt = UUID()
        connectionAttempt = attempt
        let selected = remote.endpoint
        connecting = true
        connectionError = nil
        let success = await remote.connect()
        guard !Task.isCancelled, connectionAttempt == attempt, remote.endpoint == selected else {
            if connectionAttempt == attempt { connecting = false }
            return
        }
        connecting = false
        connectionReady = success
        if !connectionReady {
            connectionError = remote.error ?? "Could not authenticate to your Mac. Try again or check Settings."
        }
    }

    private func syncSelectedMaster() {
        token = ""
        password = ""
        let selected = bridge.discoveredBridges.first { $0.name == bridge.preferredBridge }
            ?? (bridge.preferredBridge == nil ? bridge.discoveredBridges.first : nil)
        if let selected {
            remote.selectMaster(name: selected.name, advertisedURL: selected.remoteURL)
            // The saved origin, not an unauthenticated Bonjour IP, owns
            // the Desktop bearer and Mac sign-in.
            remote.useLocalEndpoint(ip: nil, port: nil)
            remote.preferPublicForDesktop()
        } else if let preferred = bridge.preferredBridge {
            remote.selectMaster(name: preferred, advertisedURL: nil)
            remote.useLocalEndpoint(ip: nil, port: nil)
            remote.preferPublicForDesktop()
        }
        address = remote.endpoint
        if let saved = MacScreenCredentials.load(for: remote.endpoint) {
            account = saved.username
            password = ""
        } else {
            account = ""
            password = ""
        }
    }

    private var discoveredAddress: String? {
        bridge.discoveredBridges.first { $0.name == bridge.preferredBridge }?.remoteURL
    }

    private func chooseAddress(_ value: String) {
        address = value
        token = ""
        password = ""
        account = MacScreenCredentials.load(for: value)?.username ?? ""
        connectionError = nil
    }

    private var configuration: some View {
        Form {
            Section("Neo Master") {
                Label(remote.selectedMasterName, systemImage: "desktopcomputer")
                Text("Desktop and Commands use this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"))")
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("neoDesktopBuild")
            }
            Section("Connect") {
                SecureField(remote.hasSavedCredential(for: address) ? "Access code saved" : "Access code", text: $token)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Text("The access code is stored on this iPhone.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Mac sign-in") {
                TextField("Mac account", text: $account)
                    .textInputAutocapitalization(.never)
                SecureField(MacScreenCredentials.load(for: address) == nil ? "Mac password" : "Mac password saved", text: $password)
                Text("Leave the password blank to keep the saved one for this secure address.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Button(connecting ? "Connecting…" : "Save and connect") {
                    do {
                        try remote.saveConfiguration(url: address, token: token)
                        if !account.isEmpty && !password.isEmpty {
                            try MacScreenCredentials.save(username: account, password: password,
                                                          for: remote.endpoint)
                        }
                        token = ""
                        password = ""
                        guard !needsConfiguration else {
                            connectionError = "Enter your Mac account and password, then Save and connect."
                            return
                        }
                        connectionError = nil
                        connectionReady = false
                        showSettings = false
                    } catch {
                        connectionError = error.localizedDescription
                    }
                }
                .disabled(connecting)
            }
            Section {
                DisclosureGroup("Connection details", isExpanded: $showAdvanced) {
                    TextField("Secure address", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: address) { _, _ in
                            token = ""
                            password = ""
                            account = MacScreenCredentials.load(for: address)?.username ?? ""
                        }
                    if let discoveredAddress, discoveredAddress != address {
                        Button("Use advertised address: " + discoveredAddress) { chooseAddress(discoveredAddress) }
                    } else if discoveredAddress == nil {
                        Text("This Mac does not advertise a secure remote address. Enable its secure Neo gateway or enter a previously paired address.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !remote.savedMacs.isEmpty {
                        Text("Previously paired addresses")
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(remote.savedMacs) { mac in
                            Button {
                                chooseAddress(mac.url)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(mac.url).font(.footnote)
                                    Text(MacScreenCredentials.load(for: mac.url) == nil ? "Mac sign-in required" : "Saved Mac sign-in")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityIdentifier("neoDesktopSavedAddress-" + mac.name)
                        }
                        Text("Choose an address only if it belongs to this Mac. Existing credentials stay scoped to their original address.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if remote.hasCredential {
                    Button("Forget this Mac", role: .destructive) {
                        Task { await remote.forgetCredential() }
                    }
                }
            }
            if let error = connectionError {
                Text(error).foregroundStyle(.red)
            }
        }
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
