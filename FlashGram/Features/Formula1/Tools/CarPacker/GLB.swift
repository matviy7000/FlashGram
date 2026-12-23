import CoreGraphics
import Foundation
import ImageIO
import simd

/// Just enough of glTF 2.0 for a static, textured model in one .glb file.
final class GLB {
    struct Texture { let image: Int, uv: Int, offset: V2, scale: V2 }
    struct Material { var name = "", color = SIMD4<Float>(1, 1, 1, 1), texture: Texture?, metal: Float = 1, rough: Float = 1, blend = "OPAQUE", cutoff: Float = 0.5, emissive = V3.zero }
    struct Part { let node: String, material: Int, mesh: Mesh }

    private let json: [String: Any], bytes: Data
    private(set) var materials: [Material] = []
    let credit: [String: Any]

    init(_ url: URL) throws {
        let file = try Data(contentsOf: url)
        func word(_ at: Int) -> Int { return Int(file.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt32.self) }) }
        precondition(word(0) == 0x46546c67, "not a GLB file: \(url.path)")
        let length = word(12)
        self.json = try JSONSerialization.jsonObject(with: file.subdata(in: 20 ..< 20 + length)) as! [String: Any]
        self.bytes = file.subdata(in: 28 + length ..< 28 + length + word(20 + length))
        self.credit = (self.json["asset"] as? [String: Any])?["extras"] as? [String: Any] ?? [:]
        for item in self.list("materials") {
            var m = Material()
            m.name = item["name"] as? String ?? ""
            let pbr = item["pbrMetallicRoughness"] as? [String: Any] ?? [:]
            if let c = Self.floats(pbr["baseColorFactor"]), c.count == 4 { m.color = SIMD4(c[0], c[1], c[2], c[3]) }
            m.metal = Self.float(pbr["metallicFactor"]) ?? 1; m.rough = Self.float(pbr["roughnessFactor"]) ?? 1
            m.blend = item["alphaMode"] as? String ?? "OPAQUE"; m.cutoff = Self.float(item["alphaCutoff"]) ?? 0.5
            if let e = Self.floats(item["emissiveFactor"]), e.count == 3 { m.emissive = V3(e[0], e[1], e[2]) }
            if let t = pbr["baseColorTexture"] as? [String: Any], let index = t["index"] as? Int, let source = self.list("textures")[index]["source"] as? Int {
                let shift = (t["extensions"] as? [String: Any])?["KHR_texture_transform"] as? [String: Any]
                let o = Self.floats(shift?["offset"]) ?? [0, 0], k = Self.floats(shift?["scale"]) ?? [1, 1]
                m.texture = Texture(image: source, uv: shift?["texCoord"] as? Int ?? t["texCoord"] as? Int ?? 0, offset: V2(o[0], o[1]), scale: V2(k[0], k[1]))
            }
            self.materials.append(m)
        }
    }

    private func list(_ key: String) -> [[String: Any]] { return self.json[key] as? [[String: Any]] ?? [] }
    private static func float(_ v: Any?) -> Float? { return (v as? NSNumber)?.floatValue }
    private static func floats(_ v: Any?) -> [Float]? { return (v as? [NSNumber])?.map(\.floatValue) }

    private func accessor(_ index: Int) -> (Data, count: Int, type: Int, stride: Int) {
        let a = self.list("accessors")[index], view = self.list("bufferViews")[a["bufferView"] as! Int]
        let type = a["componentType"] as! Int, parts = ["SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4][a["type"] as! String]!
        let size = [5120: 1, 5121: 1, 5122: 2, 5123: 2, 5125: 4, 5126: 4][type]!, count = a["count"] as! Int, stride = view["byteStride"] as? Int ?? size * parts
        let start = (view["byteOffset"] as? Int ?? 0) + (a["byteOffset"] as? Int ?? 0)
        return (self.bytes.subdata(in: start ..< start + stride * (count - 1) + size * parts), count, type, stride)
    }
    private func vectors(_ index: Int, _ parts: Int) -> [V3] {
        let (data, count, type, stride) = self.accessor(index)
        precondition(type == 5126, "only float vertices are supported")
        return data.withUnsafeBytes { raw in (0 ..< count).map { i in
            func f(_ k: Int) -> Float { return k < parts ? raw.loadUnaligned(fromByteOffset: i * stride + k * 4, as: Float.self) : 0 }
            return V3(f(0), f(1), f(2))
        } }
    }

    /// Every primitive in world space.
    func parts() -> [Part] {
        let nodes = self.list("nodes"), meshes = self.list("meshes")
        var out: [Part] = []
        func matrix(_ n: [String: Any]) -> simd_float4x4 {
            if let m = Self.floats(n["matrix"]) { return simd_float4x4(SIMD4(m[0], m[1], m[2], m[3]), SIMD4(m[4], m[5], m[6], m[7]), SIMD4(m[8], m[9], m[10], m[11]), SIMD4(m[12], m[13], m[14], m[15])) }
            let t = Self.floats(n["translation"]) ?? [0, 0, 0], r = Self.floats(n["rotation"]) ?? [0, 0, 0, 1], s = Self.floats(n["scale"]) ?? [1, 1, 1]
            var m = simd_float4x4(simd_quatf(ix: r[0], iy: r[1], iz: r[2], r: r[3]))
            m.columns.0 *= s[0]; m.columns.1 *= s[1]; m.columns.2 *= s[2]; m.columns.3 = SIMD4(t[0], t[1], t[2], 1)
            return m
        }
        func visit(_ id: Int, _ parent: simd_float4x4, _ path: String) {
            let node = nodes[id], world = parent * matrix(node), name = path + "/" + (node["name"] as? String ?? "")
            if let mesh = node["mesh"] as? Int {
                let linear = simd_float3x3(V3(world.columns.0.x, world.columns.0.y, world.columns.0.z), V3(world.columns.1.x, world.columns.1.y, world.columns.1.z), V3(world.columns.2.x, world.columns.2.y, world.columns.2.z))
                let normal = linear.inverse.transpose, flips = linear.determinant < 0
                for p in meshes[mesh]["primitives"] as? [[String: Any]] ?? [] where (p["mode"] as? Int ?? 4) == 4 {
                    let a = p["attributes"] as! [String: Int], material = p["material"] as? Int ?? 0, texture = self.materials[material].texture
                    let ps = self.vectors(a["POSITION"]!, 3), ns = a["NORMAL"].map { self.vectors($0, 3) }
                    let uvs = a["TEXCOORD_\(texture?.uv ?? 0)"].map { self.vectors($0, 2) }
                    var m = Mesh()
                    for i in ps.indices {
                        let q = world * SIMD4(ps[i], 1), n = normal * (ns?[i] ?? V3(0, 1, 0)), uv = uvs?[i] ?? .zero
                        m.vertices.append(Vertex(p: V3(q.x, q.y, q.z), n: length(n) > 0 ? normalize(n) : V3(0, 1, 0), uv: V2(uv.x, uv.y) * (texture?.scale ?? V2(1, 1)) + (texture?.offset ?? .zero)))
                    }
                    if let index = p["indices"] as? Int {
                        let (data, count, type, stride) = self.accessor(index)
                        data.withUnsafeBytes { raw in for i in 0 ..< count { m.indices.append(type == 5125 ? raw.loadUnaligned(fromByteOffset: i * stride, as: UInt32.self) : type == 5123 ? UInt32(raw.loadUnaligned(fromByteOffset: i * stride, as: UInt16.self)) : UInt32(raw[i * stride])) } }
                    } else { m.indices = (0 ..< UInt32(ps.count)).map { $0 } }
                    if flips { for i in stride(from: 0, to: m.indices.count - 2, by: 3) { m.indices.swapAt(i + 1, i + 2) } }
                    out.append(Part(node: name, material: material, mesh: m))
                }
            }
            for child in node["children"] as? [Int] ?? [] { visit(child, world, name) }
        }
        let scene = self.list("scenes")[self.json["scene"] as? Int ?? 0]
        for root in scene["nodes"] as? [Int] ?? [] { visit(root, matrix_identity_float4x4, "") }
        return out
    }

    func image(_ index: Int) -> (data: Data, image: CGImage) {
        let view = self.list("bufferViews")[self.list("images")[index]["bufferView"] as! Int], start = view["byteOffset"] as? Int ?? 0
        let data = self.bytes.subdata(in: start ..< start + (view["byteLength"] as! Int))
        return (data, CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(data as CFData, nil)!, 0, nil)!)
    }
}
