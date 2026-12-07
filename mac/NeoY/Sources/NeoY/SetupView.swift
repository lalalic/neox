import Foundation
import AppKit
import SwiftUI

@MainActor
final class NeoYSetupModel: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case workspace = "Workspace"
        case connections = "MCP"
        case features = "Features"
        case deployment = "Deployment"
        var id: String { rawValue }
    }

    enum RemoteMode: String, CaseIterable, Identifiable {
        case temporary, ownDomain
        var id: String { rawValue }
    }

    @Published var tab: Tab = .connections
    @Published var neoRootDraft = (try? NeoWorkspaceConfiguration.load().neoRoot)
        ?? NeoWorkspaceConfiguration.defaultNeoRoot.path
    @Published private(set) var appliedNeoRoot = (try? NeoWorkspaceConfiguration.load().neoRoot)
        ?? NeoWorkspaceConfiguration.defaultNeoRoot.path
    @Published private(set) var validatedNeoRoot: String?
    @Published var neoRootValidation = ""
    @Published var portText = String(NeoYDeploymentSettings.defaultPort)
    @Published var remoteEnabled = false
    @Published var remoteMode: RemoteMode = .temporary
    @Published private(set) var appliedRemoteMode: RemoteMode = .temporary
    @Published var publicHostname = ""
    @Published var remoteTools: Set<String> = []
    @Published private(set) var remoteToolOptions: [String] = []
    @Published var remoteProviders: Set<String> = []
    @Published private(set) var featureRecords: [NeoYFeatureRecord] = []
    @Published private(set) var nativeEnabledTools: Set<String> = []
    @Published private(set) var disabledDiscoveredTools: Set<String> = []
    @Published private(set) var discoveredMCPTools: [String] = []
    @Published private(set) var mcpToolDiscoveryError: String?
    private var discoveredToolSkills: [String: Set<String>] = [:]
    @Published private(set) var remoteProviderOptions: [String] = []
    @Published private(set) var oauthClientID = ""
    @Published private(set) var oauthToken = ""
    @Published var result = ""
    @Published var coreRuntimeStatus = NeoYManagedRustCoreRuntime.active()?.deletingLastPathComponent().lastPathComponent ?? "bootstrap Core (not installed)"
    @Published var neoCLIReport = "Checking Neo CLI…"
    @Published var toolkitUninstallable = false
    @Published var toolkitInstalled = false
    @Published var toolkitEnabled = NeoCLISetup.wantsProjectsToolkit()
    @Published var autoUpdateSkills = UserDefaults.standard.bool(forKey: NeoCLISetup.autoUpdateSkillsKey)
    @Published var autoUpdateProjects = UserDefaults.standard.bool(forKey: NeoCLISetup.autoUpdateProjectsKey)
    @Published var autoUpdateToolkit = UserDefaults.standard.bool(forKey: NeoCLISetup.autoUpdateToolkitKey)
    @Published var globalSkills = NeoCLISetup.globalSkills()
    @Published var optionalSkills: Set<String> = []
    @Published private(set) var projectNames: [String] = []
    @Published private(set) var enabledProjects: Set<String> = []
    @Published private(set) var projectStatuses: [String: String] = [:]
    @Published private(set) var projectAgentSetupNames: Set<String> = []
    @Published private(set) var clusterNodes: [NeoYNodeConfiguration] = []
    @Published var newNodeName = ""
    @Published var newNodeURL = ""
    @Published var newNodeToken = ""
    @Published var isBusy = false
    @Published private(set) var permissions: [NeoYPermissionStatus] = []

    init() {
        reload()
        Task {
            await refreshPermissions()
            await refreshFeatures()
            refreshNativeTools()
            await refreshMCPTools()
            refreshProjects()
            refreshClusterNodes()
            refreshNeoCLI()
        }
    }

    func refreshCoreRuntime() {
        coreRuntimeStatus = NeoYManagedRustCoreRuntime.active()?.deletingLastPathComponent().lastPathComponent ?? "bootstrap Core (not installed)"
    }


    var environmentNeoRootOverride: String? {
        ProcessInfo.processInfo.environment["NEO_ROOT"]
    }

    var canApplyNeoRoot: Bool {
        guard let validatedNeoRoot,
              let current = try? NeoWorkspaceConfiguration.validate(neoRootDraft) else { return false }
        return current == validatedNeoRoot
    }

    func chooseNeoRoot() {
        let panel = NSOpenPanel()
        panel.title = "Choose NEO_ROOT"
        panel.message = "Projects are independent Git repositories directly beneath this directory."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: neoRootDraft, isDirectory: true)
        if panel.runModal() == .OK, let url = panel.url {
            neoRootDraft = url.path
            invalidateNeoRootValidation()
        }
    }

    func invalidateNeoRootValidation() {
        validatedNeoRoot = nil
        neoRootValidation = ""
    }

    func validateNeoRoot() {
        do {
            let valid = try NeoWorkspaceConfiguration.validate(neoRootDraft)
            validatedNeoRoot = valid
            neoRootValidation = "Valid Neo Projects root."
        } catch {
            validatedNeoRoot = nil
            neoRootValidation = error.localizedDescription
        }
    }

    func applyNeoRoot() {
        do {
            let saved = try NeoWorkspaceConfiguration.save(neoRoot: neoRootDraft)
            appliedNeoRoot = saved.neoRoot
            neoRootDraft = saved.neoRoot
            validatedNeoRoot = saved.neoRoot
            neoRootValidation = "Applied and verified; project files were not moved."
            refreshProjects()
        } catch {
            neoRootValidation = "Not applied: \(error.localizedDescription)"
        }
    }

    func checkCoreUpdates() {
        guard !isBusy else { return }
        isBusy = true
        Task.detached { [weak self] in
            let message: String
            do {
                let version = try NeoYManagedRustCoreRuntime.reconcileStartup()
                message = "Signed Rust Core is healthy (version \(version))."
                await MainActor.run {
                    NotificationCenter.default.post(name: Notification.Name("neoYCoreRuntimeChanged"), object: nil)
                }
            } catch {
                message = "Rust Core recovery check failed: \(error.localizedDescription)"
            }
            await MainActor.run {
                self?.coreRuntimeStatus = message
                self?.isBusy = false
            }
        }
    }

    func refreshNeoCLI() {
        Task.detached { [weak self] in
            let report = NeoCLISetup.report()
            let canUninstall = NeoCLISetup.managedToolkitInstalled()
            let installed = NeoCLISetup.cliPath() != nil
            let skills = NeoCLISetup.allInstalledGlobalSkills()
            await MainActor.run {
                self?.neoCLIReport = report
                self?.toolkitUninstallable = canUninstall
                self?.toolkitInstalled = installed
                self?.optionalSkills = skills
            }
        }
    }

    func refreshProjects() {
        Task.detached { [weak self] in
            let names = NeoCLISetup.projectNames()
            let statuses = Dictionary(uniqueKeysWithValues: names.compactMap { name -> (String, String)? in
                NeoCLISetup.projectLifecycleStatus(name).map { (name, $0) }
            })
            let agentSetupNames = Set(names.filter { NeoCLISetup.projectSetupBootstrap($0) != nil })
            await MainActor.run {
                self?.projectNames = names
                self?.enabledProjects = NeoCLISetup.enabledProjects(discovered: names)
                self?.projectAgentSetupNames = agentSetupNames
                self?.projectStatuses = statuses
            }
        }
    }

    func setProjectEnabled(_ name: String, enabled: Bool) {
        NeoCLISetup.setProjectEnabled(name, enabled: enabled, discovered: projectNames)
        enabledProjects = NeoCLISetup.enabledProjects(discovered: projectNames)
        result = "\(name) \(enabled ? "enabled" : "disabled") in Neo Project Toolkit. Service state unchanged."
    }

    func projectSetupAgent(_ name: String) {
        do {
            _ = try NeoCLISetup.projectSetupAgent(name)
            result = "Opened ChatGPT setup for \(name) in Chrome. Send the prepared prompt to begin."
        } catch {
            result = "Could not open setup agent: \(error.localizedDescription)"
        }
    }

    func projectCommand(_ command: String, name: String) {
        guard !isBusy else { return }
        if command == "uninstall" {
            let alert = NSAlert()
            alert.messageText = "Uninstall \(name)?"
            alert.informativeText = "The project service will be removed. Your media and runs are preserved."
            alert.addButton(withTitle: "Uninstall")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        isBusy = true
        Task.detached { [weak self] in
            let message: String
            do {
                message = try command == "update"
                    ? NeoCLISetup.updateProject(name)
                    : NeoCLISetup.projectLifecycle(name, command: command)
            }
            catch { message = error.localizedDescription }
            await MainActor.run {
                self?.result = "\(name) \(command): \(message)"
                self?.isBusy = false
                self?.refreshProjects()
            }
        }
    }

    func refreshClusterNodes() {
        Task {
            let localURL = NeoYDeploymentSettingsStore.load().localMCPURL
            clusterNodes = await NeoYNodeStore().list().filter { !$0.url.hasPrefix(localURL) }
        }
    }

    func addClusterNode() {
        guard !isBusy else { return }
        let name = newNodeName.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = newNodeURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil,
              let parsed = URLComponents(string: url),
              ["http", "https"].contains(parsed.scheme?.lowercased() ?? ""),
              let host = parsed.host, !host.isEmpty,
              !clusterNodes.contains(where: { $0.name == name }),
              url != NeoYDeploymentSettingsStore.load().localMCPURL else {
            result = "Enter a unique node name and a valid remote MCP URL."
            return
        }
        isBusy = true
        let token = newNodeToken.isEmpty ? nil : newNodeToken
        Task {
            do {
                try await NeoYNodeService().pairNode(name: name, url: url, token: token)
                newNodeName = ""
                newNodeURL = ""
                newNodeToken = ""
                refreshClusterNodes()
                result = "Node \(name) added."
            } catch { result = "Node not added: \(error.localizedDescription)" }
            isBusy = false
        }
    }

    func removeClusterNode(_ name: String) {
        guard !isBusy, clusterNodes.contains(where: { $0.name == name }) else { return }
        let alert = NSAlert()
        alert.messageText = "Remove node \(name)?"
        alert.informativeText = "Remove this node from Neo's trusted cluster list. The remote machine and its services are unchanged."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        isBusy = true
        Task {
            do {
                try await NeoYNodeStore().remove(name)
                refreshClusterNodes()
                result = "Node \(name) removed."
            } catch { result = "Node not removed: \(error.localizedDescription)" }
            isBusy = false
        }
    }

    func refreshMCPTools() async {
        let urlString = NeoYDeploymentSettingsStore.load().localMCPURL
        guard let url = URL(string: urlString) else {
            mcpToolDiscoveryError = "Invalid local MCP endpoint"
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = #"{"jsonrpc":"2.0","id":"feature-tools","method":"tools/list","params":{}}"#.data(using: .utf8)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                mcpToolDiscoveryError = "MCP tool discovery returned an HTTP error"
                return
            }
            guard let rpc = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let result = rpc["result"] as? [String: Any],
                  let tools = result["tools"] as? [[String: Any]] else {
                mcpToolDiscoveryError = "MCP tool discovery returned an invalid response"
                return
            }
            discoveredMCPTools = tools.compactMap { $0["name"] as? String }.sorted()
            var declarations: [String: Set<String>] = [:]
            for tool in tools {
                guard let name = tool["name"] as? String else { continue }
                declarations[name, default: []].formUnion(NeoCLISetup.advertisedSkills(from: tool))
            }
            discoveredToolSkills = declarations
            mcpToolDiscoveryError = nil
        } catch {
            mcpToolDiscoveryError = "Tool discovery failed: \(error.localizedDescription)"
        }
    }

    var visibleMCPFeatureTools: [String] {
        NeoYRemoteToolCatalog.visibleFeatureTools(
            discovered: Set(discoveredMCPTools), disabled: disabledDiscoveredTools)
    }

    func refreshNativeTools() {
        let store = NeoYFileControlPlaneStore(directory: NeoYPaths.supportDirectory)
        guard let configuration = try? store.loadOrCreate().document.configuration else { return }
        disabledDiscoveredTools = configuration.capabilities.disabledTools
        if disabledDiscoveredTools.remove("voice.session") != nil {
            disabledDiscoveredTools.insert("voice.reply")
        }
        nativeEnabledTools = Set(NeoYRemoteToolCatalog.nativeOptionalTools.compactMap { tool, capability in
            configuration.capabilities.isEnabled(capability) ? tool : nil
        })
    }

    func setNativeTool(_ tool: String, enabled: Bool) {
        guard !isBusy, let capability = NeoYRemoteToolCatalog.nativeOptionalTools[tool] else { return }
        isBusy = true
        Task {
            do {
                let control = NeoYControlPlaneService(
                    store: NeoYFileControlPlaneStore(directory: NeoYPaths.supportDirectory))
                _ = try await control.setCapability(capability, enabled: enabled)
                NotificationCenter.default.post(name: .neoYFeaturesChanged, object: nil)
                result = "\(tool) \(enabled ? "enabled" : "disabled")."
            } catch { result = error.localizedDescription }
            refreshNativeTools()
            refreshRemoteToolOptions()
            await refreshMCPTools()
            isBusy = false
        }
    }

    func setDiscoveredTool(_ name: String, enabled: Bool) {
        guard !isBusy else { return }
        let required = NeoCLISetup.requiredSkills(
            forTool: name, advertised: discoveredToolSkills[name] ?? [])
        isBusy = true
        Task {
            do {
                if enabled && !required.isEmpty {
                    _ = try await Task.detached(priority: .utility) {
                        try NeoCLISetup.ensureToolSkills(required)
                    }.value
                    refreshNeoCLI()
                }
                let control = NeoYControlPlaneService(
                    store: NeoYFileControlPlaneStore(directory: NeoYPaths.supportDirectory))
                _ = try await control.setToolEnabled(name, enabled: enabled)
                NotificationCenter.default.post(name: .neoYFeaturesChanged, object: nil)
                result = "\(name) \(enabled ? "enabled" : "disabled")."
            } catch { result = error.localizedDescription }
            refreshNativeTools()
            await refreshMCPTools()
            isBusy = false
        }
    }

    func setToolkitEnabled(_ enabled: Bool) {
        guard !isBusy else { return }
        toolkitEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: NeoCLISetup.toolkitPreferenceKey)
        if enabled && !toolkitInstalled { setupNeoCLI() }
    }

    func setAutoUpdateSkills(_ enabled: Bool) {
        autoUpdateSkills = enabled
        UserDefaults.standard.set(enabled, forKey: NeoCLISetup.autoUpdateSkillsKey)
    }

    func setAutoUpdateToolkit(_ enabled: Bool) {
        autoUpdateToolkit = enabled
        UserDefaults.standard.set(enabled, forKey: NeoCLISetup.autoUpdateToolkitKey)
    }

    func setAutoUpdateProjects(_ enabled: Bool) {
        autoUpdateProjects = enabled
        UserDefaults.standard.set(enabled, forKey: NeoCLISetup.autoUpdateProjectsKey)
    }

    func installOptionalSkill(_ name: String) {
        guard !isBusy, NeoCLISetup.optionalSkillSources[name] != nil else { return }
        isBusy = true
        Task.detached { [weak self] in
            let message: String
            do {
                let status = try NeoCLISetup.ensureToolSkills([name])
                NeoCLISetup.setOptionalSkillDesired(name, enabled: true)
                message = "\(status). Use Setup with Agent if login or permissions are required."
            } catch { message = "Installation failed: \(error.localizedDescription)" }
            await MainActor.run {
                self?.result = message
                self?.refreshNeoCLI()
                self?.isBusy = false
            }
        }
    }

    func removeOptionalSkill(_ name: String) {
        guard !isBusy, optionalSkills.contains(name) else { return }
        let alert = NSAlert()
        alert.messageText = "Uninstall \(name)?"
        alert.informativeText = "This removes the global Skill from agent installations. Project files are unchanged."
        alert.addButton(withTitle: "Uninstall")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        isBusy = true
        Task.detached { [weak self] in
            let message: String
            do {
                try NeoCLISetup.removeOptionalSkill(name)
                NeoCLISetup.setOptionalSkillDesired(name, enabled: false)
                message = "Uninstalled \(name)."
            } catch { message = "Uninstall failed: \(error.localizedDescription)" }
            await MainActor.run {
                self?.result = message
                self?.refreshNeoCLI()
                self?.isBusy = false
            }
        }
    }

    func updateOptionalSkill(_ name: String) {
        guard !isBusy, optionalSkills.contains(name) else { return }
        isBusy = true
        Task.detached { [weak self] in
            let message: String
            do {
                try NeoCLISetup.updateOptionalSkill(name)
                message = "Updated \(name)."
            } catch { message = "Update failed: \(error.localizedDescription)" }
            await MainActor.run {
                self?.result = message
                self?.refreshNeoCLI()
                self?.isBusy = false
            }
        }
    }

    func setupOptionalSkill(_ name: String) {
        do {
            try NeoCLISetup.setupOptionalSkill(name)
            result = "Opened interactive setup for \(name). Verify the real workflow before marking it ready."
        } catch {
            result = "Could not open \(name) setup: \(error.localizedDescription)"
        }
    }

    func setupNeoCLI(update: Bool = false) {
        isBusy = true
        Task.detached { [weak self] in
            let message: String
            if update {
                do { message = try NeoCLISetup.updateManagedToolkit() }
                catch { message = "Neo CLI update failed: \(error.localizedDescription)" }
            } else {
                message = NeoCLISetup.setup()
            }
            await MainActor.run {
                self?.result = message
                self?.refreshNeoCLI()
                self?.refreshProjects()
                self?.isBusy = false
            }
        }
    }

    func uninstallNeoToolkit() {
        guard !isBusy, toolkitUninstallable else { return }
        let alert = NSAlert()
        alert.messageText = "Uninstall Neo Project Toolkit?"
        alert.informativeText = "Remove the legacy @lalalic/neo npm Project Toolkit only. The required native Rust Neo Harness, developer links, and mandatory Neo Skills are preserved."
        alert.addButton(withTitle: "Uninstall")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        isBusy = true
        Task.detached { [weak self] in
            let message: String
            do { message = try NeoCLISetup.uninstallManagedToolkit() }
            catch { message = "Uninstall failed: \(error.localizedDescription)" }
            await MainActor.run {
                self?.result = message
                self?.refreshNeoCLI()
                self?.refreshProjects()
                self?.isBusy = false
            }
        }
    }

    func reload() {
        let value = NeoYDeploymentSettingsStore.load()
        portText = String(value.mcpPort)
        remoteEnabled = value.tunnelMode != .off
        let preferred = value.preferredTunnelMode ?? value.tunnelMode
        remoteMode = preferred == .named ? .ownDomain : .temporary
        appliedRemoteMode = remoteMode
        publicHostname = value.publicHostname
        remoteTools = value.enabledRemoteTools
        refreshRemoteToolOptions()
        remoteProviders = value.enabledRemoteProviders
        let credentials = NeoYMCPPluginCredentials.current()
        oauthClientID = credentials.clientID
        oauthToken = credentials.token
    }

    var localMCPURL: String {
        "http://127.0.0.1:\(portText)/mcp"
    }

    var remoteMCPURL: String {
        let value = NeoYDeploymentSettingsStore.load()
        return value.publicMCPURL ?? "Not connected"
    }

    func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    func applyPort() {
        guard let port = UInt16(portText), port > 0 else {
            result = "Port must be 1–65535."
            reload()
            return
        }
        do {
            var value = NeoYDeploymentSettingsStore.load()
            guard value.mcpPort != port else { return }
            value.mcpPort = port
            try NeoYDeploymentSettingsStore.save(value)
            NotificationCenter.default.post(name: .neoYDeploymentSettingsChanged, object: nil)
            result = "MCP port changed to \(port)."
        } catch {
            result = error.localizedDescription
        }
    }

    func setRemoteEnabled(_ enabled: Bool) {
        do {
            let current = NeoYDeploymentSettingsStore.load()
            let value = try current.settingRemoteEnabled(enabled)
            try NeoYDeploymentSettingsStore.save(value)
            remoteEnabled = enabled
            NotificationCenter.default.post(name: .neoYDeploymentSettingsChanged, object: nil)
            result = enabled ? "Remote access is starting." : "Remote access stopped."
        } catch {
            result = error.localizedDescription
        }
    }

    func setRemoteMode(_ mode: RemoteMode) {
        remoteMode = mode
        // A selected mode is a draft. Only Apply changes the live tunnel.
    }

    var hasPendingRemoteAddress: Bool {
        if remoteMode != appliedRemoteMode { return true }
        guard remoteMode == .ownDomain else { return false }
        return publicHostname.trimmingCharacters(in: .whitespacesAndNewlines)
            != NeoYDeploymentSettingsStore.load().publicHostname
    }

    func applyRemoteMode() {
        do {
            let mode: NeoYTunnelMode = remoteMode == .ownDomain ? .named : .quick
            let value = try NeoYDeploymentSettingsStore.load()
                .applyingRemoteAddress(mode, hostname: publicHostname, enabled: remoteEnabled)
            try NeoYDeploymentSettingsStore.save(value)
            appliedRemoteMode = remoteMode
            if remoteEnabled { NotificationCenter.default.post(name: .neoYDeploymentSettingsChanged, object: nil) }
            result = remoteEnabled ? "Remote configuration applied; connection is updating." : "Remote mode saved; enable remote MCP to connect."
        } catch { result = error.localizedDescription }
    }

    func signInCloudflare() {
        guard !isBusy else { return }
        isBusy = true
        result = "Complete the Cloudflare sign-in in your browser. Your domain must be in your Cloudflare account."
        Task {
            do {
                try await NeoYCloudflaredDependency.signIn()
                result = "Cloudflare account connected. Enter your hostname and click Apply."
                NotificationCenter.default.post(name: .neoYDeploymentSettingsChanged, object: nil)
            } catch { result = error.localizedDescription }
            isBusy = false
        }
    }

    func applyHostname() {
        remoteMode = .ownDomain
        applyRemoteMode()
    }

    func setRemoteTool(_ tool: String, enabled: Bool) {
        if enabled { remoteTools.insert(tool) }
        else { remoteTools.remove(tool) }
        persistRemoteSettings(restartServer: true)
    }

    func setAllRemoteTools(_ enabled: Bool) {
        remoteTools = enabled ? Set(remoteToolOptions) : []
        remoteProviders = enabled ? Set(remoteProviderOptions) : []
        persistRemoteSettings(restartServer: true)
    }

    private func refreshRemoteToolOptions() {
        let controlPlaneURL = NeoYPaths.supportDirectory.appendingPathComponent("control-plane.json")
        let configuration = (try? Data(contentsOf: controlPlaneURL))
            .flatMap { try? JSONDecoder().decode(NeoYControlPlaneDocument.self, from: $0).configuration }
            ?? NeoYControlPlaneConfiguration()
        remoteToolOptions = NeoYRemoteToolCatalog.availableToolNames(configuration: configuration)
        remoteTools = remoteTools.intersection(Set(remoteToolOptions))
    }

    func setRemoteProvider(_ provider: String, enabled: Bool) {
        if enabled { remoteProviders.insert(provider) }
        else { remoteProviders.remove(provider) }
        persistRemoteSettings(restartServer: true)
    }

    func refreshFeatures() async {
        featureRecords = await NeoYFeatureManager.shared.records()
        var providers = Set(featureRecords.filter { $0.enabled }.compactMap(\.provider))
        let controlPlaneURL = NeoYPaths.supportDirectory.appendingPathComponent("control-plane.json")
        if let data = try? Data(contentsOf: controlPlaneURL),
           let document = try? JSONDecoder().decode(NeoYControlPlaneDocument.self, from: data) {
            providers.formUnion(document.configuration.mcpServers.filter(\.isEnabled).map(\.name))
        }
        remoteProviderOptions = providers.sorted()
    }

    func featureRecord(_ id: String) -> NeoYFeatureRecord? {
        featureRecords.first { $0.id == id }
    }

    func setFeature(_ item: NeoYFeatureCatalogItem, enabled: Bool) {
        Task {
            isBusy = true
            defer { isBusy = false }
            do {
                _ = try await NeoYFeatureManager.shared.setEnabled(item, enabled: enabled)
                await refreshFeatures()
                result = enabled ? "\(item.name) installed and setup started." : "\(item.name) disabled."
            } catch {
                await refreshFeatures()
                result = error.localizedDescription
            }
        }
    }

    func startFeatureSetup(_ item: NeoYFeatureCatalogItem) {
        Task {
            isBusy = true
            defer { isBusy = false }
            do {
                try await NeoYFeatureManager.shared.startSetup(id: item.id)
                await refreshFeatures()
                result = "Opened \(item.name) setup in Chrome. Send the prepared ChatGPT prompt to begin."
            } catch {
                result = error.localizedDescription
            }
        }
    }

    func uninstallFeature(_ item: NeoYFeatureCatalogItem) {
        Task {
            isBusy = true
            defer { isBusy = false }
            do {
                let provider = featureRecord(item.id)?.provider
                try await NeoYFeatureManager.shared.uninstall(item)
                if let provider { remoteProviders.remove(provider) }
                persistRemoteSettings(restartServer: true)
                await refreshFeatures()
                result = "Uninstalled \(item.name)."
            } catch { result = error.localizedDescription }
        }
    }

    func revokeToken() {
        oauthToken = NeoYCoreAuth.rotateToken()
        NotificationCenter.default.post(name: .neoYDeploymentSettingsChanged, object: nil)
        result = "Previous token revoked. New token issued."
    }

    /// The menu and Setup button use the same user-visible consent gate.
    /// Run the local readiness check *first*, without enabling remote access;
    /// the Setup model reports the result of the actual Neo MCP tool probe.
    func connectAI(platform: NeoAIPlatform? = nil) {
        guard !isBusy else { return }
        isBusy = true
        result = "Checking local Neo, WebHelm, NATS and Relay before connecting…"
        Task.detached { [weak self] in
            let message: String
            do {
                try await NeoConnectAI.waitUntilReady(for: platform)
                let approved = try await MainActor.run { [weak self] () throws -> Bool in
                    guard let self else { return false }
                    return try self.approveRemoteConnectionIfNeeded(platform: platform)
                }
                if approved {
                    message = try await NeoConnectAI.run(platform: platform)
                } else {
                    message = "Neo connection cancelled. Remote access was not changed."
                }
            } catch { message = error.localizedDescription }
            await MainActor.run {
                self?.result = message
                self?.isBusy = false
                self?.reload()
            }
        }
    }

    private func approveRemoteConnectionIfNeeded(platform: NeoAIPlatform?) throws -> Bool {
        let current = NeoYDeploymentSettingsStore.load()
        let missing = NeoConnectAI.requiredRemoteTools.subtracting(current.enabledRemoteTools)
        guard current.tunnelMode == .off || !missing.isEmpty else { return true }
        let alert = NSAlert()
        let destination = platform?.title ?? "your AI"
        alert.messageText = "Connect Neo to \(destination)?"
        alert.informativeText = "Neo will enable its authenticated Remote MCP tunnel and permit status, shell, and file tools. Shell access can execute commands on this Mac. Review the provider's sign-in and OAuth consent yourself."
        alert.addButton(withTitle: "Enable and connect")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        let enabled = try current.settingRemoteEnabled(true)
            .settingRemoteExposure(tools: current.enabledRemoteTools.union(NeoConnectAI.requiredRemoteTools),
                                   providers: current.enabledRemoteProviders)
        try NeoYDeploymentSettingsStore.save(enabled)
        reload()
        NotificationCenter.default.post(name: .neoYDeploymentSettingsChanged, object: nil)
        return true
    }

    func testLocal() {
        Task { await probe(localMCPURL, token: nil) }
    }

    func testRemote() {
        guard remoteMCPURL.hasPrefix("https://") else {
            result = "Remote MCP is not connected."
            return
        }
        Task { await probe(remoteMCPURL, token: oauthToken) }
    }

    func refreshPermissions() async {
        permissions = await NeoYPermissionService.snapshot()
    }

    func openPermission(_ kind: NeoYPermissionKind) {
        if NeoYPermissionService.open(kind) {
            result = "Opened System Settings for \(kind.title). Return to Neo and click Refresh after changing access."
        } else {
            result = "Could not open System Settings for \(kind.title)."
        }
    }

    private func persistRemoteSettings(restartServer: Bool = false) {
        do {
            let value = NeoYDeploymentSettingsStore.load()
                .settingRemoteExposure(tools: remoteTools, providers: remoteProviders)
            try NeoYDeploymentSettingsStore.save(value)
            if restartServer {
                NotificationCenter.default.post(name: .neoYDeploymentSettingsChanged, object: nil)
            }
        } catch {
            result = error.localizedDescription
        }
    }

    private func probe(_ urlString: String, token: String?) async {
        isBusy = true
        defer { isBusy = false }
        guard let url = URL(string: urlString) else {
            result = "Invalid MCP URL."
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = #"{"jsonrpc":"2.0","id":"setup-test","method":"tools/list","params":{}}"#.data(using: .utf8)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200,
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let rpc = object["result"] as? [String: Any],
               let tools = rpc["tools"] as? [[String: Any]] {
                result = "Connected. \(tools.count) tools available."
            } else {
                result = "MCP returned HTTP \(status)."
            }
        } catch {
            result = "Connection failed: \(error.localizedDescription)"
        }
    }

}

