import CoreImage
import ImageIO
import UniformTypeIdentifiers
import simd

/// Makes one zip with everything a 3D program needs. All pictures and cameras in it are upright.
func exportScene(_ rec: Recording, depthPictures: Bool, trainingImages: Bool, progress: @escaping (Double) -> Void) async throws -> URL {
    let fm = FileManager.default, safe = rec.info.name.replacingOccurrences(of: "/", with: "-")
    let dir = fm.temporaryDirectory.appending(path: "export/\(safe)")
    try? fm.removeItem(at: dir.deletingLastPathComponent())
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    if rec.frames.contains(where: { $0.d != nil }), !rec.has("points.ply") { try buildScan(rec) }
    for n in ["points.ply", "scan.ply"] where rec.has(n) { try fm.copyItem(at: rec.file(n), to: dir.appending(path: n)) }

    let (w, h) = rec.uprightSize, count = rec.frames.count
    let shots = (0..<count).map { rec.shot($0).turned(rec.info.turns) }
    let images = dir.appending(path: "training/images"), depths = dir.appending(path: "depth")
    if trainingImages { try fm.createDirectory(at: images, withIntermediateDirectories: true) }
    if depthPictures { try fm.createDirectory(at: depths, withIntermediateDirectories: true) }

    let out = try VideoOut(dir.appending(path: "video.mp4"), w: w, h: h, fps: rec.info.fps), every = max(1, count / 200)
    var training: [[String: Any]] = []
    try rec.eachFrame { n, px in
        let img = CIImage(cvPixelBuffer: px).oriented(rec.orientation)
        try out.add(img)
        if trainingImages, n % every == 0, rec.frames[n].ok {
            let name = String(format: "%05d.jpg", n + 1)
            try Upright.shared.ci.writeJPEGRepresentation(of: img, to: images.appending(path: name), colorSpace: Upright.shared.srgb, options: [.init(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.92])
            let s = shots[n], m = s.m
            training.append(["file_path": "images/" + name, "fl_x": s.fx, "fl_y": s.fy, "cx": s.cx, "cy": s.cy, "w": s.w, "h": s.h,
                             "transform_matrix": (0..<4).map { r in (0..<4).map { c in m[c][r] } }])
        }
        if depthPictures, let d = rec.depth(n) { try writeDepth(d, turns: rec.info.turns, to: depths.appending(path: String(format: "%05d.png", n + 1))) }
        progress(Double(n + 1) / Double(count) * 0.9)
        return true
    }
    try await out.finish(soundFrom: rec)
    if trainingImages {
        try JSONSerialization.data(withJSONObject: ["camera_model": "OPENCV", "k1": 0, "k2": 0, "p1": 0, "p2": 0, "ply_file_path": "../points.ply", "frames": training], options: .prettyPrinted)
            .write(to: dir.appending(path: "training/transforms.json"))
    }
    let mesh = rec.has("scan.ply") ? try? Mesh(ply: rec.file("scan.ply")) : nil, cloud = rec.has("points.ply") ? try? Mesh(ply: rec.file("points.ply")) : nil
    try usda(shots, fps: rec.info.fps, mesh: mesh, cloud: cloud).write(to: dir.appending(path: "scene.usda"), atomically: true, encoding: .utf8)
    let track: [[String: Any]] = rec.frames.indices.map { n in
        let s = shots[n]
        var o: [String: Any] = ["frame": n + 1, "time": rec.frames[n].t, "fx": s.fx, "fy": s.fy, "cx": s.cx, "cy": s.cy, "camera_to_world": (0..<4).map { r in (0..<4).map { c in s.m[c][r] } }, "tracking_ok": rec.frames[n].ok]
        if let f = rec.frames[n].face { let m = simd_float4x4(flat: f); o["face_to_world"] = (0..<4).map { r in (0..<4).map { c in m[c][r] } } }
        if let b = rec.frames[n].shapes { o["face_shapes"] = b }
        return o
    }
    try JSONSerialization.data(withJSONObject: ["width": w, "height": h, "fps": rec.info.fps, "units": "metres", "up": "+Y", "frames": track]).write(to: dir.appending(path: "tracking.json"))
    try """
    Made with Sightline. Distances are in metres.

    scene.usda      The tracked camera, the scan and the points. In Blender: File > Import > Universal Scene Description.
                    Set the frame rate to \(Int(rec.info.fps)) and the resolution to \(w) x \(h), then select the camera and add video.mp4 as its
                    background image (Camera properties > Background Images > Add Image > Movie Clip, or Image). Animation frame 1 is the first video frame.
    video.mp4       The video, upright, at a steady \(Int(rec.info.fps)) frames a second.
    points.ply      Every measured point, with colour.
    scan.ply        The scanned surface, with colour (back camera with LiDAR only).
    tracking.json   Camera path, lens and any face movement for each frame, for other software.
    depth/          Depth for each frame: 16-bit PNG, millimetres, 0 = unknown (if you asked for it).
    training/       Pictures and cameras for Gaussian splatting in Nerfstudio (if you asked for it).
    """.write(to: dir.appending(path: "README.txt"), atomically: true, encoding: .utf8)

    let zip = fm.temporaryDirectory.appending(path: safe + ".zip")
    try? fm.removeItem(at: zip)
    var failed: NSError?, moved: Error?
    NSFileCoordinator().coordinate(readingItemAt: dir, options: .forUploading, error: &failed) { u in do { try fm.moveItem(at: u, to: zip) } catch { moved = error } }
    if let e = failed ?? moved { throw e }
    try? fm.removeItem(at: dir.deletingLastPathComponent())
    progress(1)
    return zip
}

func writeDepth(_ d: DepthMap, turns: Int, to url: URL) throws {
    let (w, h) = turns % 2 == 1 ? (d.h, d.w) : (d.w, d.h)
    var px = [UInt16](repeating: 0, count: w * h)
    for y in 0..<h { for x in 0..<w {
        let (u, v) = untwist(Float(x) + 0.5, Float(y) + 0.5, turns: turns, w: Float(d.w), h: Float(d.h)), i = Int(v) * d.w + Int(u)
        px[y * w + x] = d.conf[i] > 0 ? d.mm[i] : 0
    } }
    let data = px.withUnsafeBytes { Data($0) }
    guard let p = CGDataProvider(data: data as CFData),
          let img = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 16, bytesPerRow: w * 2, space: CGColorSpace(name: CGColorSpace.linearGray)!, bitmapInfo: [.byteOrder16Little], provider: p, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
          let to = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw Trouble("The depth pictures couldn't be saved.") }
    CGImageDestinationAddImage(to, img, nil)
    guard CGImageDestinationFinalize(to) else { throw Trouble("The depth pictures couldn't be saved. The phone may be full.") }
}

