import SceneKit
import SwiftUI

/// The finished scan. It opens as the video's first picture; then the picture's own points fly out to where they really were,
/// because seen from the camera a photo and the place in front of it line up exactly. The camera stays in the scene as a
/// frame holding the video, and moves along its path as you slide through time.
@MainActor final class Stage: ObservableObject {
    let rec: Recording
    let view = SCNView()
    @Published var open = false             // the unfolding has finished
    @Published var n = 0 { didSet { if n != oldValue { seek() } } }
    @Published var playing = false
    private let scene = SCNScene(), eye = SCNNode(), frame = SCNNode(), picture = SCNNode(), points = SCNNode(), solid = SCNNode(), path = SCNNode()
    private var busy = false, clock: Timer?
    private var reach: Float { rec.info.front ? 0.12 : 0.34 }     // how far in front of the camera its picture hangs

    static let unfold = """
    #pragma arguments
    float t;
    float3 cam;
    float3 dir;
    float3 side;
    float3 above;
    float tanx;
    float tany;
    float sheet;
    float reach;
    #pragma body
    float3 p = _geometry.position.xyz - cam;
    float z = dot(p, dir);
    bool seen = z > 0.05 && abs(dot(p, side)) < z * tanx && abs(dot(p, above)) < z * tany;
    float k = clamp(t * 1.6 - 0.6 * clamp(z / reach, 0.0, 1.0), 0.0, 1.0);
    k = k * k * (3.0 - 2.0 * k);
    if (seen) { _geometry.position.xyz = cam + p * mix(sheet / z, 1.0, k); }
    else { _geometry.color.rgb = mix(float3(0.0033, 0.0037, 0.0033), _geometry.color.rgb, k * k); }
    """

