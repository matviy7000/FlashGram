import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import simd

struct Team {
    let id: String, file: String
    var drop: [String] = [], scale: Float = 1
    /// Materials whose tint the author darkened for another renderer.
    var untinted: [String] = []
    /// Replaces the paint and the logos.
    var livery: (() -> Livery)?
}

enum Pack {
    /// How a game or viewer material behaves under light, told from its name.
    static func kind(_ m: GLB.Material, _ team: String) -> String {
        let n = m.name.lowercased()
        func has(_ words: String...) -> Bool { return words.contains { n.contains($0) } }
        if has("glass", "visor") { return "glass" }
        if has("mirror") && !has("light") { return "chrome" }
        if has("tread", "slick", "sidewall", "tyre", "tire") { return "tyre" }
        if has("rear_light", "clearled", "clared", "kers", "indicator", "lcd", "digi", "tag_drs", "2020_light", "mirrorlight", "rtt_light") { return "light" }
        if has("decal", "number", "labels") { return "decal" }
        if has("chrome") { return "chrome" }
        if has("carbon") { return "carbon" }
        if has("paint", "chas", "livery", "body") && !has("black_painted") { return "paint" }
        if has("hub", "wheel", "rim", "detail", "metal", "nut", "disc") { return "metal" }
        return "plastic"
    }

