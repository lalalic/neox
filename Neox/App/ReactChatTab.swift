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
    @State private var reactUnsupported = false
    @State private var dotsTarget: NeoDotsTarget?
    @State private var dotsPickerTarget: NeoDotsTarget?
    @State private var dotsDictationText = ""
    @State private var dotsVoiceTurn: ChatVoiceTurn?
    @State private var dotsFiles: [String:[ChatLocalAttachment]] = [:]
    @State private var dotsAttachmentError = ""
    @State private var dotsAgentsCache = ""
    private let dotsOutbox = ChatGatewayOutbox(file:FileManager.default
        .urls(for:.cachesDirectory,in:.userDomainMask)[0]
        .appendingPathComponent("neo-dots-drafts/outbox.json"))
    private var selectedDotsFiles: [ChatLocalAttachment] { dotsTarget.flatMap{dotsFiles[$0.key]} ?? [] }

    private func syncDotsFiles() {
        NeoMobileRESTSession.setDotsFiles(session:sessionID.uuidString,target:dotsTarget,files:selectedDotsFiles)
    }

    init(master: RemoteMCPClient, isActive: Bool, store: ChatGatewayStore) {
        self.master = master
        self.isActive = isActive
        self.store = store
    }

    var body: some View {
        Group {
            if runtime.failed || reactUnsupported {
                NeoReactUnavailableView()
            } else if runtime.ready {
                NeoReactHost(screen: .chat, props: props, onUnsupported: { reactUnsupported = true })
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
        .onChange(of: reactUnsupported) { _, fallback in
            if fallback { stopAudio() }
        }
        .onChange(of: voice.transcript) { _, text in
            guard dotsTarget == nil, voiceIsRunning,
                  let preview = voiceDraftPreview.render(transcript: text,
                                                         currentDraft: store.draft) else { return }
            store.draft = preview
        }
        .onChange(of: voice.committedTurn) { _, turn in
            guard let turn, voiceIsRunning else { return }
            if dotsTarget != nil {
                dotsVoiceTurn = turn
                voice.expectReply(requestID:turn.id.uuidString)
                return
            }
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
            guard dotsTarget == nil else { return }
            for item in records where item.kind == "report" { voice.receive(item) }
        }
        .onChange(of: dictation.transcript) { _, text in
            guard !text.isEmpty else { return }
            if dotsTarget != nil { dotsDictationText=text; return }
            let separator = dictationPrefix.isEmpty || dictationPrefix.hasSuffix(" ") ||
                dictationPrefix.hasSuffix("\n") ? "" : " "
            store.draft = String((dictationPrefix + separator + text).prefix(2000))
        }
        .onChange(of: pickedPhoto) { photo in
            guard let photo else { return }
            let target=dotsPickerTarget
            Task {
                let data=try? await photo.loadTransferable(type:Data.self)
                let ext=photo.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                if let data, target == dotsTarget {
                    let name="photo-"+UUID().uuidString+"."+ext
                    if let target { stageDots(data,name:name,target:target) }
                    else if store.draftAttachments.count < 4 { store.attach(data:data,name:name) }
                }
                pickedPhoto=nil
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
            if enabled { NeoMobileRESTSession.bind(sessionID.uuidString, master: master); syncDotsFiles() }
            else { NeoMobileRESTSession.unbind(sessionID.uuidString) }
        }
        // The unified Chat stream does not need the MCP connection, so nothing
        // verified the Master here until Connector ran. Paired REST (the Neos
        // agent picker) needs it, so Chat connects the saved Master itself.
        .task(id: "\(ownsRESTSession)|\(master.connected)|\(master.endpoint)") {
            var delay: Double = 2
            while ownsRESTSession, !master.connected, master.hasConfiguredAddress,
                  master.hasCredential, !Task.isCancelled {
                if !master.busy, await master.connect() { return }
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                delay = min(delay * 2, 30)
            }
        }
        .onChange(of: master.endpoint, initial: true) { _, _ in dotsAgentsCache = NeoDotsAgentCache.read(for: master.endpoint) }
        .onChange(of: master.endpoint) { _, _ in resetREST() }
        .onChange(of: master.selectedMasterName) { _, _ in resetREST() }
        .onChange(of: master.connected) { _, connected in if !connected { resetREST() } }
        .onDisappear { stopAudio(); NeoMobileRESTSession.unbind(sessionID.uuidString) }
    }

    private var ownsRESTSession: Bool { ownsReactSession && scenePhase == .active }

    private func resetREST() {
        restRevision = UUID().uuidString
        NeoMobileRESTSession.unbind(sessionID.uuidString)
        if ownsRESTSession { NeoMobileRESTSession.bind(sessionID.uuidString, master: master); syncDotsFiles() }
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
            "dotsComposerEnabled": true,
            "dotsSelection": dotsTarget?.key ?? "",
            "dotsDictationText": dotsDictationText,
            "dotsVoiceTurn": dotsVoiceTurn.map{["id":$0.id.uuidString,"text":$0.text]} ?? [:],
            "dotsAttachments": selectedDotsFiles.map{["id":$0.id,"name":$0.name]},
            "dotsAttachmentError": dotsAttachmentError,
            "dotsAgentsCache": dotsAgentsCache,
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
        isActive && runtime.ready && !runtime.failed && !reactUnsupported
    }

    private func handleAction(_ notification: Notification) {
        guard let info = notification.userInfo,
              let rawSession = info["session"] as? String,
              let eventSession = UUID(uuidString: rawSession), eventSession == sessionID,
              info["area"] as? String == "chat",
              let action = info["action"] as? String,
              let payload = info["payload"] as? [String: Any] else { return }

        switch action {
        case "selectDots":
            let target=NeoDotsTarget(payload)
            guard payload.isEmpty || (payload.count == 3 && target != nil) else { return }
            if target != dotsTarget {
                stopAudio()
                dotsDictationText=""; dotsVoiceTurn=nil; dotsAttachmentError=""
                dotsTarget=target
                syncDotsFiles()
            }
        case "dotsVoiceReply","dotsVoiceFailure":
            guard dotsTarget != nil, let id=payload["id"] as? String,
                  id == dotsVoiceTurn?.id.uuidString else { return }
            if action == "dotsVoiceFailure", payload.count == 1 {
                voice.receiveFailure(requestID:id)
            } else if payload.count == 2, let text=payload["text"] as? String, !text.isEmpty,
                      let report=try? ChatGatewayItem(wire:["id":"report:"+id,"kind":"report","text":String(text.prefix(12000)),
                        "at":"","status":"completed"]) {
                voice.receive(report)
            }
        case "discardDotsFiles":
            guard let target=dotsTarget, NeoDotsTarget(payload)==target, payload.count==4, let packed=payload["ids"] as? String,
                  let data=packed.data(using:.utf8), let ids=try? JSONDecoder().decode([String].self,from:data),
                  ids.count <= 3 else { return }
            for id in ids { removeDotsFile(id,target:target) }
        case "stopChatAudio":
            guard payload.isEmpty else { return }
            stopAudio()
        case "cacheDotsAgents":
            guard payload.count == 1, let value = payload["agents"] as? String,
                  master.canUseAuthenticatedMobileREST,
                  NeoDotsAgentCache.write(value, for: master.endpoint) else { return }
            dotsAgentsCache = value
        case "send":
            guard dotsTarget == nil, payload.isEmpty, store.draft.count <= 2000 else { return }
            dictation.stop()
            if voiceIsRunning { stopVoice() }
            store.send(using: master)
        case "setDraft":
            guard dotsTarget == nil, payload.count == 1, let text = payload["text"] as? String, text.count <= 2000 else { return }
            store.draft = text
        case "toggleVoice":
            guard payload.isEmpty else { return }
            toggleVoice()
        case "toggleDictation":
            guard payload.isEmpty else { return }
            toggleDictation()
        case "attachPhoto":
            guard payload.isEmpty, dotsTarget != nil ? selectedDotsFiles.count < 3 : store.draftAttachments.count < 4 else { return }
            dotsAttachmentError=""; dotsPickerTarget=dotsTarget
            showPhotoPicker = true
        case "attachFile":
            guard payload.isEmpty, dotsTarget != nil ? selectedDotsFiles.count < 3 : store.draftAttachments.count < 4 else { return }
            dotsAttachmentError=""; dotsPickerTarget=dotsTarget
            importingFile = true
        case "clearHistory":
            guard dotsTarget == nil, payload.isEmpty else { return }
            showClearHistoryConfirmation = true
        case "removeAttachment":
            guard payload.count == 1, let id = payload["id"] as? String else { return }
            if let target=dotsTarget { removeDotsFile(id,target:target); return }
            guard let attachment = store.draftAttachments.first(where: { $0.id == id }) else { return }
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
            if dotsTarget == nil { voiceDraftPreview.begin(draft: store.draft) }
            Task { await voice.start() }
        }
    }

    private func toggleDictation() {
        if voiceIsRunning { stopVoice() }
        if voice.phase == .error { voice.stop() }
        if !dictation.isRecording && !dictation.isStarting {
            if dotsTarget == nil { dictationPrefix = store.draft }
            else { dotsDictationText="" }
        }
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

    private func removeDotsFile(_ id:String,target:NeoDotsTarget) {
        guard let file=dotsFiles[target.key]?.first(where:{$0.id==id}) else { return }
        dotsOutbox.discard(file)
        dotsFiles[target.key]?.removeAll(where:{$0.id==id})
        dotsAttachmentError=""
        syncDotsFiles()
    }

    private func stageDots(_ data:Data,name:String,target:NeoDotsTarget) {
        guard target == dotsTarget else { return }
        let existing=dotsFiles[target.key] ?? []
        guard existing.count < 3, !data.isEmpty, data.count <= 5*1024*1024,
              existing.reduce(data.count,{$0+$1.size}) <= 10*1024*1024,
              let file=try? dotsOutbox.stage(data,name:name) else {
            dotsAttachmentError="Attach up to three files, 5 MiB each and 10 MiB total."
            return
        }
        dotsFiles[target.key,default:[]].append(file)
        syncDotsFiles()
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, dotsPickerTarget == dotsTarget else { return }
        if let target=dotsTarget {
            for url in urls.prefix(max(0,3-selectedDotsFiles.count)) {
                let scoped=url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let size=try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize,
                      size <= 5*1024*1024, let data=try? Data(contentsOf:url) else {
                    dotsAttachmentError="Each attachment must be 5 MiB or less."
                    continue
                }
                stageDots(data,name:url.lastPathComponent,target:target)
            }
        } else {
            for url in urls.prefix(max(0,4-store.draftAttachments.count)) { store.attach(fileURL:url) }
        }
    }
}

private extension Notification.Name {
    static let neoMobileReactAction = Notification.Name("NeoMobileReactAction")
}
