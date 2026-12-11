import AppKit

/// Jev supplies a bounded *gesture*, not coordinates, permissions or tool calls.
/// The local Mac owns route planning, cursor avoidance and display geometry.
enum NeoSpritePose: Equatable, Sendable {
    case idle, walk, run, jump, working, listening, speaking, recovering
    case glide, orbit, hover, wave, twirl, sit, observe, peek
}

struct NeoSpriteMotion {
    private var waypoint: NSPoint?
    private var waypointIndex = 0
    private var previousPose: NeoSpritePose?
    private var previousVisible: NSRect?
    private var orbitAnchor: NSPoint?
    private var orbitAngle: CGFloat = 0

    /// Normalized screen waypoints visit all quadrants, not only the bottom.
    /// The route is independent of the remote model and never teleports.
    private static let itinerary: [(CGFloat, CGFloat)] = [
        (0.20, 0.78), (0.83, 0.25), (0.46, 0.94),
        (0.11, 0.39), (0.87, 0.69), (0.39, 0.12),
        (0.71, 0.46), (0.12, 0.88), (0.78, 0.12)
    ]

    mutating func resetRoute() {
        waypoint = nil
        orbitAnchor = nil
        orbitAngle = 0
        previousPose = nil
    }

    mutating func advance(position: NSPoint, size: NSSize, visible: NSRect,
                          cursor: NSPoint, seconds: TimeInterval,
                          pose: NeoSpritePose, destination: NSPoint? = nil) -> NSPoint {
        let minX = visible.minX + 12
        let maxX = max(minX, visible.maxX - size.width - 12)
        let minY = visible.minY + 12
        let maxY = max(minY, visible.maxY - size.height - 12)
        func bounded(_ p: NSPoint) -> NSPoint {
            NSPoint(x: min(max(p.x, minX), maxX), y: min(max(p.y, minY), maxY))
        }
        let current = bounded(position)
        // A chosen screen element/region is a temporary local destination.
        // The model cannot place the window outside the screen, chase the
        // pointer, or move it during spoken conversation.
        if let destination, pose != .speaking && pose != .listening {
            let target = bounded(destination)
            let distance = hypot(target.x - current.x, target.y - current.y)
            guard distance > 2 else { return current }
            let speed: CGFloat = pose == .run ? 175 :
                (pose == .glide || pose == .orbit ? 115 : 85)
            let limit = speed * CGFloat(min(max(seconds, 0), 0.15))
            guard limit > 0 else { return current }
            if NSRect(origin: current, size: size).contains(cursor) { return current }
            let next = bounded(approach(current, target: target, limit: limit))
            if NSRect(origin: next, size: size).insetBy(dx: -34, dy: -30).contains(cursor) {
                return current
            }
            return next
        }
        if pose != previousPose || visible != previousVisible {
            waypoint = nil
            orbitAnchor = nil
            orbitAngle = 0
            previousPose = pose
            previousVisible = visible
        }
        let speed: CGFloat
        switch pose {
        case .walk: speed = 58
        case .run: speed = 175
        case .recovering: speed = 75
        case .glide: speed = 115
        case .orbit: speed = 95
        default: return current // talking, listening, hovering and celebrations stay in place
        }
        let dt = CGFloat(min(max(seconds, 0), 0.15))
        guard dt > 0, maxX > minX, maxY > minY else { return current }
        // Do not slide out from under a click while the pointer is on Neo.
        if NSRect(origin: current, size: size).contains(cursor) { return current }
        let candidate: NSPoint
        if pose == .orbit {
            if orbitAnchor == nil { orbitAnchor = current }
            // Continuous local 2D ellipse, anchored at the current position.
            // Small orbit stays fully bounded even when started in a corner.
            orbitAngle += dt * 1.05
            let base = orbitAnchor ?? current
            let radiusX = min(72, (maxX - minX) / 4)
            let radiusY = min(55, (maxY - minY) / 4)
            let orbitPoint = bounded(NSPoint(x: base.x + radiusX * (cos(orbitAngle) - 1),
                                             y: base.y + radiusY * sin(orbitAngle)))
            candidate = approach(current, target: orbitPoint, limit: speed * dt)
        } else {
            if waypoint == nil || distance(current, waypoint!) < 18 {
                waypoint = nextWaypoint(minX: minX, maxX: maxX, minY: minY, maxY: maxY)
            }
            candidate = approach(current, target: waypoint!, limit: speed * dt)
        }
        let next = bounded(candidate)
        let expanded = NSRect(origin: next, size: size).insetBy(dx: -34, dy: -30)
        if expanded.contains(cursor) {
            // Change direction rather than follow the pointer across an input.
            // When already near the cursor, retreat in the opposite direction.
            waypoint = nil
            orbitAnchor = nil
            let awayX = current.x + size.width / 2 - cursor.x
            let awayY = current.y + size.height / 2 - cursor.y
            let magnitude = max(hypot(awayX, awayY), 1)
            let retreat = bounded(NSPoint(x: current.x + awayX / magnitude * speed * dt,
                                          y: current.y + awayY / magnitude * speed * dt))
            // If a retreat is impossible at the edge, hold instead of covering the pointer.
            if distance(retreat, current) < 0.1 { return current }
            return retreat
        }
        return next
    }

    private mutating func nextWaypoint(minX: CGFloat, maxX: CGFloat,
                                       minY: CGFloat, maxY: CGFloat) -> NSPoint {
        let unit = Self.itinerary[waypointIndex % Self.itinerary.count]
        waypointIndex += 1
        return NSPoint(x: minX + unit.0 * (maxX - minX),
                       y: minY + unit.1 * (maxY - minY))
    }

    private func distance(_ a: NSPoint, _ b: NSPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    private func approach(_ a: NSPoint, target b: NSPoint, limit: CGFloat) -> NSPoint {
        let d = distance(a, b)
        guard d > 0.0001 else { return a }
        let ratio = min(1, limit / d)
        return NSPoint(x: a.x + (b.x - a.x) * ratio,
                       y: a.y + (b.y - a.y) * ratio)
    }
}
