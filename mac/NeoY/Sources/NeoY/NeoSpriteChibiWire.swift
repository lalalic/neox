import AppKit
import SceneKit

/// Browser-safe scene descriptor produced from the very same native chibi
/// geometry. There are no image bytes, user paths, embeddings or raw landmarks.
@MainActor
enum NeoSpriteChibiWire {
    struct Model: Codable {
        let version: Int
        let root: Part
    }

    struct Part: Codable {
        let name: String
        let position: [CGFloat]
        let rotation: [CGFloat]
        let scale: [CGFloat]
        let color: [CGFloat]?
        let children: [Part]

        init(_ node: SCNNode) {
            func values(_ v: SCNVector3) -> [CGFloat] { [v.x, v.y, v.z] }
            name = node.name ?? ""
            position = values(node.position)
            rotation = values(node.eulerAngles)
            scale = values(node.scale)
            if node.geometry is SCNSphere,
               let diffuse = node.geometry?.firstMaterial?.diffuse.contents as? NSColor,
               let rgb = diffuse.usingColorSpace(.sRGB) {
                color = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
            } else {
                color = nil
            }
            children = node.childNodes.map(Part.init)
        }
    }

    static func model(_ profile: NeoSpriteChibiProfile = .standard) -> Model {
        let character = SCNNode()
        character.name = "NeoSpriteCharacter"
        character.position.y = 0.04
        let head = SCNNode()
        head.name = "NeoSpriteHead"
        let glow = SCNMaterial()
        glow.diffuse.contents = NSColor.systemTeal
        _ = NeoSpriteChibiRig.install(character: character, head: head, glow: glow, profile: profile)
        return Model(version: 1, root: Part(character))
    }

    static func data(_ profile: NeoSpriteChibiProfile) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(model(profile))
    }
}
