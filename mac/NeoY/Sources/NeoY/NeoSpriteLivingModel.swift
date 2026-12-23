import AppKit
import SceneKit
import simd

/// A verified living character (contract neo-live3d/1): one skinned mesh with
/// ARKit-named expressions and named clips, inside the same bounded GLB that
/// carries a static Studio model. Read here once, then played locally.
struct NeoSpriteLivingModel: Sendable {
    struct Shape: Sendable { let index: [Int32]; let offset: [SIMD3<Float>] }
    struct Part: Sendable {
        let positions: Data, normals: Data, uvs: Data?
        let joints: [SIMD4<UInt16>], weights: Data
        let indices: Data, bytesPerIndex: Int
        let vertexCount: Int, triangleCount: Int
        let texture: Data?
        let shapes: [Shape]
    }
    struct Joint: Sendable {
        let name: String, parent: Int
        var position: SIMD3<Float>, rotation: simd_quatf, scale: SIMD3<Float>
    }
    enum Path: String, Sendable { case translation, rotation, scale, weights }
    struct Track: Sendable { let node: Int, path: Path, times: [Float], values: [Float], size: Int, step: Bool }
    struct Clip: Sendable { let length: Float; let tracks: [Track] }

    let parts: [Part]
    let nodes: [Joint]
    let joints: [Int]
    let inverseBind: [simd_float4x4]
    let shapeNames: [String]
    let clips: [String: Clip]
    let height: Float
    let bottom: Float

    var vertices: Int { parts.reduce(0) { $0 + $1.vertexCount } }
    var triangles: Int { parts.reduce(0) { $0 + $1.triangleCount } }

    static func isLiving(_ doc: [String: Any]) -> Bool {
        (doc["skins"] as? [Any])?.count == 1 && !((doc["animations"] as? [Any]) ?? []).isEmpty
    }

