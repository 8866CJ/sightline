import simd

typealias V3 = SIMD3<Float>
typealias RGB = SIMD3<UInt8>

/// A camera at one moment, in ARKit's terms: metres, y up, looking along -z, picture coordinates from the top left.
struct Shot {
    var fx, fy, cx, cy: Float
    var w, h: Int
    var m: simd_float4x4        // camera to world

    var position: V3 { V3(m.columns.3.x, m.columns.3.y, m.columns.3.z) }

    func sized(_ nw: Int, _ nh: Int) -> Shot {
        let sx = Float(nw) / Float(w), sy = Float(nh) / Float(h)
        return Shot(fx: fx * sx, fy: fy * sy, cx: cx * sx, cy: cy * sy, w: nw, h: nh, m: m)
    }
    func world(_ u: Float, _ v: Float, _ depth: Float) -> V3 {
        let p = m * SIMD4((u - cx) / fx * depth, -(v - cy) / fy * depth, -depth, 1)
        return V3(p.x, p.y, p.z)
    }
    /// Picture position and distance, or nil behind the camera. `inv` is `m.inverse`, passed in because loops reuse it.
    func project(_ p: V3, _ inv: simd_float4x4) -> (u: Float, v: Float, z: Float)? {
        let c = inv * SIMD4(p, 1)
        guard c.z < -0.01 else { return nil }
        return (cx + fx * c.x / -c.z, cy - fy * c.y / -c.z, -c.z)
    }
    /// The same camera after turning its picture clockwise by quarter turns. ARKit pictures always lie on their side.
    func turned(_ turns: Int) -> Shot {
        var s = self
        for _ in 0..<(turns % 4) {
            let o = s
            s.fx = o.fy; s.fy = o.fx; s.cx = Float(o.h) - o.cy; s.cy = o.cx; s.w = o.h; s.h = o.w
            s.m = o.m * simd_float4x4(SIMD4(0, 1, 0, 0), SIMD4(-1, 0, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, 0, 0, 1))
        }
        return s
    }
    /// Quarter turns that put the sky at the top, judged by gravity. Pointing straight up or down is ambiguous: assume portrait.
    var turnsToUpright: Int {
        let up = simd_transpose(m) * SIMD4<Float>(0, 1, 0, 0)
        guard max(abs(up.x), abs(up.y)) > 0.3 else { return 1 }
        return abs(up.y) > abs(up.x) ? (up.y > 0 ? 0 : 2) : (up.x < 0 ? 1 : 3)
    }
}

/// Where a pixel of the upright picture sits in the picture as it was recorded.
func untwist(_ u: Float, _ v: Float, turns: Int, w: Float, h: Float) -> (Float, Float) {   // w, h: recorded size
    switch turns % 4 {
    case 1: return (v, h - u)
    case 2: return (w - u, h - v)
    case 3: return (w - v, u)
    default: return (u, v)
    }
}
