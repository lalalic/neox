import AppKit
import SceneKit

/// A real, fully local 3D character. No WebKit, downloads, model hosting, or new permissions.
@MainActor
final class NeoSpriteRenderer: SCNView {
    var onClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var onRightClick: ((NSEvent) -> Void)?
    var onDragFinished: (() -> Void)?

    private let character = SCNNode()
    // The action timeline must never become the source of the model's world position.
    private let restPosition = SCNVector3(0, 0.04, 0)
    private let head = SCNNode()
    private let leftEye = SCNNode()
    private let rightEye = SCNNode()
    private let eyeMaterial = SCNMaterial()
    private let heartMaterial = SCNMaterial()
    private let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private var dragStart: NSPoint?
    private var windowStart: NSPoint?
    private var didDrag = false

    override init(frame: NSRect, options: [String: Any]? = nil) {
        super.init(frame: frame, options: options)
        setupScene()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupScene()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func material(_ color: NSColor, metal: CGFloat = 0, roughness: CGFloat = 0.4) -> SCNMaterial {
        let result = SCNMaterial()
        result.diffuse.contents = color
        result.metalness.contents = metal
        result.roughness.contents = roughness
        return result
    }

    @discardableResult
    private func ellipsoid(_ radius: CGFloat, scale: SCNVector3, at point: SCNVector3,
                           material: SCNMaterial, parent: SCNNode) -> SCNNode {
        let sphere = SCNSphere(radius: radius)
        sphere.segmentCount = 32
        sphere.firstMaterial = material
        let result = SCNNode(geometry: sphere)
        result.position = point
        result.scale = scale
        parent.addChildNode(result)
        return result
    }

    private func setupScene() {
        let world = SCNScene()
        world.background.contents = NSColor.clear
        scene = world
        backgroundColor = .clear
        layer?.backgroundColor = NSColor.clear.cgColor
        allowsCameraControl = false
        autoenablesDefaultLighting = false
        rendersContinuously = false
        preferredFramesPerSecond = 24
        isPlaying = true
        antialiasingMode = .multisampling2X

        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.usesOrthographicProjection = true
        camera.camera?.orthographicScale = 2.65
        camera.position = SCNVector3(0, 0.04, 5)
        world.rootNode.addChildNode(camera)
        pointOfView = camera

        let softLight = SCNNode()
        softLight.light = SCNLight()
        softLight.light?.type = .omni
        softLight.light?.intensity = 900
        softLight.position = SCNVector3(-3, 4, 6)
        world.rootNode.addChildNode(softLight)
        let fill = SCNNode()
        fill.light = SCNLight()
        fill.light?.type = .ambient
        fill.light?.color = NSColor(white: 0.65, alpha: 1)
        world.rootNode.addChildNode(fill)
        character.name = "NeoSpriteCharacter"
        world.rootNode.addChildNode(character)

        let shell = material(NSColor(calibratedRed: 0.86, green: 0.94, blue: 1, alpha: 1),
                             metal: 0.17, roughness: 0.22)
        let dark = material(NSColor(calibratedRed: 0.05, green: 0.11, blue: 0.20, alpha: 1),
                            metal: 0.3, roughness: 0.15)
        let seam = material(NSColor(calibratedRed: 0.32, green: 0.51, blue: 0.67, alpha: 1),
                            metal: 0.4, roughness: 0.36)
        eyeMaterial.lightingModel = .constant
        heartMaterial.lightingModel = .constant
        setGlow(.systemTeal)

        // Body and limbs are separate meshes, so animation can evolve without rig files.
        ellipsoid(0.42, scale: SCNVector3(1, 1.05, 0.74),
                  at: SCNVector3(0, -0.54, -0.05), material: shell, parent: character)
        for side: Float in [-1, 1] {
            ellipsoid(0.16, scale: SCNVector3(0.75, 1.4, 0.8),
                      at: SCNVector3(side * 0.54, -0.57, 0), material: shell, parent: character)
            ellipsoid(0.17, scale: SCNVector3(1, 0.55, 0.9),
                      at: SCNVector3(side * 0.22, -1.0, 0.09), material: seam, parent: character)
            ellipsoid(0.16, scale: SCNVector3(0.7, 1.15, 0.7),
                      at: SCNVector3(side * 0.68, 0.26, -0.04), material: shell, parent: character)
        }
        ellipsoid(0.12, scale: SCNVector3(1, 1, 0.35),
                  at: SCNVector3(0, -0.56, 0.27), material: heartMaterial, parent: character)

        head.name = "NeoSpriteHead"
        character.addChildNode(head)
        ellipsoid(0.67, scale: SCNVector3(1.08, 0.78, 0.75),
                  at: SCNVector3(0, 0, 0), material: shell, parent: head)
        ellipsoid(0.56, scale: SCNVector3(1.08, 0.61, 0.33),
                  at: SCNVector3(0, 0.0, 0.45), material: dark, parent: head)
        for side: Float in [-1, 1] {
            let eye = ellipsoid(0.105, scale: SCNVector3(0.85, 1.2, 0.38),
                                at: SCNVector3(side * 0.24, 0.045, 0.64),
                                material: eyeMaterial, parent: head)
            if side < 0 { leftEye.addChildNode(eye) } else { rightEye.addChildNode(eye) }
        }
        // A small centered mouth; not a flat photo or a static image sprite.
        ellipsoid(0.055, scale: SCNVector3(1.5, 0.30, 0.22),
                  at: SCNVector3(0, -0.18, 0.64), material: eyeMaterial, parent: head)
        head.position.y = 0.34
        let antenna = SCNCylinder(radius: 0.045, height: 0.20)
        antenna.firstMaterial = seam
        let antennaNode = SCNNode(geometry: antenna)
        antennaNode.position = SCNVector3(0, 0.90, 0)
        character.addChildNode(antennaNode)
        ellipsoid(0.08, scale: SCNVector3(1, 1, 1),
                  at: SCNVector3(0, 1.05, 0), material: heartMaterial, parent: character)
        character.position = restPosition

        if !reduceMotion {
            let blink = SCNAction.repeatForever(.sequence([
                .wait(duration: 3.8), .scale(to: 0.08, duration: 0.085),
                .scale(to: 1, duration: 0.12)
            ]))
            for eye in [leftEye, rightEye] {
                // Eye holder nodes keep the original eye mesh proportions intact.
                head.addChildNode(eye)
                eye.runAction(blink)
            }
        }
        apply(.idle)
    }

    private func setGlow(_ color: NSColor) {
        for glowing in [eyeMaterial, heartMaterial] {
            glowing.diffuse.contents = color
            glowing.emission.contents = color
        }
    }

    func apply(_ mood: NeoSpriteMood) {
        character.removeAllActions()
        head.removeAllActions()
        // Cancelling a relative action mid-flight can leave a permanent offset.
        // Reset the anchor on EVERY state change, not only with Reduce Motion.
        character.position = restPosition
        head.eulerAngles = SCNVector3Zero
        let glow: NSColor
        switch mood {
        case .idle: glow = .systemTeal
        case .working: glow = .cyan
        case .healing: glow = .systemPurple
        case .completed: glow = .systemGreen
        case .attention: glow = .systemOrange
        }
        setGlow(glow)
        guard !reduceMotion else { return }
        let amplitude: CGFloat = mood == .working ? 0.13 : 0.08
        let duration: TimeInterval = mood == .working ? 0.65 : 1.8
        character.runAction(.repeatForever(.sequence([
            .move(to: SCNVector3(0, restPosition.y + amplitude, 0), duration: duration),
            .move(to: restPosition, duration: duration)
        ])), forKey: "float")
        if mood == .healing || mood == .attention {
            head.runAction(.repeatForever(.sequence([
                .rotateTo(x: 0, y: 0, z: 0.11, duration: 0.42),
                .rotateTo(x: 0, y: 0, z: -0.11, duration: 0.84),
                .rotateTo(x: 0, y: 0, z: 0, duration: 0.42)
            ])), forKey: "look")
        }
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = NSEvent.mouseLocation
        windowStart = window?.frame.origin
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragStart, let windowStart else { return }
        let cursor = NSEvent.mouseLocation
        let dx = cursor.x - dragStart.x
        let dy = cursor.y - dragStart.y
        if hypot(dx, dy) > 3 { didDrag = true }
        guard didDrag else { return }
        window?.setFrameOrigin(NSPoint(x: windowStart.x + dx, y: windowStart.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil; windowStart = nil }
        if didDrag { onDragFinished?(); return }
        if event.clickCount > 1 { onDoubleClick?() } else { onClick?() }
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClick?(event)
    }
}
