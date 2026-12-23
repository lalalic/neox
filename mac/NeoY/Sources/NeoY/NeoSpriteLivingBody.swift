import AppKit
import SceneKit
import simd

/// Plays a living character in the Sprite's scene: clips with crossfades, real
/// expression shapes and lip sync on top. Driven from the main actor, never
/// from SceneKit's render thread.
@MainActor
final class NeoSpriteLivingBody {
    private struct State {
        var position: [SIMD3<Float>], rotation: [simd_quatf], scale: [SIMD3<Float>], weights: [Float]
    }

    let node = SCNNode()
    private let model: NeoSpriteLivingModel
    private var bones: [SCNNode] = []
    private var morphers: [SCNMorpher] = []
    private let rest: State
    private var now: State
    private var before: State
    private var time: Float = 0
    private var fade: Float = 1
    private var speed: Float = 1
    private var following: String?
    private(set) var clip = "idle"
    private var talking = false
    private var cue: [String: Float]?
    private var speech: Float = 0
    private var timer: Timer?
    private var last: CFTimeInterval = 0

    init(_ model: NeoSpriteLivingModel, fittingMin lo: SCNVector3, max hi: SCNVector3) {
        self.model = model
        rest = State(position: model.nodes.map(\.position), rotation: model.nodes.map(\.rotation),
                     scale: model.nodes.map(\.scale), weights: [Float](repeating: 0, count: model.shapeNames.count))
        now = rest
        before = rest
        node.name = "NeoSpriteLivingBody"
        let fit = Float(hi.y - lo.y) / model.height
        node.simdScale = SIMD3(repeating: fit)
        node.simdPosition = SIMD3(Float(lo.x + hi.x) / 2, Float(lo.y) - fit * model.bottom, Float(lo.z + hi.z) / 2)
        bones = model.nodes.map { joint in
            let bone = SCNNode()
            bone.name = joint.name
            return bone
        }
        for (i, joint) in model.nodes.enumerated() { (joint.parent < 0 ? node : bones[joint.parent]).addChildNode(bones[i]) }
        for part in model.parts { node.addChildNode(skinned(part)) }
        advance(0)
    }

    private func skinned(_ part: NeoSpriteLivingModel.Part) -> SCNNode {
        func source(_ data: Data, _ semantic: SCNGeometrySource.Semantic, _ n: Int, _ stride: Int, float: Bool = true, size: Int = 4) -> SCNGeometrySource {
            SCNGeometrySource(data: data, semantic: semantic, vectorCount: part.vertexCount, usesFloatComponents: float,
                              componentsPerVector: n, bytesPerComponent: size, dataOffset: 0, dataStride: stride)
        }
        var sources = [source(part.positions, .vertex, 3, 12), source(part.normals, .normal, 3, 12)]
        if let uv = part.uvs { sources.append(source(uv, .texcoord, 2, 8)) }
        let element = SCNGeometryElement(data: part.indices, primitiveType: .triangles, primitiveCount: part.triangleCount,
                                         bytesPerIndex: part.bytesPerIndex)
        let geometry = SCNGeometry(sources: sources, elements: [element])
        let paint = SCNMaterial()
        paint.lightingModel = .lambert
        paint.isDoubleSided = true
        paint.diffuse.contents = part.texture.flatMap(NSImage.init(data:)) ?? NSColor(white: 0.82, alpha: 1)
        paint.diffuse.mipFilter = .linear
        geometry.materials = [paint]
        let result = SCNNode(geometry: geometry)
        result.name = "NeoSpriteAppliedMesh"
        if !part.shapes.isEmpty {
            let morpher = SCNMorpher()
            morpher.calculationMode = .additive
            morpher.targets = part.shapes.map { shape in
                var offsets = [Float](repeating: 0, count: part.vertexCount * 3)
                for (i, v) in zip(shape.index, shape.offset) {
                    offsets[Int(i) * 3] = v.x; offsets[Int(i) * 3 + 1] = v.y; offsets[Int(i) * 3 + 2] = v.z
                }
                let still = Data(count: part.vertexCount * 12)      // zero normal change
                return SCNGeometry(sources: [source(offsets.withUnsafeBufferPointer { Data(buffer: $0) }, .vertex, 3, 12),
                                             source(still, .normal, 3, 12)], elements: [element])
            }
            result.morpher = morpher
            morphers.append(morpher)
        }
        let skinner = SCNSkinner(
            baseGeometry: geometry, bones: model.joints.map { bones[$0] },
            boneInverseBindTransforms: model.inverseBind.map { NSValue(scnMatrix4: SCNMatrix4($0)) },
            boneWeights: source(part.weights, .boneWeights, 4, 16),
            boneIndices: source(part.joints.withUnsafeBufferPointer { Data(buffer: $0) }, .boneIndices, 4, 8, float: false, size: 2))
        result.skinner = skinner
        return result
    }

    // MARK: - Performance

    /// Play a clip with a short crossfade. One-shot clips continue into `then`.
    func play(_ name: String, speed: Float = 1, then: String? = nil) {
        guard model.clips[name] != nil else { return play(name == "idle" ? clip : "idle") }
        self.speed = speed
        following = then
        guard clip != name || then != nil else { return }
        before = now
        clip = name
        time = 0
        fade = 0
    }

    func setTalking(_ on: Bool) {
        talking = on
        if !on { cue = nil; speech = 0 }
    }