    init(_ r: Recording) {
        rec = r
        scene.background.contents = UIColor(Color.paper)
        view.scene = scene; view.backgroundColor = UIColor(Color.paper); view.antialiasingMode = .multisampling2X; view.preferredFramesPerSecond = 60
        let c = SCNCamera(); c.zNear = 0.01; c.zFar = 200; eye.camera = c; view.pointOfView = eye
        for x in [eye, frame, points, solid, path] { scene.rootNode.addChildNode(x) }
        solid.isHidden = true
        // The camera's frame: its picture, the bright corners, and faint lines back to the lens.
        let s = r.shot(0), d = reach, l = -s.cx / s.fx * d, rt = (Float(s.w) - s.cx) / s.fx * d, t = s.cy / s.fy * d, b = -(Float(s.h) - s.cy) / s.fy * d
        let quad = [V3(l, t, -d), V3(rt, t, -d), V3(rt, b, -d), V3(l, b, -d)].map { SCNVector3($0) }
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: quad), SCNGeometrySource(textureCoordinates: [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)])], elements: [SCNGeometryElement(indices: [UInt16(0), 3, 1, 1, 3, 2], primitiveType: .triangles)])
        let m = SCNMaterial(); m.lightingModel = .constant; m.isDoubleSided = true; m.diffuse.contents = UIColor(Color.paper); g.materials = [m]; picture.geometry = g; frame.addChildNode(picture)
        let mid = V3((l + rt) / 2, (t + b) / 2, -d), q = [V3(l, t, -d), V3(rt, t, -d), V3(rt, b, -d), V3(l, b, -d)].map { mid + ($0 - mid) * 0.95 + V3(0, 0, d * 0.004) }, w = d * 0.0055
        for i in 0..<4 {
            for j in [(i + 1) % 4, (i + 3) % 4] { frame.addChildNode(Self.bar(q[i], q[i] + simd_normalize(q[j] - q[i]) * d * 0.11, w, .init(Color.bright))) }
            frame.addChildNode(Self.bar(.zero, q[i], w * 0.35, UIColor(Color.bright).withAlphaComponent(0.45)))
        }
    }
    private static func bar(_ a: V3, _ b: V3, _ w: Float, _ c: UIColor) -> SCNNode {
        let g = SCNCapsule(capRadius: CGFloat(w), height: CGFloat(simd_distance(a, b) + w * 2)), m = SCNMaterial(); m.lightingModel = .constant; m.diffuse.contents = c; g.materials = [m]
        let n = SCNNode(geometry: g); n.simdPosition = (a + b) / 2; n.simdOrientation = simd_quatf(from: V3(0, 1, 0), to: simd_normalize(b - a)); return n
    }

    func show(_ cloud: Mesh, calm: Bool) async {
        let first = rec.shot(0), up = first.turned(rec.info.turns), back = V3(up.m.columns.2.x, up.m.columns.2.y, up.m.columns.2.z)
        points.geometry = geometry(faded(cloud), size: rec.info.front ? 0.004 : 0.016)
        let m = points.geometry!.materials[0], f = SCNVector3(first.position), ax = first.m.columns
        m.shaderModifiers = [.geometry: Self.unfold]
        let far = min(6, cloud.v.map { -simd_dot($0 - first.position, back) }.max() ?? 5)
        for (k, v) in ["t": 0.0, "tanx": Float(first.w) / 2 / first.fx, "tany": Float(first.h) / 2 / first.fy, "sheet": reach * 1.002, "reach": max(0.5, far)] as [String: Float] { m.setValue(NSNumber(value: v), forKey: k) }
        m.setValue(NSValue(scnVector3: f), forKey: "cam"); m.setValue(NSValue(scnVector3: SCNVector3(-back)), forKey: "dir")
        m.setValue(NSValue(scnVector3: SCNVector3(ax.0.x, ax.0.y, ax.0.z)), forKey: "side"); m.setValue(NSValue(scnVector3: SCNVector3(ax.1.x, ax.1.y, ax.1.z)), forKey: "above")
        frame.simdTransform = first.m
        trail()
        picture.geometry!.materials[0].diffuse.contents = try? await rec.lying(0)
        // Start exactly where the video camera stood, with its own field of view: all you see is the photo.
        eye.simdTransform = up.m; eye.camera!.projectionDirection = .horizontal; eye.camera!.fieldOfView = CGFloat(2 * atan(Float(up.w) / 2 / up.fx) * 180 / .pi)
        let mid = cloud.middle, away = simd_distance(mid, first.position), stand = SCNNode()
        stand.simdPosition = first.position + back * max(0.3, away * 0.2) + V3(up.m.columns.0.x, 0, up.m.columns.0.z) * away * 0.16 + V3(0, away * 0.09, 0)        // off to the side enough to feel the depth, not so far that you look behind things nobody filmed
        stand.simdLook(at: simd_mix(first.position, mid, V3(repeating: 0.62)), up: V3(0, 1, 0), localFront: V3(0, 0, -1))
        var stop: Float = 1
        #if DEBUG
        if let i = CommandLine.arguments.firstIndex(of: "-unfold"), let v = Float(CommandLine.arguments[i + 1]) { stop = v }
        #endif
        guard !calm, stop == 1 else {
            eye.simdTransform = stop == 1 ? stand.simdTransform : simd_float4x4(translation: simd_mix(eye.simdPosition, stand.simdPosition, V3(repeating: stop)), turn: simd_slerp(eye.simdOrientation, stand.simdOrientation, stop))
            m.setValue(NSNumber(value: stop), forKey: "t"); settle(mid); return
        }
        try? await Task.sleep(nanoseconds: 650_000_000)          // long enough to read it as a photo
        Feel.tap()
        SCNTransaction.begin(); SCNTransaction.animationDuration = 2.1; SCNTransaction.animationTimingFunction = CAMediaTimingFunction(controlPoints: 0.6, 0, 0.12, 1)
        m.setValue(NSNumber(value: Float(1)), forKey: "t"); eye.simdTransform = stand.simdTransform; eye.camera!.fieldOfView = 58
        SCNTransaction.commit()
        try? await Task.sleep(nanoseconds: 2_150_000_000)
        Feel.shot(); settle(mid)
    }
    private func settle(_ mid: V3) {
        view.allowsCameraControl = true
        let c = view.defaultCameraController; c.interactionMode = .orbitTurntable; c.target = SCNVector3(mid); c.inertiaEnabled = true; c.maximumVerticalAngle = 88; c.minimumVerticalAngle = -20
        open = true
    }
    func surface(_ on: Bool) {
        if on, solid.geometry == nil, let m = try? Mesh(ply: rec.file("scan.ply")) { solid.geometry = geometry(m, size: 0) }
        solid.isHidden = !on; points.isHidden = on
    }
    func play() {
        playing.toggle(); clock?.invalidate()
        guard playing else { return }
        if n >= rec.frames.count - 1 { n = 0 }
        let from = n, t0 = Date()
        clock = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] t in MainActor.assumeIsolated {
            guard let self, self.playing else { return t.invalidate() }
            let k = from + Int(Date().timeIntervalSince(t0) * self.rec.info.fps)
            if k >= self.rec.frames.count { self.playing = false; t.invalidate() } else { self.n = k }
        } }
    }
    func end() { playing = false; clock?.invalidate() }
    private func seek() {
        frame.simdTransform = rec.shot(n).m
        guard !busy else { return }
        busy = true
        Task { let at = n; if let i = try? await rec.lying(at) { picture.geometry!.materials[0].diffuse.contents = i }; busy = false; if at != n { seek() } }
    }
    private func trail() {
        let p = stride(from: 0, to: rec.frames.count, by: max(1, rec.frames.count / 400)).map { SCNVector3(rec.shot($0).position) }
        guard p.count > 1 else { return }
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: p)], elements: [SCNGeometryElement(indices: (0..<UInt32(p.count - 1)).flatMap { [$0, $0 + 1] }, primitiveType: .line)]), m = SCNMaterial()
        m.lightingModel = .constant; m.diffuse.contents = UIColor(Color.bright); g.materials = [m]; path.geometry = g
    }
    /// The place ends where the filming did. Points only ever seen at the rim of the picture sink into the dark, so it ends softly instead of torn.
    private func faded(_ m: Mesh) -> Mesh {
        let shots = stride(from: 0, to: rec.frames.count, by: max(1, rec.frames.count / 24)).map { rec.shot($0) }.map { ($0, $0.m.inverse) }
        let dark = V3(11, 12, 11); var out = m
        for i in m.v.indices {
            var rim: Float = 0
            for (s, inv) in shots {
                guard let q = s.project(m.v[i], inv) else { continue }
                rim = max(rim, min(min(q.u, Float(s.w) - q.u) / Float(s.w), min(q.v, Float(s.h) - q.v) / Float(s.h)))
                if rim > 0.09 { break }
            }
            let k = min(1, max(0, rim / 0.09)), e = k * k * (3 - 2 * k)
            if e < 1 { let c = V3(Float(m.c[i].x), Float(m.c[i].y), Float(m.c[i].z)), f = dark + (c - dark) * e; out.c[i] = RGB(UInt8(f.x), UInt8(f.y), UInt8(f.z)) }
        }
        return out
    }
    private func geometry(_ mesh: Mesh, size: CGFloat) -> SCNGeometry {
        let col = mesh.c.map(\.linear), stride = MemoryLayout<V3>.stride
        let c = SCNGeometrySource(data: col.withUnsafeBytes { Data($0) }, semantic: .color, vectorCount: col.count, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: stride)
        let v = SCNGeometrySource(data: mesh.v.withUnsafeBytes { Data($0) }, semantic: .vertex, vectorCount: mesh.v.count, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: stride)
        let e: SCNGeometryElement
        if mesh.f.isEmpty { e = SCNGeometryElement(indices: Array(0..<UInt32(mesh.v.count)), primitiveType: .point); e.pointSize = size; e.minimumPointScreenSpaceRadius = 1; e.maximumPointScreenSpaceRadius = 9 }
        else { e = SCNGeometryElement(indices: mesh.f, primitiveType: .triangles) }
        let g = SCNGeometry(sources: [v, c], elements: [e]), m = SCNMaterial(); m.lightingModel = .constant; m.isDoubleSided = true; g.materials = [m]
        return g
    }
}
extension Mesh {
    var middle: V3 {   // the median, so a few stray points don't pull it away
        guard !v.isEmpty else { return .zero }
        let s = stride(from: 0, to: v.count, by: max(1, v.count / 5000)).map { v[$0] }
        return V3(s.map(\.x).sorted()[s.count / 2], s.map(\.y).sorted()[s.count / 2], s.map(\.z).sorted()[s.count / 2])
    }
}
extension simd_float4x4 {
    init(translation p: V3, turn q: simd_quatf) { self.init(q); columns.3 = SIMD4(p, 1) }
}
struct StageView: UIViewRepresentable {
    let stage: Stage
    func makeUIView(context: Context) -> SCNView { stage.view }
    func updateUIView(_ v: SCNView, context: Context) {}
}
