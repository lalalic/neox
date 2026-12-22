import AVFoundation
import Foundation

enum DemoPrimitive: String, CaseIterable, Codable, Sendable {
    case step
    case spotlight
    case annotate
    case caption
    case say
    case cursor
    case operation
    case highlight
    case clear
    case pause
    case resume
    case wait
    case startRecording = "start_recording"
    case stopRecording = "stop_recording"
}

struct DemoTarget: Codable, Equatable, Sendable {
    var rect: CGRect?
    var stateID: String?
    var elementIndex: String?
    var path: String?
    var label: String?
    var role: String?
    /// Look the label up inside web page content instead of native controls.
    var page: Bool?

    enum CodingKeys: String, CodingKey {
        case rect
        case stateID = "state_id"
        case elementIndex = "element_index"
        case path
        case label
        case role
        case page
    }

    init(rect: CGRect? = nil, stateID: String? = nil, elementIndex: String? = nil, path: String? = nil, label: String? = nil, role: String? = nil, page: Bool? = nil) {
        self.rect = rect
        self.stateID = stateID
        self.elementIndex = elementIndex
        self.path = path
        self.label = label
        self.role = role
        self.page = page
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        rect = try values.decodeIfPresent(CGRect.self, forKey: .rect)
        stateID = try values.decodeIfPresent(String.self, forKey: .stateID)
        elementIndex = try values.decodeIfPresent(String.self, forKey: .elementIndex)
        path = try values.decodeIfPresent(String.self, forKey: .path)
        label = try values.decodeIfPresent(String.self, forKey: .label)
        role = try values.decodeIfPresent(String.self, forKey: .role)
        page = try values.decodeIfPresent(Bool.self, forKey: .page)
        guard rect != nil || !(elementIndex ?? "").isEmpty || !(path ?? "").isEmpty || !(label ?? "").isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Target requires an element_index, rect, path, or label"))
        }
        if elementIndex != nil && rect == nil && (stateID ?? "").isEmpty {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "element_index requires state_id from get_app_state"))
        }
    }

    var summary: String {
        if let rect {
            return "rect(\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width)),\(Int(rect.height)))"
        }
        if let elementIndex { return "state:\(stateID ?? "latest")/element:\(elementIndex)" }
        if let path { return "element:\(path)" }
        if let label { return "label:\(label)" }
        return "unresolved"
    }
}

// Immutable target geometry observed at Demo command execution time.
// Stored on the semantic timeline so locale-specific overlays need no re-capture.
struct DemoFrame: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(_ value: CGRect) {
        x = value.minX
        y = value.minY
        width = value.width
        height = value.height
    }
}

struct DemoEvent: Codable, Equatable, Sendable {
    var sequence: Int
    var primitive: DemoPrimitive
    var elapsedMS: Int
    var target: String?
    var frame: DemoFrame?
    var text: String?
    var durationMS: Int?
    var status: String
    var operation: String?
    var atUnixMS: Int?
    var earliestMS: Int?
    var latestMS: Int?
    var timingBasis: String?

    enum CodingKeys: String, CodingKey {
        case sequence
        case primitive
        case elapsedMS = "elapsed_ms"
        case target
        case frame
        case text
        case durationMS = "duration_ms"
        case status
        case operation
        case atUnixMS = "at_unix_ms"
        case earliestMS = "earliest_ms"
        case latestMS = "latest_ms"
        case timingBasis = "timing_basis"
    }
}

@MainActor
final class DemoTimeline {
    private(set) var events: [DemoEvent] = []
    private(set) var isPaused = false
    private var startedAt: Date?
    private let clock: @Sendable () -> Date

    init(clock: @escaping @Sendable () -> Date = Date.init) {
        self.clock = clock
    }

    var isActive: Bool { startedAt != nil }

    func start() {
        events.removeAll()
        isPaused = false
        startedAt = clock()
        _ = append(.startRecording, status: "started")
    }

    func record(
        _ primitive: DemoPrimitive,
        target: DemoTarget? = nil,
        text: String? = nil,
        durationMS: Int? = nil,
        status: String = "completed"
    ) throws -> DemoEvent {
        guard isActive else {
            throw DemoRecorderError.message("Call start_recording before demo primitives")
        }
        if primitive == .resume && !isPaused {
            throw DemoRecorderError.message("Demo timeline is not paused")
        }
        if primitive != .pause && primitive != .resume && isPaused {
            throw DemoRecorderError.message("Demo timeline is paused")
        }
        if primitive == .pause { isPaused = true }
        if primitive == .resume { isPaused = false }
        return append(primitive, target: target, text: text, durationMS: durationMS, status: status)
    }

    func recordObservedInput(kind: String, at: Date, target: DemoTarget? = nil) throws -> DemoEvent {
        guard ["click", "type"].contains(kind) else {
            throw DemoRecorderError.message("Observed input must be click/type")
        }
        guard isActive, !isPaused else {
            throw DemoRecorderError.message("Observed input outside active Demo recording")
        }
        // A passive NSEvent listener supplies this timestamp. It never issues
        // key/mouse events and never receives/stores typed characters.
        return append(.operation, target: target, status: "native_input_observed",
                      operation: kind, observedAt: at)
    }

    func finish(outputReference: String?) -> [DemoEvent] {
        append(.stopRecording, status: "completed")
        isPaused = false
        startedAt = nil
        return events
    }

    private func append(
        _ primitive: DemoPrimitive,
        target: DemoTarget? = nil,
        text: String? = nil,
        durationMS: Int? = nil,
        status: String,
        operation: String? = nil,
        observedAt: Date? = nil
    ) -> DemoEvent {
        let observed = observedAt ?? clock()
        let atMS = Int(observed.timeIntervalSince1970 * 1000)
        let relativeMS = startedAt.map { Int(max(0, observed.timeIntervalSince($0) * 1000)) } ?? 0
        let event = DemoEvent(
            sequence: events.count,
            primitive: primitive,
            elapsedMS: relativeMS,
            target: target.map(\.summary),
            frame: target?.rect.map(DemoFrame.init),
            text: text,
            durationMS: durationMS,
            status: status,
            operation: operation,
            atUnixMS: operation == nil ? nil : atMS,
            earliestMS: operation == nil ? nil : atMS,
            latestMS: operation == nil ? nil : atMS,
            timingBasis: operation == nil ? nil : "native_input_observed"
        )
        events.append(event)
        return event
    }

    private var elapsedMilliseconds: Int {
        guard let startedAt else { return 0 }
        return Int(max(0, clock().timeIntervalSince(startedAt) * 1000))
    }
}
