import CoreImage
import SceneKit
import simd

/// Objects placed in a recording. Saved as cg.json beside it.
struct Prop: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind = "ball"           // ball, vase, cube, or the file name of an imported model
    var at: [Float]             // the point it stands on
    var size: Float = 0.3       // height in metres
    var turn: Float = 0         // degrees
}
struct Look: Codable, Equatable {
    var props: [Prop] = []
    var sun: Float?             // compass direction of the light in degrees; nil = judged from the video
    var shadow: Float = 0.6
}

/// Draws CG objects into the recorded frames: same lens, same path, lit and reflected by the place itself,
/// casting shadows, and hidden by anything the depth sensor saw in front of them.
final class Compositor {
    let rec: Recording
    private let scene = SCNScene(), eye = SCNNode(), sun = SCNNode(), hider = SCNNode(), stage = SCNNode()
    private let draw: SCNRenderer
    private(set) var brightest: Float = 40
    private var hiderFrame = -1

    init(_ rec: Recording) throws {
        self.rec = rec
        draw = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        draw.scene = scene; draw.autoenablesDefaultLighting = false
        let cam = SCNCamera(); cam.zNear = 0.05; cam.zFar = 100
        eye.camera = cam; scene.rootNode.addChildNode(eye); draw.pointOfView = eye
        let l = SCNLight(); l.type = .directional; l.castsShadow = true; l.intensity = 700
        l.shadowMapSize = CGSize(width: 2048, height: 2048); l.shadowSampleCount = 32; l.shadowRadius = 8; l.shadowBias = 2
        sun.light = l
        for n in [sun, hider, stage] { scene.rootNode.addChildNode(n) }
        hider.renderingOrder = -10; hider.castsShadow = false
        let (pano, dir) = try surroundings(rec)
        scene.lightingEnvironment.contents = pano; scene.lightingEnvironment.intensity = 1.1
        brightest = dir
        _ = draw.snapshot(atTime: 0, with: CGSize(width: 8, height: 8), antialiasingMode: .none)        // SceneKit prepares reflections during the first drawing and only uses them from the second
    }

    func set(_ look: Look) {
        stage.childNodes.forEach { $0.removeFromParentNode() }
        let az = (look.sun ?? brightest) * .pi / 180, el: Float = 52 * .pi / 180
        let toward = V3(sin(az) * cos(el), sin(el), -cos(az) * cos(el))
        let mid = look.props.isEmpty ? V3.zero : look.props.map { V3($0.at[0], $0.at[1], $0.at[2]) }.reduce(.zero, +) / Float(look.props.count)
        sun.simdPosition = mid + toward * 4; sun.simdLook(at: mid)
        sun.light!.shadowColor = UIColor(white: 0, alpha: CGFloat(look.shadow))
        let reach = look.props.map { simd_distance(V3($0.at[0], $0.at[1], $0.at[2]), mid) + $0.size * 3 }.max() ?? 1
        sun.light!.automaticallyAdjustsShadowProjection = false; sun.light!.orthographicScale = CGFloat(reach); sun.light!.zNear = 0.1; sun.light!.zFar = 20
        for p in look.props {
            let holder = SCNNode(); holder.simdPosition = V3(p.at[0], p.at[1], p.at[2]); holder.simdEulerAngles.y = p.turn * .pi / 180
            let body = Self.model(p.kind, in: rec), (lo, hi) = body.boundingBox, tall = max(hi.y - lo.y, 0.0001), k = p.size / tall
            body.simdScale = V3(repeating: k)
            body.simdPosition = V3(-(lo.x + hi.x) / 2 * k, -lo.y * k, -(lo.z + hi.z) / 2 * k)
            holder.addChildNode(body)
            let floor = SCNPlane(width: CGFloat(p.size * 8), height: CGFloat(p.size * 8)), m = SCNMaterial()
            m.lightingModel = .shadowOnly; floor.materials = [m]
            let f = SCNNode(geometry: floor); f.eulerAngles.x = -.pi / 2; f.position.y = 0.001; f.castsShadow = false; f.renderingOrder = -5
            holder.addChildNode(f); stage.addChildNode(holder)
            // Where something touches the floor no light gets in at all. Without this dark spot it looks as if it hovers.
            let wide = CGFloat(max(hi.x - lo.x, hi.z - lo.z) * k) * (p.kind == "ball" ? 0.75 : 1.25), spot = SCNPlane(width: wide, height: wide), s = SCNMaterial()
            s.lightingModel = .constant; s.diffuse.contents = Self.contact; s.transparency = CGFloat(min(1, look.shadow * 1.3)); s.writesToDepthBuffer = false; spot.materials = [s]
            let c = SCNNode(geometry: spot); c.eulerAngles.x = -.pi / 2; c.position.y = 0.003; c.castsShadow = false; c.renderingOrder = -4
            holder.addChildNode(c)
        }
    }

