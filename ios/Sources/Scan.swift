import CoreVideo
import Foundation
import simd

/// Triangles, or just coloured points when `f` is empty.
struct Mesh {
    var v: [V3] = [], c: [RGB] = [], f: [UInt32] = []

    /// Binary PLY, which Blender, MeshLab and CloudCompare all open.
    func write(to url: URL) throws {
        let col = c.count == v.count
        var d = Data("ply\nformat binary_little_endian 1.0\nelement vertex \(v.count)\nproperty float x\nproperty float y\nproperty float z\n\(col ? "property uchar red\nproperty uchar green\nproperty uchar blue\n" : "")element face \(f.count / 3)\nproperty list uchar int vertex_indices\nend_header\n".utf8)
        d.reserveCapacity(d.count + v.count * 15 + f.count / 3 * 13)
        for i in v.indices {
            withUnsafeBytes(of: (v[i].x, v[i].y, v[i].z)) { d.append(contentsOf: $0) }
            if col { d.append(c[i].x); d.append(c[i].y); d.append(c[i].z) }
        }
        for t in stride(from: 0, to: f.count, by: 3) { d.append(3); withUnsafeBytes(of: (f[t], f[t + 1], f[t + 2])) { d.append(contentsOf: $0) } }
        try d.write(to: url, options: .atomic)
    }
    /// Reads only what `write` makes.
    init(ply url: URL) throws {
        let d = try Data(contentsOf: url)
        guard let end = d.range(of: Data("end_header\n".utf8)), let head = String(data: d[..<end.lowerBound], encoding: .utf8) else { throw Trouble("The scan file is damaged.") }
        func count(_ n: String) -> Int { head.split(separator: "\n").first { $0.hasPrefix("element \(n) ") }.flatMap { Int($0.split(separator: " ")[2]) } ?? 0 }
        let nv = count("vertex"), nf = count("face"), col = head.contains("red"), size = col ? 15 : 12
        guard d.count == end.upperBound + nv * size + nf * 13 else { throw Trouble("The scan file is damaged.") }
        v.reserveCapacity(nv); f.reserveCapacity(nf * 3)
        d.withUnsafeBytes { b in
            var o = end.upperBound
            for _ in 0..<nv {
                v.append(V3(b.loadUnaligned(fromByteOffset: o, as: Float.self), b.loadUnaligned(fromByteOffset: o + 4, as: Float.self), b.loadUnaligned(fromByteOffset: o + 8, as: Float.self)))
                if col { c.append(RGB(b[o + 12], b[o + 13], b[o + 14])) }
                o += size
            }
            for _ in 0..<nf { for k in 0..<3 { f.append(b.loadUnaligned(fromByteOffset: o + 1 + k * 4, as: UInt32.self)) }; o += 13 }
        }
    }
    init() {}

    /// Splits every triangle in four, so colours stored on corners show finer detail.
    func finer() -> Mesh {
        var m = Mesh(), mid: [UInt64: UInt32] = [:]
        m.v = v; m.f.reserveCapacity(f.count * 4); mid.reserveCapacity(f.count)
        func half(_ a: UInt32, _ b: UInt32) -> UInt32 {
            let key = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
            if let i = mid[key] { return i }
            m.v.append((v[Int(a)] + v[Int(b)]) / 2); mid[key] = UInt32(m.v.count - 1)
            return UInt32(m.v.count - 1)
        }
        for t in stride(from: 0, to: f.count, by: 3) {
            let (a, b, c) = (f[t], f[t + 1], f[t + 2]), (x, y, z) = (half(a, b), half(b, c), half(c, a))
            m.f += [a, x, z, x, b, y, z, y, c, x, y, z]
        }
        return m
    }
}

