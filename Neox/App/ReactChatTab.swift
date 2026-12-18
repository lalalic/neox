#if NEO_RN_PILOT
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// React owns Chat presentation; the existing Swift services remain the
/// authority for durable messages, gateway transport, and device audio.
struct ReactChatTab: View {
    @ObservedObject private var master: RemoteMCPClient
    let isActive: Bool
    @ObservedObject private var store: ChatGatewayStore

    @Environment(\.scenePhase) private var scenePhase
    @State private var restRevision = UUID().uuidString
    @ObservedObject private var runtime = NeoReactRuntime.shared
    @StateObject private var dictation = ChatComposerDictation()
    @StateObject private var voice = ChatVoiceConversation()
    @State private var voiceDraftPreview = ChatVoiceDraftPreview()
    @State private var sessionID = UUID()
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var showPhotoPicker = false
    @State private var importingFile = false
    @State private var showClearHistoryConfirmation = false
    @State private var selectedMarkcut: ChatMarkcutReference?
    @State private var dictationPrefix = ""
    @State private var useSwiftFallback = false

    init(master: RemoteMCPClient, isActive: Bool, store: ChatGatewayStore) {
        self.master = master
        self.isActive = isActive
        self.store = store
    }

    var body: some View {
        Group {
            if runtime.failed || useSwiftFallback {
                ChatGatewayView(master: master, isActive: isActive, store: store)
            } else if runtime.ready {
                NeoReactHost(screen: .chat, props: props, onUnsupported: { useSwiftFallback = true })
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("neoChatReactLoading")
            }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $pickedPhoto, matching: .images)
        .fileImporter(isPresented: $importingFile, allowedContentTypes: [.item],
                      allowsMultipleSelection: true, onCompletion: importFiles)
        .confirmationDialog("Clear chat messages on this phone?", isPresented: $showClearHistoryConfirmation,
                            titleVisibility: .visible) {
            Button("Clear displayed history", role: .destructive) {
                store.clearVisibleHistory()
            }
            .accessibilityIdentifier("neoChatConfirmClear")
        } message: {
            Text("This hides old messages in Neo Mobile. It does not delete Neo Master history or cancel queued messages.")
        }
        .sheet(item: $selectedMarkcut) { reference in
            ChatMarkcutPreviewSheet(master: master, hash: reference.hash)
        }
        .onAppear {
            if isActive { runtime.start() }
        }
        .onChange(of: isActive) { _, active in
            if active {
                runtime.start()
            } else {
                stopAudio()
            }
        }
        .onChange(of: useSwiftFallback) { _, fallback in
            if fallback { stopAudio() }
        }
        .onChange(of: voice.transcript) { _, text in
            guard voiceIsRunning,
                  let preview = voiceDraftPreview.render(transcript: text,
                                                         currentDraft: store.draft) else { return }
            store.draft = preview
        }
        .onChange(of: voice.committedTurn) { _, turn in
            guard let turn else { return }
            // Keep typed text intact while auto-submitting the spoken turn.
            store.draft = voiceDraftPreview.committed(currentDraft: store.draft)
            if let requestID = store.sendVoiceText(turn.text, using: master) {
                voice.expectReply(requestID: requestID)
            } else {
                stopVoice()
            }
        }
        .onChange(of: voice.phase) { _, phase in
            if phase == .error { voiceDraftPreview.cancel() }
        }
        .onChange(of: store.lastFailedRequestID) { _, requestID in
            if let requestID { voice.receiveFailure(requestID: requestID) }
        }
        .onChange(of: store.items) { _, records in
            for item in records where item.kind == "report" { voice.receive(item) }
        }
        .onChange(of: dictation.transcript) { _, text in
            guard !text.isEmpty else { return }
            let separator = dictationPrefix.isEmpty || dictationPrefix.hasSuffix(" ") ||
                dictationPrefix.hasSuffix("\n") ? "" : " "
            store.draft = String((dictationPrefix + separator + text).prefix(2000))
        }
        .onChange(of: pickedPhoto) { photo in
            guard let photo else { return }
            Task {
                if store.draftAttachments.count < 4,
                   let data = try? await photo.loadTransferable(type: Data.self) {
                    let ext = photo.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                    store.attach(data: data, name: "photo-" + UUID().uuidString + "." + ext)
                }
                pickedPhoto = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .neoMobileReactAction)) { notification in
            guard isActive, ownsReactSession else { return }
            handleAction(notification)
        }
        .task(id: ownsReactSession) {
            guard ownsReactSession else { return }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-neo-chat-rich-fixture") { return }
            #endif
            while !Task.isCancelled {
                let unified = await store.runUnifiedSession(using: master)
                guard !Task.isCancelled else { return }
                if !unified { await store.refresh(from: master) }
                do { try await Task.sleep(for: .seconds(unified ? 2 : 8)) }
                catch { return }
            }
        }
        .onChange(of: ownsRESTSession, initial: true) { _, enabled in
            if enabled { NeoMobileRESTSession.bind(sessionID.uuidString, master: master) }
            else { NeoMobileRESTSession.unbind(sessionID.uuidString) }
        }
        .onChange(of: master.endpoint) { _, _ in resetREST() }
        .onChange(of: master.selectedMasterName) { _, _ in resetREST() }
        .onChange(of: master.connected) { _, connected in if !connected { resetREST() } }
        .onDisappear { stopAudio(); NeoMobileRESTSession.unbind(sessionID.uuidString) }
    }

