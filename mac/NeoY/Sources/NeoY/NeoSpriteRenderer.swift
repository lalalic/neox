import AppKit
import SceneKit

/// A real, fully local 3D character. No WebKit, downloads, model hosting, or new permissions.
@MainActor
final class NeoSpriteRenderer: SCNView {
    enum Appearance { case robot, chibiPrototype }

    var onClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var onRightClick: ((NSEvent) -> Void)?
    var onDragStarted: (() -> Void)?
    var onDragFinished: (() -> Void)?

    private let character = SCNNode()
    // The action timeline must never become the source of the model's world position.
    private let restPosition = SCNVector3(0, 0.04, 0)
    let head = SCNNode()
    private let builtInHead = SCNNode()
    private var builtInHeadAccessories: [SCNNode] = []
    private var appliedBody: SCNNode?
    private var appliedExtras: [SCNNode] = []
    private var appliedHidden: [SCNNode] = []
    private var appliedJointRest: [(SCNNode, SCNVector3)] = []
    private var appliedMouth: SCNNode?
    private(set) var livingBody: NeoSpriteLivingBody?
    private var appliedMouthRadii = SCNVector3(1, 1, 1)
    private var builtInBody: [SCNNode] = []
    private var builtInBodyBounds = (min: SCNVector3(-0.6, -1, -0.5), max: SCNVector3(0.6, 1, 0.5))
    private(set) var arms: [SCNNode] = []
    private(set) var legs: [SCNNode] = []
    private var mouth: SCNNode?
    private var chibiRig: NeoSpriteChibiRig?
    private var currentPose: NeoSpritePose = .idle
    private var lastMood: NeoSpriteMood = .idle
    private var speakingOverlay = false
    private let leftEye = SCNNode()
    private let rightEye = SCNNode()
    private let eyeMaterial = SCNMaterial()
    private let heartMaterial = SCNMaterial()
    private let reduceMotion: Bool
    private var dragStart: NSPoint?
    private var windowStart: NSPoint?
    private var didDrag = false
    private var pendingSingleClick: DispatchWorkItem?

    override init(frame: NSRect, options: [String: Any]? = nil) {
        reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        super.init(frame: frame, options: options)
        setupScene(appearance: .robot)
    }

    init(frame: NSRect, appearance: Appearance, reduceMotion: Bool? = nil) {
        self.reduceMotion = reduceMotion ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        super.init(frame: frame, options: nil)
        setupScene(appearance: appearance)
    }

