import simd

/// How a camera saw a helmet: its turn in degrees, pixels per unit and the middle in the picture.
struct View {
    var yaw: Float, pitch: Float, roll: Float, scale: Float, x: Float, y: Float
    var distance: Float = 8.6

    var turn: simd_quatf {
        let k = Float.pi / 180
        return simd_quatf(angle: -roll * k, axis: V3(0, 0, 1)) * simd_quatf(angle: pitch * k, axis: V3(1, 0, 0)) * simd_quatf(angle: yaw * k, axis: V3(0, 1, 0))
    }
    func project(_ p: V3) -> V2 { return Self.flat(turn.act(p), self) }
    static func flat(_ q: V3, _ v: View) -> V2 { let k = v.scale * v.distance / (v.distance - q.z); return V2(v.x + q.x * k, v.y - q.y * k) }
    /// The ray through a pixel, in the helmet's own frame.
    func ray(_ at: V2) -> (V3, V3) {
        let eye = V3(0, 0, distance), back = turn.inverse
        return (back.act(eye), back.act(simd_normalize(V3((at.x - x) / scale, (y - at.y) / scale, 0) - eye)))
    }
    /// Where the ray through a pixel comes closest to the shell, and how close; it stops at the shell.
    func reach(_ at: V2, _ pace: Float = 0.02) -> (Float, Float) {
        let (eye, ray) = self.ray(at)
        var t = distance - 1.6, best = (Float.infinity, t)
        while t < distance + 1.4 {
            let d = Shell.field(eye + ray * t)
            if d < best.0 { best = (d, t) }
            if d < 0 { var a = t - pace, b = t; for _ in 0 ..< 14 { let m = (a + b) / 2; if Shell.field(eye + ray * m) < 0 { b = m } else { a = m } }; return (0, b) }
            t += pace
        }
        return best
    }
    /// The place on the shell under a pixel; the closest one when the pixel is beside the helmet.
    func place(_ at: V2) -> V3 { let (eye, ray) = self.ray(at), p = simd_normalize(eye + ray * reach(at).1); return p * Shell.radius(p) }

    /// The view that puts places of the shell where a picture shows them, and its outline on the outline.
    static func fit(_ marks: [(V3, V2)], rim: [V2] = [], from start: View) -> View {
        var v = [start.yaw, start.pitch, start.roll, start.scale, start.x, start.y], step: [Float] = [4, 3, 2, 12, 12, 12]
        func view(_ v: [Float]) -> View { return View(yaw: v[0], pitch: v[1], roll: v[2], scale: v[3], x: v[4], y: v[5], distance: start.distance) }
        func miss(_ v: [Float]) -> Float {
            let w = view(v), middle = V2(w.x, w.y)
            var sum: Float = marks.reduce(0) { let d = simd_length(w.project($1.0) - $1.1); return $0 + min(d * d, 400 + d * 20) * 0.7 }
            for q in rim {
                var e = w.reach(q, 0.05).0 * w.scale
                if e <= 0 { let n = simd_normalize(q - middle); var k: Float = 0; while k < 60, w.reach(q + n * (k + 3), 0.05).0 <= 0 { k += 3 }; e = k + 1.5 }
                sum += min(e * e, 400 + e * 20)
            }
            return sum
        }
        var best = miss(v)
        for _ in 0 ..< 70 {
            var moved = false
            for i in 0 ..< 6 { for s in [step[i], -step[i]] { var n = v; n[i] += s; let m = miss(n); if m < best { best = m; v = n; moved = true; break } } }
            if !moved { for i in 0 ..< 6 { step[i] *= 0.55 }; if step[3] < 0.08 { break } }
        }
        return view(v)
    }
}