    /// A timed mouth cue from the speech player; nil returns to the clip's own face.
    func setMouth(_ shapes: [String: Float]?) { cue = shapes }

    /// Reduce Motion keeps one calm standing pose.
    func start(reduceMotion: Bool) {
        stop()
        guard !reduceMotion else { return }
        last = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let at = CACurrentMediaTime()
                let step = Float(min(0.1, at - self.last))
                self.last = at
                self.advance(step)
            }
        }
        timer.tolerance = 0.006
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func advance(_ dt: Float) {
        guard let current = model.clips[clip] else { return }
        time += dt * speed
        if time >= current.length {
            if let next = following, model.clips[next] != nil {
                before = now
                (clip, time, fade, speed, following) = (next, 0, 0, 1, nil)
            } else {
                time.formTruncatingRemainder(dividingBy: current.length)
            }
        }
        sample(model.clips[clip]!, time, into: &now)
        fade = min(1, fade + dt / 0.28)
        if fade < 1 { blend(fade * fade * (3 - 2 * fade)) }
        var weights = now.weights
        for (name, value) in mouth(dt) {
            if let i = model.shapeNames.firstIndex(of: name) { weights[i] = min(1, weights[i] + value) }
        }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        SCNTransaction.disableActions = true
        for i in bones.indices {
            bones[i].simdPosition = now.position[i]
            bones[i].simdOrientation = now.rotation[i]
            bones[i].simdScale = now.scale[i]
        }
        for morpher in morphers { morpher.weights = weights.map { NSNumber(value: $0) } }
        SCNTransaction.commit()
    }

    private func mouth(_ dt: Float) -> [String: Float] {
        if let cue { return cue }
        guard talking else { return [:] }
        // No cues from the voice: syllable-like movement with small pauses.
        speech += dt
        let beat = max(0, 0.6 * sin(24.5 * speech) + 0.4 * sin(14.5 * speech + 1))
        let open: Float = speech.truncatingRemainder(dividingBy: 1.9) > 1.55 ? 0 : beat
        return ["jawOpen": 0.6 * open, "mouthFunnel": 0.45 * open * (0.5 + 0.5 * sin(6.9 * speech))]
    }

    private func sample(_ clip: NeoSpriteLivingModel.Clip, _ t: Float, into out: inout State) {
        out = rest
        for track in clip.tracks {
            var lo = 0, hi = track.times.count - 1
            while hi - lo > 1 { let m = (lo + hi) / 2; if track.times[m] <= t { lo = m } else { hi = m } }
            let span = track.times[hi] - track.times[lo]
            let u: Float = track.step || span <= 0 ? 0 : min(1, max(0, (t - track.times[lo]) / span))
            let a = lo * track.size, b = hi * track.size, v = track.values
            switch track.path {
            case .translation: out.position[track.node] = simd_mix(SIMD3(v[a], v[a + 1], v[a + 2]), SIMD3(v[b], v[b + 1], v[b + 2]), SIMD3(repeating: u))
            case .scale: out.scale[track.node] = simd_mix(SIMD3(v[a], v[a + 1], v[a + 2]), SIMD3(v[b], v[b + 1], v[b + 2]), SIMD3(repeating: u))
            case .rotation: out.rotation[track.node] = simd_slerp(simd_quatf(ix: v[a], iy: v[a + 1], iz: v[a + 2], r: v[a + 3]),
                                                                 simd_quatf(ix: v[b], iy: v[b + 1], iz: v[b + 2], r: v[b + 3]), u)
            case .weights: for i in 0..<track.size { out.weights[i] = v[a + i] + (v[b + i] - v[a + i]) * u }
            }
        }
    }

    private func blend(_ u: Float) {
        for i in now.position.indices {
            now.position[i] = simd_mix(before.position[i], now.position[i], SIMD3(repeating: u))
            now.scale[i] = simd_mix(before.scale[i], now.scale[i], SIMD3(repeating: u))
            now.rotation[i] = simd_slerp(before.rotation[i], now.rotation[i], u)
        }
        for i in now.weights.indices { now.weights[i] = before.weights[i] + (now.weights[i] - before.weights[i]) * u }
    }
}

extension NeoSpriteChibiRig.MouthShape {
    /// The same cue as real face shapes.
    var expression: [String: Float] {
        switch self {
        case .rest, .closed: [:]
        case .open: ["jawOpen": 0.62]
        case .wide: ["jawOpen": 0.28, "mouthSmileLeft": 0.35, "mouthSmileRight": 0.35]
        case .round: ["jawOpen": 0.30, "mouthFunnel": 0.70]
        }
    }
}

extension NeoSpritePose {
    /// Which clip shows this pose: name, speed, and what follows a one-shot.
    var performance: (clip: String, speed: Float, then: String?) {
        switch self {
        case .idle, .glide, .orbit: ("idle", 1, nil)
        case .walk: ("walk", 1, nil)
        case .run: ("walk", 1.7, nil)
        case .recovering: ("walk", 0.8, nil)
        case .jump: ("hop", 1, "idle")
        case .hover: ("cheer", 1, "idle")
        case .wave: ("wave", 1, nil)
        case .twirl: ("dance", 1.2, nil)
        case .working, .observe: ("think", 1, nil)
        case .listening, .peek: ("listen", 1, nil)
        case .speaking: ("talk", 1, nil)
        case .sit: ("sit", 1, nil)
        }
    }
}