    static func write(_ team: Team, _ glb: GLB, to output: URL, cache: URL) throws {
        // Glossary of axes: the files have x to the left, y up, z to the nose; the app has x to the tail, z to the left.
        var parts = glb.parts().filter { p in !team.drop.contains { glb.materials[p.material].name.contains($0) || p.node.contains($0) } }
        var lo = V3(repeating: 1e9), hi = V3(repeating: -1e9)
        var meshes = [Mesh](repeating: Mesh(), count: glb.materials.count)
        for part in parts {
            let base = UInt32(meshes[part.material].vertices.count)
            meshes[part.material].indices += part.mesh.indices.map { $0 + base }
            for var v in part.mesh.vertices {
                v.p = V3(-v.p.z, v.p.y, v.p.x) * team.scale; v.n = V3(-v.n.z, v.n.y, v.n.x)
                lo = simd_min(lo, v.p); hi = simd_max(hi, v.p)
                meshes[part.material].vertices.append(v)
            }
        }
        parts = []
        let shift = V3((lo.x + hi.x) / 2, lo.y, 0)
        for i in meshes.indices { for j in meshes[i].vertices.indices { meshes[i].vertices[j].p -= shift } }
        let shadow = "Formula1CarShadow-\(team.id).png"
        try self.bake(&meshes, glb, cache: cache.appendingPathComponent(team.id), shadow: output.appendingPathComponent(shadow))

        var repainted: [Int: CGImage] = [:], sheet: (mesh: Mesh, sheet: CGImage)?
        if let livery = team.livery?() {
            for (i, m) in glb.materials.enumerated() where m.name.hasPrefix("decal") { meshes[i] = Mesh() }
            for (i, m) in glb.materials.enumerated() where !meshes[i].indices.isEmpty {
                guard let t = m.texture else { continue }
                if m.name.hasPrefix("chas") { repainted[i] = Repaint.bake(meshes[i], over: glb.image(t.image).image, livery, wing: m.name.hasPrefix("chassis2")) }
                if m.name.hasPrefix("redbull_wheel_hub") { repainted[i] = Repaint.wheels(glb.image(t.image).image, livery) }
                if m.name.hasPrefix("TIRE_SIDES"), let ink = livery.tyre { repainted[i] = Repaint.tyres(glb.image(t.image).image, ink) }
            }
            if !livery.stickers.isEmpty { sheet = Repaint.stick(livery.stickers, on: Tracer(meshes.indices.filter { glb.materials[$0].blend != "BLEND" }.map { meshes[$0] })) }
        }
        var header = F1CarFile.Header(), blob = Data()
        header.credit = F1CarFile.Credit(title: glb.credit["title"] as? String ?? "", author: glb.credit["author"] as? String ?? "", source: glb.credit["source"] as? String ?? "", license: glb.credit["license"] as? String ?? "")
        if team.livery != nil {
            // The viewer shows both names up to the first bracket.
            header.credit.author = (header.credit.author.components(separatedBy: " (").first ?? "") + ", logos after Lukas Raich (Wikimedia Commons)"
            header.credit.license = "CC-BY-4.0, CC-BY-SA-4.0 (http://creativecommons.org/licenses/by-sa/4.0/)"
        }
        header.length = hi.x - lo.x
        header.shadow = shadow
        for (i, mesh) in meshes.enumerated() where !mesh.indices.isEmpty {
            let m = glb.materials[i], blend = m.blend == "BLEND"
            var item = F1CarFile.Material(name: m.name, kind: self.kind(m, team.id), texture: nil, color: team.untinted.contains(m.name) ? [1, 1, 1, 1] : [m.color.x, m.color.y, m.color.z, m.color.w], blend: blend, cutoff: m.blend == "MASK" ? m.cutoff : nil)
            if let image = repainted[i] {
                item.texture = "Formula1CarTex-\(team.id)-\(header.materials.count).heic"
                try Picture.save(image, to: output.appendingPathComponent(item.texture!), type: "public.heic", quality: 0.82)
            } else if let t = m.texture { item.texture = try Picture.store(glb.image(t.image), blend || item.cutoff != nil, item.kind, to: output) }
            header.parts.append(self.part(mesh, header.materials.count, &blob))
            header.materials.append(item)
        }
        if let sheet = sheet {
            let name = "Formula1CarTex-\(team.id)-logos.heic"
            try Picture.save(sheet.sheet, to: output.appendingPathComponent(name), type: "public.heic", quality: 0.86)
            header.parts.append(self.part(sheet.mesh, header.materials.count, &blob))
            header.materials.append(F1CarFile.Material(name: "decal_logos", kind: "decal", texture: name, color: [1, 1, 1, 1], blend: true, cutoff: nil))
        }
        var data = Data()
        var json = try JSONEncoder().encode(header)
        while json.count % 4 != 0 { json.append(0x20) }
        for word in [F1CarFile.magic, UInt32(json.count)] { withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) } }
        data += json; data += blob
        let packed = try (data as NSData).compressed(using: .lzma)
        try packed.write(to: output.appendingPathComponent("Formula1Car-\(team.id).f1car"))
        print(team.id, "vertices", meshes.reduce(0) { $0 + $1.vertices.count }, "triangles", meshes.reduce(0) { $0 + $1.indices.count / 3 }, "size", hi - lo, "KB", data.count / 1024, "->", packed.length / 1024)
    }

    /// Shade per vertex and the shadow on the ground; kept between runs, as they take most of the time.
    private static func bake(_ meshes: inout [Mesh], _ glb: GLB, cache: URL, shadow: URL) throws {
        let file = cache.appendingPathExtension("ao"), picture = cache.appendingPathExtension("png"), count = meshes.reduce(0) { $0 + $1.vertices.count }
        if let old = try? Data(contentsOf: file), old.count == count * 4, let image = try? Data(contentsOf: picture) {
            var at = 0
            old.withUnsafeBytes { raw in for i in meshes.indices { for j in meshes[i].vertices.indices { meshes[i].vertices[j].ao = raw.loadUnaligned(fromByteOffset: at, as: Float.self); at += 4 } } }
            try image.write(to: shadow)
            return
        }
        let tracer = Tracer(meshes.indices.filter { glb.materials[$0].blend != "BLEND" }.map { meshes[$0] })
        for i in meshes.indices where !meshes[i].indices.isEmpty { tracer.bake(&meshes[i], rays: 40, far: 0.8) }
        try Picture.save(self.shadow(tracer), to: picture, type: "public.png", quality: 1)
        var data = Data(capacity: count * 4)
        for mesh in meshes { for v in mesh.vertices { withUnsafeBytes(of: v.ao) { data.append(contentsOf: $0) } } }
        try data.write(to: file)
        try Data(contentsOf: picture).write(to: shadow)
    }

    private static func part(_ mesh: Mesh, _ material: Int, _ blob: inout Data) -> F1CarFile.Part {
        var lo = V3(repeating: 1e9), hi = V3(repeating: -1e9), tlo = V2(repeating: 1e9), thi = V2(repeating: -1e9)
        for v in mesh.vertices { lo = simd_min(lo, v.p); hi = simd_max(hi, v.p); tlo = simd_min(tlo, v.uv); thi = simd_max(thi, v.uv) }
        let size = simd_max(hi - lo, V3(repeating: 1e-6)), tsize = simd_max(thi - tlo, V2(repeating: 1e-6))
        let part = F1CarFile.Part(material: material, vertices: mesh.vertices.count, indices: mesh.indices.count, offset: blob.count, origin: [lo.x, lo.y, lo.z], size: [size.x, size.y, size.z], uvOrigin: [tlo.x, tlo.y], uvSize: [tsize.x, tsize.y])
        func short(_ v: Float) { withUnsafeBytes(of: UInt16(min(max((v * 65535).rounded(), 0), 65535)).littleEndian) { blob.append(contentsOf: $0) } }
        for a in 0 ..< 3 { for v in mesh.vertices { short((v.p[a] - lo[a]) / size[a]) } }
        for a in 0 ..< 2 { for v in mesh.vertices { short((v.uv[a] - tlo[a]) / tsize[a]) } }
        for a in 0 ..< 3 { for v in mesh.vertices { blob.append(UInt8(bitPattern: Int8(min(max((v.n[a] * 127).rounded(), -127), 127)))) } }
        for v in mesh.vertices { blob.append(UInt8(min(max(pow(v.ao, 1.1), 0), 1) * 255)) }
        while (blob.count - part.offset) % 4 != 0 { blob.append(0) }
        for i in mesh.indices { if mesh.vertices.count > 65535 { withUnsafeBytes(of: i.littleEndian) { blob.append(contentsOf: $0) } } else { withUnsafeBytes(of: UInt16(i).littleEndian) { blob.append(contentsOf: $0) } } }
        precondition(blob.count - part.offset == F1CarFile.bytes(part))
        while blob.count % 4 != 0 { blob.append(0) }
        return part
    }

    /// Sky occlusion seen from the ground: 8 x 4 m around the car.
    private static func shadow(_ tracer: Tracer) -> CGImage {
        let w = 400, h = 200
        var pixels = [UInt8](repeating: 0, count: w * h * 4), rays: [V3] = []
        for i in 0 ..< 96 { let r = sqrt((Float(i) + 0.5) / 96), a = Float(i) * 2.39996; rays.append(V3(r * cos(a), sqrt(max(0, 1 - r * r)), r * sin(a))) }
        pixels.withUnsafeMutableBufferPointer { buffer in
            let base = UncheckedPointer(buffer.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: h) { y in let stack = Tracer.Stack.allocate(capacity: 64); defer { stack.deallocate() }; for x in 0 ..< w {
                let o = V3((Float(x) + 0.5) / Float(w) * 8 - 4, -0.004, (Float(y) + 0.5) / Float(h) * 4 - 2)
                var closed: Float = 0
                for ray in rays { if let d = tracer.hit(o, ray, 1.6, stack) { closed += 1 - 0.55 * d / 1.6 } }
                base.p[(y * w + x) * 4 + 3] = UInt8(min(1, closed / 96 * 1.15) * 255)
            } }
        }
        return CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    }
}

enum Picture {
    static func save(_ image: CGImage, to url: URL, type: String, quality: Double) throws {
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(d, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(d) else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Files are named by content, so pictures that cars share (tyres, carbon) ship once.
    static func store(_ picture: (data: Data, image: CGImage), _ alpha: Bool, _ kind: String, to output: URL) throws -> String {
        let limit = kind == "tyre" || kind == "light" || kind == "metal" || kind == "plastic" ? 2048 : 4096
        let hash = SHA256.hash(data: picture.data + Data("\(alpha)\(limit)".utf8)).prefix(5).map { String(format: "%02x", $0) }.joined()
        let side = max(picture.image.width, picture.image.height), small = side <= 64, name = "Formula1CarTex-\(hash).\(small ? "png" : "heic")", url = output.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: url.path) { return name }
        let k = min(1, CGFloat(limit) / CGFloat(side)), w = max(1, Int(CGFloat(picture.image.width) * k)), h = max(1, Int(CGFloat(picture.image.height) * k))
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)!
        c.interpolationQuality = .high
        c.draw(picture.image, in: CGRect(x: 0, y: 0, width: w, height: h))
        try self.save(c.makeImage()!, to: url, type: small ? "public.png" : "public.heic", quality: 0.82)
        return name
    }
}
