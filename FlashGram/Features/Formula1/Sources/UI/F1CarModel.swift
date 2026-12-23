import Accelerate
import Foundation
import ImageIO
import SceneKit
#if canImport(UIKit)
import UIKit
#endif

/// A constructor's car, prepared on the Mac by Tools/CarPacker: geometry with soft shadows baked
/// into its vertices, and materials that name their pictures in the app bundle.
struct F1CarFile {
    struct Credit: Codable { var title = "", author = "", source = "", license = "" }
    struct Material: Codable {
        var name = "", kind = "", texture: String?, color: [Float] = [1, 1, 1, 1], blend = false, cutoff: Float?
    }
    struct Part: Codable {
        var material = 0, vertices = 0, indices = 0, offset = 0
        var origin: [Float] = [], size: [Float] = [], uvOrigin: [Float] = [], uvSize: [Float] = []
    }
    struct Header: Codable { var credit = Credit(), materials: [Material] = [], parts: [Part] = [], shadow = "", length: Float = 5.4 }

    static let magic: UInt32 = 0x32433146 // "F1C2"
    let header: Header
    private let data: Data
    private let base: Int

    init?(packed: Data) {
        guard let plain = try? (packed as NSData).decompressed(using: .lzma) as Data, plain.count > 8 else { return nil }
        let words = plain.withUnsafeBytes { ($0.loadUnaligned(fromByteOffset: 0, as: UInt32.self), $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) }
        guard words.0 == Self.magic, Int(words.1) + 8 <= plain.count,
              let header = try? JSONDecoder().decode(Header.self, from: plain.subdata(in: 8 ..< 8 + Int(words.1))) else { return nil }
        self.header = header
        self.data = plain
        self.base = 8 + Int(words.1)
        for part in header.parts {
            guard part.vertices > 0, part.indices > 0, part.offset >= 0, part.material < header.materials.count, part.origin.count == 3, part.size.count == 3,
                  part.uvOrigin.count == 2, part.uvSize.count == 2, self.base + part.offset + Self.bytes(part) <= plain.count else { return nil }
        }
    }

    /// Bytes of a part: planes of positions, texture coordinates, normals and shade, then indices.
    static func bytes(_ part: Part) -> Int {
        return (part.vertices * 14 + 3) / 4 * 4 + part.indices * (part.vertices > 65535 ? 4 : 2)
    }

    /// The planes are widened by Accelerate, which is fast in every build configuration.
    func geometry(_ part: Part) -> SCNGeometry {
        let count = part.vertices, length = vDSP_Length(count)
        func plane(_ parts: Int, _ fill: (UnsafeRawPointer, UnsafeMutablePointer<Float>) -> Void) -> Data {
            var out = Data(count: count * parts * 4)
            out.withUnsafeMutableBytes { target in
                self.data.withUnsafeBytes { source in
                    guard let from = source.baseAddress, let to = target.bindMemory(to: Float.self).baseAddress else { return }
                    fill(from + self.base + part.offset, to)
                }
            }
            return out
        }
        func shorts(_ from: UnsafeRawPointer, _ to: UnsafeMutablePointer<Float>, _ parts: Int, _ origin: [Float], _ size: [Float]) {
            for axis in 0 ..< parts {
                var scale = size[axis] / 65535, shift = origin[axis]
                vDSP_vfltu16((from + axis * count * 2).assumingMemoryBound(to: UInt16.self), 1, to + axis, parts, length)
                vDSP_vsmsa(to + axis, parts, &scale, &shift, to + axis, parts, length)
            }
        }
        let positions = plane(3) { shorts($0, $1, 3, part.origin, part.size) }
        let coordinates = plane(2) { shorts($0 + count * 6, $1, 2, part.uvOrigin, part.uvSize) }
        let normals = plane(3) { from, to in
            for axis in 0 ..< 3 {
                var scale: Float = 1 / 127
                vDSP_vflt8((from + count * (10 + axis)).assumingMemoryBound(to: Int8.self), 1, to + axis, 3, length)
                vDSP_vsmul(to + axis, 3, &scale, to + axis, 3, length)
            }
        }
        let shade = plane(3) { from, to in
            for axis in 0 ..< 3 {
                var scale: Float = 1 / 255
                vDSP_vfltu8((from + count * 13).assumingMemoryBound(to: UInt8.self), 1, to + axis, 3, length)
                vDSP_vsmul(to + axis, 3, &scale, to + axis, 3, length)
            }
        }
        func source(_ data: Data, _ semantic: SCNGeometrySource.Semantic, _ parts: Int) -> SCNGeometrySource {
            return SCNGeometrySource(data: data, semantic: semantic, vectorCount: count, usesFloatComponents: true, componentsPerVector: parts, bytesPerComponent: 4, dataOffset: 0, dataStride: parts * 4)
        }
        let wide = count > 65535 ? 4 : 2, start = self.base + part.offset + (count * 14 + 3) / 4 * 4
        let element = SCNGeometryElement(data: self.data.subdata(in: start ..< start + part.indices * wide), primitiveType: .triangles, primitiveCount: part.indices / 3, bytesPerIndex: wide)
        return SCNGeometry(sources: [source(positions, .vertex, 3), source(normals, .normal, 3), source(coordinates, .texcoord, 2), source(shade, .color, 3)], elements: [element])
    }
}

