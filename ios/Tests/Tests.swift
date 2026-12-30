import SceneKit
import WebKit
import XCTest
@testable import Sightline

/// Everything is checked against Demo's room, where the right answer is known. Files land in /tmp/sightline-out for the Blender check.
final class Tests: XCTestCase {
    static var made: Recording?
    let out = URL(filePath: "/tmp/sightline-out")
    func room() async throws -> Recording {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        if let r = Self.made { return r }
        let r = try await Demo.make(root: FileManager.default.temporaryDirectory); Self.made = r; return r
    }
    func save(_ i: CGImage, _ n: String) throws { try UIImage(cgImage: i).pngData()!.write(to: out.appending(path: n)) }
    func pixels(_ i: CGImage) -> [SIMD3<Float>] {
        var b = [UInt8](repeating: 0, count: i.width * i.height * 4)
        CGContext(data: &b, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: i.width * 4, space: Upright.shared.srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
        return (0..<(i.width * i.height)).map { (n: Int) -> SIMD3<Float> in
            let r = Float(b[n * 4]), g = Float(b[n * 4 + 1]), l = Float(b[n * 4 + 2])
            return SIMD3<Float>(r, g, l)
        }
    }

    func testTurningKeepsPointsInPlace() {
        let s = Demo.shot(3, of: 45), p = V3(0.1, 0.3, -1.2), a = s.project(p, s.m.inverse)!
        XCTAssertEqual(s.turnsToUpright, 1)
        for t in 0..<4 {
            let u = s.turned(t), b = u.project(p, u.m.inverse)!, back = untwist(b.u, b.v, turns: t, w: Float(s.w), h: Float(s.h))
            XCTAssertEqual(back.0, a.u, accuracy: 0.01); XCTAssertEqual(back.1, a.v, accuracy: 0.01); XCTAssertEqual(b.z, a.z, accuracy: 0.001)
        }
        XCTAssertLessThan(simd_distance(s.world(a.u, a.v, a.z), p), 0.001)
        XCTAssertEqual(s.turned(1).turnsToUpright, 0)
    }
    func testDepthRoundTrip() {
        let d = DepthMap(w: 3, h: 2, mm: [1, 2, 3, 4000, 5, 65000], conf: [0, 1, 2, 2, 1, 0]), e = DepthMap(packed: d.packed())!
        XCTAssertEqual(d.mm, e.mm); XCTAssertEqual(d.conf, e.conf); XCTAssertNil(e.metres(0, 0)); XCTAssertEqual(e.metres(0, 1), 4); XCTAssertNil(DepthMap(packed: Data([1, 2, 3])))
    }
    func testScanMatchesRoom() async throws {
        let r = try await room(), t = Date(); try buildScan(r)
        let c = try Mesh(ply: r.file("points.ply")), m = try Mesh(ply: r.file("scan.ply"))
        XCTAssertGreaterThan(c.v.count, 20_000)
        let off = c.v.map { p -> Float in
            let q: V3 = simd_max(simd_max(Demo.boxLo - p, p - Demo.boxHi), V3.zero)
            let inside: Float = simd_reduce_min(simd_min(p - Demo.boxLo, Demo.boxHi - p))
            let box: Float = inside > 0 ? inside : simd_length(q)
            let walls: Float = min(abs(p.z - Demo.wall), abs(p.x - Demo.side))
            return min(abs(p.y), walls, box)
        }.sorted()
        print("SCAN points \(c.v.count) mesh \(m.f.count / 3) median \(off[off.count / 2]) p99 \(off[off.count * 99 / 100]) took \(Date().timeIntervalSince(t))")
        XCTAssertLessThan(off[off.count * 99 / 100], 0.01)
        let red = m.v.indices.filter { (i: Int) -> Bool in
            let p = m.v[i]
            return abs(p.z - Demo.boxHi.z) < 1e-4 && (0.1...0.7).contains(p.y) && (-0.7 ... -0.3).contains(p.x)
        }.map { m.c[$0] }
        let good = red.filter { $0.x > 150 && $0.y < 100 }.count
        XCTAssertGreaterThan(Double(good) / Double(red.count), 0.95, "the box front is painted red")
    }
    func testExport() async throws {
        let r = try await room(), zip = try await exportScene(r, depthPictures: true, trainingImages: true) { _ in }
        try? FileManager.default.removeItem(at: out.appending(path: "export.zip")); try FileManager.default.copyItem(at: zip, to: out.appending(path: "export.zip"))
        XCTAssertGreaterThan(try Data(contentsOf: zip).count, 100_000)
    }
    /// Finds out which way SceneKit thinks each part of a panorama faces, by looking at it in a mirror ball.
    func testPanoramaDirections() throws {
        var wrong = 0
        for d in [V3(0.02, 0, -1), V3(1, 0, 0), V3(-1, 0, 0), V3(0, 0, 1), V3(0.6, 0.5, -0.6), V3(-0.5, -0.4, 0.7)] {
            let dir = simd_normalize(d), W = 256, H = 128
            func seen(_ paint: (Int, Int) -> RGB) -> SIMD3<Float> {
                var px = [UInt8](repeating: 255, count: W * H * 4)
                for y in 0..<H { for x in 0..<W { let c = paint(x, y), i = (y * W + x) * 4; px[i] = c.x; px[i + 1] = c.y; px[i + 2] = c.z } }
                let img = CGImage(width: W, height: H, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: W * 4, space: Upright.shared.srgb, bitmapInfo: .init(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
                let s = SCNScene(); s.lightingEnvironment.contents = img; s.background.contents = UIColor.black
                let b = SCNNode(geometry: SCNSphere(radius: 1)), m = SCNMaterial(); m.lightingModel = .physicallyBased; m.metalness.contents = 1.0; m.roughness.contents = 0.0; m.diffuse.contents = UIColor.white; b.geometry!.materials = [m]; s.rootNode.addChildNode(b)
                let e = SCNNode(); e.camera = SCNCamera(); e.simdPosition = dir * 5; e.simdLook(at: .zero, up: V3(0, 1, 0), localFront: V3(0, 0, -1)); s.rootNode.addChildNode(e)
                let rr = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil); rr.scene = s; rr.pointOfView = e
                _ = rr.snapshot(atTime: 0, with: CGSize(width: 65, height: 65), antialiasingMode: .none)
                return pixels(rr.snapshot(atTime: 0, with: CGSize(width: 65, height: 65), antialiasingMode: .none).cgImage!)[32 * 65 + 32]
            }
            // Which sixteenth across shows up here?
            let across = (0..<16).filter { k in seen { x, _ in x / 16 == k ? RGB(255, 0, 0) : RGB(0, 0, 255) }.x > 100 }
            let hit = seen { x, y in simd_dot(panoDirection((Float(x) + 0.5) / 256, (Float(y) + 0.5) / 128), dir) > 0.94 ? RGB(255, 0, 0) : RGB(0, 0, 255) }
            print("PANO \(d) shows sixteenths \(across) of the width, hit \(hit)")
            if hit.x < hit.z { wrong += 1 }
        }
        XCTAssertEqual(wrong, 0, "directions that reflect the wrong part")
    }
    func testObjectsSitInThePicture() async throws {
        let r = try await room(), n = 22, photo = try await r.still(n), c = try Compositor(r), plain = pixels(photo), W = photo.width, H = photo.height
        XCTAssertEqual(W, 480); XCTAssertEqual(H, 640)
        func changed(_ props: [Prop], _ name: String, shadow: Float = 0) throws -> [Int] {
            c.set(Look(props: props, shadow: shadow)); let i = try XCTUnwrap(c.render(n, over: photo)); try save(i, name)
            let now = pixels(i)
            return plain.indices.filter { (k: Int) -> Bool in simd_reduce_max(simd_abs(plain[k] - now[k])) > 14 }
        }
        XCTAssertLessThan(try changed([], "cg-0-none.png").count, 300, "an empty scene leaves the video alone")
        let at = V3(0.45, 0, -0.9), ball = Prop(kind: "ball", at: [at.x, at.y, at.z], size: 0.4)
        let px = try changed([ball], "cg-1-ball.png"), s = r.shot(n).turned(1), q = s.project(at + V3(0, 0.2, 0), s.m.inverse)!
        let many = Float(px.count)
        let mx: Float = Float(px.map { $0 % W }.reduce(0, +)) / many
        let my: Float = Float(px.map { $0 / W }.reduce(0, +)) / many
        let radius = (Float(px.count) / .pi).squareRoot(), want = s.fx * 0.2 / q.z
        print("BALL centre \(mx),\(my) want \(q.u),\(q.v); radius \(radius) want \(want)")
        XCTAssertEqual(mx, q.u, accuracy: 6); XCTAssertEqual(my, q.v, accuracy: 6); XCTAssertEqual(radius, want, accuracy: want * 0.08)
        let hid = try changed([Prop(kind: "ball", at: [-0.5, 0, -1.95], size: 0.3)], "cg-2-hidden.png").count
        XCTAssertLessThan(hid, 200, "a ball behind the box stays hidden")
        let dark = try changed([ball], "cg-3-shadow.png", shadow: 0.7).count
        XCTAssertGreaterThan(dark, px.count + 400, "it casts a shadow")
        let p = try XCTUnwrap(surfacePoint(r, n, x: q.u / 480, y: 0.8)); XCTAssertEqual(p.y, 0, accuracy: 0.02, "a tap on the floor finds the floor")
        _ = try changed([ball, Prop(kind: "vase", at: [0.05, 0, -0.7], size: 0.45), Prop(kind: "cube", at: [0.9, 0, -1.6], size: 0.3, turn: 30)], "cg-4-all.png", shadow: 0.6)
        let (pano, _) = try surroundings(r); try save(pano, "pano.png")
        let t = Date(), film = try await exportCG(r, Look(props: [ball, Prop(kind: "vase", at: [0.05, 0, -0.7], size: 0.45)])) { _ in }
        print("CG video took \(Date().timeIntervalSince(t)) s for \(r.info.frames) frames")
        try? FileManager.default.removeItem(at: out.appending(path: "cg.mp4")); try FileManager.default.copyItem(at: film, to: out.appending(path: "cg.mp4"))
    }
    @MainActor func testBundledWebApp() async throws {
        let h = WebHost(), v = h.view; v.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let win = UIWindow(frame: v.frame); win.addSubview(v); win.isHidden = false
        func js(_ s: String) async throws -> Any? { try await v.callAsyncJavaScript(s, contentWorld: .page) }
        for _ in 0..<60 { if (try? await js("return document.readyState === 'complete' && !document.getElementById('gate').hidden")) as? Bool == true { break }; try await Task.sleep(nanoseconds: 500_000_000) }
        let facts = try await js("return JSON.stringify({url: location.href, secure: isSecureContext, camera: !!navigator.mediaDevices?.getUserMedia, db: !!indexedDB, isolated: self.crossOriginIsolated, share: !!navigator.share, gate: document.getElementById('gate').dataset.k, button: !document.getElementById('go3d').hidden})") as? String ?? ""
        print("WEB \(facts)")
        for f in ["\"secure\":true", "\"camera\":true", "\"gate\":\"first\"", "\"button\":true"] { XCTAssertTrue(facts.contains(f), facts) }
        let scan = try await js("""
            const f = await import('./camera/finder.js'), c = document.createElement('canvas'); c.width = 768; c.height = 1024; const x = c.getContext('2d');
            x.fillStyle = '#d8d2c6'; x.fillRect(0, 0, 768, 1024); x.fillStyle = '#b3402a'; x.fillRect(500, 600, 100, 200); const t = performance.now(), r = await f.scan(c, {aspect: .75, debug: true});
            return JSON.stringify({shots: r.shots.length, model: r.model, why: r.shots[0].reason, ms: performance.now() - t})
            """) as? String ?? ""
        print("WEB SCAN \(scan)"); XCTAssertTrue(scan.contains("\"model\":true"), scan)
        v.load(URLRequest(url: URL(string: "sightline://app/chromasmith-22.html")!))
        var ok = false
        for _ in 0..<60 where !ok { try await Task.sleep(nanoseconds: 500_000_000); ok = (try? await js("return !!window.MobileLibrary && typeof getFXParams === 'function'")) as? Bool == true }
        XCTAssertTrue(ok, "the editor loads")
    }
}
