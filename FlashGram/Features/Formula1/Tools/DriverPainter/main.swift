import AppKit

// DriverPainter: draws the 22 drivers' figures of 2026. See README.md.
//   painter <folder with the figures' PNG pictures> <folder for the drivers> [driver ids]
let arguments = CommandLine.arguments
guard arguments.count >= 3 else { print("painter <pictures> <out> [ids]"); exit(2) }
let pictures = URL(fileURLWithPath: arguments[1]), folder = arguments[2], only = Set(arguments.dropFirst(3))
let sky = URL(fileURLWithPath: folder + "/sky-\(getpid()).hdr")
HelmetStudio.writeSky(to: sky)
defer { try? FileManager.default.removeItem(at: sky) }
var studios = [Shell.Maker: HelmetStudio]()
let reference = Tailor.picture("Cadillac", from: pictures)
var bolts = [Stance: Pixels]()
for driver in Grid.drivers where only.isEmpty || only.contains(driver.id) {
    let picture: Pixels
    if let own = driver.original { picture = Tailor.picture(own, from: pictures) } else {
        if bolts[driver.stance] == nil { bolts[driver.stance] = Tailor.plain(driver.stance, from: pictures) }
        picture = Tailor.dye(bolts[driver.stance]!, driver.stance, driver.cloth!)
    }
    let figure = Figure(picture, named: driver.original ?? driver.stance.rawValue, pose: driver.stance.pose, mirrored: driver.mirrored, like: driver.stance == .touch ? reference : nil)
    let stamps = Grid.stamps(driver).map { driver.mirrored ? $0.mirrored(in: Float(figure.w) / Figure.k) : $0 }
    let lid = Lids.lid(driver.id)
    if studios[lid.maker] == nil { studios[lid.maker] = HelmetStudio(sky: sky, maker: lid.maker) }
    let result = figure.compose(stamps: stamps, studio: studios[lid.maker]!, lid: lid, yaw: driver.mirrored ? -driver.yaw : driver.yaw, pitch: driver.pitch)
    save(result.cg, folder + "/\(driver.id).png")
    print(driver.id)
}
