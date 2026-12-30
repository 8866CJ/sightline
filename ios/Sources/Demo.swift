#if DEBUG
import AVFoundation
import simd

/// A made-up room "recorded" by a made-up phone, for tests and screenshots: every distance in it is known exactly.
enum Demo {
    static let boxLo = V3(-0.75, 0, -1.6), boxHi = V3(-0.25, 0.8, -1.1), wall: Float = -2.4, side: Float = 1.6

    /// Distance along the ray and colour of the first thing it hits.
    static func trace(_ o: V3, _ d: V3) -> (Float, V3) {
        var t: Float = 1e9, c = V3(170, 205, 240)                                              // sky
        if d.y < 0 { let k = -o.y / d.y; if k < t { t = k; let p = o + d * k; c = (Int(floor(p.x * 4)) + Int(floor(p.z * 4))) % 2 == 0 ? V3(150, 120, 90) : V3(188, 158, 122) } }
        if d.z < 0 { let k = (wall - o.z) / d.z, p = o + d * k; if k > 0, k < t, p.y < 2.2 { t = k; c = Int(floor(p.y * 5)) % 2 == 0 ? V3(200, 192, 178) : V3(184, 176, 164) } }
        if d.x > 0 { let k = (side - o.x) / d.x, p = o + d * k; if k > 0, k < t, p.y < 2.2 { t = k; c = V3(110, 140, 150) } }
        let a = (boxLo - o) / d, b = (boxHi - o) / d, near = simd_reduce_max(simd_min(a, b)), out = simd_reduce_min(simd_max(a, b))
        if near < out, near > 0, near < t { t = near; let p = o + d * near; c = abs(p.z - boxHi.z) < 1e-3 ? V3(190, 60, 50) : abs(p.y - boxHi.y) < 1e-3 ? V3(230, 120, 90) : V3(140, 40, 35) }
        return (t, c)
    }
    static func shot(_ n: Int, of count: Int) -> Shot {
        let k = Float(n) / Float(count - 1), pos = V3(-0.5 + k, 1.35 + 0.1 * sin(k * 9), 0.9 - 0.2 * k), z = simd_normalize(pos - V3(0.1, 0.45, -1)), x = simd_normalize(simd_cross(V3(0, 1, 0), z)), y = simd_cross(z, x)
        // Upright camera first, then laid on its side the way the iPhone's sensor sits.
        let up = simd_float4x4(SIMD4(x, 0), SIMD4(y, 0), SIMD4(z, 0), SIMD4(pos, 1)), lay = simd_float4x4(SIMD4(0, 1, 0, 0), SIMD4(-1, 0, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, 0, 0, 1))
        return Shot(fx: 480, fy: 480, cx: 326, cy: 234, w: 640, h: 480, m: up * lay.inverse)
    }
    static func make(frames count: Int = 45, root: URL = Recording.root) async throws -> Recording {
        let dir = root.appending(path: "demo"), fm = FileManager.default
        try? fm.removeItem(at: dir); try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let wr = try AVAssetWriter(outputURL: dir.appending(path: "video.mov"), fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 480, AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 12_000_000]])
        let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 480])
        wr.add(input); wr.startWriting(); wr.startSession(atSourceTime: .zero)
        var depth = Data(), lines = Data()
        for n in 0..<count {
            let s = shot(n, of: count), o = s.position
            func ray(_ s: Shot, _ x: Int, _ y: Int) -> V3 { s.world(Float(x) + 0.5, Float(y) + 0.5, 1) - o }   // length 1 along the view, so t is depth
            var px: CVPixelBuffer?; CVPixelBufferPoolCreatePixelBuffer(nil, ad.pixelBufferPool!, &px)
            CVPixelBufferLockBaseAddress(px!, []); let b = CVPixelBufferGetBaseAddress(px!)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(px!)
            for y in 0..<480 { for x in 0..<640 { let c = trace(o, ray(s, x, y)).1, i = y * row + x * 4; b[i] = UInt8(c.z); b[i + 1] = UInt8(c.y); b[i + 2] = UInt8(c.x); b[i + 3] = 255 } }
            CVPixelBufferUnlockBaseAddress(px!, [])
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
            ad.append(px!, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: 30))
            let q = s.sized(256, 192); var map = DepthMap(w: 256, h: 192, mm: .init(repeating: 0, count: 256 * 192), conf: .init(repeating: 2, count: 256 * 192))
            for y in 0..<192 { for x in 0..<256 { let t = trace(o, ray(q, x, y)).0; map.mm[y * 256 + x] = t < 5 ? UInt16(t * 1000) : 0 } }
            let p = map.packed()
            lines += try JSONEncoder().encode(FrameMeta(t: Double(n) / 30, k: [s.fx, s.fy, s.cx, s.cy], m: s.m.flat, ok: true, d: [depth.count, p.count])) + Data([10]); depth += p
        }
        input.markAsFinished(); await wr.finishWriting()
        try depth.write(to: dir.appending(path: "depth.bin")); try lines.write(to: dir.appending(path: "frames.jsonl"))
        var m = Mesh()
        func quad(_ a: V3, _ b: V3, _ c: V3, _ d: V3) { let i = UInt32(m.v.count); m.v += [a, b, c, d]; m.f += [i, i + 1, i + 2, i, i + 2, i + 3] }
        quad(V3(-2, 0, 1), V3(side, 0, 1), V3(side, 0, wall), V3(-2, 0, wall)); quad(V3(-2, 0, wall), V3(side, 0, wall), V3(side, 2.2, wall), V3(-2, 2.2, wall))
        quad(V3(boxLo.x, 0, boxHi.z), V3(boxHi.x, 0, boxHi.z), boxHi, V3(boxLo.x, boxHi.y, boxHi.z)); quad(V3(boxLo.x, boxHi.y, boxHi.z), boxHi, V3(boxHi.x, boxHi.y, boxLo.z), V3(boxLo.x, boxHi.y, boxLo.z))
        try m.write(to: dir.appending(path: "mesh.ply"))
        let turns = shot(0, of: count).turnsToUpright
        try JSONEncoder().encode(Info(name: "Demo room", w: 640, h: 480, turns: turns, fps: 30, frames: count)).write(to: dir.appending(path: "info.json"))
        guard let r = Recording(dir: dir) else { throw Trouble("demo") }
        return r
    }
}
#endif
