import AppKit
import Foundation
import SceneKit
import simd

// Prepares the 3D cars of Formula 1 (see README.md in this directory).
//   carpacker pack <folder of .glb> <out> <cache> [team ...]
//   carpacker stills <out> [team ...]
//   carpacker render <out> <png> <team,...> <shot,...> [width]
typealias UIColor = NSColor

let teams = [
    Team(id: "ferrari", file: "f1-ferrari_sf26", untinted: ["sf25_paints", "sf25_decals2"]), Team(id: "red_bull", file: "2026_redbull_rb22"),
    Team(id: "mercedes", file: "2026_mercedes_w17"), Team(id: "mclaren", file: "2026_mclaren_mcl40"),
    Team(id: "aston_martin", file: "2026_aston_martin_amr26"), Team(id: "williams", file: "2026_williams_fw48", livery: Liveries.williams),
    Team(id: "alpine", file: "2026_williams_fw48", livery: Liveries.alpine), Team(id: "haas", file: "2026_haas_vf-26", livery: Liveries.haas),
    Team(id: "rb", file: "racing_bulls_2026__arvid_limbland"), Team(id: "audi", file: "2026_audi_r26"),
    Team(id: "cadillac", file: "2026_cadillac_mac-26"),
    Team(id: "ruler", file: "2026_haas_vf-26", livery: { Liveries.ruler })
]
let shots: [String: F1CarModel.Orbit] = [
    "hero": F1CarModel.hero, "side": .init(azimuth: 0, elevation: 5, distance: 9.4), "front": .init(azimuth: -84, elevation: 9, distance: 6.2),
    "rear": .init(azimuth: 58, elevation: 15, distance: 8.6), "top": .init(azimuth: 0, elevation: 84, distance: 9.2), "above": .init(azimuth: -30, elevation: 45, distance: 7), "nose": .init(azimuth: -70, elevation: 35, distance: 6), "close": .init(azimuth: -20, elevation: 18, distance: 3.6)
]
let arguments = Array(CommandLine.arguments.dropFirst())
func readImage(_ url: URL) -> CGImage? { return CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } }
switch arguments.first ?? "" {
case "pack":
    let input = URL(fileURLWithPath: arguments[1]), output = URL(fileURLWithPath: arguments[2]), cache = URL(fileURLWithPath: arguments[3])
    for folder in [output, cache] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    for team in teams where arguments.count == 4 && team.id != "ruler" || arguments.count > 4 && arguments[4...].contains(team.id) {
        let file = input.appendingPathComponent(team.file + ".glb")
        guard FileManager.default.fileExists(atPath: file.path) else { print(team.id, "has no model"); continue }
        try autoreleasepool { try Pack.write(team, GLB(file), to: output, cache: cache) }
    }
case "render":
    let output = URL(fileURLWithPath: arguments[1]), width = arguments.count > 5 ? Double(arguments[5])! : 1000
    var images: [CGImage] = []
    for id in arguments[3].split(separator: ",") {
        guard let file = F1CarFile(packed: try Data(contentsOf: output.appendingPathComponent("Formula1Car-\(id).f1car"))) else { fatalError("cannot read \(id)") }
        let clock = Date(), stage = F1CarModel.stage(file) { readImage(output.appendingPathComponent($0)) }
        print(id, "stage", Date().timeIntervalSince(clock))
        F1CarModel.addFloor(to: stage, reflective: true)
        stage.scene.background.contents = UIColor(red: 0.035, green: 0.040, blue: 0.052, alpha: 1)
        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        renderer.scene = stage.scene; renderer.pointOfView = stage.camera
        for name in arguments[4].split(separator: ",") {
            F1CarModel.place(stage.camera, shots[String(name)]!, around: F1CarModel.target)
            images.append(renderer.snapshot(atTime: 0, with: CGSize(width: width, height: width * 0.5), antialiasingMode: .multisampling4X).cgImage(forProposedRect: nil, context: nil, hints: nil)!)
        }
    }
    let columns = images.count == 1 ? 1 : 2, rows = (images.count + columns - 1) / columns, w = images[0].width, h = images[0].height
    let sheet = CGContext(data: nil, width: w * columns, height: h * rows, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for (i, image) in images.enumerated() { sheet.draw(image, in: CGRect(x: (i % columns) * w, y: (rows - 1 - i / columns) * h, width: w, height: h)) }
    try Picture.save(sheet.makeImage()!, to: URL(fileURLWithPath: arguments[2]), type: "public.png", quality: 1)
case "stills":
    // The app shows these on its own backgrounds, and in the viewer until the model has loaded.
    let output = URL(fileURLWithPath: arguments[1])
    for team in teams where arguments.count == 2 && team.id != "ruler" || arguments.count > 2 && arguments[2...].contains(team.id) {
        try autoreleasepool {
            guard let file = F1CarFile(packed: try Data(contentsOf: output.appendingPathComponent("Formula1Car-\(team.id).f1car"))) else { fatalError("cannot read \(team.id)") }
            let stage = F1CarModel.stage(file) { readImage(output.appendingPathComponent($0)) }
            stage.scene.background.contents = NSColor.clear
            let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
            renderer.scene = stage.scene; renderer.pointOfView = stage.camera
            let image = renderer.snapshot(atTime: 0, with: CGSize(width: 1536 * 2, height: 800 * 2), antialiasingMode: .multisampling4X).cgImage(forProposedRect: nil, context: nil, hints: nil)!
            let c = CGContext(data: nil, width: 1536, height: 800, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.interpolationQuality = .high
            c.draw(image, in: CGRect(x: 0, y: 0, width: 1536, height: 800))
            try Picture.save(c.makeImage()!, to: output.appendingPathComponent("Formula1CarStill-\(team.id).heic"), type: "public.heic", quality: 0.86)
        }
    }
case "marks":
    // A sheet with every logo, to check them.
    let marks = AlpineMarks.all + HaasMarks.all + WilliamsMarks.all, columns = 6, w = 400, h = 170, rows = (marks.count + columns - 1) / columns
    let sheet = CGContext(data: nil, width: w * columns, height: h * rows, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    sheet.interpolationQuality = .high
    sheet.setFillColor(CGColor(red: 0.45, green: 0.55, blue: 0.5, alpha: 1)); sheet.fill(CGRect(x: 0, y: 0, width: w * columns, height: h * rows))
    for (i, (name, mark)) in marks.enumerated() {
        let x = (i % columns) * w, y = (rows - 1 - i / columns) * h, k = min(Float(w - 20) / Float(mark.width), Float(h - 34) / Float(mark.height))
        sheet.draw(mark.picture(V3(1, 1, 1)), in: CGRect(x: CGFloat(x + 10), y: CGFloat(y + 24), width: CGFloat(Float(mark.width) * k), height: CGFloat(Float(mark.height) * k)))
        sheet.draw(Mark("\(name) \(mark.width)x\(mark.height)", font: "Helvetica").picture(V3(0, 0, 0)), in: CGRect(x: x + 10, y: y + 4, width: 150, height: 14))
    }
    try Picture.save(sheet.makeImage()!, to: URL(fileURLWithPath: arguments[1]), type: "public.png", quality: 1)
default: print("usage: carpacker pack|stills|render ..."); exit(2)
}
