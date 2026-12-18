import SwiftUI

/// The code is display-only and lives in memory for the current Connector visit.
@MainActor
final class PersonalSignInCodePresentation: ObservableObject {
    @Published private(set) var trailing = ""
    @Published private(set) var busy = false
    private var flight: Task<Void, Never>?

    func request(from master: RemoteMCPClient) {
        guard !busy, master.canRequestPersonalSignInCode else { return }
        clear()
        busy = true
        flight = Task { @MainActor [weak self, weak master] in
            guard let master else { return }
            do {
                let result = try await master.requestPersonalSignInCode()
                guard !Task.isCancelled, let self else { return }
                self.busy = false
                self.trailing = result.digits
                try await Task.sleep(for: .seconds(max(0, result.expiresAt.timeIntervalSinceNow)))
                if !Task.isCancelled { self.trailing = "" }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.busy = false
                switch error {
                case RemoteError.http(401), RemoteError.http(403), RemoteError.missingCredential:
                    self.trailing = "Pair again"
                case RemoteError.http(404):
                    self.trailing = "Update Neo.app"
                default:
                    self.trailing = "Try again"
                }
            }
        }
    }

    func clear() {
        flight?.cancel()
        flight = nil
        trailing = ""
        busy = false
    }
}