/// Minimal Big Sur setup: use native Neo's existing settings model and
/// disable only the newer setup features that require macOS 12–14 SwiftUI.
struct NeoYLegacySetupView: View {
    @ObservedObject var model: NeoYSetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Neo Setup (macOS 11)").font(.title2)
            Text("Local MCP: \(model.localMCPURL)")
            HStack {
                Button("Test Local MCP") { model.testLocal() }
                Button("Copy OAuth Token") { model.copy(model.oauthToken) }
                Button("Copy OAuth Client ID") { model.copy(model.oauthClientID) }
            }
            Divider()
            Toggle("Enable Remote MCP", isOn: Binding(
                get: { model.remoteEnabled },
                set: { model.setRemoteEnabled($0) }
            ))
            HStack {
                Button("Temporary Tunnel (no account)") {
                    model.setRemoteMode(.temporary)
                    model.applyRemoteMode()
                }
                Button("Own Domain") { model.setRemoteMode(.ownDomain) }
            }
            if model.remoteMode == .ownDomain {
                TextField("mcp.example.com", text: $model.publicHostname)
                HStack {
                    Button("Sign in to Cloudflare") { model.signInCloudflare() }
                    Button("Apply Own Domain") { model.applyRemoteMode() }
                }
            }
            Text("Remote MCP: \(model.remoteMCPURL)")
                .font(.system(.body, design: .monospaced))
            HStack {
                Button("Copy MCP URL") { model.copy(model.remoteMCPURL) }
                Button("Test Remote MCP") { model.testRemote() }
                Button("Refresh") { model.reload() }
            }
            Divider()
            Text("Remote tool access requires explicit approval. Shell executes commands on this Mac.")
                .font(.caption)
            HStack {
                Button("Connect your AI (approve shell/file tools)") { model.connectAI() }
                    .disabled(model.isBusy)
            }
            Text(model.result).font(.caption).lineLimit(4)
            Spacer()
        }
        .padding(20)
        .frame(width: 640, height: 470)
    }
}