/// Fuses a recording's depth pictures into one coloured point cloud, and paints ARKit's mesh.
func buildScan(_ rec: Recording, progress: (Double) -> Void = { _ in }) throws {
    let usable = rec.frames.indices.filter { rec.frames[$0].d != nil && rec.frames[$0].ok }, all = usable.isEmpty ? rec.frames.indices.filter { rec.frames[$0].d != nil } : usable
    guard !all.isEmpty else { throw Trouble("This recording has no depth, so there is no 3D scene. The camera path and video still export.") }
    let want = 90, pick = Set(stride(from: 0, to: Double(all.count), by: max(1, Double(all.count) / Double(want))).map { all[Int($0)] })
    let far: Float = rec.info.front ? 2 : 5                    // beyond this the sensors guess
    let cell: Float = rec.info.front ? 0.003 : 0.012
    struct Sum { var p = V3.zero, c = V3.zero, n: Float = 0 }
    var grid: [SIMD3<Int32>: Sum] = [:]

    var mesh = rec.has("mesh.ply") ? try Mesh(ply: rec.file("mesh.ply")) : Mesh()
    if !mesh.f.isEmpty { while mesh.f.count < 1_200_000 { mesh = mesh.finer() } }
    var paint = [V3](repeating: .zero, count: mesh.v.count), weight = [Float](repeating: 0, count: mesh.v.count)
    var done = 0

    try rec.eachFrame { n, px in
        guard pick.contains(n), let d = rec.depth(n) else { return true }
        CVPixelBufferLockBaseAddress(px, .readOnly); defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
        let pw = CVPixelBufferGetWidth(px), ph = CVPixelBufferGetHeight(px), row = CVPixelBufferGetBytesPerRow(px), base = CVPixelBufferGetBaseAddress(px)!.assumingMemoryBound(to: UInt8.self)
        func colour(_ u: Float, _ v: Float) -> V3 {            // u, v as fractions of the picture
            let i = min(ph - 1, max(0, Int(v * Float(ph)))) * row + min(pw - 1, max(0, Int(u * Float(pw)))) * 4
            return V3(Float(base[i + 2]), Float(base[i + 1]), Float(base[i]))
        }
        let cam = rec.shot(n).sized(d.w, d.h), step = d.w > 400 ? 2 : 1
        for y in stride(from: 1, to: d.h - 1, by: step) { for x in stride(from: 1, to: d.w - 1, by: step) {
            guard let z = d.metres(x, y, minConf: 2) ?? (d.w < 400 ? d.metres(x, y) : nil), z < far else { continue }
            // At an object's edge the sensor smears between front and back; those points float in mid-air.
            guard let l = d.metres(x - 1, y), let r = d.metres(x + 1, y), let a = d.metres(x, y - 1), let b = d.metres(x, y + 1), max(abs(l - r), abs(a - b)) < 0.05 * z + 0.01 else { continue }
            let u = Float(x) + 0.5, v = Float(y) + 0.5, p = cam.world(u, v, z), key = SIMD3<Int32>((p / cell).rounded(.down))
            var s = grid[key, default: Sum()]
            s.p += p; s.c += colour(u / Float(d.w), v / Float(d.h)); s.n += 1
            grid[key] = s
        } }
        if !mesh.v.isEmpty {
            let inv = cam.m.inverse
            for i in mesh.v.indices {
                guard let q = cam.project(mesh.v[i], inv), q.z < far, q.u >= 0, q.v >= 0, q.u < Float(d.w), q.v < Float(d.h), let z = d.metres(Int(q.u), Int(q.v)), abs(z - q.z) < 0.04 + 0.02 * z else { continue }
                let w = 1 / (0.2 + q.z * q.z)                  // nearer views are sharper
                paint[i] += colour(q.u / Float(d.w), q.v / Float(d.h)) * w; weight[i] += w
            }
        }
        done += 1; progress(Double(done) / Double(pick.count))
        return done < pick.count
    }

    var cloud = Mesh()
    let need: Float = pick.count > 20 ? 2 : 1                  // seen once in many pictures is usually noise
    for s in grid.values where s.n >= need { cloud.v.append(s.p / s.n); cloud.c.append(RGB((s.c / s.n).clamped(lowerBound: .zero, upperBound: V3(repeating: 255)))) }
    try cloud.write(to: rec.file("points.ply"))
    if !mesh.f.isEmpty {
        mesh.c = mesh.v.indices.map { weight[$0] > 0 ? RGB((paint[$0] / weight[$0]).clamped(lowerBound: .zero, upperBound: V3(repeating: 255))) : RGB(repeating: 128) }
        try mesh.write(to: rec.file("scan.ply"))
    }
}
