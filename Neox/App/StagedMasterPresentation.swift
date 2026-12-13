import SwiftUI

/// A nearby Mac is a candidate, not the current Master. Its independent
/// client can resolve identity, pair, and use Desktop without disturbing the
/// actively connected Mobile Chat/Jobs/Reviews client.
struct StagedMasterDestination: Identifiable {
    enum Mode { case remote, pair }
    let id = UUID()
    let name: String
    let remoteURL: String?
    let nodeID: String?
    let mode: Mode

    init(entry: AgentBridgeDiscovery.Entry, mode: Mode) {
        name = entry.name
        remoteURL = entry.remoteURL
        nodeID = entry.nodeID
        self.mode = mode
    }
}

struct StagedMasterPresentation: View {
    let destination: StagedMasterDestination
    let onAuthenticated: (RemoteMCPClient) -> Void
    @StateObject private var candidate = RemoteMCPClient(persistSelection: false)
    @State private var ready = false

    var body: some View {
        Group {
            if ready {
                switch destination.mode {
                case .remote:
                    if candidate.hasCredential {
                        RemoteControlView(candidateMasterName: destination.name, onAuthenticated: {
                            if candidate.connected { onAuthenticated(candidate) }
                        })
                        .environmentObject(candidate)
                    } else {
                        NeoMobileMasterReauthorization(master: candidate, onConnected: {
                            if candidate.connected { onAuthenticated(candidate) }
                        })
                    }
                case .pair:
                    NeoMobileMasterReauthorization(master: candidate, onConnected: {
                        if candidate.connected { onAuthenticated(candidate) }
                    })
                }
            } else {
                ProgressView("Preparing nearby Master…")
            }
        }
        .task {
            candidate.selectMaster(name: destination.name, advertisedURL: destination.remoteURL,
                                   advertisedNodeID: destination.nodeID)
            ready = true
        }
    }
}