/// A text USD scene: animated camera, plus the scan and a thinned point cloud in the same space.
func usda(_ shots: [Shot], fps: Double, mesh: Mesh?, cloud: Mesh?) -> String {
    let W = shots.first.map { Float($0.w) } ?? 1, H = shots.first.map { Float($0.h) } ?? 1
    let samples: (String, (Shot) -> String) -> String = { name, f in "            \(name).timeSamples = {\n" + shots.enumerated().map { "                \($0.offset + 1): \(f($0.element)),\n" }.joined() + "            }\n" }
    var s = """
    #usda 1.0
    (
        defaultPrim = "Sightline"
        metersPerUnit = 1
        upAxis = "Y"
        startTimeCode = 1
        endTimeCode = \(shots.count)
        timeCodesPerSecond = \(fps)
        framesPerSecond = \(fps)
    )

    def Xform "Sightline"
    {
        def Xform "CameraPath"
        {
            uniform token[] xformOpOrder = ["xformOp:transform"]

    """
    s += samples("matrix4d xformOp:transform") { q in "(" + (0..<4).map { c in "(\(q.m[c].x), \(q.m[c].y), \(q.m[c].z), \(q.m[c].w))" }.joined(separator: ", ") + ")" }
    s += """
            def Camera "Camera"
            {
                token projection = "perspective"
                float2 clippingRange = (0.01, 1000)
                float horizontalAperture = 36
                float verticalAperture = \(36 * H / W)

    """
    s += samples("float focalLength") { "\($0.fx * 36 / W)" }
    s += samples("float horizontalApertureOffset") { "\((W / 2 - $0.cx) * 36 / W)" }
    s += samples("float verticalApertureOffset") { "\(($0.cy - H / 2) * 36 / W)" }
    s += "        }\n    }\n"
    func colours(_ c: [RGB]) -> String { c.map { p in let l = p.linear; return String(format: "(%.3f,%.3f,%.3f)", l.x, l.y, l.z) }.joined(separator: ",") }
    func points(_ v: [V3]) -> String { v.map { String(format: "(%.4f,%.4f,%.4f)", $0.x, $0.y, $0.z) }.joined(separator: ",") }
    if let m = mesh, !m.f.isEmpty {
        s += "    def Mesh \"Scan\"\n    {\n        uniform bool doubleSided = 1\n        uniform token subdivisionScheme = \"none\"\n        point3f[] points = [\(points(m.v))]\n"
        s += "        int[] faceVertexCounts = [\([String](repeating: "3", count: m.f.count / 3).joined(separator: ","))]\n        int[] faceVertexIndices = [\(m.f.map(String.init).joined(separator: ","))]\n"
        s += "        color3f[] primvars:displayColor = [\(colours(m.c))] (interpolation = \"vertex\")\n    }\n"
    }
    if let c = cloud, !c.v.isEmpty {
        let every = max(1, c.v.count / 200_000), i = stride(from: 0, to: c.v.count, by: every)
        s += "    def Points \"Points\"\n    {\n        point3f[] points = [\(points(i.map { c.v[$0] }))]\n        float[] widths = [0.01] (interpolation = \"constant\")\n"
        s += "        color3f[] primvars:displayColor = [\(colours(i.map { c.c[$0] }))] (interpolation = \"vertex\")\n    }\n"
    }
    return s + "}\n"
}

extension RGB {
    var linear: V3 { let c = V3(Float(x), Float(y), Float(z)) / 255; return V3(pow(c.x, 2.2), pow(c.y, 2.2), pow(c.z, 2.2)) }
}