    /// `bin` is the GLB's only buffer. Every offset, count and index is checked.
    init(document doc: [String: Any], bin: Data) throws {
        typealias Bad = NeoSpriteModelAsset.Failure
        func int(_ v: Any?) -> Int? { (v as? NSNumber)?.intValue }
        func list(_ key: String) -> [[String: Any]] { doc[key] as? [[String: Any]] ?? [] }
        let views = list("bufferViews"), accessors = list("accessors")
        func bytes(_ index: Int?, _ offset: Int, _ length: Int) throws -> Data {
            guard let index, views.indices.contains(index) else { throw Bad.malformed }
            let view = views[index]
            guard (int(view["buffer"]) ?? 0) == 0, view["byteStride"] == nil, let size = int(view["byteLength"]),
                  offset >= 0, length >= 0, length <= size, offset <= size - length else { throw Bad.malformed }
            let start = int(view["byteOffset"]) ?? 0
            guard start >= 0, start <= bin.count - size else { throw Bad.malformed }
            let at = bin.startIndex + start + offset
            return bin.subdata(in: at..<(at + length))
        }
        let widths = [5121: 1, 5123: 2, 5125: 4, 5126: 4]
        let kinds = ["SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT4": 16]
        func raw(_ index: Int?, _ type: String, _ allowed: Set<Int>) throws -> (data: Data, count: Int, kind: Int) {
            guard let index, accessors.indices.contains(index) else { throw Bad.malformed }
            let a = accessors[index]
            guard a["type"] as? String == type, let kind = int(a["componentType"]), allowed.contains(kind),
                  a["sparse"] == nil, let count = int(a["count"]), (1...2_000_000).contains(count) else { throw Bad.malformed }
            return (try bytes(int(a["bufferView"]), int(a["byteOffset"]) ?? 0, count * kinds[type]! * widths[kind]!), count, kind)
        }
        func array<T>(_ data: Data, _: T.Type) -> [T] {
            let n = data.count / MemoryLayout<T>.stride
            return data.withUnsafeBytes { p in (0..<n).map { p.loadUnaligned(fromByteOffset: $0 * MemoryLayout<T>.stride, as: T.self) } }
        }
        func floats(_ index: Int?, _ type: String) throws -> [Float] {
            let v = array(try raw(index, type, [5126]).data, Float.self)
            guard v.allSatisfy({ $0.isFinite && abs($0) <= 1e4 }) else { throw Bad.malformed }
            return v
        }
        func integers(_ data: Data, _ kind: Int) -> [Int] {
            switch kind {
            case 5121: array(data, UInt8.self).map(Int.init)
            case 5123: array(data, UInt16.self).map(Int.init)
            default: array(data, UInt32.self).map(Int.init)
            }
        }
        func triples(_ v: [Float]) -> [SIMD3<Float>] {
            stride(from: 0, to: v.count - 2, by: 3).map { SIMD3(v[$0], v[$0 + 1], v[$0 + 2]) }
        }
        func numbers(_ v: Any?, _ n: Int) throws -> [Float]? {
            guard let v else { return nil }
            guard let a = v as? [NSNumber], a.count == n else { throw Bad.malformed }
            let f = a.map(\.floatValue)
            guard f.allSatisfy({ $0.isFinite && abs($0) <= 1e4 }) else { throw Bad.malformed }
            return f
        }

        // Skeleton
        let rawNodes = list("nodes")
        guard (2...128).contains(rawNodes.count), let skin = list("skins").first, list("meshes").count == 1,
              let mesh = list("meshes").first, let jointIDs = (skin["joints"] as? [NSNumber])?.map(\.intValue),
              (2...64).contains(jointIDs.count), jointIDs.allSatisfy(rawNodes.indices.contains) else { throw Bad.malformed }
        var parents = [Int](repeating: -1, count: rawNodes.count)
        for (i, node) in rawNodes.enumerated() {
            for child in (node["children"] as? [NSNumber] ?? []).map(\.intValue) {
                guard rawNodes.indices.contains(child), child != i, parents[child] == -1 else { throw Bad.malformed }
                parents[child] = i
            }
        }
        for i in parents.indices {              // no cycles
            var at = i, steps = 0
            while at >= 0 { at = parents[at]; steps += 1; guard steps <= parents.count else { throw Bad.malformed } }
        }
        nodes = try rawNodes.enumerated().map { i, node in
            guard node["matrix"] == nil else { throw Bad.malformed }
            let t = try numbers(node["translation"], 3) ?? [0, 0, 0], s = try numbers(node["scale"], 3) ?? [1, 1, 1]
            let r = try numbers(node["rotation"], 4) ?? [0, 0, 0, 1]
            return Joint(name: node["name"] as? String ?? "", parent: parents[i], position: SIMD3(t[0], t[1], t[2]),
                         rotation: simd_quatf(ix: r[0], iy: r[1], iz: r[2], r: r[3]).normalized, scale: SIMD3(s[0], s[1], s[2]))
        }
        joints = jointIDs
        let bind = try floats(int(skin["inverseBindMatrices"]), "MAT4")
        guard bind.count == jointIDs.count * 16 else { throw Bad.malformed }
        inverseBind = jointIDs.indices.map { j in
            simd_float4x4((0..<4).map { c in SIMD4(bind[j * 16 + c * 4], bind[j * 16 + c * 4 + 1],
                                                  bind[j * 16 + c * 4 + 2], bind[j * 16 + c * 4 + 3]) })
        }

        // Mesh
        let names = (mesh["extras"] as? [String: Any])?["targetNames"] as? [String] ?? []
        guard names.count <= 64, Set(names).count == names.count else { throw Bad.malformed }
        shapeNames = names
        let materials = list("materials"), textures = list("textures"), images = list("images")
        func picture(_ material: Int?) throws -> Data? {
            guard let material else { return nil }
            guard materials.indices.contains(material) else { throw Bad.malformed }
            let colour = (materials[material]["pbrMetallicRoughness"] as? [String: Any])?["baseColorTexture"] as? [String: Any]
            guard let t = int(colour?["index"]) else { return nil }
            guard textures.indices.contains(t), let source = int(textures[t]["source"]), images.indices.contains(source),
                  ["image/jpeg", "image/png"].contains(images[source]["mimeType"] as? String ?? ""),
                  let view = int(images[source]["bufferView"]), views.indices.contains(view),
                  let size = int(views[view]["byteLength"]) else { throw Bad.malformed }
            let data = try bytes(view, 0, size)
            guard data.starts(with: [0xFF, 0xD8, 0xFF]) || data.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { throw Bad.malformed }
            return data
        }
        func shape(_ index: Int?, _ count: Int) throws -> Shape {
            guard let index, accessors.indices.contains(index) else { throw Bad.malformed }
            let a = accessors[index]
            guard a["type"] as? String == "VEC3", int(a["componentType"]) == 5126, int(a["count"]) == count else { throw Bad.malformed }
            var at: [Int], by: [SIMD3<Float>]
            if let sparse = a["sparse"] as? [String: Any] {
                guard a["bufferView"] == nil, let n = int(sparse["count"]), (1...count).contains(n),
                      let i = sparse["indices"] as? [String: Any], let v = sparse["values"] as? [String: Any],
                      let kind = int(i["componentType"]), [5121, 5123, 5125].contains(kind) else { throw Bad.malformed }
                at = integers(try bytes(int(i["bufferView"]), int(i["byteOffset"]) ?? 0, n * widths[kind]!), kind)
                by = triples(array(try bytes(int(v["bufferView"]), int(v["byteOffset"]) ?? 0, n * 12), Float.self))
            } else if a["bufferView"] == nil {
                (at, by) = ([], [])
            } else {
                by = triples(try floats(index, "VEC3"))
                at = by.indices.filter { by[$0] != .zero }
                by = at.map { by[$0] }
            }
            guard at.allSatisfy({ $0 < count }), by.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && simd_length($0) <= 1e4 })
            else { throw Bad.malformed }
            return Shape(index: at.map(Int32.init), offset: by)
        }
        var lowest = Float.greatestFiniteMagnitude, highest = -Float.greatestFiniteMagnitude
        let primitives = mesh["primitives"] as? [[String: Any]] ?? []
        guard (1...8).contains(primitives.count) else { throw Bad.malformed }
        parts = try primitives.map { (p: [String: Any]) -> Part in
            guard (int(p["mode"]) ?? 4) == 4, let at = p["attributes"] as? [String: Any] else { throw Bad.malformed }
            let position = try floats(int(at["POSITION"]), "VEC3"), count = position.count / 3
            for i in stride(from: 1, to: position.count, by: 3) { lowest = min(lowest, position[i]); highest = max(highest, position[i]) }
            let normal = try floats(int(at["NORMAL"]), "VEC3")
            let uv = try at["TEXCOORD_0"].map { try floats(int($0), "VEC2") }
            let joint = try raw(int(at["JOINTS_0"]), "VEC4", [5121, 5123]), weight = try floats(int(at["WEIGHTS_0"]), "VEC4")
            let ids = integers(joint.data, joint.kind)
            let index = try raw(int(p["indices"]), "SCALAR", [5125, 5123])
            let targets = p["targets"] as? [[String: Any]] ?? []
            guard normal.count == count * 3, uv == nil || uv!.count == count * 2, ids.count == count * 4,
                  weight.count == count * 4, index.count % 3 == 0, targets.count == names.count else { throw Bad.malformed }
            let corners = integers(index.data, index.kind)
            guard ids.max()! < jointIDs.count, corners.max()! < count else { throw Bad.malformed }
            func data(_ v: [Float]) -> Data { v.withUnsafeBufferPointer { Data(buffer: $0) } }
            let short = ids.map { UInt16($0) }
            let bound: [SIMD4<UInt16>] = (0..<count).map { i in
                SIMD4<UInt16>(short[i * 4], short[i * 4 + 1], short[i * 4 + 2], short[i * 4 + 3])
            }
            let picked = try picture(int(p["material"]))
            let shapes: [Shape] = try targets.map { try shape(int($0["POSITION"]), count) }
            return Part(positions: data(position), normals: data(normal), uvs: uv.map(data),
                        joints: bound,
                        weights: data(weight), indices: index.data, bytesPerIndex: widths[index.kind]!, vertexCount: count,
                        triangleCount: index.count / 3, texture: picked, shapes: shapes)
        }
        height = highest - lowest
        bottom = lowest
        guard height > 1e-4 else { throw Bad.malformed }

        // Clips
        var found: [String: Clip] = [:]
        for animation in list("animations") {
            guard let name = animation["name"] as? String, found[name] == nil, found.count < 40,
                  let samplers = animation["samplers"] as? [[String: Any]],
                  let channels = animation["channels"] as? [[String: Any]] else { throw Bad.malformed }
            var length: Float = 0
            let tracks = try channels.map { channel -> Track in
                guard let s = int(channel["sampler"]), samplers.indices.contains(s), let target = channel["target"] as? [String: Any],
                      let node = int(target["node"]), rawNodes.indices.contains(node),
                      let path = Path(rawValue: target["path"] as? String ?? "") else { throw Bad.malformed }
                let mode = samplers[s]["interpolation"] as? String ?? "LINEAR"
                let times = try floats(int(samplers[s]["input"]), "SCALAR")
                let values = try floats(int(samplers[s]["output"]), path == .weights ? "SCALAR" : path == .rotation ? "VEC4" : "VEC3")
                let size = path == .weights ? names.count : path == .rotation ? 4 : 3
                guard mode == "LINEAR" || mode == "STEP", size > 0, values.count == times.count * size,
                      times.first! >= 0, zip(times, times.dropFirst()).allSatisfy({ $0 < $1 }), times.last! <= 120 else { throw Bad.malformed }
                length = max(length, times.last!)
                return Track(node: node, path: path, times: times, values: values, size: size, step: mode == "STEP")
            }
            found[name] = Clip(length: max(length, 1e-3), tracks: tracks)
        }
        guard found["idle"] != nil else { throw Bad.malformed }
        clips = found
    }
}