    /// Frame n with the objects in it. `photo` is that frame, upright.
    func render(_ n: Int, over photo: CGImage, quick: Bool = false) -> CGImage? {
        let w = quick ? photo.width / 2 : photo.width, h = quick ? photo.height / 2 : photo.height, s = rec.shot(n).turned(rec.info.turns).sized(w, h)
        eye.simdTransform = s.m
        // Start from SceneKit's own matrix so its depth convention is kept, then put in the real lens.
        eye.camera!.projectionDirection = .vertical; eye.camera!.fieldOfView = 50
        var p = eye.camera!.projectionTransform
        p.m11 = 2 * s.fx / Float(w); p.m22 = 2 * s.fy / Float(h); p.m31 = 1 - 2 * s.cx / Float(w); p.m32 = 2 * s.cy / Float(h) - 1
        eye.camera!.projectionTransform = p
        if let d = rec.depthFrame(near: n), d != hiderFrame, let map = rec.depth(d) {
            hider.geometry = Self.surface(map, rec.shot(d)); hider.simdTransform = rec.shot(d).m; hiderFrame = d
        }
        scene.background.contents = photo
        // ponytail: snapshot copies each frame through the CPU; render into a pixel buffer if export feels slow
        return draw.snapshot(atTime: 0, with: CGSize(width: w, height: h), antialiasingMode: quick ? .none : .multisampling4X).cgImage
    }
    /// A small picture of an object for the tray.
    static func icon(_ kind: String, _ rec: Recording) -> CGImage? {
        let s = SCNScene(), n = model(kind, in: rec), e = SCNNode(), (lo, hi) = n.boundingBox, mid = SCNVector3((lo.x + hi.x) / 2, (lo.y + hi.y) / 2, (lo.z + hi.z) / 2)
        s.background.contents = UIColor.clear
        s.lightingEnvironment.contents = [UIColor(white: 0.6, alpha: 1), UIColor(white: 0.35, alpha: 1), UIColor(white: 1, alpha: 1), UIColor(white: 0.08, alpha: 1), UIColor(white: 0.85, alpha: 1), UIColor(white: 0.25, alpha: 1)]
        s.rootNode.addChildNode(n); e.camera = SCNCamera(); e.camera!.fieldOfView = 28
        let far = max(hi.x - lo.x, hi.y - lo.y) * 2.7
        e.position = SCNVector3(mid.x + far * 0.35, mid.y + far * 0.35, mid.z + far); e.look(at: mid); s.rootNode.addChildNode(e)
        let r = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil); r.scene = s; r.pointOfView = e; r.autoenablesDefaultLighting = true
        _ = r.snapshot(atTime: 0, with: CGSize(width: 8, height: 8), antialiasingMode: .none)      // the light is only ready on the second drawing
        return r.snapshot(atTime: 0, with: CGSize(width: 200, height: 200), antialiasingMode: .multisampling4X).cgImage
    }

    private static let contact: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 128, height: 128)).image { g in
        let fade = CGGradient(colorsSpace: nil, colors: [UIColor(white: 0, alpha: 0.85).cgColor, UIColor(white: 0, alpha: 0.45).cgColor, UIColor(white: 0, alpha: 0).cgColor] as CFArray, locations: [0, 0.45, 1])!
        g.cgContext.drawRadialGradient(fade, startCenter: CGPoint(x: 64, y: 64), startRadius: 0, endCenter: CGPoint(x: 64, y: 64), endRadius: 64, options: [])
    }

    /// The seen surface as an invisible sheet that hides what is behind it, moved back a little so noise doesn't nibble at objects.
    static func surface(_ d: DepthMap, _ cam: Shot) -> SCNGeometry {
        let step = d.w > 400 ? 2 : 1, w = d.w / step, h = d.h / step, s = cam.sized(d.w, d.h)
        var v = [SCNVector3](), z = [Float](repeating: 0, count: w * h), idx = [UInt32]()
        v.reserveCapacity(w * h)
        for y in 0..<h { for x in 0..<w {
            let q = d.metres(x * step, y * step) ?? 0, far = q > 0 ? q * 1.02 + 0.02 : 0
            z[y * w + x] = q
            v.append(SCNVector3((Float(x * step) + 0.5 - s.cx) / s.fx * far, -(Float(y * step) + 0.5 - s.cy) / s.fy * far, -far))
        } }
        for y in 0..<(h - 1) { for x in 0..<(w - 1) {
            let a = y * w + x, q = [z[a], z[a + 1], z[a + w], z[a + w + 1]], lo = q.min()!, hi = q.max()!
            guard lo > 0, hi - lo < 0.1 * lo + 0.02 else { continue }
            let i = UInt32(a), r = UInt32(w)
            idx += [i, i + r, i + 1, i + 1, i + r, i + r + 1]
        } }
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: v)], elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)]), m = SCNMaterial()
        m.lightingModel = .constant; m.colorBufferWriteMask = []; m.isDoubleSided = true
        g.materials = [m]
        return g
    }

    static let builtIn = ["ball", "vase", "cube"]
    static func model(_ kind: String, in rec: Recording) -> SCNNode {
        let m = SCNMaterial(); m.lightingModel = .physicallyBased
        switch kind {
        case "ball":
            let g = SCNSphere(radius: 0.5); g.segmentCount = 96
            m.metalness.contents = 1.0; m.roughness.contents = 0.04; m.diffuse.contents = UIColor(white: 0.92, alpha: 1); g.materials = [m]
            return SCNNode(geometry: g)
        case "vase":
            m.metalness.contents = 0.0; m.roughness.contents = 0.22; m.diffuse.contents = UIColor(red: 0.12, green: 0.33, blue: 0.25, alpha: 1); m.isDoubleSided = true
            let g = lathe([(0, 0), (0.2, 0), (0.29, 0.1), (0.33, 0.28), (0.3, 0.46), (0.19, 0.64), (0.12, 0.76), (0.11, 0.86), (0.15, 0.96), (0.17, 1), (0.14, 0.97), (0.09, 0.86), (0.09, 0.7)]); g.materials = [m]
            return SCNNode(geometry: g)
        case "cube":
            let g = SCNBox(width: 1, height: 1, length: 1, chamferRadius: 0.04)
            m.metalness.contents = 0.0; m.roughness.contents = 0.5; m.diffuse.contents = UIColor(red: 0.85, green: 0.35, blue: 0.2, alpha: 1); g.materials = [m]
            return SCNNode(geometry: g)
        default:
            let n = SCNNode()
            if let s = try? SCNScene(url: rec.file(kind)) { s.rootNode.childNodes.forEach { n.addChildNode($0) } }
            n.enumerateHierarchy { c, _ in c.light = nil; c.camera = nil }
            return n.flattenedClone()
        }
    }
    /// Spins a profile of (radius, height) around the upright axis, smoothed.
    static func lathe(_ profile: [(Float, Float)]) -> SCNGeometry {
        var p = profile.map { SIMD2($0.0, $0.1) }
        for _ in 0..<3 { var q = [p[0]]; for i in 0..<(p.count - 1) { q += [p[i] * 0.75 + p[i + 1] * 0.25, p[i] * 0.25 + p[i + 1] * 0.75] }; q.append(p[p.count - 1]); p = q }
        let seg = 72; var v = [SCNVector3](), n = [SCNVector3](), idx = [UInt32]()
        for i in p.indices {
            let t = p[min(i + 1, p.count - 1)] - p[max(i - 1, 0)], nn = simd_normalize(SIMD2(t.y, -t.x) + SIMD2(1e-6, 0))
            for k in 0...seg { let a = Float(k) / Float(seg) * 2 * .pi; v.append(SCNVector3(p[i].x * cos(a), p[i].y, p[i].x * sin(a))); n.append(SCNVector3(nn.x * cos(a), nn.y, nn.x * sin(a))) }
        }
        let r = UInt32(seg + 1)
        for i in 0..<UInt32(p.count - 1) { for k in 0..<UInt32(seg) { let a = i * r + k; idx += [a, a + r, a + 1, a + 1, a + r, a + r + 1] } }
        return SCNGeometry(sources: [SCNGeometrySource(vertices: v), SCNGeometrySource(normals: n)], elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
    }
}

