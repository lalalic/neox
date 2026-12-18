// Isolated renderer preview; compile with the NeoSprite* sources from the same checkout.
// No gateway, app install, desktop capture, or owner's photo.
import AppKit
import Metal
import SceneKit

// Only needed to compile the unused NeoSpriteActivity state machine standalone.
enum ToolCallAudit { enum Status { case started, succeeded, warning, failed, denied, notFound } }

@main
struct RenderSpriteChibi {
    @MainActor
    static func main() throws {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--fit-png" {
            let input = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
            let profile = try NeoSpriteFaceFitter.shared.fit(input)
            let data = try NeoSpriteChibiWire.data(profile)
            try FileHandle.standardOutput.write(contentsOf: data)
            return
        }
        guard CommandLine.arguments.count == 2 else { throw Failure.arguments }
        if CommandLine.arguments[1] == "--sample-module" {
            let json = try NeoSpriteChibiWire.data(.standard)
            print("// Generated from the native chibi rig. Regenerate with --sample-module.")
            print("export default " + String(decoding: json, as: UTF8.self) + ";")
            return
        }
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let size = NSSize(width: 480, height: 480)
        let sprite = NeoSpriteRenderer(frame: NSRect(origin: .zero, size: size), appearance: .chibiPrototype,
                                       reduceMotion: false)
        guard let world = sprite.scene, let device = MTLCreateSystemDefaultDevice(),
              let character = world.rootNode.childNode(withName: "NeoSpriteCharacter", recursively: false)
        else { throw Failure.scene }
        sprite.isPlaying = false
        world.background.contents = NSColor(srgbRed: 0.10, green: 0.12, blue: 0.17, alpha: 1)

        let render = SCNRenderer(device: device, options: nil)
        render.scene = world
        render.pointOfView = sprite.pointOfView
        render.isPlaying = true

        let clip = ProcessInfo.processInfo.environment["NEO_CHIBI_FRAME_LIMIT"].flatMap(Int.init) ?? 216
        for i in 0..<clip {
            let t = Double(i) / 24
            switch i {
            case 0:
                character.removeAction(forKey: "float")
                sprite.setChibiBlink(false)
            case 72:
                character.eulerAngles.y = 0
            case 78: sprite.setChibiBlink(true)
            case 81: sprite.setChibiBlink(false)
            case 87: sprite.setChibiMouthShape(.open)
            case 98: sprite.setChibiMouthShape(.rest)
            case 105: sprite.setChibiMouthShape(.wide)
            case 116: sprite.setChibiMouthShape(.rest)
            case 123: sprite.setChibiMouthShape(.round)
            case 134: sprite.setChibiMouthShape(.rest)
            case 138: sprite.setPose(.walk)
            case 162: sprite.setPose(.run)
            case 178: sprite.setPose(.jump)
            case 194: sprite.setPose(.sit)
            default: break
            }
            if i < 72 {
                character.eulerAngles.y = CGFloat(t * (2 * .pi / 3))
            }
            let image = render.snapshot(atTime: t, with: size, antialiasingMode: .multisampling4X)
            var imageRect = CGRect(origin: .zero, size: size)
            guard let pixels = image.cgImage(forProposedRect: &imageRect, context: nil, hints: nil),
                  let png = NSBitmapImageRep(cgImage: pixels).representation(using: .png, properties: [:])
            else { throw Failure.render }
            try png.write(to: output.appendingPathComponent(String(format: "frame-%04d.png", i)))
        }
    }
    enum Failure: Error { case arguments, scene, render }
}