@available(macOS 14.0, *)
struct NeoYSetupView: View {
    @ObservedObject var model: NeoYSetupModel

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 9) {
                    Image(systemName: "n.square.fill").font(.system(size: 26))
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Neo").font(.headline)
                        Text("v\(NeoYCoreRuntime.version)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 22)

                ForEach(NeoYSetupModel.Tab.allCases) { tab in
                    Button { model.tab = tab } label: {
                        Label(tab.rawValue, systemImage: tabIcon(tab))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 9)
                            .padding(.horizontal, 10)
                            .background(model.tab == tab ? Color.accentColor.opacity(0.16) : .clear)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(18)
            .frame(width: 180)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            VStack(spacing: 0) {
                ScrollView {
                    Group {
                        switch model.tab {
                        case .workspace: workspaceTab
                        case .connections: connectionsTab
                        case .features: featuresTab
                        case .deployment: deploymentTab
                        }
                    }
                    .padding(24)
                }
                if !model.result.isEmpty {
                    Divider()
                    Text(model.result)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
            }
        }
        .frame(width: 810, height: 650)
        .background(Color(nsColor: .windowBackgroundColor))
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("neoYCoreRuntimeChanged"))) { _ in
            model.refreshCoreRuntime()
        }
        .disabled(model.isBusy)
    }

    private func tabIcon(_ tab: NeoYSetupModel.Tab) -> String {
        switch tab {
        case .workspace: "folder"
        case .connections: "point.3.connected.trianglepath.dotted"
        case .features: "square.grid.2x2"
        case .deployment: "server.rack"
        }
    }

    private var workspaceTab: some View {
        VStack(alignment: .leading, spacing: 18) {
            heading("Neo Projects", "Configure the single NEO_ROOT setting.")
            GroupBox("Neo Root (NEO_ROOT)") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Each direct child Project owns an independent Git repository. The default is ~/Workspace. Changing this path does not move existing projects, Runs or active jobs.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        TextField("Absolute directory path", text: $model.neoRootDraft)
                            .textFieldStyle(.roundedBorder)
                            .onChange(of: model.neoRootDraft) { _, _ in
                                model.invalidateNeoRootValidation()
                            }
                        Button("Choose directory…") { model.chooseNeoRoot() }
                    }
                    valueRow("Applied Neo Root", value: model.appliedNeoRoot)
                    if let override = model.environmentNeoRootOverride {
                        Text("NEO_ROOT environment override is active: \(override). It takes precedence over the saved directory until the environment setting is cleared.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if !model.neoRootValidation.isEmpty {
                        Text(model.neoRootValidation)
                            .font(.caption)
                            .foregroundStyle(model.validatedNeoRoot == nil ? .orange : .secondary)
                    }
                    HStack {
                        Spacer()
                        Button("Validate") { model.validateNeoRoot() }
                        Button("Apply") { model.applyNeoRoot() }
                            .buttonStyle(.borderedProminent)
                            .disabled(!model.canApplyNeoRoot)
                    }
                }
                .padding(8)
            }
        }
    }

    private var connectionsTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading("MCP", "Neo MCP connection settings.")
            Button("Connect your AI…") { model.connectAI() }
                .buttonStyle(.borderedProminent)

            GroupBox("Local MCP Server") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Port")
                        Spacer()
                        TextField("", text: $model.portText)
                            .frame(width: 90)
                            .multilineTextAlignment(.trailing)
                            .onSubmit { model.applyPort() }
                        Button("Apply") { model.applyPort() }
                    }
                    valueRow("Server URL", value: model.localMCPURL)
                    HStack {
                        Spacer()
                        Button("Test") { model.testLocal() }
                    }
                    Divider()
                    valueRow("Client ID", value: model.oauthClientID)
                    valueRow("Token", value: model.oauthToken)
                    HStack {
                        Text("Keep the token private.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Revoke token", role: .destructive) { model.revokeToken() }
                    }
                }
                .padding(8)
            }
            remoteConnectionSection
        }
    }

    private var remoteConnectionSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            heading("Remote MCP", "Select a mode. Apply to activate.")

            Toggle("Enable remote MCP", isOn: Binding(
                get: { model.remoteEnabled },
                set: { model.setRemoteEnabled($0) }
            ))

            GroupBox("Remote address") {
                VStack(alignment: .leading, spacing: 14) {
                    Picker("Address", selection: Binding(
                        get: { model.remoteMode },
                        set: { model.setRemoteMode($0) }
                    )) {
                        Text("Temporary").tag(NeoYSetupModel.RemoteMode.temporary)
                        Text("Own domain").tag(NeoYSetupModel.RemoteMode.ownDomain)
                    }
                    .pickerStyle(.segmented)

                    if model.remoteMode == .temporary {
                        Text("No Cloudflare account or domain required. This temporary address changes after tunnel restarts, may need AI reconnection, and is not guaranteed for long-lived MCP traffic.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        TextField("Hostname, e.g. neo.qili2.com", text: $model.publicHostname)
                        Text("Use a hostname managed by your Cloudflare account. Once configured, this address remains stable across restarts.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Sign in to Cloudflare") { model.signInCloudflare() }
                            .disabled(model.isBusy)
                    }

                    HStack {
                        Text(model.hasPendingRemoteAddress ? "Pending change" : "Applied: \(model.appliedRemoteMode == .temporary ? "Temporary" : "Own Domain")")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Apply") { model.applyRemoteMode() }.disabled(!model.hasPendingRemoteAddress)
                        Button("Test") { model.testRemote() }
                    }
                    if model.remoteEnabled {
                        Divider()
                        valueRow("Remote endpoint", value: model.remoteMCPURL)
                    }
                }
                .padding(8)
            }

        }
    }

    private var featuresTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                heading("Features", "Manage Neo capabilities.")
                Button("Refresh") {
                    Task {
                        await model.refreshFeatures()
                        model.refreshNativeTools()
                        await model.refreshMCPTools()
                        model.refreshProjects()
                        model.refreshNeoCLI()
                    }
                }
            }
            if let error = model.mcpToolDiscoveryError {
                Text(error).font(.caption).foregroundStyle(.red)
                    .accessibilityIdentifier("mcpToolDiscoveryError")
            }
            GroupBox("Neo Core") {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Signed Rust Core · versioned recovery").font(.subheadline)
                        Text("Installed: \(model.coreRuntimeStatus)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Verify / repair") { model.checkCoreUpdates() }
                        .disabled(model.isBusy)
                }
                .padding(8)
            }

            VStack(alignment: .leading, spacing: 0) {
                ForEach(model.visibleMCPFeatureTools, id: \.self) { tool in
                    featureRow(featureTitle(tool), detail: "MCP") {
                        if NeoYRemoteToolCatalog.nativeOptionalTools[tool] != nil {
                            Toggle("", isOn: Binding(
                                get: { model.nativeEnabledTools.contains(tool) },
                                set: { model.setNativeTool(tool, enabled: $0) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.checkbox)
                        } else {
                            Toggle("", isOn: Binding(
                                get: { !model.disabledDiscoveredTools.contains(tool) },
                                set: { model.setDiscoveredTool(tool, enabled: $0) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.checkbox)
                            .disabled(model.isBusy)
                        }
                    }
                    Divider()
                }

                ForEach(NeoCLISetup.optionalSkillSources.keys.sorted(), id: \.self) { skill in
                    featureRow(skill, detail: "Skill") {
                        Toggle("", isOn: Binding(
                            get: { model.optionalSkills.contains(skill) },
                            set: { enabled in
                                if enabled { model.installOptionalSkill(skill) }
                                else { model.removeOptionalSkill(skill) }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        .disabled(model.isBusy)
                        if model.optionalSkills.contains(skill) {
                            Button("Setup with Agent") { model.setupOptionalSkill(skill) }
                                .disabled(model.isBusy)
                            Button("Update") { model.updateOptionalSkill(skill) }.disabled(model.isBusy)
                        }
                    }
                    Divider()
                }

                featureRow("Auto-update Skills", detail: "Daily checks of installed Neo Skills and dependencies") {
                    Toggle("", isOn: Binding(
                        get: { model.autoUpdateSkills },
                        set: { model.setAutoUpdateSkills($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                }
                Divider()

                featureRow("Neo Harness", detail: "Managed CLI, bootstrap and shared Skills") {
                    Text(model.toolkitInstalled ? "Installed" : "Needs recovery")
                        .font(.caption).foregroundStyle(.secondary)
                    Button(model.toolkitInstalled ? "Update" : "Repair") {
                        model.setupNeoCLI(update: model.toolkitInstalled)
                    }.disabled(model.isBusy)
                }
                if model.toolkitInstalled {
                    HStack(spacing: 20) {
                        Toggle("Auto-update Neo CLI", isOn: Binding(
                            get: { model.autoUpdateToolkit },
                            set: { model.setAutoUpdateToolkit($0) }
                        ))
                        Toggle("Auto-update clean Git projects", isOn: Binding(
                            get: { model.autoUpdateProjects },
                            set: { model.setAutoUpdateProjects($0) }
                        ))
                    }
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .padding(.leading, 32)

                    HStack {
                        Spacer()
                        Button("Refresh projects") { model.refreshProjects() }
                            .controlSize(.small)
                    }
                    .padding(.leading, 32)
                    .padding(.top, 6)

                    ForEach(model.projectNames, id: \.self) { name in
                        HStack(spacing: 10) {
                            Toggle("Enable \(name)", isOn: Binding(
                                get: { model.enabledProjects.contains(name) },
                                set: { model.setProjectEnabled(name, enabled: $0) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.checkbox)
                            .accessibilityLabel("Enable \(name)")
                            .help("Include in Neo Project Toolkit. Does not start or stop services.")
                            Text(name).font(.subheadline)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(name)
                            Spacer(minLength: 6)
                            if let status = model.projectStatuses[name] {
                                Text(status.capitalized)
                                    .font(.caption)
                                    .foregroundStyle(status == "online" ? .green : .secondary)
                            }
                            Menu("Actions") {
                                if model.projectAgentSetupNames.contains(name) {
                                    Button("Setup with Agent") { model.projectSetupAgent(name) }
                                }
                                Button("Update") { model.projectCommand("update", name: name) }
                                if let status = model.projectStatuses[name] {
                                    Divider()
                                    Button("Setup") { model.projectCommand("setup", name: name) }
                                    Button("Start") { model.projectCommand("start", name: name) }
                                        .disabled(status == "online")
                                    Button("Stop") { model.projectCommand("stop", name: name) }
                                        .disabled(status != "online")
                                    Button("Restart") { model.projectCommand("restart", name: name) }
                                        .disabled(status != "online")
                                    Divider()
                                    Button("Uninstall", role: .destructive) {
                                        model.projectCommand("uninstall", name: name)
                                    }
                                }
                            }
                            .controlSize(.small)
                            .disabled(model.isBusy || !model.enabledProjects.contains(name))
                        }
                        .padding(.leading, 40)
                        .padding(.trailing, 12)
                        .padding(.vertical, 5)
                        .accessibilityIdentifier("neo-project-\(name)")
                    }
                }
                Divider()

                ForEach(NeoYFeatureCatalog.all) { item in
                    let record = model.featureRecord(item.id)
                    featureRow(item.name, detail: item.summary) {
                        Toggle("", isOn: Binding(
                            get: { record?.enabled == true },
                            set: { model.setFeature(item, enabled: $0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        Text(record?.state.rawValue ?? "not installed")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let record, record.enabled {
                            if record.state == .setupRequired || record.state == .configuring {
                                Button("Setup") { model.startFeatureSetup(item) }
                            }
                            Button("Uninstall", role: .destructive) { model.uninstallFeature(item) }
                        }
                    }
                    if record?.enabled == true, let error = record?.error, !error.isEmpty {
                        Text(error).font(.caption).foregroundStyle(.red).padding(.horizontal, 12)
                    }
                    Divider()
                }

            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    private func featureTitle(_ tool: String) -> String {
        switch tool {
        case "ask_questions": "Ask Questions"
        case "voice.reply": "Voice"
        default: tool.capitalized
        }
    }

    private func featureRow<Actions: View>(
        _ name: String,
        detail: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.body.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            actions()
        }
        .padding(12)
    }

    private var deploymentTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading("Deployment", "Cluster nodes.")

            HStack {
                Text("\(model.clusterNodes.count + 1) nodes")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Refresh") { model.refreshClusterNodes() }
            }

            DisclosureGroup("Add node") {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Node name", text: $model.newNodeName)
                    TextField("MCP URL", text: $model.newNodeURL)
                    SecureField("Token (if required)", text: $model.newNodeToken)
                    HStack {
                        Spacer()
                        Button("Add") { model.addClusterNode() }
                            .disabled(model.isBusy || model.newNodeName.isEmpty || model.newNodeURL.isEmpty)
                    }
                }
                .padding(12)
            }

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Neo Master").font(.body.weight(.medium))
                        Text(NeoYDeploymentSettingsStore.load().localMCPURL)
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("Local").foregroundStyle(.secondary)
                }
                .padding(12)

                ForEach(model.clusterNodes, id: \.name) { node in
                    Divider()
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(node.name).font(.body.weight(.medium))
                            Text(nodeDisplayURL(node.url)).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(node.isEnabled ? "Configured" : "Disabled")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Remove", role: .destructive) { model.removeClusterNode(node.name) }
                            .disabled(model.isBusy)
                    }
                    .padding(12)
                }
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    private func nodeDisplayURL(_ raw: String) -> String {
        guard var components = URLComponents(string: raw) else {
            return String(raw.split(separator: "?", maxSplits: 1)[0])
        }
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        return components.string ?? "Invalid node URL"
    }

    private func permissionRow(_ kind: NeoYPermissionKind) -> some View {
        let status = model.permissions.first { $0.kind == kind }
        return HStack(alignment: .center, spacing: 12) {
            Image(systemName: status?.state == .authorized ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(status?.state == .authorized ? .green : .orange)
            VStack(alignment: .leading, spacing: 3) {
                Text(kind.title)
                Text("Used by: \(kind.dependentFeatures.joined(separator: ", "))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(status?.state.rawValue ?? "checking")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            if status?.state != .authorized {
                Button("Open Settings") { model.openPermission(kind) }
            }
        }
    }

    private func heading(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 26, weight: .semibold))
            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func valueRow(_ title: String, value: String) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(1)
            }
            Spacer()
            Button("Copy") { model.copy(value) }
        }
    }
}

extension Notification.Name {
    static let neoYDeploymentSettingsChanged = Notification.Name("NeoY.deploymentSettingsChanged")
}
