import Foundation

/// A recording plan (录制计划): an ordered list of shots the owner records
/// one by one. Version 1 is the original camera-only Capture Tour manifest;
/// version 2 adds screen recording, spoken script lines and on-screen steps.
/// Keys are snake_case JSON so agents can write plans by hand.
public struct CaptureTourManifest: Codable, Sendable, Equatable {
    /// "record-plan" in a `.rp.json` file: a light check that the file is a
    /// recording plan. Kept when the plan is saved again.
    public var type: String?
    public var version: Int
    public var tourID: String
    public var title: String
    public var language: String?
    public var source: CaptureTourSource?
    public var shots: [CaptureShot]

    public init(version: Int = 2, tourID: String, title: String, language: String? = "zh",
                source: CaptureTourSource? = nil, shots: [CaptureShot], type: String? = nil) {
        self.type = type
        self.version = version
        self.tourID = tourID
        self.title = title
        self.language = language
        self.source = source
        self.shots = shots
    }

    enum CodingKeys: String, CodingKey { case type, version, tourID = "tour_id", title, language, source, shots }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decodeIfPresent(String.self, forKey: .type)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        tourID = try c.decode(String.self, forKey: .tourID)
        title = try c.decode(String.self, forKey: .title)
        language = try c.decodeIfPresent(String.self, forKey: .language)
        source = try c.decodeIfPresent(CaptureTourSource.self, forKey: .source)
        shots = try c.decode([CaptureShot].self, forKey: .shots)
    }

    /// "zh" unless the plan says "en".
    public var speechLanguage: String { language?.lowercased().hasPrefix("en") == true ? "en" : "zh" }

    public func validated() throws -> CaptureTourManifest {
        guard version == 1 || version == 2 else { throw RecordingPlanError.invalid("version must be 1 or 2") }
        guard Self.isSafeID(tourID) else {
            throw RecordingPlanError.invalid("tour_id must be 1-64 letters, digits, '-', '_' or '.'")
        }
        guard !title.trimmingCharacters(in: .whitespaces).isEmpty, !shots.isEmpty else {
            throw RecordingPlanError.invalid("title and at least one shot are required")
        }
        guard shots.count <= 200 else { throw RecordingPlanError.invalid("a plan holds at most 200 shots") }
        var ids = Set<String>()
        for shot in shots {
            guard Self.isSafeID(shot.id), ids.insert(shot.id).inserted else {
                throw RecordingPlanError.invalid("shot ids must be unique, 1-64 letters, digits, '-', '_' or '.': \(shot.id)")
            }
            guard CaptureShot.kinds.contains(shot.kind) else {
                throw RecordingPlanError.invalid("shot \(shot.id): kind must be one of \(CaptureShot.kinds.sorted().joined(separator: ", "))")
            }
            if let duration = shot.targetDurationS, duration < 0 || duration > 1800 {
                throw RecordingPlanError.invalid("shot \(shot.id): target_duration_s must be 0-1800")
            }
        }
        return self
    }

    /// IDs become folder names, so keep them to a safe, portable alphabet.
    public static func isSafeID(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 64, value != ".", value != ".." else { return false }
        return value.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || "-_.".unicodeScalars.contains($0)
        }
    }
}

public struct CaptureTourSource: Codable, Sendable, Equatable {
    public var kind: String
    public var path: String?
    public var sha256: String?
    public var generatedAt: String?

    public init(kind: String, path: String? = nil, sha256: String? = nil, generatedAt: String? = nil) {
        self.kind = kind; self.path = path; self.sha256 = sha256; self.generatedAt = generatedAt
    }

    enum CodingKeys: String, CodingKey { case kind, path, sha256, generatedAt = "generated_at" }
}

public struct CaptureShot: Codable, Sendable, Equatable, Identifiable {
    /// screen: the Mac display with the microphone. camera: the camera with the
    /// microphone. screen_camera: both, as two files. voice: microphone only.
    /// talking_head is the version 1 name for camera.
    public static let kinds: Set<String> = ["screen", "camera", "screen_camera", "voice", "talking_head"]

    public var id: String
    public var title: String
    public var kind: String
    public var instruction: String?
    /// What to say, one line per sentence.
    public var script: String?
    /// What to do on screen while talking, in order.
    public var actions: [String]?
    public var setup: String?
    public var priority: String?
    public var targetDurationS: Double?
    public var camera: String
    public var orientation: String
    public var lens: String
    public var framing: CaptureFraming?
    public var quality: CaptureQuality?
    public var notes: [String: String]?
    /// Footage that already exists for this shot, such as an automatic
    /// capture from the product's material library, so the owner can watch
    /// it and decide whether the shot still needs a human take.
    public var existing: [ExistingCapture]?

    public init(id: String, title: String, kind: String = "screen", instruction: String? = nil, script: String? = nil,
                actions: [String]? = nil, setup: String? = nil, priority: String? = nil, targetDurationS: Double? = nil,
                camera: String = "front", orientation: String = "landscape", lens: String = "default",
                framing: CaptureFraming? = nil, quality: CaptureQuality? = nil, notes: [String: String]? = nil,
                existing: [ExistingCapture]? = nil) {
        self.id = id; self.title = title; self.kind = kind; self.instruction = instruction; self.script = script
        self.actions = actions; self.setup = setup; self.priority = priority; self.targetDurationS = targetDurationS
        self.camera = camera; self.orientation = orientation; self.lens = lens; self.framing = framing
        self.quality = quality; self.notes = notes; self.existing = existing
    }

