import AppKit
import CryptoKit
import SceneKit

/// A verified Studio 3D sprite: the compact GLB produced by the local Studio
/// worker (indexed triangles plus at most one embedded base-colour texture).
/// No external URIs, extensions, skins or node transforms are accepted.
struct NeoSpriteModelAsset: Equatable, Sendable {
    static let maxBytes = 24 * 1024 * 1024
    static let maxVertices = 400_000
    static let maxTriangles = 600_000

    let sha256: String
    let glb: Data

    struct Part: Sendable {
        let positions: Data
        let normals: Data?
        let uvs: Data?
        let indices: Data
        let bytesPerIndex: Int
        let vertexCount: Int
        let triangleCount: Int
    }

    struct Model: Sendable {
        let parts: [Part]
        let texture: Data?
        let vertices: Int
        let triangles: Int
        /// Present when the file is a whole neo-live3d character.
        var living: NeoSpriteLivingModel? = nil
    }

    enum Failure: Error { case malformed }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func inspect() throws -> Model {
        let data = glb
        guard (28...Self.maxBytes).contains(data.count), NeoSpriteStudioGNM.hex(sha256, size: 64),
              Self.digest(data) == sha256 else { throw Failure.malformed }
        func u32(_ offset: Int) -> UInt32 {
            data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
        }
        guard u32(0) == 0x4654_6C67, u32(4) == 2, Int(u32(8)) == data.count else { throw Failure.malformed }
        let jsonLength = Int(u32(12))
        guard u32(16) == 0x4E4F_534A, 20 + jsonLength + 8 <= data.count,
              let doc = try? JSONSerialization.jsonObject(with: data.subdata(in: 20..<(20 + jsonLength))) as? [String: Any]
        else { throw Failure.malformed }
        let binStart = 20 + jsonLength
        let binLength = Int(u32(binStart))
        guard u32(binStart + 4) == 0x004E_4942, binStart + 8 + binLength <= data.count,
              (doc["extensionsRequired"] as? [Any] ?? []).isEmpty else { throw Failure.malformed }
        let bin = binStart + 8
        if NeoSpriteLivingModel.isLiving(doc) {
            let living = try NeoSpriteLivingModel(document: doc, bin: data.subdata(in: bin..<(bin + binLength)))
            guard living.vertices <= Self.maxVertices, living.triangles <= Self.maxTriangles else { throw Failure.malformed }
            return Model(parts: [], texture: nil, vertices: living.vertices, triangles: living.triangles, living: living)
        }
        let views = doc["bufferViews"] as? [[String: Any]] ?? []
        let accessors = doc["accessors"] as? [[String: Any]] ?? []
        func int(_ value: Any?) -> Int? { (value as? NSNumber)?.intValue }

        func slice(_ index: Int?) throws -> Range<Int> {
            guard let index, views.indices.contains(index) else { throw Failure.malformed }
            let view = views[index]
            guard (int(view["buffer"]) ?? 0) == 0, view["byteStride"] == nil,
                  let length = int(view["byteLength"]), length >= 0 else { throw Failure.malformed }
            let offset = int(view["byteOffset"]) ?? 0
            guard offset >= 0, offset <= binLength, length <= binLength - offset else { throw Failure.malformed }
            return (bin + offset)..<(bin + offset + length)
        }
        let components = ["SCALAR": 1, "VEC2": 2, "VEC3": 3]
        let widths = [5126: 4, 5125: 4, 5123: 2]
        func read(_ index: Int?, _ type: String, _ allowed: Set<Int>) throws -> (data: Data, count: Int, width: Int) {
            guard let index, accessors.indices.contains(index) else { throw Failure.malformed }
            let accessor = accessors[index]
            guard accessor["type"] as? String == type, let kind = int(accessor["componentType"]),
                  allowed.contains(kind), accessor["sparse"] == nil,
                  let count = int(accessor["count"]), count > 0,
                  count <= (type == "SCALAR" ? Self.maxTriangles * 3 : Self.maxVertices) else { throw Failure.malformed }
            let range = try slice(int(accessor["bufferView"]))
            let offset = int(accessor["byteOffset"]) ?? 0
            let size = count * components[type]! * widths[kind]!
            guard offset >= 0, offset <= range.count, size <= range.count - offset else { throw Failure.malformed }
            let start = range.lowerBound + offset
            return (data.subdata(in: start..<(start + size)), count, widths[kind]!)
        }

