import AppKit
import SceneKit
import simd

/// Rigs a verified Studio model onto the Sprite's own animated joints.
///
/// The model is fitted to the built-in Sprite, its torso, head, arms and legs
/// are found from its silhouette, and it is skinned to the existing `head`,
/// `arms` and `legs` nodes with smooth seam weights. Every stock pose (walk,
/// run, wave, sit, flight, head tilts) therefore moves the model's limbs and
/// head, not only the whole picture. Painted eyes and mouth found on the face
/// texture get skin-coloured lids that blink and a mouth that moves while Neo
/// speaks. Pure local geometry analysis: no rig files, downloads or services.
struct NeoSpriteModelRig {
    /// Bone order used by the skin weights.
    enum Bone: UInt16 { case torso = 0, head, leftArm, rightArm, leftLeg, rightLeg }

    struct Anatomy: Equatable {
        var centerX: Float
        var centerZ: Float
        var bottom: Float
        var top: Float
        var width: Float
        var neckY: Float
        var crotchY: Float
        var torsoHalf: Float
        var legOuter: Float
        /// Pivots, as offsets from the centre line (x) and absolute y.
        var shoulderX: Float
        var shoulderY: Float
        var hipX: Float

        var neck: SIMD3<Float> { SIMD3(centerX, neckY, centerZ) }
        func shoulder(left: Bool) -> SIMD3<Float> { SIMD3(centerX + (left ? -shoulderX : shoulderX), shoulderY, centerZ) }
        func hip(left: Bool) -> SIMD3<Float> { SIMD3(centerX + (left ? -hipX : hipX), crotchY, centerZ) }
    }

    /// A face feature overlay in fitted (character) space.
    struct Feature: Equatable {
        var center: SIMD3<Float>
        var radii: SIMD3<Float>
        var color: SIMD3<Float>
    }

    struct Mesh {
        let part: NeoSpriteModelAsset.Part
        let positions: [SIMD3<Float>]
        let bones: [SIMD4<UInt16>]
        let weights: [SIMD4<Float>]
    }

    let anatomy: Anatomy
    let meshes: [Mesh]
    let lids: [Feature]
    let mouth: Feature?
    let texture: Data?
    /// A character that brings its own skeleton needs no guessing.
    var living: NeoSpriteLivingModel? = nil