enum F1CarModel {
    struct Stage { let scene: SCNScene, camera: SCNNode, credit: F1CarFile.Credit }

    /// A camera position around the car: degrees from its left side towards the tail and above the
    /// ground, and metres.
    struct Orbit {
        var azimuth: Double, elevation: Double, distance: Double
    }

    static let target = SCNVector3(-0.12, 0.42, 0)
    /// Three-quarter view from the front left, as on the grid. The rendered pictures use it too.
    static let hero = Orbit(azimuth: -47, elevation: 15.5, distance: 8.1)
    static let fieldOfView: CGFloat = 39

    static func stage(_ file: F1CarFile, picture: (String) -> CGImage?) -> Stage {
        let scene = SCNScene()
        scene.lightingEnvironment.contents = self.studio()
        scene.lightingEnvironment.intensity = 1.35
        let car = SCNNode()
        car.name = "Car"
        scene.rootNode.addChildNode(car)
        var pictures: [String: CGImage] = [:]
        let materials = file.header.materials.map { item -> SCNMaterial in
            var image: CGImage?
            if let name = item.texture { image = pictures[name] ?? picture(name); pictures[name] = image }
            return self.material(item, image)
        }
        for part in file.header.parts {
            let geometry = file.geometry(part), node = SCNNode(geometry: geometry), item = file.header.materials[part.material]
            geometry.materials = [materials[part.material]]
            node.renderingOrder = item.blend ? (item.kind == "glass" ? 4 : 3) : 0
            node.castsShadow = !item.blend
            car.addChildNode(node)
        }
        self.addGround(to: scene, shadow: picture(file.header.shadow))
        self.addLights(to: scene)
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = self.fieldOfView
        camera.camera?.projectionDirection = .horizontal
        camera.camera?.zNear = 0.05
        camera.camera?.zFar = 60
        scene.rootNode.addChildNode(camera)
        self.place(camera, self.hero, around: self.target)
        return Stage(scene: scene, camera: camera, credit: file.header.credit)
    }

    static func place(_ camera: SCNNode, _ orbit: Orbit, around target: SCNVector3) {
        let azimuth = orbit.azimuth * .pi / 180, elevation = orbit.elevation * .pi / 180
        let x = Double(target.x) + orbit.distance * cos(elevation) * sin(azimuth)
        let y = Double(target.y) + orbit.distance * sin(elevation)
        let z = Double(target.z) + orbit.distance * cos(elevation) * cos(azimuth)
        camera.position = SCNVector3(x, y, z)
        self.aim(camera, at: target)
    }

