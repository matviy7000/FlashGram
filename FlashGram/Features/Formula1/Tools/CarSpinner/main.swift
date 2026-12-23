import AppKit
import Foundation
import SceneKit

// Films the 3D cars turning on a stand and packs the film into fonts for the widget (see README.md in this directory).
//   carspinner <folder of .f1car> <out> [team ...]
//   carspinner sheet <folder of .f1car> <png> <team>      a few frames side by side
typealias UIColor = NSColor

let teams: [(id: String, rgb: UInt32)] = [("mclaren", 0xff8000), ("ferrari", 0xe80020), ("red_bull", 0x3671c6), ("mercedes", 0x27f4d2), ("aston_martin", 0x229971), ("williams", 0x64a4ff),
                                          ("alpine", 0xff87bc), ("haas", 0xb6babd), ("rb", 0x6692ff), ("audi", 0xf50537), ("cadillac", 0xc8ccd4)]
/// Twelve pictures a second, ten seconds for a turn.
let rate = 12, turn = 10, width = 600, height = 300
/// The widget's own background: the edges of a picture must not show.
let ground: (CGFloat, CGFloat, CGFloat) = (11, 13, 18)
let quality = 0.46

func bitmap(_ w: Int, _ h: Int, alpha: Bool = true) -> CGContext {
    return CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                     bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)!
}

func color(_ rgb: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    return CGColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}

final class Film {
    private let stage: F1CarModel.Stage, table = SCNNode(), renderer: SCNRenderer, backdrop: CGImage, veil: CGImage