        let primitives = ((doc["meshes"] as? [[String: Any]])?.first?["primitives"] as? [[String: Any]]) ?? []
        guard (1...8).contains(primitives.count) else { throw Failure.malformed }
        var parts: [Part] = []
        var vertices = 0, triangles = 0
        for primitive in primitives {
            guard (int(primitive["mode"]) ?? 4) == 4,
                  let attributes = primitive["attributes"] as? [String: Any] else { throw Failure.malformed }
            let position = try read(int(attributes["POSITION"]), "VEC3", [5126])
            let count = position.count
            let normal = try attributes["NORMAL"].map { try read(int($0), "VEC3", [5126]) }
            let uv = try attributes["TEXCOORD_0"].map { try read(int($0), "VEC2", [5126]) }
            let index = try read(int(primitive["indices"]), "SCALAR", [5125, 5123])
            guard normal.map({ $0.count == count }) ?? true, uv.map({ $0.count == count }) ?? true,
                  index.count % 3 == 0 else { throw Failure.malformed }
            try position.data.withUnsafeBytes { raw in
                for i in 0..<(count * 3) {
                    let x = raw.loadUnaligned(fromByteOffset: i * 4, as: Float.self)
                    guard x.isFinite, abs(x) <= 1e4 else { throw Failure.malformed }
                }
            }
            try index.data.withUnsafeBytes { raw in
                for i in 0..<index.count {
                    let v = index.width == 4 ? Int(raw.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self))
                                             : Int(raw.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self))
                    guard v < count else { throw Failure.malformed }
                }
            }
            parts.append(Part(positions: position.data, normals: normal?.data, uvs: uv?.data, indices: index.data,
                              bytesPerIndex: index.width, vertexCount: count, triangleCount: index.count / 3))
            vertices += count
            triangles += index.count / 3
        }
        guard vertices <= Self.maxVertices, triangles <= Self.maxTriangles else { throw Failure.malformed }

        var texture: Data?
        let material = (doc["materials"] as? [[String: Any]])?.first
        let colour = (material?["pbrMetallicRoughness"] as? [String: Any])?["baseColorTexture"] as? [String: Any]
        if let textureIndex = int(colour?["index"]) {
            let textures = doc["textures"] as? [[String: Any]] ?? []
            let images = doc["images"] as? [[String: Any]] ?? []
            guard textures.indices.contains(textureIndex), let source = int(textures[textureIndex]["source"]),
                  images.indices.contains(source),
                  ["image/jpeg", "image/png"].contains(images[source]["mimeType"] as? String ?? "")
            else { throw Failure.malformed }
            let bytes = data.subdata(in: try slice(int(images[source]["bufferView"])))
            guard bytes.starts(with: [0xFF, 0xD8, 0xFF]) || bytes.starts(with: [0x89, 0x50, 0x4E, 0x47])
            else { throw Failure.malformed }
            texture = bytes
        }
        return Model(parts: parts, texture: texture, vertices: vertices, triangles: triangles)
    }
}

extension NeoSpriteModelAsset.Model {
    /// Build untransformed SceneKit geometry; the renderer fits it to the Sprite.
    @MainActor func node() -> SCNNode {
        let material = SCNMaterial()
        material.lightingModel = .lambert
        material.isDoubleSided = true
        if let texture, let image = NSImage(data: texture) {
            material.diffuse.contents = image
            material.diffuse.mipFilter = .linear
        } else {
            material.diffuse.contents = NSColor(white: 0.82, alpha: 1)
        }
        let result = SCNNode()
        result.name = "NeoSpriteStudioModel"
        for part in parts {
            var sources = [SCNGeometrySource(data: part.positions, semantic: .vertex, vectorCount: part.vertexCount,
                                             usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                                             dataOffset: 0, dataStride: 12)]
            if let normals = part.normals {
                sources.append(SCNGeometrySource(data: normals, semantic: .normal, vectorCount: part.vertexCount,
                                                 usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                                                 dataOffset: 0, dataStride: 12))
            }
            if let uvs = part.uvs {
                sources.append(SCNGeometrySource(data: uvs, semantic: .texcoord, vectorCount: part.vertexCount,
                                                 usesFloatComponents: true, componentsPerVector: 2, bytesPerComponent: 4,
                                                 dataOffset: 0, dataStride: 8))
            }
            let element = SCNGeometryElement(data: part.indices, primitiveType: .triangles,
                                             primitiveCount: part.triangleCount, bytesPerIndex: part.bytesPerIndex)
            let geometry = SCNGeometry(sources: sources, elements: [element])
            geometry.materials = [material]
            result.addChildNode(SCNNode(geometry: geometry))
        }
        return result
    }
}