    /// Swings the camera around the car, never through it.
    static func move(_ camera: SCNNode, to orbit: Orbit, animated: Bool) {
        camera.removeAllActions()
        guard animated else { self.place(camera, orbit, around: self.target); return }
        let from = camera.position, front = camera.worldFront
        // A panned camera looks past the car: its aim comes back along with it.
        let reach = max(0.5, Double(from.y - self.target.y) / max(0.08, Double(-front.y)))
        let far = min(reach, 14)
        let aim = SCNVector3(Double(from.x) + Double(front.x) * far, Double(from.y) + Double(front.y) * far, Double(from.z) + Double(front.z) * far)
        let dx = Double(from.x - aim.x), dy = Double(from.y - aim.y), dz = Double(from.z - aim.z)
        let start = Orbit(azimuth: atan2(dx, dz) * 180 / .pi, elevation: atan2(dy, (dx * dx + dz * dz).squareRoot()) * 180 / .pi, distance: (dx * dx + dy * dy + dz * dz).squareRoot())
        var turn = (orbit.azimuth - start.azimuth).truncatingRemainder(dividingBy: 360)
        if turn > 180 { turn -= 360 } else if turn < -180 { turn += 360 }
        let end = self.target, duration = 0.9
        camera.runAction(SCNAction.customAction(duration: duration) { node, elapsed in
            let t = min(1, Double(elapsed) / duration), k = t * t * (3 - 2 * t)
            func mix(_ a: Double, _ b: Double) -> Double { return a + (b - a) * k }
            let now = Orbit(azimuth: start.azimuth + turn * k, elevation: mix(start.elevation, orbit.elevation), distance: mix(start.distance, orbit.distance))
            let look = SCNVector3(mix(Double(aim.x), Double(end.x)), mix(Double(aim.y), Double(end.y)), mix(Double(aim.z), Double(end.z)))
            self.place(node, now, around: look)
        })
    }

    static func aim(_ node: SCNNode, at target: SCNVector3) {
        node.look(at: target, up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
    }

    private static func material(_ item: F1CarFile.Material, _ image: CGImage?) -> SCNMaterial {
        let material = SCNMaterial()
        material.name = item.name
        material.lightingModel = .physicallyBased
        material.isDoubleSided = true
        let tint = UIColor(red: CGFloat(item.color[0]), green: CGFloat(item.color[1]), blue: CGFloat(item.color[2]), alpha: 1)
        if let image {
            material.diffuse.contents = image
            material.multiply.contents = tint
        } else {
            material.diffuse.contents = tint
        }
        material.diffuse.wrapS = .repeat
        material.diffuse.wrapT = .repeat
        material.diffuse.mipFilter = .linear
        material.diffuse.maxAnisotropy = 16
        // metalness, roughness, clear coat
        let look: (CGFloat, CGFloat, CGFloat)
        switch item.kind {
        case "paint": look = (0.10, 0.36, 0.80)
        case "decal": look = (0.05, 0.40, 0.60)
        case "carbon": look = (0.10, 0.42, 0.30)
        case "metal": look = (0.85, 0.34, 0)
        case "chrome": look = (1, 0.16, 0)
        case "tyre": look = (0, 0.74, 0)
        case "glass": look = (0.6, 0.05, 0)
        case "light": look = (0, 0.35, 0)
        default: look = (0, 0.60, 0)
        }
        material.metalness.contents = look.0
        material.roughness.contents = look.1
        if look.2 > 0 {
            material.clearCoat.contents = look.2
            material.clearCoatRoughness.contents = 0.05
        }
        if item.kind == "light" { material.emission.contents = image ?? tint }
        if item.kind == "glass" { material.transparency = 0.35 }
        if item.blend {
            material.blendMode = .alpha
            material.writesToDepthBuffer = false
        } else if let cutoff = item.cutoff {
            // Cut-out pictures: discarding keeps depth, so nothing needs sorting.
            material.shaderModifiers = [.fragment: "if (_surface.diffuse.a < \(cutoff)) { discard_fragment(); }"]
        }
        return material
    }

    private static func addGround(to scene: SCNScene, shadow: CGImage?) {
        guard let shadow else { return }
        let plane = SCNPlane(width: 8, height: 4)
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = shadow
        material.blendMode = .alpha
        material.writesToDepthBuffer = false
        plane.firstMaterial = material
        let node = SCNNode(geometry: plane)
        node.eulerAngles.x = -.pi / 2
        node.renderingOrder = -1
        node.castsShadow = false
        scene.rootNode.addChildNode(node)
    }

    /// A polished studio floor. The reflection is the car itself upside down, seen through the floor:
    /// it costs its triangles once more, but no second rendering pass.
    static func addFloor(to stage: Stage, reflective: Bool) {
        let side = 512
        let picture = self.bitmap(side, side) { context in
            let colors = [(0.17, 0.88), (0.13, 0.90), (0.08, 0.90), (0.03, 0)].map { CGColor(gray: $0.0, alpha: $0.1) }
            guard let glow = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: [0, 0.35, 0.7, 1]) else { return }
            let middle = CGPoint(x: side / 2, y: side / 2)
            context.drawRadialGradient(glow, startCenter: middle, startRadius: 0, endCenter: middle, endRadius: CGFloat(side) / 2, options: [])
        }
        let plane = SCNPlane(width: 18, height: 18), material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = picture
        material.blendMode = .alpha
        material.writesToDepthBuffer = false
        plane.firstMaterial = material
        let floor = SCNNode(geometry: plane)
        floor.eulerAngles.x = -.pi / 2
        floor.position.y = -0.004
        floor.renderingOrder = -2
        floor.castsShadow = false
        stage.scene.rootNode.addChildNode(floor)
        guard reflective, let car = stage.scene.rootNode.childNode(withName: "Car", recursively: false) else { return }
        let mirror = car.clone()
        mirror.name = "Reflection"
        mirror.scale = SCNVector3(1, -1, 1)
        mirror.position.y = -0.01
        mirror.enumerateHierarchy { node, _ in
            node.castsShadow = false
            node.renderingOrder -= 10
        }
        stage.scene.rootNode.addChildNode(mirror)
    }