    enum CodingKeys: String, CodingKey {
        case id, title, kind, instruction, script, actions, setup, priority, targetDurationS = "target_duration_s"
        case camera, orientation, lens, framing, quality, notes, existing
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "talking_head"
        instruction = try c.decodeIfPresent(String.self, forKey: .instruction)
        // Accept the script either as one string or as a list of lines.
        if let lines = try? c.decodeIfPresent([String].self, forKey: .script) {
            script = lines.joined(separator: "\n")
        } else {
            script = try c.decodeIfPresent(String.self, forKey: .script)
        }
        actions = try c.decodeIfPresent([String].self, forKey: .actions)
        setup = try c.decodeIfPresent(String.self, forKey: .setup)
        priority = try c.decodeIfPresent(String.self, forKey: .priority)
        targetDurationS = try c.decodeIfPresent(Double.self, forKey: .targetDurationS)
        camera = try c.decodeIfPresent(String.self, forKey: .camera) ?? "front"
        orientation = try c.decodeIfPresent(String.self, forKey: .orientation) ?? "portrait"
        lens = try c.decodeIfPresent(String.self, forKey: .lens) ?? "default"
        framing = try c.decodeIfPresent(CaptureFraming.self, forKey: .framing)
        quality = try c.decodeIfPresent(CaptureQuality.self, forKey: .quality)
        notes = try c.decodeIfPresent([String: String].self, forKey: .notes)
        existing = try c.decodeIfPresent([ExistingCapture].self, forKey: .existing)
    }

    /// camera for the version 1 alias, otherwise the kind as written.
    public var captureKind: String { kind == "talking_head" ? "camera" : kind }
    public var recordsScreen: Bool { captureKind == "screen" || captureKind == "screen_camera" }
    public var recordsCamera: Bool { captureKind == "camera" || captureKind == "screen_camera" }

    /// Non-empty script lines, trimmed.
    public var scriptLines: [String] {
        (script ?? "").split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

/// A finished or partial recording made outside the plan (for example by an
/// automatic capture run). Paths are relative to the plan folder unless
/// absolute. `preview` is the edited cut with narration when one exists;
/// `video` is the raw picture.
public struct ExistingCapture: Codable, Sendable, Equatable, Identifiable {
    public var id: String { captureID ?? video ?? preview ?? title ?? "existing" }
    public var source: String
    public var captureID: String?
    public var title: String?
    /// VERIFIED, PARTIAL, PLANNED or another library status.
    public var status: String?
    public var statusLabel: String?
    public var producedOn: String?
    public var video: String?
    public var preview: String?
    public var markcut: String?
    public var images: [String]?
    public var durationS: Double?
    public var note: String?

    public init(source: String = "auto_capture", captureID: String? = nil, title: String? = nil, status: String? = nil,
                statusLabel: String? = nil, producedOn: String? = nil, video: String? = nil, preview: String? = nil,
                markcut: String? = nil, images: [String]? = nil, durationS: Double? = nil, note: String? = nil) {
        self.source = source; self.captureID = captureID; self.title = title; self.status = status
        self.statusLabel = statusLabel; self.producedOn = producedOn; self.video = video; self.preview = preview
        self.markcut = markcut; self.images = images; self.durationS = durationS; self.note = note
    }

    enum CodingKeys: String, CodingKey {
        case source, captureID = "capture_id", title, status, statusLabel = "status_label", producedOn = "produced_on"
        case video, preview, markcut, images, durationS = "duration_s", note
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "auto_capture"
        captureID = try c.decodeIfPresent(String.self, forKey: .captureID)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        statusLabel = try c.decodeIfPresent(String.self, forKey: .statusLabel)
        producedOn = try c.decodeIfPresent(String.self, forKey: .producedOn)
        video = try c.decodeIfPresent(String.self, forKey: .video)
        preview = try c.decodeIfPresent(String.self, forKey: .preview)
        markcut = try c.decodeIfPresent(String.self, forKey: .markcut)
        images = try c.decodeIfPresent([String].self, forKey: .images)
        durationS = try c.decodeIfPresent(Double.self, forKey: .durationS)
        note = try c.decodeIfPresent(String.self, forKey: .note)
    }

    /// True when there is something to watch.
    public var hasFootage: Bool { video != nil || preview != nil }
}

public struct CaptureFraming: Codable, Sendable, Equatable {
    public var subject: String?
    public var guide: String?
    public var position: String?
}

public struct CaptureQuality: Codable, Sendable, Equatable {
    public var faceRequired: Bool?
    public var warnIfTooNear: Bool?
    public var warnIfTooFar: Bool?
    public var warnIfDark: Bool?
    public var warnIfSoft: Bool?

    enum CodingKeys: String, CodingKey {
        case faceRequired = "face_required"
        case warnIfTooNear = "warn_if_too_near"
        case warnIfTooFar = "warn_if_too_far"
        case warnIfDark = "warn_if_dark"
        case warnIfSoft = "warn_if_soft"
    }
}

public enum RecordingPlanError: LocalizedError, Equatable {
    case invalid(String)
    public var errorDescription: String? { if case .invalid(let message) = self { message } else { nil } }
}