    init(_ folder: URL, _ team: (id: String, rgb: UInt32)) throws {
        guard let file = F1CarFile(packed: try Data(contentsOf: folder.appendingPathComponent("Formula1Car-\(team.id).f1car"))) else { throw CocoaError(.fileReadCorruptFile) }
        self.stage = F1CarModel.stage(file) { name in
            guard let source = CGImageSourceCreateWithURL(folder.appendingPathComponent(name) as CFURL, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        let root = self.stage.scene.rootNode
        // The car and its shadow turn; the lights stay.
        for node in root.childNodes where node.name == "Car" || node.geometry is SCNPlane { self.table.addChildNode(node) }
        root.addChildNode(self.table)
        self.table.addChildNode(Self.stand(team.rgb))
        self.stage.camera.camera?.fieldOfView = 36
        F1CarModel.place(self.stage.camera, .init(azimuth: 0, elevation: 13.5, distance: 9.9), around: SCNVector3(0, 0.34, 0))
        self.renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        self.renderer.scene = self.stage.scene
        self.renderer.pointOfView = self.stage.camera

        // The team's light behind the car.
        let back = bitmap(width, height, alpha: false), w = CGFloat(width), h = CGFloat(height)
        let base = CGColor(srgbRed: ground.0 / 255, green: ground.1 / 255, blue: ground.2 / 255, alpha: 1)
        back.setFillColor(base)
        back.fill(CGRect(x: 0, y: 0, width: w, height: h))
        back.translateBy(x: w / 2, y: h * 0.56)
        back.scaleBy(x: 1, y: 0.47)
        let glow = CGGradient(colorsSpace: nil, colors: [color(team.rgb, 0.46), color(team.rgb, 0.2), color(team.rgb, 0)] as CFArray, locations: [0, 0.5, 1])!
        back.drawRadialGradient(glow, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: w * 0.47, options: [])
        self.backdrop = back.makeImage()!

        // Whatever comes near an edge fades into the widget.
        let veil = bitmap(width, height)
        for y in 0 ..< height {
            for x in 0 ..< width {
                let near = min(Double(min(x, width - 1 - x)) / 34, Double(min(y, height - 1 - y)) / 20)
                let t = min(1, max(0, (near - 0.12) / 0.88)), alpha = 1 - t * t * (3 - 2 * t)
                guard alpha > 0 else { continue }
                veil.setFillColor(base.copy(alpha: alpha)!)
                veil.fill(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        self.veil = veil.makeImage()!
    }

    /// A dark round stand with a bright rim in the team's colour, and marks that show it turning.
    private static func stand(_ rgb: UInt32) -> SCNNode {
        let side = 2048, context = bitmap(side, side), c = CGFloat(side) / 2, tint = color(rgb)
        context.translateBy(x: c, y: c)
        context.setFillColor(CGColor(srgbRed: 0.05, green: 0.055, blue: 0.07, alpha: 0.95))
        context.fillEllipse(in: CGRect(x: -c * 0.97, y: -c * 0.97, width: c * 1.94, height: c * 1.94))
        let shine = CGGradient(colorsSpace: nil, colors: [CGColor(gray: 1, alpha: 0.13), CGColor(gray: 1, alpha: 0)] as CFArray, locations: [0, 1])!
        context.drawRadialGradient(shine, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: c * 0.9, options: [])
        for step in 0 ..< 72 {
            context.saveGState()
            context.rotate(by: CGFloat(step) * .pi / 36)
            context.setFillColor(step % 6 == 0 ? tint : CGColor(gray: 1, alpha: 0.35))
            context.fill(CGRect(x: c * (step % 6 == 0 ? 0.83 : 0.87), y: -3.5, width: c * (step % 6 == 0 ? 0.09 : 0.05), height: step % 6 == 0 ? 10 : 6))
            context.restoreGState()
        }
        context.setStrokeColor(tint)
        context.setLineWidth(20)
        context.setShadow(offset: .zero, blur: 40, color: tint)
        context.strokeEllipse(in: CGRect(x: -c * 0.955, y: -c * 0.955, width: c * 1.91, height: c * 1.91))
        let plane = SCNPlane(width: 6.3, height: 6.3), material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = context.makeImage()
        material.diffuse.mipFilter = .linear
        material.diffuse.maxAnisotropy = 16
        material.blendMode = .alpha
        material.writesToDepthBuffer = false
        plane.firstMaterial = material
        let node = SCNNode(geometry: plane)
        node.eulerAngles.x = -.pi / 2
        node.position.y = -0.01
        node.renderingOrder = -3
        node.castsShadow = false
        return node
    }

    /// The car after a part of its turn, on a clear background or on the widget's.
    func frame(_ share: Double, clear: Bool = false, scale: Int = 1) -> CGImage {
        // It starts as in the garage: the front left towards the viewer.
        self.table.eulerAngles.y = CGFloat(47 * Double.pi / 180 + share * 2 * .pi)
        let w = width * scale, h = height * scale
        let shot = self.renderer.snapshot(atTime: 0, with: CGSize(width: w * 2, height: h * 2), antialiasingMode: .multisampling4X).cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let context = bitmap(w, h, alpha: clear), bounds = CGRect(x: 0, y: 0, width: w, height: h)
        context.interpolationQuality = .high
        if !clear { context.draw(self.backdrop, in: bounds) }
        context.draw(shot, in: bounds)
        if !clear { context.draw(self.veil, in: bounds) }
        return context.makeImage()!
    }
}

func encode(_ image: CGImage, _ type: String, _ quality: Double) -> Data {
    let data = NSMutableData(), target = CGImageDestinationCreateWithData(data, type as CFString, 1, nil)!
    CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    CGImageDestinationFinalize(target)
    return data as Data
}

/// Without the colour profile and the camera's notes: they would repeat in every picture.
func bare(_ jpeg: Data) -> Data {
    let bytes = [UInt8](jpeg)
    var out = Array(bytes[0 ..< 2]), at = 2
    while at + 4 <= bytes.count, bytes[at] == 0xff {
        let marker = bytes[at + 1], length = Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
        if marker == 0xda { break }
        if !(0xe1 ... 0xef).contains(marker) { out += bytes[at ..< at + 2 + length] }
        at += 2 + length
    }
    return Data(out + bytes[at...])
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 2 else { print("usage: carspinner <folder of .f1car> <out> [team ...]"); exit(2) }
if arguments[0] == "sheet" {
    let film = try Film(URL(fileURLWithPath: arguments[1]), teams.first { $0.id == arguments[3] }!)
    let sheet = bitmap(width * 2, height * 3)
    for index in 0 ..< 6 { sheet.draw(film.frame(Double(index) / 6), in: CGRect(x: index % 2 * width, y: (2 - index / 2) * height, width: width, height: height)) }
    try encode(sheet.makeImage()!, "public.png", 1).write(to: URL(fileURLWithPath: arguments[2]))
    exit(0)
}
let folder = URL(fileURLWithPath: arguments[0]), out = URL(fileURLWithPath: arguments[1]), wanted = arguments.dropFirst(2)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for team in teams where wanted.isEmpty || wanted.contains(team.id) {
    try autoreleasepool {
        let film = try Film(folder, team)
        let frames = (0 ..< rate * turn).map { index in autoreleasepool { bare(encode(film.frame(Double(index) / Double(rate * turn)), "public.jpeg", quality)) } }
        var total = 0
        for phase in 0 ..< rate {
            // Two fonts for a phase: one has the even seconds, the other the odd ones.
            for half in 0 ..< 2 {
                let name = "F1Spin-\(team.id)-\(phase)\(half == 0 ? "a" : "b")"
                let font = PictureFont(name: name, width: width, height: height, pictures: (0 ..< turn).map { $0 % 2 == half ? frames[$0 * rate + phase] : nil }).data()
                total += font.count
                try font.write(to: out.appendingPathComponent(name + ".ttf"))
            }
        }
        try encode(film.frame(0, clear: true, scale: 2), "public.heic", 0.8).write(to: out.appendingPathComponent("F1Spin-\(team.id).heic"))
        try encode(film.frame(0), "public.jpeg", 0.85).write(to: out.appendingPathComponent("F1Spin-\(team.id).jpg"))
        print(team.id, total / 1024, "KB")
    }
}
// Shown in the odd seconds: lets the second half through.
try PictureFont(name: "F1Spin-Blink", width: width, height: height, pictures: [], blocks: [1, 3, 5, 7, 9]).data().write(to: out.appendingPathComponent("F1Spin-Blink.ttf"))