    private static func addLights(to scene: SCNScene) {
        func add(_ intensity: CGFloat, _ color: UIColor, _ position: SCNVector3) -> SCNLight {
            let light = SCNLight()
            light.type = .directional
            light.intensity = intensity
            light.color = color
            let node = SCNNode()
            node.light = light
            node.position = position
            self.aim(node, at: SCNVector3(0, 0.2, 0))
            scene.rootNode.addChildNode(node)
            return light
        }
        let key = add(780, UIColor(red: 1, green: 0.97, blue: 0.93, alpha: 1), SCNVector3(-3.2, 6.5, 4.0))
        key.castsShadow = true
        key.shadowMapSize = CGSize(width: 2048, height: 2048)
        key.shadowRadius = 4
        key.shadowSampleCount = 8
        key.shadowColor = UIColor(white: 0, alpha: 0.5)
        key.orthographicScale = 3.4
        key.automaticallyAdjustsShadowProjection = false
        key.zNear = 1
        key.zFar = 16
        _ = add(240, UIColor(red: 0.74, green: 0.85, blue: 1, alpha: 1), SCNVector3(5, 3, -5))
    }

    private static func bitmap(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        draw(context)
        return context.makeImage()
    }

    /// An equirectangular photo studio: long soft boxes overhead and at the sides draw the
    /// highlights that make the bodywork's curves readable.
    private static func studio() -> CGImage? {
        let width: CGFloat = 1024, height: CGFloat = 512
        return self.bitmap(Int(width), Int(height)) { context in
            let tones: [CGFloat] = [0.05, 0.15, 0.26, 0.36]
            guard let sky = CGGradient(colorsSpace: context.colorSpace, colors: tones.map { CGColor(gray: $0, alpha: 1) } as CFArray, locations: [0, 0.47, 0.56, 1]) else { return }
            context.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: height), options: [])
            func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ level: CGFloat) {
                for wrap in [-width, 0, width] {
                    context.saveGState()
                    context.setShadow(offset: .zero, blur: 26, color: CGColor(gray: level, alpha: 0.85))
                    context.setFillColor(CGColor(gray: level, alpha: 1))
                    context.addPath(CGPath(roundedRect: CGRect(x: x * width + wrap, y: y * height, width: w * width, height: h * height), cornerWidth: 9, cornerHeight: 9, transform: nil))
                    context.fillPath()
                    context.restoreGState()
                }
            }
            box(0.02, 0.60, 0.21, 0.13, 1.0)
            box(0.30, 0.66, 0.16, 0.08, 0.95)
            box(0.53, 0.60, 0.20, 0.13, 1.0)
            box(0.79, 0.64, 0.15, 0.09, 0.95)
            box(0.0, 0.88, 1.0, 0.05, 0.85)
        }
    }
}
