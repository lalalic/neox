import AppKit
import SceneKit

/// Visual rig for a fictional Q-style character. All surfaces are 3D geometry;
/// the existing Sprite renderer retains ownership of poses and screen movement.
@MainActor
struct NeoSpriteChibiRig {
    enum MouthShape: CaseIterable {
        case rest, closed, open, wide, round

        var scale: SCNVector3 {
            switch self {
            case .rest: SCNVector3(1, 0.20, 1)
            case .closed: SCNVector3(0.83, 0.09, 1)
            case .open: SCNVector3(0.88, 0.94, 1)
            case .wide: SCNVector3(1.14, 0.52, 1)
            case .round: SCNVector3(0.59, 0.78, 1)
            }
        }
    }

    let arms: [SCNNode]
    let legs: [SCNNode]
    let eyes: [SCNNode]
    let mouth: SCNNode

    func setMouthShape(_ shape: MouthShape) {
        mouth.scale = shape.scale
    }

    func setBlink(_ closed: Bool) {
        for eye in eyes { eye.scale.y = closed ? 0.08 : 1 }
    }

    static func install(character: SCNNode, head: SCNNode, glow: SCNMaterial,
                        profile: NeoSpriteChibiProfile = .standard) -> Self {
        func color(_ hex: UInt32, roughness: CGFloat = 0.73) -> SCNMaterial {
            let material = SCNMaterial()
            material.lightingModel = .physicallyBased
            material.diffuse.contents = NSColor(
                srgbRed: CGFloat((hex >> 16) & 255) / 255,
                green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255,
                alpha: 1
            )
            material.roughness.contents = roughness
            return material
        }

        @discardableResult
        func piece(_ name: String, _ radii: SCNVector3, _ at: SCNVector3, _ material: SCNMaterial,
                   in parent: SCNNode) -> SCNNode {
            let shape = SCNSphere(radius: 1)
            shape.segmentCount = 32
            shape.firstMaterial = material
            let node = SCNNode(geometry: shape)
            node.name = name
            node.scale = radii
            node.position = at
            parent.addChildNode(node)
            return node
        }

        func joint(_ name: String, at point: SCNVector3, in parent: SCNNode) -> SCNNode {
            let node = SCNNode()
            node.name = name
            node.position = point
            parent.addChildNode(node)
            return node
        }

        let skin = color(0xF7B885)
        let ear = color(0xD68265)
        let blush = color(0xE8886E)
        let hair = color(0x2E2228)
        let hairHighlight = color(0x47343B)
        let eyeWhite = color(0xFFF4E3, roughness: 0.35)
        let iris = color(0x583A2C, roughness: 0.33)
        let ink = color(0x271B22)
        let mouthColor = color(0x4A202C)
        let lip = color(0xBD615A)
        let tongue = color(0xF08B8D)
        let jacket = color(0x2F8C87)
        let jacketDark = color(0x246560)
        let pants = color(0x333D55)
        let sole = color(0xA8ADA8)
        let shoes = color(0xF8EBD8)

        // Bring the head up into the Q-style silhouette. Negative Z is the back;
        // the hair and jacket fully wrap around to that side.
        head.position = SCNVector3(0, 0.43, 0)
        head.scale.x = profile.headWidth
        character.addChildNode(head)
        piece("ChibiNeck", SCNVector3(0.15, 0.18, 0.14), SCNVector3(0, -0.21, -0.015), skin, in: character)
        piece("ChibiTorso", SCNVector3(0.34, 0.42, 0.245), SCNVector3(0, -0.43, -0.015), jacket, in: character)
        piece("ChibiJacketHem", SCNVector3(0.301, 0.095, 0.233), SCNVector3(0, -0.73, -0.022), jacketDark, in: character)
        piece("ChibiShirt", SCNVector3(0.17, 0.235, 0.052), SCNVector3(0, -0.385, 0.198), shoes, in: character)
        piece("ChibiBadge", SCNVector3(0.048, 0.048, 0.019), SCNVector3(-0.167, -0.438, 0.218), glow, in: character)
        piece("ChibiCollarBack", SCNVector3(0.246, 0.13, 0.227), SCNVector3(0, -0.192, -0.078), jacketDark, in: character)
        piece("ChibiHip", SCNVector3(0.281, 0.124, 0.212), SCNVector3(0, -0.778, -0.035), pants, in: character)

        var arms: [SCNNode] = []
        var legs: [SCNNode] = []
        for (side, suffix) in [(CGFloat(-1), "L"), (CGFloat(1), "R")] {
            let shoulder = joint("ChibiShoulder" + suffix, at: SCNVector3(side * 0.319, -0.317, 0), in: character)
            let sleeve = piece("ChibiSleeve" + suffix, SCNVector3(0.106, 0.222, 0.106),
                               SCNVector3(side * 0.043, -0.148, -0.004), jacket, in: shoulder)
            sleeve.eulerAngles.z = side * 0.21
            piece("ChibiCuff" + suffix, SCNVector3(0.088, 0.057, 0.090),
                  SCNVector3(side * 0.073, -0.302, 0.003), jacketDark, in: shoulder)
            piece("ChibiHand" + suffix, SCNVector3(0.092, 0.104, 0.071),
                  SCNVector3(side * 0.080, -0.382, 0.026), skin, in: shoulder)
            arms.append(shoulder)

            let hip = joint("ChibiHip" + suffix, at: SCNVector3(side * 0.145, -0.795, -0.036), in: character)
            piece("ChibiTrouser" + suffix, SCNVector3(0.112, 0.156, 0.113),
                  SCNVector3(0, -0.102, 0.005), pants, in: hip)
            piece("ChibiSole" + suffix, SCNVector3(0.131, 0.046, 0.182),
                  SCNVector3(0, -0.273, 0.074), sole, in: hip)
            piece("ChibiShoe" + suffix, SCNVector3(0.127, 0.083, 0.176),
                  SCNVector3(0, -0.224, 0.085), shoes, in: hip)
            legs.append(hip)
        }

        piece("ChibiFace", SCNVector3(0.559, 0.510, 0.464), SCNVector3(0, -0.016, 0.007), skin, in: head)
        piece("ChibiChin", SCNVector3(0.379 * profile.lowerFace, 0.282, 0.322), SCNVector3(0, -0.194, 0.100), skin, in: head)
        piece("ChibiHairCap", SCNVector3(0.566, 0.426, 0.454), SCNVector3(0, 0.109, -0.080), hair, in: head)
        piece("ChibiHairBack", SCNVector3(0.522, 0.353, 0.350), SCNVector3(0, -0.003, -0.186), hair, in: head)

        // Sculpted sweep, split into a few overlapping locks instead of a
        // forward image. Their actual depth is visible in profile and rotation.
        for (index, at, size, angle) in [
            (0, SCNVector3(-0.285, 0.334, 0.246), SCNVector3(0.305, 0.174, 0.235), CGFloat(0.62)),
            (1, SCNVector3(-0.097, 0.405, 0.257), SCNVector3(0.326, 0.151, 0.226), CGFloat(0.24)),
            (2, SCNVector3(0.150, 0.380, 0.244), SCNVector3(0.316, 0.168, 0.209), CGFloat(-0.17)),
            (3, SCNVector3(0.349, 0.269, 0.226), SCNVector3(0.210, 0.148, 0.181), CGFloat(-0.56)),
        ] {
            let lock = piece("ChibiHairLock\(index)", size, at, index == 1 ? hairHighlight : hair, in: head)
            lock.eulerAngles.z = angle
        }

        var eyes: [SCNNode] = []
        for (side, suffix) in [(CGFloat(-1), "L"), (CGFloat(1), "R")] {
            piece("ChibiEar" + suffix, SCNVector3(0.103, 0.142, 0.094),
                  SCNVector3(side * 0.516, -0.072, -0.010), skin, in: head)
            piece("ChibiEarInner" + suffix, SCNVector3(0.051, 0.090, 0.022),
                  SCNVector3(side * 0.543, -0.071, 0.076), ear, in: head)
            piece("ChibiSideHair" + suffix, SCNVector3(0.085, 0.145, 0.138),
                  SCNVector3(side * 0.502, 0.129, 0.042), hair, in: head)
            let brow = piece("ChibiBrow" + suffix, SCNVector3(0.102, 0.029, 0.029),
                             SCNVector3(side * 0.207 * profile.eyeSpacing, 0.138, 0.404), hair, in: head)
            brow.eulerAngles.z = side * -0.10

            let eye = joint("ChibiEye" + suffix, at: SCNVector3(side * 0.203 * profile.eyeSpacing, 0.006, 0.416), in: head)
            eye.eulerAngles.y = side * 0.20
            eye.scale.x = profile.eyeSize
            piece("ChibiEyeRim", SCNVector3(0.116, 0.104, 0.030), SCNVector3Zero, ink, in: eye)
            piece("ChibiEyeWhite", SCNVector3(0.104, 0.093, 0.030), SCNVector3(0, 0, 0.012), eyeWhite, in: eye)
            piece("ChibiIris", SCNVector3(0.061, 0.071, 0.021), SCNVector3(-side * 0.012, 0.001, 0.041), iris, in: eye)
            piece("ChibiPupil", SCNVector3(0.033, 0.050, 0.012), SCNVector3(-side * 0.012, 0, 0.056), ink, in: eye)
            piece("ChibiCatchlight", SCNVector3(0.016, 0.021, 0.009), SCNVector3(-0.018, 0.030, 0.065), eyeWhite, in: eye)
            piece("ChibiCheek" + suffix, SCNVector3(0.083, 0.034, 0.023),
                  SCNVector3(side * 0.304, -0.118, 0.374), blush, in: head).eulerAngles.y = side * 0.53
            eyes.append(eye)
        }
        piece("ChibiNose", SCNVector3(0.068 * profile.noseWidth, 0.056, 0.097),
              SCNVector3(0, -0.093, 0.459), skin, in: head)

        let mouth = joint("ChibiMouth", at: SCNVector3(0, -0.229, 0.411), in: head)
        piece("ChibiLips", SCNVector3(0.123 * profile.mouthWidth, 0.080, 0.027), SCNVector3Zero, lip, in: mouth)
        piece("ChibiMouthCavity", SCNVector3(0.102 * profile.mouthWidth, 0.065, 0.020), SCNVector3(0, 0, 0.016), mouthColor, in: mouth)
        piece("ChibiTongue", SCNVector3(0.052 * profile.mouthWidth, 0.022, 0.015), SCNVector3(0, -0.027, 0.032), tongue, in: mouth)
        let rig = Self(arms: arms, legs: legs, eyes: eyes, mouth: mouth)
        rig.setMouthShape(.rest)
        return rig
    }
}