    private var ownsRESTSession: Bool { ownsReactSession && scenePhase == .active }

    private func resetREST() {
        restRevision = UUID().uuidString
        NeoMobileRESTSession.unbind(sessionID.uuidString)
        if ownsRESTSession { NeoMobileRESTSession.bind(sessionID.uuidString, master: master) }
    }

    private var props: [AnyHashable: Any] {
        let items: [[String: Any]] = store.visibleItems.map { item in
            [
                "id": item.id,
                "kind": item.kind,
                "text": item.text,
                "at": item.at,
                "dateLabel": item.dateLabel,
                "isPushNotification": item.isPushNotification,
                "jobId": item.jobID as Any? ?? NSNull(),
                "repository": item.repository as Any? ?? NSNull(),
                "source": item.source as Any? ?? NSNull(),
                "level": item.level as Any? ?? NSNull(),
                "status": item.status as Any? ?? NSNull()
            ]
        }
        return [
            "session": sessionID.uuidString,
            "pairedREST": ["enabled": ownsRESTSession && master.canUseAuthenticatedMobileREST, "revision": restRevision],
            "items": items,
            "draft": store.draft,
            "attachments": store.draftAttachments.map { ["id": $0.id, "name": $0.name] },
            "voicePhase": voice.phase.rawValue,
            "voiceError": voice.errorText ?? "",
            "dictationRecording": dictation.isRecording,
            "dictationStarting": dictation.isStarting,
            "dictationError": dictation.errorText ?? "",
            "accessibilityIdentifiers": [
                "composer": "neoChatComposer",
                "send": "neoChatSend",
                "message": "neoChatMessage",
                "voice": "neoChatVoiceConversation",
                "dictation": "neoChatMicrophone",
                "clearHistory": "neoChatClearHistory",
                "confirmClearHistory": "neoChatConfirmClear",
                "addAttachment": "neoChatAdd",
                "markcutPreview": "neoChatMarkcutPreview"
            ]
        ]
    }

    private var voiceIsRunning: Bool {
        switch voice.phase {
        case .starting, .listening, .thinking, .speaking: true
        case .idle, .stopped, .error: false
        }
    }

    private var ownsReactSession: Bool {
        isActive && runtime.ready && !runtime.failed && !useSwiftFallback
    }

    private func handleAction(_ notification: Notification) {
        guard let info = notification.userInfo,
              let rawSession = info["session"] as? String,
              let eventSession = UUID(uuidString: rawSession), eventSession == sessionID,
              info["area"] as? String == "chat",
              let action = info["action"] as? String,
              let payload = info["payload"] as? [String: Any] else { return }

        switch action {
        case "stopChatAudio":
            guard payload.isEmpty else { return }
            stopAudio()
        case "send":
            guard payload.isEmpty, store.draft.count <= 2000 else { return }
            dictation.stop()
            if voiceIsRunning { stopVoice() }
            store.send(using: master)
        case "setDraft":
            guard payload.count == 1, let text = payload["text"] as? String, text.count <= 2000 else { return }
            store.draft = text
        case "toggleVoice":
            guard payload.isEmpty else { return }
            toggleVoice()
        case "toggleDictation":
            guard payload.isEmpty else { return }
            toggleDictation()
        case "attachPhoto":
            guard payload.isEmpty, store.draftAttachments.count < 4 else { return }
            showPhotoPicker = true
        case "attachFile":
            guard payload.isEmpty, store.draftAttachments.count < 4 else { return }
            importingFile = true
        case "clearHistory":
            guard payload.isEmpty else { return }
            showClearHistoryConfirmation = true
        case "removeAttachment":
            guard payload.count == 1, let id = payload["id"] as? String,
                  let attachment = store.draftAttachments.first(where: { $0.id == id }) else { return }
            store.removeAttachment(attachment)
        case "openMarkcut":
            guard payload.count == 1, let hash = payload["hash"] as? String,
                  hash.range(of: "^[a-fA-F0-9]{64}$", options: .regularExpression) != nil else { return }
            selectedMarkcut = ChatMarkcutReference(hash: hash.lowercased())
        default:
            return
        }
    }

    private func toggleVoice() {
        if voiceIsRunning {
            stopVoice()
        } else {
            dictation.stop()
            voiceDraftPreview.begin(draft: store.draft)
            Task { await voice.start() }
        }
    }

    private func toggleDictation() {
        if voiceIsRunning { stopVoice() }
        if voice.phase == .error { voice.stop() }
        if !dictation.isRecording && !dictation.isStarting { dictationPrefix = store.draft }
        dictation.toggle()
    }

    private func stopVoice() {
        voice.stop()
        voiceDraftPreview.cancel()
    }

    private func stopAudio() {
        dictation.stop()
        stopVoice()
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        for url in urls.prefix(max(0, 4 - store.draftAttachments.count)) {
            store.attach(fileURL: url)
        }
    }
}

private extension Notification.Name {
    static let neoMobileReactAction = Notification.Name("NeoMobileReactAction")
}
#endif
