import Foundation

/// Local UI telemetry only. Tool arguments, credentials, and results never enter the sprite.
extension Notification.Name {
    static let neoSpriteToolActivity = Notification.Name("neoSpriteToolActivity")
}

enum NeoSpriteMood: Equatable {
    case idle
    case working
    case healing
    case completed
    case attention
}

struct NeoSpriteSnapshot: Equatable {
    let mood: NeoSpriteMood
    let activeCount: Int
    let message: String
}

/// Reflects actual MCP call lifecycle; success is only a tool completion, never a mission completion.
struct NeoSpriteActivity {
    private(set) var active: [UUID: String] = [:]
    private(set) var recentTerminal: NeoSpriteMood = .idle
    private(set) var captureActive = false
    private(set) var orchestratorMood: NeoSpriteMood?

    var snapshot: NeoSpriteSnapshot {
        if let orchestratorMood {
            switch orchestratorMood {
            case .working: return NeoSpriteSnapshot(mood: .working, activeCount: max(1, active.count), message: "")
            case .completed: return NeoSpriteSnapshot(mood: .completed, activeCount: 0, message: "")
            case .attention: return NeoSpriteSnapshot(mood: .attention, activeCount: 0, message: "")
            default: break
            }
        }
        if active.values.contains(where: Self.isRecovery) {
            return NeoSpriteSnapshot(mood: .healing, activeCount: active.count,
                                     message: "Neo is recovering…")
        }
        if !active.isEmpty || captureActive {
            let count = active.count + (captureActive ? 1 : 0)
            return NeoSpriteSnapshot(mood: .working, activeCount: count,
                                     message: count == 1 ? "Neo is working…" : "Neo is handling \(count) operations…")
        }
        switch recentTerminal {
        case .completed: return NeoSpriteSnapshot(mood: .completed, activeCount: 0, message: "Operation completed")
        case .attention: return NeoSpriteSnapshot(mood: .attention, activeCount: 0, message: "An operation needs attention")
        default: return NeoSpriteSnapshot(mood: .idle, activeCount: 0, message: "Neo is ready")
        }
    }

    /// Unknown call IDs are deliberately not allowed to erase concurrent activity.
    mutating func record(callID: UUID, name: String, status: ToolCallAudit.Status) {
        if status == .started {
            active[callID] = name
            recentTerminal = .idle
            return
        }
        guard active.removeValue(forKey: callID) != nil else { return }
        switch status {
        case .succeeded:
            // Keep an earlier failure visible if a concurrent operation succeeds later.
            if recentTerminal != .attention { recentTerminal = .completed }
        case .warning, .failed, .denied, .notFound: recentTerminal = .attention
        case .started: break
        }
    }

    mutating func setCapturing(_ capturing: Bool, finished: Bool = false) {
        captureActive = capturing
        recentTerminal = capturing ? .idle : (finished ? .completed : .idle)
    }

    mutating func setOrchestratorMood(_ mood: NeoSpriteMood?) {
        orchestratorMood = mood
    }

    mutating func clearTerminal() {
        recentTerminal = .idle
        if orchestratorMood == .completed || orchestratorMood == .attention {
            orchestratorMood = nil
        }
    }

    private static func isRecovery(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return lowered.contains("heal") || lowered.contains("recover") || lowered.contains("escalat")
    }
}
