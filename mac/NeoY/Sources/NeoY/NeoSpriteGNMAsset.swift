import AppKit
import CryptoKit
import SceneKit

/// The exact finite GNM1 output shown by Studio; no loaders, URLs, or textures.
struct NeoSpriteGNMAsset: Codable, Equatable, Sendable {
    static let vertices = 17_821
    static let triangles = 35_324
    static let bounds = 2.1 as Float
    static let byteCount = 12 + 48 * vertices + 12 * triangles
    let sha256: String
    let wire: Data
    let expression: Int

    struct Mesh: Sendable {
        let points: [SIMD3<Float>]
        let normals: [SIMD3<Float>]
        let indices: Data
    }
    enum Failure: Error { case malformed }

    func inspect() throws -> Mesh {
        let n = Self.vertices, triangles = Self.triangles
        guard wire.count == Self.byteCount, (0...100).contains(expression),
              NeoSpriteStudioGNM.hex(sha256, size: 64),
              SHA256.hash(data: wire).map({ String(format: "%02x", $0) }).joined() == sha256
        else { throw Failure.malformed }
        return try wire.withUnsafeBytes { data in
            func u(_ offset: Int) -> UInt32 {
                UInt32(littleEndian: data.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
            guard u(0) == 0x314d4e47, u(4) == UInt32(n), u(8) == UInt32(triangles)
            else { throw Failure.malformed }
            let blend = Float(expression) / 100
            func point(_ group: Int, _ index: Int) throws -> SIMD3<Float> {
                let base = 12 + (group * n + index) * 12
                let v = SIMD3(Float(bitPattern: u(base)), Float(bitPattern: u(base + 4)),
                              Float(bitPattern: u(base + 8)))
                let limit = group < 2 ? Self.bounds : 1.01
                guard v.x.isFinite, v.y.isFinite, v.z.isFinite,
                      abs(v.x) <= limit, abs(v.y) <= limit, abs(v.z) <= limit
                else { throw Failure.malformed }
                return v
            }
            var minv = SIMD3<Float>(repeating: .infinity)
            var maxv = SIMD3<Float>(repeating: -.infinity)
            var points = [SIMD3<Float>](), normals = [SIMD3<Float>]()
            points.reserveCapacity(n)
            normals.reserveCapacity(n)
            for i in 0..<n {
                let a = try point(0, i), b = try point(1, i)
                let normalA = try point(2, i), normalB = try point(3, i)
                let p = a + (b - a) * blend
                let v = normalA + (normalB - normalA) * blend
                let length = (v.x * v.x + v.y * v.y + v.z * v.z).squareRoot()
                minv = SIMD3(min(minv.x, p.x), min(minv.y, p.y), min(minv.z, p.z))
                maxv = SIMD3(max(maxv.x, p.x), max(maxv.y, p.y), max(maxv.z, p.z))
                points.append(p)
                normals.append(length > 1e-6 ? v / length : SIMD3(0, 0, 1))
            }
            let extent = maxv - minv
            guard (0.15...4.2).contains(extent.x), (0.15...4.2).contains(extent.y),
                  (0.15...4.2).contains(extent.z) else { throw Failure.malformed }
            let start = 12 + n * 48
            for triangle in 0..<triangles {
                let base = start + 12 * triangle
                let a = u(base), b = u(base + 4), c = u(base + 8)
                guard a < n, b < n, c < n, a != b, b != c, a != c else { throw Failure.malformed }
            }
            return Mesh(points: points, normals: normals, indices: wire.subdata(in: start..<wire.count))
        }
    }
}

extension NeoSpriteGNMAsset.Mesh {
    @MainActor func node() -> SCNNode {
        let points = points.map { SCNVector3($0.x, $0.y, $0.z) }
        let normals = normals.map { SCNVector3($0.x, $0.y, $0.z) }
        let geometry = SCNGeometry(sources: [
            SCNGeometrySource(vertices: points), SCNGeometrySource(normals: normals)
        ], elements: [
            SCNGeometryElement(data: indices, primitiveType: .triangles,
                               primitiveCount: NeoSpriteGNMAsset.triangles, bytesPerIndex: 4)
        ])
        let clay = SCNMaterial()
        clay.lightingModel = .lambert
        clay.diffuse.contents = NSColor(calibratedRed: 0.57, green: 0.75, blue: 0.72, alpha: 1)
        clay.isDoubleSided = true
        geometry.materials = [clay]
        let result = SCNNode(geometry: geometry)
        result.name = "NeoSpriteVerifiedGNMHead"
        let (lo, hi) = geometry.boundingBox
        let scale = min(1.12 / (hi.y - lo.y), 1.34 / (hi.x - lo.x))
        result.scale = SCNVector3(scale, scale, scale)
        result.position = SCNVector3(-scale * (hi.x + lo.x) / 2, -0.46 - scale * lo.y, 0)
        return result
    }
}