    required init?(coder: NSCoder) {
        reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        super.init(coder: coder)
        setupScene(appearance: .robot)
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

    private func setupScene(appearance: Appearance) {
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

        eyeMaterial.lightingModel = .constant
        heartMaterial.lightingModel = .constant
        setGlow(.systemTeal)
        head.name = "NeoSpriteHead"
        character.position = restPosition

        switch appearance {
        case .robot:
            setupRobot()
        case .chibiPrototype:
            // Keep the face readable at desktop scale, with headroom for the jump.
            camera.camera?.orthographicScale = 1.77
            softLight.light?.intensity = 525
            fill.light?.color = NSColor(white: 0.54, alpha: 1)
            let rig = NeoSpriteChibiRig.install(character: character, head: head, glow: heartMaterial)
            chibiRig = rig
            arms = rig.arms
            legs = rig.legs
            if !reduceMotion {
                let blink = SCNAction.repeatForever(.sequence([
                    .wait(duration: 3.8),
                    .customAction(duration: 0.085) { node, time in
                        node.scale.y = 1 - 0.92 * min(time / 0.085, 1)
                    },
                    .customAction(duration: 0.12) { node, time in
                        node.scale.y = 0.08 + 0.92 * min(time / 0.12, 1)
                    }
                ]))
                for eye in rig.eyes { eye.runAction(blink, forKey: "chibiBlink") }
            }
        }
        let stockNodes = head.childNodes
        builtInHead.name = "NeoSpriteBuiltInHead"
        head.addChildNode(builtInHead)
        for node in stockNodes { builtInHead.addChildNode(node) }
        apply(.idle)
        builtInBody = character.childNodes
        let (lo, hi) = character.boundingBox
        if hi.y > lo.y { builtInBodyBounds = (lo, hi) }
    }

    /// Fit and rig a verified Studio model to this Sprite without touching
    /// the scene, so a commit can prebuild it before persisting.
    func prepareBody(_ model: NeoSpriteModelAsset.Model) -> NeoSpriteModelRig {
        let (lo, hi) = builtInBodyBounds
        return NeoSpriteModelRig.build(model, fittingMin: SIMD3(Float(lo.x), Float(lo.y), Float(lo.z)),
                                       max: SIMD3(Float(hi.x), Float(hi.y), Float(hi.z)))
    }

    /// Replace the visible Sprite with a rigged Studio model. The model is
    /// skinned to the Sprite's own head, arm and leg joints (moved to the
    /// model's neck, shoulders and hips), so every existing pose and the
    /// whole-body motion drive it; its eyes blink and its mouth talks.
    /// Built-in meshes are hidden, and restored exactly on revert.
    func replaceBodyAppearance(with rig: NeoSpriteModelRig?) {
        appliedBody?.removeFromParentNode()
        appliedBody = nil
        for node in appliedExtras { node.removeFromParentNode() }
        appliedExtras = []
        appliedMouth = nil
        let wasLiving = livingBody != nil
        livingBody?.stop()
        livingBody?.node.removeFromParentNode()
        livingBody = nil
        for (node, position) in appliedJointRest { node.position = position }
        appliedJointRest = []
        for node in appliedHidden { node.isHidden = false }
        appliedHidden = []
        defer { updateMouthAnimation(); setNeedsDisplay(bounds) }
        guard let rig else {
            if wasLiving { restartPose() }
            return
        }
        if let living = rig.living {
            for node in builtInBody { if !node.isHidden { node.isHidden = true; appliedHidden.append(node) } }
            let (lo, hi) = builtInBodyBounds
            let body = NeoSpriteLivingBody(living, fittingMin: lo, max: hi)
            character.addChildNode(body.node)
            livingBody = body
            restartPose()
            body.start(reduceMotion: reduceMotion)
            return
        }
        if wasLiving { restartPose() }

        let joints = [head] + arms + legs
        func hide(_ node: SCNNode) { if !node.isHidden { node.isHidden = true; appliedHidden.append(node) } }
        for node in builtInBody where !joints.contains(where: { $0 === node }) { hide(node) }
        for joint in joints { joint.childNodes.forEach(hide) }

        let anatomy = rig.anatomy
        func place(_ node: SCNNode, _ point: SIMD3<Float>) -> SIMD3<Float> {
            appliedJointRest.append((node, node.position))
            node.position = SCNVector3(point)
            return point
        }
        func side(_ nodes: [SCNNode], left: Bool) -> SCNNode? {
            nodes.first { (Float($0.position.x) < 0) == left } ?? (left ? nodes.first : nodes.last)
        }
        let torso = SCNNode()
        torso.name = "NeoSpriteAppliedTorso"
        character.addChildNode(torso)
        appliedExtras.append(torso)
        var bones: [SCNNode] = [torso, head]
        var rest: [SIMD3<Float>] = [.zero, place(head, anatomy.neck)]
        let limbs = [side(arms, left: true), side(arms, left: false), side(legs, left: true), side(legs, left: false)]
        for (index, limb) in limbs.enumerated() {
            let left = index % 2 == 0
            let point = index < 2 ? anatomy.shoulder(left: left) : anatomy.hip(left: left)
            if let limb, !bones.contains(where: { $0 === limb }) {
                bones.append(limb)
                rest.append(place(limb, point))
            } else {
                bones.append(torso)
                rest.append(.zero)
            }
        }
        var root = matrix_identity_float4x4
        root.columns.3 = SIMD4(Float(restPosition.x), Float(restPosition.y), Float(restPosition.z), 1)
        if let parent = character.parent { root = simd_float4x4(parent.simdWorldTransform) * root }

        let holder = SCNNode()
        holder.name = "NeoSpriteAppliedModel"
        for node in rig.skinnedNodes(bones: bones, restRoot: root, restJoints: rest) { holder.addChildNode(node) }
        character.addChildNode(holder)
        appliedBody = holder

        func feature(_ f: NeoSpriteModelRig.Feature, _ name: String) -> SCNNode {
            let sphere = SCNSphere(radius: 1)
            sphere.segmentCount = 24
            let paint = SCNMaterial()
            paint.lightingModel = .lambert
            paint.diffuse.contents = NSColor(calibratedRed: CGFloat(f.color.x), green: CGFloat(f.color.y),
                                             blue: CGFloat(f.color.z), alpha: 1)
            sphere.firstMaterial = paint
            let node = SCNNode(geometry: sphere)
            node.name = name
            node.position = SCNVector3(f.center - anatomy.neck)
            node.scale = SCNVector3(f.radii)
            node.isHidden = true
            head.addChildNode(node)
            appliedExtras.append(node)
            return node
        }
        for lid in rig.lids {
            let node = feature(lid, "NeoSpriteAppliedEyelid")
            guard !reduceMotion else { continue }
            let open = CGFloat(lid.radii.y)
            node.runAction(.repeatForever(.sequence([
                .wait(duration: 3.8),
                .customAction(duration: 0.085) { node, time in
                    node.isHidden = false
                    node.scale.y = open * max(0.05, min(time / 0.085, 1))
                },
                .customAction(duration: 0.12) { node, time in
                    node.scale.y = open * max(0.05, 1 - min(time / 0.12, 1))
                },
                .run { $0.isHidden = true }
            ])), forKey: "modelBlink")
        }
        if let mouth = rig.mouth {
            appliedMouth = feature(mouth, "NeoSpriteAppliedMouth")
            appliedMouthRadii = SCNVector3(mouth.radii)
        }
    }

    private func setupRobot() {
        let shell = material(NSColor(calibratedRed: 0.86, green: 0.94, blue: 1, alpha: 1),
                             metal: 0.17, roughness: 0.22)
        let dark = material(NSColor(calibratedRed: 0.05, green: 0.11, blue: 0.20, alpha: 1),
                            metal: 0.3, roughness: 0.15)
        let seam = material(NSColor(calibratedRed: 0.32, green: 0.51, blue: 0.67, alpha: 1),
                            metal: 0.4, roughness: 0.36)

        // Body and limbs are separate meshes, so animation can evolve without rig files.
        ellipsoid(0.42, scale: SCNVector3(1, 1.05, 0.74),
                  at: SCNVector3(0, -0.54, -0.05), material: shell, parent: character)
        for side: Float in [-1, 1] {
            let arm = SCNNode()
            arm.position = SCNVector3(side * 0.51, -0.36, 0)
            character.addChildNode(arm)
            ellipsoid(0.16, scale: SCNVector3(0.75, 1.3, 0.8),
                      at: SCNVector3(0, -0.17, 0), material: shell, parent: arm)
            arms.append(arm)
            let leg = SCNNode()
            leg.position = SCNVector3(side * 0.23, -0.78, 0)
            character.addChildNode(leg)
            ellipsoid(0.13, scale: SCNVector3(0.8, 1.1, 0.8),
                      at: SCNVector3(0, -0.09, 0), material: shell, parent: leg)
            ellipsoid(0.17, scale: SCNVector3(1, 0.55, 0.9),
                      at: SCNVector3(0, -0.22, 0.09), material: seam, parent: leg)
            legs.append(leg)
            // The two side caps belong to the stock head visually, although
            // their existing attachment to the body is deliberately preserved.
            let sideCap = ellipsoid(0.16, scale: SCNVector3(0.7, 1.15, 0.7),
                                    at: SCNVector3(side * 0.68, 0.26, -0.04), material: shell, parent: character)
            sideCap.name = "NeoSpriteBuiltInHeadSideCap"
            builtInHeadAccessories.append(sideCap)
        }
        ellipsoid(0.12, scale: SCNVector3(1, 1, 0.35),
                  at: SCNVector3(0, -0.56, 0.27), material: heartMaterial, parent: character)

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
        mouth = ellipsoid(0.055, scale: SCNVector3(1.5, 0.30, 0.22),
                          at: SCNVector3(0, -0.18, 0.64), material: eyeMaterial, parent: head)
        mouth?.name = "NeoSpriteMouth"
        head.position.y = 0.34
        let antenna = SCNCylinder(radius: 0.045, height: 0.20)
        antenna.firstMaterial = seam
        let antennaNode = SCNNode(geometry: antenna)
        antennaNode.position = SCNVector3(0, 0.90, 0)
        character.addChildNode(antennaNode)
        let antennaGlow = ellipsoid(0.08, scale: SCNVector3(1, 1, 1),
                                    at: SCNVector3(0, 1.05, 0), material: heartMaterial, parent: character)
        builtInHeadAccessories.append(contentsOf: [antennaNode, antennaGlow])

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
        character.scale = SCNVector3(1, 1, 1)
        character.eulerAngles = SCNVector3Zero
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
        // A character with feet stands on them; only the robot hovers.
        guard !reduceMotion, livingBody == nil else { return }
        lastMood = mood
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

    /// Hand the current pose to a newly applied or restored body.
    private func restartPose() {
        let pose = currentPose
        currentPose = pose == .idle ? .walk : .idle
        character.removeAllActions()
        if livingBody == nil { apply(lastMood) } else { character.position = restPosition }
        setPose(pose)
    }

    /// Apply a timed cue supplied by the preview/player, not by an assumed voice rhythm.
    func setChibiMouthShape(_ shape: NeoSpriteChibiRig.MouthShape) {
        chibiRig?.setMouthShape(shape)
        livingBody?.setMouth(shape.expression)
        if let appliedMouth {
            appliedMouth.removeAction(forKey: "talk")
            appliedMouth.isHidden = shape == .rest || shape == .closed
            appliedMouth.scale = SCNVector3(appliedMouthRadii.x * shape.scale.x,
                                            appliedMouthRadii.y * shape.scale.y * 2.2, appliedMouthRadii.z)
        }
    }

    /// Deterministic pose sampling for the isolated prototype renders.
    func setChibiBlink(_ closed: Bool) {
        for eye in chibiRig?.eyes ?? [] { eye.removeAction(forKey: "chibiBlink") }
        chibiRig?.setBlink(closed)
    }

    func setTalkingOverlay(_ enabled: Bool) {
        guard speakingOverlay != enabled else { return }
        speakingOverlay = enabled
        updateMouthAnimation()
    }

    private func updateMouthAnimation() {
        livingBody?.setTalking(speakingOverlay || currentPose == .speaking)
        mouth?.removeAllActions()
        mouth?.scale = SCNVector3(1.5, 0.30, 0.22)
        if let appliedMouth {
            appliedMouth.removeAllActions()
            appliedMouth.isHidden = true
            appliedMouth.scale = appliedMouthRadii
            if !reduceMotion, speakingOverlay || currentPose == .speaking {
                // Open and close the model's mouth while Neo speaks.
                let open = appliedMouthRadii.y
                appliedMouth.isHidden = false
                appliedMouth.runAction(.repeatForever(.sequence([
                    .customAction(duration: 0.13) { node, time in
                        node.scale.y = open * (0.3 + 1.4 * min(time / 0.13, 1))
                    },
                    .customAction(duration: 0.15) { node, time in
                        node.scale.y = open * (1.7 - 1.4 * min(time / 0.15, 1))
                    }
                ])), forKey: "talk")
            }
        }
        guard !reduceMotion, speakingOverlay || currentPose == .speaking else { return }
        mouth?.runAction(.repeatForever(.sequence([
            .scale(to: 1.5, duration: 0.13),
            .scale(to: 0.8, duration: 0.15)
        ])), forKey: "talk")
    }

    func setPose(_ pose: NeoSpritePose) {
        guard currentPose != pose else { return }
        currentPose = pose
        defer { updateMouthAnimation() }
        for limb in arms + legs {
            limb.removeAllActions()
            limb.eulerAngles = SCNVector3Zero
        }
        mouth?.removeAllActions()
        mouth?.scale = SCNVector3(1.5, 0.30, 0.22)
        head.removeAction(forKey: "pose")
        head.removeAction(forKey: "observe")
        head.removeAction(forKey: "peek")
        head.eulerAngles = SCNVector3Zero
        character.removeAction(forKey: "twirl")
        character.removeAction(forKey: "celebrate")
        character.removeAction(forKey: "sit")
        character.eulerAngles = SCNVector3Zero
        character.scale = SCNVector3(1, 1, 1)
        if pose != .jump { character.position = restPosition }
        if let livingBody {
            let (clip, speed, then) = pose.performance
            livingBody.play(clip, speed: speed, then: then)
            return
        }
        if reduceMotion {
            // Static, nonanimated accessibility fallback still shows sitting.
            if pose == .sit {
                character.position.y = restPosition.y - 0.15
                character.scale = SCNVector3(0.82, 0.82, 0.82)
                for (index, leg) in legs.enumerated() {
                    leg.eulerAngles.z = index == 0 ? 0.65 : -0.65
                }
            }
            return
        }

        if pose == .walk || pose == .run || pose == .recovering {
            let running = pose == .run
            let period = running ? 0.18 : 0.36
            let swing: CGFloat = running ? 0.65 : 0.34
            for (index, limb) in (arms + legs).enumerated() {
                let sign: CGFloat = index % 2 == 0 ? 1 : -1
                limb.runAction(.repeatForever(.sequence([
                    .rotateTo(x: 0, y: 0, z: swing * sign, duration: period),
                    .rotateTo(x: 0, y: 0, z: -swing * sign, duration: period)
                ])), forKey: "gait")
            }
        }
        if pose == .hover || pose == .glide || pose == .orbit {
            // Lifted arms and tucked legs make flight visibly different from a run.
            for (index, arm) in arms.enumerated() {
                let angle: CGFloat = index == 0 ? -0.68 : 0.68
                arm.runAction(.repeatForever(.sequence([
                    .rotateTo(x: 0, y: 0, z: angle, duration: 0.55),
                    .rotateTo(x: 0, y: 0, z: angle * 0.82, duration: 0.55)
                ])), forKey: "flight")
            }
            for (index, leg) in legs.enumerated() {
                leg.runAction(.rotateTo(x: 0, y: 0,
                                        z: index == 0 ? 0.15 : -0.15, duration: 0.30))
            }
        }
        if pose == .wave {
            // Lift the +x arm out to the side (positive z swings a
            // hanging +x arm outward, as in flight) and wag it there.
            if let arm = arms.last {
                arm.runAction(.repeatForever(.sequence([
                    .rotateTo(x: 0, y: 0, z: 1.35, duration: 0.24),
                    .rotateTo(x: 0, y: 0, z: 0.95, duration: 0.24)
                ])), forKey: "wave")
            }
        }
        if pose == .sit {
            character.removeAction(forKey: "float")
            // Bend the hips, extend little feet and lower the body beside the
            // object. Keep absolute rest anchors so transitions never drift.
            character.runAction(.group([
                .scale(to: 0.82, duration: 0.38),
                .move(to: SCNVector3(0, restPosition.y - 0.15, 0), duration: 0.38)
            ]), forKey: "sit")
            for (index, leg) in legs.enumerated() {
                leg.runAction(.rotateTo(x: -0.38, y: 0,
                                        z: index == 0 ? 0.65 : -0.65, duration: 0.36))
            }
            for (index, arm) in arms.enumerated() {
                arm.runAction(.rotateTo(x: 0, y: 0,
                                        z: index == 0 ? 0.18 : -0.18, duration: 0.36))
            }
        }
        if pose == .observe {
            head.runAction(.repeatForever(.sequence([
                .rotateTo(x: 0, y: 0.18, z: -0.11, duration: 0.65),
                .rotateTo(x: 0, y: -0.11, z: 0.08, duration: 0.75)
            ])), forKey: "observe")
        }
        if pose == .peek {
            head.runAction(.repeatForever(.sequence([
                .rotateTo(x: 0, y: -0.22, z: -0.28, duration: 0.43),
                .rotateTo(x: 0, y: 0.10, z: 0.03, duration: 0.56)
            ])), forKey: "peek")
        }
        if pose == .twirl {
            // Named action + absolute reset prevents the original sprite drift.
            character.runAction(.rotateBy(x: 0, y: 2 * .pi, z: 0, duration: 0.95), forKey: "twirl")
        }
        if pose == .working {
            // Alternating hand motions signal actual tool activity without text.
            for (index, arm) in arms.enumerated() {
                let direction: CGFloat = index == 0 ? -1 : 1
                arm.runAction(.repeatForever(.sequence([
                    .rotateTo(x: 0, y: 0, z: direction * 0.35, duration: 0.45),
                    .rotateTo(x: 0, y: 0, z: -direction * 0.15, duration: 0.45)
                ])), forKey: "work")
            }
        }
        if pose == .listening {
            head.runAction(.rotateTo(x: 0, y: 0, z: -0.17, duration: 0.22), forKey: "pose")
        }
        if pose == .jump {
            character.removeAction(forKey: "float")
            character.position = restPosition
            character.runAction(.sequence([
                .move(to: SCNVector3(0, restPosition.y + 0.52, 0), duration: 0.23),
                .move(to: restPosition, duration: 0.30)
            ]), forKey: "celebrate")
            for (i, arm) in arms.enumerated() {
                let sign: CGFloat = i == 0 ? -1 : 1
                arm.runAction(.rotateTo(x: 0, y: 0, z: sign * 0.8, duration: 0.20))
            }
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
        if hypot(dx, dy) > 3 && !didDrag {
            didDrag = true
            onDragStarted?()
        }
        guard didDrag else { return }
        window?.setFrameOrigin(NSPoint(x: windowStart.x + dx, y: windowStart.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil; windowStart = nil }
        if didDrag {
            pendingSingleClick?.cancel()
            onDragFinished?()
            return
        }
        if event.clickCount > 1 {
            pendingSingleClick?.cancel()
            pendingSingleClick = nil
            onDoubleClick?()
        } else {
            // First mouseUp also occurs in a double-click. Do not launch an
            // unexpected microphone permission prompt when opening Setup.
            pendingSingleClick?.cancel()
            let click = DispatchWorkItem { [weak self] in self?.onClick?() }
            pendingSingleClick = click
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: click)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        pendingSingleClick?.cancel()
        onRightClick?(event)
    }
}