/// The point under a tap, given as fractions of the upright picture.
func surfacePoint(_ rec: Recording, _ n: Int, x: Float, y: Float) -> V3? {
    guard let k = rec.depthFrame(near: n), let d = rec.depth(k) else { return nil }
    let (uw, uh) = rec.info.turns % 2 == 1 ? (d.h, d.w) : (d.w, d.h)
    let (u, v) = untwist(x * Float(uw), y * Float(uh), turns: rec.info.turns, w: Float(d.w), h: Float(d.h))
    var near: [Float] = []
    for r in [2, 6, 14] where near.isEmpty { for dy in -r...r { for dx in -r...r { if let z = d.metres(Int(u) + dx, Int(v) + dy) { near.append(z) } } } }
    guard !near.isEmpty else { return nil }
    return rec.shot(k).sized(d.w, d.h).world(u, v, near.sorted()[near.count / 2])
}

/// Builds a view in every direction from the video, for reflections and light. Parts never filmed are filled from their surroundings.
/// Also returns the compass direction the brightest light above the horizon comes from.
func surroundings(_ rec: Recording, W: Int = 512) throws -> (CGImage, Float) {
    let H = W / 2, every = max(1, rec.frames.count / 36)
    var sum = [SIMD4<Float>](repeating: .zero, count: W * H)
    var dirs = [V3](); dirs.reserveCapacity(W * H)
    for y in 0..<H { for x in 0..<W { dirs.append(panoDirection((Float(x) + 0.5) / Float(W), (Float(y) + 0.5) / Float(H))) } }
    try rec.eachFrame { n, px in
        guard n % every == 0 else { return true }
        CVPixelBufferLockBaseAddress(px, .readOnly); defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
        let row = CVPixelBufferGetBytesPerRow(px), b = CVPixelBufferGetBaseAddress(px)!.assumingMemoryBound(to: UInt8.self)
        let s = rec.shot(n).sized(CVPixelBufferGetWidth(px), CVPixelBufferGetHeight(px)), inv = s.m.inverse, o = s.position
        for i in dirs.indices {
            guard let q = s.project(o + dirs[i], inv), q.u >= 0, q.v >= 0, q.u < Float(s.w), q.v < Float(s.h) else { continue }
            let e = min(min(q.u, Float(s.w) - q.u) / Float(s.w), min(q.v, Float(s.h) - q.v) / Float(s.h)) + 0.01, k = Int(q.v) * row + Int(q.u) * 4
            sum[i] += SIMD4(Float(b[k + 2]), Float(b[k + 1]), Float(b[k]), 1) * pow(e * 2, 8)        // nearly all from the view that looked most directly that way: an average over a walk is a blur
        }
        return true
    }
    // Nobody filmed what was behind them. Film crews mirror the half they have, so shiny things still reflect a real-looking place.
    let filmed = sum
    for y in 0..<H { for x in 0..<W where filmed[y * W + x].w == 0 {
        let q = filmed[y * W + (W / 2 - 1 - x + W * 2 + panoAhead(rec, W)) % W]
        if q.w > 0 { sum[y * W + x] = SIMD4(q.x * 0.5, q.y * 0.5, q.z * 0.5, q.w) }        // darker, or chrome shows the wall it stands in front of and passes for glass
    } }
    // Halve until nothing is empty, then fill the gaps back down.
    var levels = [(sum, W, H)]
    while levels.last!.1 > 2 {
        let (a, w, h) = levels.last!, w2 = w / 2, h2 = max(1, h / 2)
        var c = [SIMD4<Float>](repeating: .zero, count: w2 * h2)
        for y in 0..<h { for x in 0..<w { let q = a[y * w + x]; if q.w > 0 { c[min(y / 2, h2 - 1) * w2 + x / 2] += q / q.w } } }
        levels.append((c, w2, h2))
    }
    for l in stride(from: levels.count - 2, through: 0, by: -1) {
        let (up, w2, h2) = levels[l + 1], w = levels[l].1, h = levels[l].2
        for y in 0..<h { for x in 0..<w where levels[l].0[y * w + x].w == 0 {
            // Blend the four nearest coarse cells, wrapping around sideways.
            let fx = Float(x) / 2 - 0.25, fy = Float(y) / 2 - 0.25, x0 = Int(fx.rounded(.down)), y0 = Int(fy.rounded(.down)), tx = fx - Float(x0), ty = fy - Float(y0)
            var q = SIMD4<Float>.zero
            for (dx, dy, k) in [(0, 0, (1 - tx) * (1 - ty)), (1, 0, tx * (1 - ty)), (0, 1, (1 - tx) * ty), (1, 1, tx * ty)] { let c = up[min(h2 - 1, max(0, y0 + dy)) * w2 + (x0 + dx + w2) % w2]; if c.w > 0 { q += c / c.w * k } }
            levels[l].0[y * w + x] = q
        } }
    }
    var px = [UInt8](repeating: 255, count: W * H * 4), light = SIMD2<Float>.zero
    for i in 0..<(W * H) {
        let q = levels[0].0[i], c = q.w > 0 ? q / q.w : SIMD4(110, 110, 110, 1)
        for k in 0..<3 { px[i * 4 + k] = UInt8(max(0, min(255, c[k]))) }
        let y = (c.x + c.y + c.z) / 765
        if i < W * H / 2 { light += SIMD2(dirs[i].x, -dirs[i].z) * pow(y, 6) }
    }
    guard let p = CGDataProvider(data: Data(px) as CFData), let img = CGImage(width: W, height: H, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: W * 4, space: Upright.shared.srgb, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { throw Trouble("Not enough memory to light the scene.") }
    return (img, simd_length(light) > 0.001 ? atan2(light.x, light.y) * 180 / .pi : 40)
}
/// Mirroring front to back swaps columns around the axis across the way the camera mostly looked.
private func panoAhead(_ rec: Recording, _ W: Int) -> Int {
    let look = rec.frames.indices.map { -V3(rec.shot($0).m.columns.2.x, 0, rec.shot($0).m.columns.2.z) }.reduce(V3.zero, +)
    return Int((atan2(look.z, look.x) / (2 * .pi) * 2 * Float(W)).rounded())
}
/// Which way a point of a SceneKit panorama faces: its middle is -x. Measured with a mirror ball in the tests, since Apple doesn't document it.
func panoDirection(_ u: Float, _ v: Float) -> V3 {
    let a = u * 2 * .pi, e = (0.5 - v) * .pi
    return V3(cos(a) * cos(e), sin(e), sin(a) * cos(e))
}

/// Saves the whole video with the objects in it.
func exportCG(_ rec: Recording, _ look: Look, progress: @escaping (Double) -> Void) async throws -> URL {
    let c = try Compositor(rec), (w, h) = rec.uprightSize
    c.set(look)
    let url = FileManager.default.temporaryDirectory.appending(path: rec.info.name.replacingOccurrences(of: "/", with: "-") + " CG.mp4")
    let out = try VideoOut(url, w: w, h: h, fps: rec.info.fps)
    try rec.eachFrame { n, px in
        guard let img = c.render(n, over: try Upright.shared.image(CIImage(cvPixelBuffer: px), rec.orientation)) else { throw Trouble("Not enough memory to draw the objects.") }
        try out.add(CIImage(cgImage: img)); progress(Double(n + 1) / Double(rec.frames.count))
        try Task.checkCancellation()
        return true
    }
    try await out.finish(soundFrom: rec)
    return url
}
