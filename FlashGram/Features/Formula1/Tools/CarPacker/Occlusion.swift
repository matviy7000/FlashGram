import Foundation
import simd

typealias V2 = SIMD2<Float>
typealias V3 = SIMD3<Float>

struct Vertex { var p: V3; var n: V3; var uv: V2; var ao: Float = 1 }
struct Mesh { var vertices: [Vertex] = []; var indices: [UInt32] = [] }

func clamp01(_ x: Float) -> Float { return min(max(x, 0), 1) }
struct UncheckedPointer<T>: @unchecked Sendable { let p: UnsafeMutablePointer<T>; init(_ p: UnsafeMutablePointer<T>) { self.p = p } }

/// Rays against the whole car, for soft shadows baked into its vertices and onto the ground.
final class Tracer {
    private struct Node { var lo: V3, hi: V3, left: Int32, right: Int32, start: Int32, count: Int32 }
    private var nodes: [Node] = [], tris: [(V3, V3, V3)] = []

    init(_ meshes: [Mesh]) {
        for mesh in meshes { for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = mesh.vertices[Int(mesh.indices[t])].p, b = mesh.vertices[Int(mesh.indices[t + 1])].p, c = mesh.vertices[Int(mesh.indices[t + 2])].p
            self.tris.append((a, b - a, c - a))
        } }
        _ = self.build(0, self.tris.count)
    }

    private func build(_ start: Int, _ count: Int) -> Int32 {
        var lo = V3(repeating: 1e9), hi = V3(repeating: -1e9), clo = lo, chi = hi
        for i in start ..< start + count {
            let t = self.tris[i], b = t.0 + t.1, c = t.0 + t.2
            lo = simd_min(lo, simd_min(t.0, simd_min(b, c))); hi = simd_max(hi, simd_max(t.0, simd_max(b, c)))
            let m = (t.0 + b + c) / 3; clo = simd_min(clo, m); chi = simd_max(chi, m)
        }
        let id = Int32(self.nodes.count)
        self.nodes.append(Node(lo: lo, hi: hi, left: -1, right: -1, start: Int32(start), count: Int32(count)))
        guard count > 6 else { return id }
        let size = chi - clo, axis = size.x > size.y ? (size.x > size.z ? 0 : 2) : (size.y > size.z ? 1 : 2)
        let mid = (clo[axis] + chi[axis]) / 2
        var split = start
        for i in start ..< start + count where (self.tris[i].0[axis] * 3 + self.tris[i].1[axis] + self.tris[i].2[axis]) / 3 < mid { self.tris.swapAt(i, split); split += 1 }
        if split == start || split == start + count { split = start + count / 2 }
        let l = self.build(start, split - start), r = self.build(split, start + count - split)
        self.nodes[Int(id)].left = l; self.nodes[Int(id)].right = r; self.nodes[Int(id)].count = 0
        return id
    }

    typealias Stack = UnsafeMutablePointer<Int32>

    /// The nearest surface along a ray. `stack` is scratch space for 64 nodes.
    func hit(_ o: V3, _ d: V3, _ far: Float, _ stack: Stack) -> Float? {
        return self.nodes.withUnsafeBufferPointer { nodes in self.tris.withUnsafeBufferPointer { tris in
            let inv = V3(repeating: 1) / d
            func enter(_ n: Int32, _ best: Float) -> Float {
                let a = (nodes[Int(n)].lo - o) * inv, b = (nodes[Int(n)].hi - o) * inv
                let near = max(simd_min(a, b).max(), 0)
                return simd_max(a, b).min() < near || near > best ? .infinity : near
            }
            var top = 1, best = far, found = false
            stack[0] = 0
            while top > 0 {
                top -= 1
                let node = nodes[Int(stack[top])]
                if node.count == 0 {
                    let l = enter(node.left, best), r = enter(node.right, best)
                    // The nearer child goes on top, so that it can rule the other one out.
                    if l <= r {
                        if r < .infinity { stack[top] = node.right; top += 1 }
                        if l < .infinity { stack[top] = node.left; top += 1 }
                    } else {
                        if l < .infinity { stack[top] = node.left; top += 1 }
                        stack[top] = node.right; top += 1
                    }
                    continue
                }
                if enter(stack[top], best) == .infinity { continue }
                for i in Int(node.start) ..< Int(node.start + node.count) {
                    let t = tris[i], p = cross(d, t.2), det = dot(t.1, p)
                    if abs(det) < 1e-12 { continue }
                    let s = o - t.0, u = dot(s, p) / det
                    if u < 0 || u > 1 { continue }
                    let q = cross(s, t.1), v = dot(d, q) / det
                    if v < 0 || u + v > 1 { continue }
                    let r = dot(t.2, q) / det
                    if r > 1e-4, r < best { best = r; found = true }
                }
            }
            return found ? best : nil
        } }
    }

    func bake(_ mesh: inout Mesh, rays: Int, far: Float) {
        var directions: [V3] = []
        for i in 0 ..< rays {
            let r = sqrt((Float(i) + 0.5) / Float(rays)), phi = Float(i) * 2.39996323
            directions.append(V3(r * cos(phi), r * sin(phi), sqrt(max(0, 1 - r * r))))
        }
        mesh.vertices.withUnsafeMutableBufferPointer { buffer in
            let base = UncheckedPointer(buffer.baseAddress!), count = buffer.count
            DispatchQueue.concurrentPerform(iterations: 64) { part in
                let stack = Stack.allocate(capacity: 64)
                defer { stack.deallocate() }
                for index in stride(from: part, to: count, by: 64) {
                    let v = base.p[index], n = v.n
                    let t = normalize(cross(abs(n.y) < 0.9 ? V3(0, 1, 0) : V3(1, 0, 0), n)), b = cross(n, t)
                    let o = v.p + n * 0.004
                    var open: Float = 0
                    for d in directions {
                        let w = t * d.x + b * d.y + n * d.z
                        var light: Float = 1
                        if let distance = self.hit(o, w, far, stack) { light = pow(distance / far, 0.8) * 0.75 }
                        else if w.y < 0 { light = 0.45 + 0.55 * clamp01(o.y / 0.9) }
                        open += light
                    }
                    base.p[index].ao = open / Float(rays)
                }
            }
        }
    }
}
