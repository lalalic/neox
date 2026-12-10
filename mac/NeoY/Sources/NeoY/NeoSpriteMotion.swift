import AppKit

/// Desktop movement remains local, deterministic, and bounded by the visible screen.
/// The agent/event bus never supplies window coordinates.
enum NeoSpritePose: Equatable {
    case idle, walk, run, jump, working, listening, speaking, recovering
}

struct NeoSpriteMotion {
    private(set) var direction: CGFloat = -1

    mutating func advance(position: NSPoint, size: NSSize, visible: NSRect,
                          cursor: NSPoint, seconds: TimeInterval,
                          pose: NeoSpritePose) -> NSPoint {
        let minX = visible.minX + 12
        let maxX = max(minX, visible.maxX - size.width - 12)
        let currentX = min(max(position.x, minX), maxX)
        guard pose == .walk || pose == .run || pose == .recovering else {
            return NSPoint(x: currentX, y: min(max(position.y, visible.minY),
                                              max(visible.minY, visible.maxY - size.height)))
        }
        let speed: CGFloat = pose == .run ? 175 : (pose == .recovering ? 75 : 43)
        let delta = speed * CGFloat(min(max(seconds, 0), 0.15))
        // Roam along the bottom of the screen; don't patrol over editors or menus.
        let ground = min(visible.maxY - size.height, visible.minY + 56)
        // Respect manually placed sprites above the bottom patrol band.
        guard position.y <= ground + 20 else { return position }
        let nextY = min(max(position.y, visible.minY), max(ground, visible.minY))
        var candidate = currentX + direction * delta
        if candidate <= minX || candidate >= maxX {
            direction *= -1
            candidate = min(max(candidate, minX), maxX)
        }
        let future = NSRect(x: candidate, y: nextY, width: size.width, height: size.height)
        // Never chase the pointer into a click target or trap the cursor.
        if future.insetBy(dx: -32, dy: -20).contains(cursor) {
            direction *= -1
            candidate = currentX
        }
        return NSPoint(x: candidate, y: nextY)
    }

    mutating func reverse() { direction *= -1 }
}