    static func build(_ model: NeoSpriteModelAsset.Model, fittingMin lo: SIMD3<Float>,
                      max hi: SIMD3<Float>) -> NeoSpriteModelRig {
        if let living = model.living {
            return NeoSpriteModelRig(anatomy: analyze([]), meshes: [], lids: [], mouth: nil, texture: nil, living: living)
        }
        let raw = model.parts.map { floats3($0.positions, $0.vertexCount) }
        var mlo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), mhi = -mlo
        for points in raw { for p in points { mlo = simd_min(mlo, p); mhi = simd_max(mhi, p) } }
        if mlo.x > mhi.x { mlo = .zero; mhi = SIMD3(repeating: 1) }
        let s = (hi.y - lo.y) / max(mhi.y - mlo.y, 1e-4)
        let offset = SIMD3<Float>((lo.x + hi.x) / 2 - s * (mlo.x + mhi.x) / 2,
                                  lo.y - s * mlo.y,
                                  (lo.z + hi.z) / 2 - s * (mlo.z + mhi.z) / 2)
        let fitted = raw.map { $0.map { $0 * s + offset } }
        let anatomy = analyze(fitted.flatMap { $0 })
        let meshes = zip(model.parts, fitted).map { part, points in
            let w = points.map { weigh($0, anatomy) }
            return Mesh(part: part, positions: points, bones: w.map(\.0), weights: w.map(\.1))
        }
        let face = model.texture.flatMap { findFace(model.parts, fitted, anatomy, texture: $0) }
        return NeoSpriteModelRig(anatomy: anatomy, meshes: meshes, lids: face?.lids ?? [],
                                 mouth: face?.mouth, texture: model.texture)
    }

    // MARK: - Silhouette analysis

    static func floats3(_ data: Data, _ count: Int) -> [SIMD3<Float>] {
        let n = min(count, data.count / 12)
        return data.withUnsafeBytes { raw in
            (0..<n).map { i in
                SIMD3(raw.loadUnaligned(fromByteOffset: i * 12, as: Float.self),
                      raw.loadUnaligned(fromByteOffset: i * 12 + 4, as: Float.self),
                      raw.loadUnaligned(fromByteOffset: i * 12 + 8, as: Float.self))
            }
        }
    }

    static func floats2(_ data: Data, _ count: Int) -> [SIMD2<Float>] {
        let n = min(count, data.count / 8)
        return data.withUnsafeBytes { raw in
            (0..<n).map { i in
                SIMD2(raw.loadUnaligned(fromByteOffset: i * 8, as: Float.self),
                      raw.loadUnaligned(fromByteOffset: i * 8 + 4, as: Float.self))
            }
        }
    }

    /// Find neck, crotch, torso width and limb pivots of an upright,
    /// front-facing character. Every estimate has a proportional fallback,
    /// so unusual outfits (dresses, touching arms) still get a usable rig.
    static func analyze(_ points: [SIMD3<Float>]) -> Anatomy {
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for p in points { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        if points.isEmpty { lo = .zero; hi = SIMD3(repeating: 1) }
        let height = max(hi.y - lo.y, 1e-4), width = max(hi.x - lo.x, 1e-4)
        let cx = (lo.x + hi.x) / 2, cz = (lo.z + hi.z) / 2
        let rows = 48, cols = 64
        var masks = [UInt64](repeating: 0, count: rows)
        var minX = [Float](repeating: .greatestFiniteMagnitude, count: rows)
        var maxX = [Float](repeating: -.greatestFiniteMagnitude, count: rows)
        func row(_ y: Float) -> Int { min(rows - 1, max(0, Int((y - lo.y) / height * Float(rows)))) }
        func col(_ x: Float) -> Int { min(cols - 1, max(0, Int((x - lo.x) / width * Float(cols)))) }
        for p in points {
            let r = row(p.y)
            masks[r] |= 1 << UInt64(col(p.x))
            minX[r] = min(minX[r], p.x)
            maxX[r] = max(maxX[r], p.x)
        }
        func filled(_ r: Int, _ c: Int) -> Bool { c >= 0 && c < cols && masks[r] & (1 << UInt64(c)) != 0 }
        func y(atRow r: Int) -> Float { lo.y + Float(r) / Float(rows) * height }
        let centerCol = col(cx)
        let cell = width / Float(cols)

        // Neck: the narrowest slice between the shoulders and the big head.
        var neckRow = Int(Float(rows) * 0.66), narrowest = Float.greatestFiniteMagnitude
        for r in Int(Float(rows) * 0.42)...Int(Float(rows) * 0.85) where maxX[r] >= minX[r] {
            let w = maxX[r] - minX[r]
            if w < narrowest { narrowest = w; neckRow = r }
        }
        // Crotch: the top of the gap between the legs. The gap must start
        // low and last at least two slices; dresses or legs pressed together
        // fall back to a proportional hip height so the legs still swing.
        var crotchRow = -1
        var r0 = 0
        while r0 < neckRow / 2 {
            let leftBits = masks[r0] & ((1 << UInt64(max(centerCol - 1, 0))) - 1)
            let rightBits = centerCol + 2 < cols ? masks[r0] >> UInt64(centerCol + 2) : 0
            guard !filled(r0, centerCol), leftBits != 0, rightBits != 0 else { r0 += 1; continue }
            var r1 = r0
            while r1 + 1 < neckRow && !filled(r1 + 1, centerCol) { r1 += 1 }
            if r1 > r0 { crotchRow = r1 + 1; break }
            r0 = r1 + 1
        }
        if crotchRow < 2 { crotchRow = max(2, Int(Float(neckRow) * 0.30)) }
        let neckY = y(atRow: neckRow), crotchY = y(atRow: crotchRow)

        var feetHalf: Float = 0
        for p in points where p.y < lo.y + 0.10 * height { feetHalf = max(feetHalf, abs(p.x - cx)) }

        // Torso: the filled run around the centre line (bridging one-cell
        // holes between sparse vertex columns) in slices that also contain
        // separate arm runs. Arms held against the body leave no gap, so the
        // torso is also capped by the stance width.
        var halves: [Float] = []
        let span = max(neckRow - crotchRow, 1)
        let first = crotchRow + max(1, span / 5), last = neckRow - max(1, span / 5)
        if first <= last {
            for r in first...last where filled(r, centerCol) {
                var l = centerCol, h = centerCol
                while filled(r, l - 1) || filled(r, l - 2) { l -= filled(r, l - 1) ? 1 : 2 }
                while filled(r, h + 1) || filled(r, h + 2) { h += filled(r, h + 1) ? 1 : 2 }
                let outside = (0..<cols).contains { c in (c < l || c > h) && filled(r, c) }
                if outside { halves.append(Float(max(centerCol - l, h - centerCol)) * cell + cell) }
            }
        }
        halves.sort()
        let measured = halves.isEmpty ? 0.30 * width : halves[halves.count / 2]
        let torsoHalf = feetHalf > 0 ? min(measured, feetHalf * 1.13) : measured
        let legOuter = max(feetHalf * 1.08, torsoHalf * 0.6)
        var hipSum: Float = 0, hipCount: Float = 0
        for p in points where p.y < crotchY && abs(p.x - cx) <= legOuter {
            hipSum += abs(p.x - cx); hipCount += 1
        }
        let hipX = hipCount > 0 ? hipSum / hipCount : torsoHalf * 0.5

        var shoulderTop = neckY - 0.2 * (neckY - crotchY)
        if crotchRow < neckRow {
            for r in stride(from: neckRow - 1, through: crotchRow, by: -1) {
                let outside = (0..<cols).contains { c in
                    filled(r, c) && abs(lo.x + (Float(c) + 0.5) * cell - cx) > torsoHalf + cell
                }
                if outside { shoulderTop = y(atRow: r + 1); break }
            }
        }
        let shoulderY = max(crotchY, min(neckY, shoulderTop - 0.10 * (neckY - crotchY)))
        return Anatomy(centerX: cx, centerZ: cz, bottom: lo.y, top: hi.y, width: width,
                       neckY: neckY, crotchY: crotchY, torsoHalf: torsoHalf, legOuter: legOuter,
                       shoulderX: torsoHalf * 0.9, shoulderY: shoulderY, hipX: hipX)
    }

    private static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / max(b - a, 1e-6), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Smooth four-bone weights: torso, head and the arm and leg on the
    /// vertex's side. Hands hanging beside the legs stay with the arm.
    static func weigh(_ p: SIMD3<Float>, _ a: Anatomy) -> (SIMD4<UInt16>, SIMD4<Float>) {
        let left = p.x < a.centerX
        let d = abs(p.x - a.centerX)
        let blendY = 0.03 * (a.top - a.bottom), blendX = 0.025 * a.width
        let head = smooth(a.neckY - blendY, a.neckY + blendY, p.y)
        let legZone = 1 - smooth(a.crotchY - blendY, a.crotchY + blendY, p.y)
        let hand = smooth(a.legOuter - blendX, a.legOuter + blendX, d)
        // Soft armpit seam plus a shoulder cap, so a lifted arm carries its
        // sleeve instead of tearing the texture at the torso's edge.
        let seam = smooth(a.torsoHalf - 3 * blendX, a.torsoHalf + blendX, d)
        let cap = 0.6 * smooth(0.7 * a.shoulderX, a.shoulderX, d)
            * smooth(a.shoulderY - blendY, a.shoulderY + blendY, p.y)
        let side = max(seam, cap)
        let arm = (1 - head) * ((1 - legZone) * side + legZone * hand)
        let leg = (1 - head) * legZone * (1 - hand)
        let torso = max(0, 1 - head - arm - leg)
        var w = SIMD4<Float>(torso, head, arm, leg)
        w /= max(w.sum(), 1e-6)
        let bones = SIMD4<UInt16>(Bone.torso.rawValue, Bone.head.rawValue,
                                  (left ? Bone.leftArm : Bone.rightArm).rawValue,
                                  (left ? Bone.leftLeg : Bone.rightLeg).rawValue)
        return (bones, w)
    }

    // MARK: - Face features

    private struct Sample { let p: SIMD3<Float>; let lum: Float; let rgb: SIMD3<Float> }

    /// Locate the painted eyes and mouth on the front of the head from the
    /// base-colour texture. Returns nil when they are not clearly visible.
    static func findFace(_ parts: [NeoSpriteModelAsset.Part], _ fitted: [[SIMD3<Float>]],
                         _ a: Anatomy, texture: Data) -> (lids: [Feature], mouth: Feature?)? {
        guard let rep = NSBitmapImageRep(data: texture), let image = rep.cgImage else { return nil }
        let w = image.width, h = image.height
        guard w > 0, h > 0, w <= 8192, h <= 8192 else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }

        let headHeight = a.top - a.neckY
        var headHalf: Float = 0
        for points in fitted { for p in points where p.y > a.neckY { headHalf = max(headHalf, abs(p.x - a.centerX)) } }
        guard headHeight > 0, headHalf > 0 else { return nil }
        let bandLow = a.neckY + 0.08 * headHeight, bandHigh = a.neckY + 0.62 * headHeight
        var samples: [Sample] = []
        for (part, points) in zip(parts, fitted) {
            guard let uvData = part.uvs, let normalData = part.normals else { continue }
            let uvs = floats2(uvData, part.vertexCount), normals = floats3(normalData, part.vertexCount)
            for i in 0..<min(points.count, uvs.count, normals.count) {
                let p = points[i]
                guard p.y > bandLow, p.y < bandHigh, abs(p.x - a.centerX) < 0.75 * headHalf,
                      simd_normalize(normals[i]).z > 0.5 else { continue }
                var u = uvs[i].x, v = uvs[i].y
                u -= u.rounded(.down); v -= v.rounded(.down)
                let x = min(w - 1, Int(u * Float(w))), yy = min(h - 1, Int(v * Float(h)))
                let k = (yy * w + x) * 4
                let rgb = SIMD3<Float>(Float(pixels[k]), Float(pixels[k + 1]), Float(pixels[k + 2])) / 255
                samples.append(Sample(p: p, lum: simd_dot(rgb, SIMD3(0.299, 0.587, 0.114)), rgb: rgb))
            }
        }
        guard samples.count >= 40 else { return nil }
        let sortedLum = samples.map(\.lum).sorted()
        let skinLum = sortedLum[sortedLum.count / 2]
        let skinSamples = samples.filter { abs($0.lum - skinLum) < 0.06 }
        let skin = skinSamples.reduce(SIMD3<Float>.zero) { $0 + $1.rgb } / Float(max(skinSamples.count, 1))
        let darkLimit = min(skinLum * 0.6, skinLum - 0.2)

        func region(_ chosen: [Sample]) -> (center: SIMD3<Float>, size: SIMD2<Float>, front: Float)? {
            guard chosen.count >= 4 else { return nil }
            let xs = chosen.map(\.p.x).sorted(), ys = chosen.map(\.p.y).sorted()
            func pct(_ v: [Float], _ q: Float) -> Float { v[min(v.count - 1, Int(Float(v.count - 1) * q))] }
            let center = SIMD3(pct(xs, 0.5), pct(ys, 0.5), chosen.map(\.p.z).max() ?? a.centerZ)
            return (center, SIMD2(pct(xs, 0.8) - pct(xs, 0.2), pct(ys, 0.8) - pct(ys, 0.2)), center.z)
        }

        // Eyes: the dark painted regions either side of the centre line.
        let dark = samples.filter {
            // Hair is dark too: keep to the eye band and inside the fringe.
            $0.lum < darkLimit && $0.p.y > a.neckY + 0.22 * headHeight && $0.p.y < a.neckY + 0.55 * headHeight
                && abs($0.p.x - a.centerX) < 0.6 * headHalf
        }
        var lids: [Feature] = []
        let eyes = [true, false].compactMap { left in
            region(dark.filter { ($0.p.x < a.centerX) == left && abs($0.p.x - a.centerX) > 0.06 * headHalf })
        }
        if eyes.count == 2, abs(eyes[0].center.y - eyes[1].center.y) < 0.10 * headHeight,
           eyes.allSatisfy({ $0.size.x < 0.45 * headHalf && $0.size.y < 0.3 * headHeight }) {
            lids = eyes.map { eye in
                let rx = min(max(eye.size.x * 0.65, 0.07 * headHalf), 0.16 * headHalf)
                let ry = min(max(eye.size.y * 0.65, 0.05 * headHeight), 0.12 * headHeight)
                return Feature(center: SIMD3(eye.center.x, eye.center.y, eye.front + 0.004 * headHeight),
                               radii: SIMD3(rx, ry, 0.025 * headHeight), color: skin)
            }
        }
        // Mouth: a clearly non-skin painted mark on the centre line below the eyes.
        let eyeLine = lids.isEmpty ? a.neckY + 0.40 * headHeight : lids.map(\.center.y).reduce(0, +) / Float(lids.count)
        let marks = samples.filter {
            $0.p.y < eyeLine - 0.08 * headHeight && abs($0.p.x - a.centerX) < 0.28 * headHalf
                && simd_distance($0.rgb, skin) > 0.22
        }
        var mouth: Feature?
        if let m = region(marks), m.size.x < 0.7 * headHalf, m.size.y < 0.25 * headHeight {
            let lip = marks.reduce(SIMD3<Float>.zero) { $0 + $1.rgb } / Float(marks.count)
            mouth = Feature(center: SIMD3(m.center.x, m.center.y, m.front + 0.004 * headHeight),
                            radii: SIMD3(min(max(m.size.x * 0.5, 0.08 * headHalf), 0.15 * headHalf),
                                         0.035 * headHeight, 0.02 * headHeight),
                            color: simd_min(lip, SIMD3(repeating: 1)) * 0.45)
        } else if !lids.isEmpty {
            let front = samples.filter { abs($0.p.x - a.centerX) < 0.1 * headHalf && $0.p.y < eyeLine }.map(\.p.z).max()
            mouth = Feature(center: SIMD3(a.centerX, eyeLine - 0.22 * headHeight, (front ?? a.centerZ) + 0.004 * headHeight),
                            radii: SIMD3(0.10 * headHalf, 0.035 * headHeight, 0.02 * headHeight),
                            color: SIMD3(0.30, 0.10, 0.10))
        }
        return (lids, mouth)
    }

    // MARK: - SceneKit

    /// Skinned geometry for the given joints. `bones` follow `Bone` order.
    @MainActor func skinnedNodes(bones: [SCNNode], restRoot: simd_float4x4,
                                 restJoints: [SIMD3<Float>]) -> [SCNNode] {
        let material = SCNMaterial()
        material.lightingModel = .lambert
        material.isDoubleSided = true
        if let texture, let image = NSImage(data: texture) {
            material.diffuse.contents = image
            material.diffuse.mipFilter = .linear
        } else {
            material.diffuse.contents = NSColor(white: 0.82, alpha: 1)
        }
        let inverse = restJoints.map { joint -> NSValue in
            var t = matrix_identity_float4x4
            t.columns.3 = SIMD4(joint, 1)
            return NSValue(scnMatrix4: SCNMatrix4(simd_inverse(restRoot * t)))
        }
        return meshes.map { mesh in
            let n = mesh.positions.count
            let positions = mesh.positions.withUnsafeBufferPointer { Data(buffer: $0) }
            var sources = [SCNGeometrySource(data: positions, semantic: .vertex, vectorCount: n,
                                             usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                                             dataOffset: 0, dataStride: MemoryLayout<SIMD3<Float>>.stride)]
            if let normals = mesh.part.normals {
                sources.append(SCNGeometrySource(data: normals, semantic: .normal, vectorCount: n,
                                                 usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                                                 dataOffset: 0, dataStride: 12))
            }
            if let uvs = mesh.part.uvs {
                sources.append(SCNGeometrySource(data: uvs, semantic: .texcoord, vectorCount: n,
                                                 usesFloatComponents: true, componentsPerVector: 2, bytesPerComponent: 4,
                                                 dataOffset: 0, dataStride: 8))
            }
            let element = SCNGeometryElement(data: mesh.part.indices, primitiveType: .triangles,
                                             primitiveCount: mesh.part.triangleCount,
                                             bytesPerIndex: mesh.part.bytesPerIndex)
            let geometry = SCNGeometry(sources: sources, elements: [element])
            geometry.materials = [material]
            let node = SCNNode(geometry: geometry)
            node.name = "NeoSpriteAppliedMesh"
            let weights = mesh.weights.withUnsafeBufferPointer { Data(buffer: $0) }
            let indices = mesh.bones.withUnsafeBufferPointer { Data(buffer: $0) }
            let skinner = SCNSkinner(
                baseGeometry: geometry, bones: bones, boneInverseBindTransforms: inverse,
                boneWeights: SCNGeometrySource(data: weights, semantic: .boneWeights, vectorCount: n,
                                               usesFloatComponents: true, componentsPerVector: 4,
                                               bytesPerComponent: 4, dataOffset: 0, dataStride: 16),
                boneIndices: SCNGeometrySource(data: indices, semantic: .boneIndices, vectorCount: n,
                                               usesFloatComponents: false, componentsPerVector: 4,
                                               bytesPerComponent: 2, dataOffset: 0, dataStride: 8))
            skinner.baseGeometryBindTransform = SCNMatrix4(restRoot)
            node.skinner = skinner
            return node
        }
    }
}
