import CoreGraphics
import Foundation
import GGFormula1Core
import SceneKit
import simd
#if canImport(UIKit)
import UIKit
#endif

/// A circuit as a scale model: the road on its real heights, kerbs, run-off, stands, pits, and what
/// stands around the track. Everything but the line itself is drawn here, so a circuit costs 10 KB.
enum F1TrackModel {
    /// What surrounds a circuit.
    struct Surroundings {
        enum Ground { case grass, dry, desert, city }
        var ground = Ground.grass
        var isNight = false
        var trees = 0.0
        var buildings = 0.0
        var height = 18.0

        static func of(_ id: String) -> Surroundings {
            switch id {
            case "au-1953": return Self(trees: 0.8, buildings: 0.1)
            case "cn-2004": return Self(trees: 0.3)
            case "jp-1962": return Self(trees: 1.1)
            case "us-2022": return Self(ground: .dry, trees: 0.35, buildings: 0.3, height: 14)
            case "ca-1978": return Self(trees: 1.2)
            case "mc-1929": return Self(ground: .city, trees: 0.15, buildings: 1.5, height: 26)
            case "es-1991", "it-1953": return Self(ground: .dry, trees: 0.7)
            case "at-1969": return Self(trees: 1.0)
            case "gb-1948": return Self(trees: 0.25)
            case "be-1925": return Self(trees: 1.9)
            case "hu-1986": return Self(ground: .dry, trees: 0.8)
            case "nl-1948": return Self(ground: .dry, trees: 0.1)
            case "it-1922": return Self(trees: 1.9)
            case "es-2026": return Self(ground: .dry, trees: 0.25, buildings: 0.6, height: 24)
            case "az-2016": return Self(ground: .city, trees: 0.2, buildings: 1.2, height: 30)
            case "sg-2008": return Self(ground: .city, isNight: true, trees: 0.3, buildings: 1.1, height: 62)
            case "us-2012": return Self(ground: .dry, trees: 0.4)
            case "mx-1962": return Self(trees: 0.5, buildings: 0.35, height: 14)
            case "br-1940": return Self(trees: 0.4, buildings: 0.4, height: 16)
            case "us-2023": return Self(ground: .city, isNight: true, buildings: 1.1, height: 58)
            case "qa-2004", "bh-2002": return Self(ground: .desert, isNight: true)
            case "sa-2021": return Self(ground: .city, isNight: true, trees: 0.2, buildings: 0.7, height: 22)
            case "ae-2009": return Self(ground: .desert, isNight: true, trees: 0.2, buildings: 0.45, height: 24)
            case "my-1999": return Self(trees: 1.2)
            default: return Self(trees: 0.5)
            }
        }
    }

    /// Places metres of the timing service in the scene: one unit is a hundred metres.
    struct Frame {
        let centre: SIMD2<Double>, turn: SIMD2<Double>, floor: Double, half: SIMD2<Double>
        static let scale = 0.01
        /// Heights are drawn larger than they are: at a kilometre's distance real ones look flat.
        let relief: Double

        init(_ line: F1TrackLine) {
            let angle = -line.bearing
            self.turn = SIMD2(cos(angle), sin(angle))
            var low = SIMD2(repeating: Double.infinity), high = SIMD2(repeating: -Double.infinity), floor = Double.infinity, top = -Double.infinity
            for point in line.points + line.pit {
                let p = SIMD2(point.x * self.turn.x - point.y * self.turn.y, point.x * self.turn.y + point.y * self.turn.x)
                low = simd_min(low, p)
                high = simd_max(high, p)
                floor = min(floor, point.z)
                top = max(top, point.z)
            }
            self.centre = (low + high) / 2
            self.half = (high - low) / 2 + 150
            self.floor = floor
            self.relief = top - floor > 60 ? 1.5 : 2
        }

        /// East and north to the model's own axes, in metres from its middle.
        func plan(_ x: Double, _ y: Double) -> SIMD2<Double> {
            return SIMD2(x * self.turn.x - y * self.turn.y, x * self.turn.y + y * self.turn.x) - self.centre
        }

        func height(_ z: Double) -> Double { return (z - self.floor) * self.relief }

        func scene(_ point: F1TrackLine.Point, lift: Double = 0) -> SIMD3<Float> {
            let p = self.plan(point.x, point.y)
            return Self.scene(p, self.height(point.z) + lift)
        }

        static func scene(_ plan: SIMD2<Double>, _ height: Double) -> SIMD3<Float> {
            return SIMD3(Float(plan.x * scale), Float(height * scale), Float(-plan.y * scale))
        }
    }

    struct Model {
        let scene: SCNScene
        let frame: Frame
        /// Half the size of the base, in scene units.
        let half: SIMD2<Float>
        /// How high the ground is at a place of the model, in metres.
        let height: (SIMD2<Double>) -> Double
    }

    /// Half the road's width in metres. A little wider than real roads, which vanish from a distance.
    static let road = 8.0

    // MARK: Building

    /// Takes a few tenths of a second: call it off the main thread.
    static func build(_ line: F1TrackLine, tint: UInt32, road: Double = F1TrackModel.road, detail: Int = 2048) -> Model {
        let frame = Frame(line), around = Surroundings.of(line.id)
        let path = Ribbon(line.path(step: 5).map { (frame.plan($0.x, $0.y), frame.height($0.z)) }, closed: true)
        let pit = line.pit.count > 6 ? Ribbon(line.pit.map { (frame.plan($0.x, $0.y), frame.height($0.z)) }, closed: false) : nil
        let near = Near(path.points)
        let land = Land(frame: frame, path: path, pit: pit)
        var random = Random(seed: line.id.utf8.reduce(17) { $0 &* 31 &+ UInt64($1) })
        let props = Props(path: path, pit: pit, near: near, land: land, frame: frame, around: around, road: road, tint: tint, random: &random)

        let scene = SCNScene()
        scene.lightingEnvironment.contents = Self.sky(isNight: around.isNight)
        scene.lightingEnvironment.intensity = around.isNight ? 0.55 : 1.0
        let root = SCNNode()
        root.name = "Track"
        scene.rootNode.addChildNode(root)
        func add(_ mesh: Mesh, _ material: SCNMaterial, name: String) {
            guard !mesh.indices.isEmpty else { return }
            let node = SCNNode(geometry: mesh.geometry())
            node.geometry?.firstMaterial = material
            node.name = name
            root.addChildNode(node)
        }
        let picture = Self.ground(frame: frame, path: path, pit: pit, props: props, around: around, road: road, side: detail)
        add(land.top(), Self.material(picture, roughness: 0.96), name: "Ground")
        add(land.sides(), Self.material(Self.color(0x15181e), roughness: 0.5, clearCoat: 0.5), name: "Base")
        add(land.rim(), Self.material(Self.color(tint), glow: 1), name: "Rim")
        add(Self.ribbon(path, half: road, lift: 0.55, skirt: 5), Self.asphalt(isNight: around.isNight), name: "Road")
        if let pit { add(Self.ribbon(pit, half: 4.5, lift: 0.4, skirt: 3), Self.asphalt(isNight: around.isNight, isPit: true), name: "Pit") }
        add(Self.kerbs(path, road: road), Self.material(Self.color(0xffffff), roughness: 0.5), name: "Kerbs")
        add(Self.startLine(path, road: road), Self.material(Self.chequer(), roughness: 0.6, glow: 0.2), name: "Start")
        add(props.trees, Self.material(Self.color(0xffffff), roughness: 1), name: "Trees")
        add(props.solids, Self.material(Self.color(0xffffff), roughness: 0.7), name: "Solids")
        add(props.crowd, Self.material(Self.crowd(), roughness: 0.9, glow: around.isNight ? 0.25 : 0), name: "Crowd")
        add(props.towers, Self.material(Self.windows(isNight: around.isNight), roughness: 0.45, glow: around.isNight ? 0.9 : 0), name: "Towers")
        add(props.lamps, Self.material(Self.color(0xfff1d0), glow: 1), name: "Lamps")
        Self.addLights(to: scene, isNight: around.isNight)
        return Model(scene: scene, frame: frame, half: SIMD2(Float(frame.half.x * Frame.scale), Float(frame.half.y * Frame.scale)), height: { land.height(at: $0) })
    }

    // MARK: Shapes

    struct Mesh {
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], colors: [SIMD3<Float>] = [], coordinates: [SIMD2<Float>] = [], indices: [UInt32] = []

        mutating func add(_ position: SIMD3<Float>, _ normal: SIMD3<Float>, _ coordinate: SIMD2<Float> = .zero, _ color: SIMD3<Float> = SIMD3(repeating: 1)) {
            self.positions.append(position)
            self.normals.append(normal)
            self.coordinates.append(coordinate)
            self.colors.append(color)
        }

        /// Four corners in order around the face, seen from its front.
        mutating func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, color: SIMD3<Float> = SIMD3(repeating: 1), across: Float = 1, up: Float = 1) {
            let cross = simd_cross(b - a, d - a), size = simd_length(cross), normal = size > 0 ? cross / size : SIMD3(0, 1, 0), first = UInt32(self.positions.count)
            self.add(a, normal, SIMD2(0, up), color)
            self.add(b, normal, SIMD2(across, up), color)
            self.add(c, normal, SIMD2(across, 0), color)
            self.add(d, normal, SIMD2(0, 0), color)
            self.indices += [first, first + 1, first + 2, first, first + 2, first + 3]
        }

        /// A box standing on `height`, turned so that `along` is its long side.
        mutating func box(_ centre: SIMD2<Double>, along: SIMD2<Double>, _ length: Double, _ depth: Double, from height: Double, to top: Double, color: SIMD3<Float>, roof: SIMD3<Float>? = nil, window: Double? = nil) {
            let u = along * length / 2, v = SIMD2(-along.y, along.x) * depth / 2
            let corners = [centre - u - v, centre + u - v, centre + u + v, centre - u + v]
            for index in 0 ..< 4 {
                let a = corners[index], b = corners[(index + 1) % 4], wide = simd_distance(a, b)
                self.quad(Frame.scene(a, height), Frame.scene(b, height), Frame.scene(b, top), Frame.scene(a, top), color: color,
                          across: window.map { Float(wide / $0) } ?? 1, up: window.map { Float((top - height) / $0) } ?? 1)
            }
            // A roof shows no windows: its coordinates stay on the dark frame between them.
            self.quad(Frame.scene(corners[0], top), Frame.scene(corners[1], top), Frame.scene(corners[2], top), Frame.scene(corners[3], top), color: roof ?? color,
                      across: window == nil ? 1 : 0, up: window == nil ? 1 : 0)
        }

        func geometry() -> SCNGeometry {
            func source<T>(_ values: [T], _ semantic: SCNGeometrySource.Semantic, _ parts: Int) -> SCNGeometrySource {
                let data = values.withUnsafeBytes { Data($0) }
                return SCNGeometrySource(data: data, semantic: semantic, vectorCount: values.count, usesFloatComponents: true, componentsPerVector: parts, bytesPerComponent: 4, dataOffset: 0, dataStride: MemoryLayout<T>.stride)
            }
            let element = SCNGeometryElement(data: self.indices.withUnsafeBytes { Data($0) }, primitiveType: .triangles, primitiveCount: self.indices.count / 3, bytesPerIndex: 4)
            return SCNGeometry(sources: [source(self.positions, .vertex, 3), source(self.normals, .normal, 3), source(self.colors, .color, 3), source(self.coordinates, .texcoord, 2)], elements: [element])
        }
    }

    /// A line on the ground with its direction, its height and how hard it turns.
    struct Ribbon {
        struct Point { var at: SIMD2<Double>, height: Double, side: SIMD2<Double>, distance: Double, bend: Double }
        private(set) var points: [Point] = []
        let closed: Bool
        let length: Double

        init(_ source: [(SIMD2<Double>, Double)], closed: Bool) {
            let n = source.count
            var total = 0.0
            self.closed = closed
            func at(_ index: Int) -> SIMD2<Double> { return closed ? source[(index + n) % n].0 : source[min(n - 1, max(0, index))].0 }
            for index in 0 ..< n {
                let ahead = at(index + 1) - at(index - 1), size = max(1e-6, simd_length(ahead)), forward = ahead / size
                self.points.append(Point(at: source[index].0, height: source[index].1, side: SIMD2(-forward.y, forward.x), distance: total, bend: 0))
                if index + 1 < n || closed { total += simd_distance(source[index].0, at(index + 1)) }
            }
            self.length = total
            // Turning per metre over about thirty metres. Positive to the left.
            let reach = max(1, Int(15 / max(1, total / Double(n))))
            for index in 0 ..< n {
                let a = at(index) - at(index - reach), b = at(index + reach) - at(index), long = max(1e-6, (simd_length(a) + simd_length(b)) / 2)
                self.points[index].bend = atan2(a.x * b.y - a.y * b.x, simd_dot(a, b)) / long
            }
        }

        /// A point `offset` metres to the left of the line.
        func offset(_ index: Int, _ offset: Double) -> SIMD2<Double> {
            let point = self.points[index]
            return point.at + point.side * offset
        }
    }

    private static func ribbon(_ ribbon: Ribbon, half: Double, lift: Double, skirt: Double) -> Mesh {
        var mesh = Mesh()
        let n = ribbon.points.count, rows = ribbon.closed ? n + 1 : n
        for row in 0 ..< rows {
            let index = row % n, point = ribbon.points[index], v = Float((row == n ? ribbon.length : point.distance) / 24)
            let side = SIMD3<Float>(Float(point.side.x), 0, Float(-point.side.y))
            let left = ribbon.offset(index, half), right = ribbon.offset(index, -half)
            mesh.add(Frame.scene(left, point.height + lift - skirt), side, SIMD2(0.01, v), SIMD3(repeating: 0.45))
            mesh.add(Frame.scene(left, point.height + lift), side, SIMD2(0.01, v), SIMD3(repeating: 0.8))
            mesh.add(Frame.scene(left, point.height + lift), SIMD3(0, 1, 0), SIMD2(0, v))
            mesh.add(Frame.scene(right, point.height + lift), SIMD3(0, 1, 0), SIMD2(1, v))
            mesh.add(Frame.scene(right, point.height + lift), -side, SIMD2(0.99, v), SIMD3(repeating: 0.8))
            mesh.add(Frame.scene(right, point.height + lift - skirt), -side, SIMD2(0.99, v), SIMD3(repeating: 0.45))
        }
        for row in 0 ..< rows - 1 {
            for strip in [0, 2, 4] {
                let a = UInt32(row * 6 + strip), b = a + 6
                mesh.indices += [a, a + 1, b + 1, a, b + 1, b]
            }
        }
        return mesh
    }

    /// Red and white, on both sides of every corner.
    private static func kerbs(_ path: Ribbon, road: Double) -> Mesh {
        var mesh = Mesh()
        let n = path.points.count, reach = 3
        let strong = path.points.indices.map { index in (-reach ... reach).contains { abs(path.points[(index + $0 + n) % n].bend) > 1 / 130.0 } }
        for index in 0 ..< n where strong[index] {
            let next = (index + 1) % n, color: SIMD3<Float> = index % 4 < 2 ? SIMD3(0.80, 0.055, 0.045) : SIMD3(0.93, 0.93, 0.92)
            for side in [1.0, -1.0] {
                let inner = road - 0.4, outer = road + 2.6
                let a = Frame.scene(path.offset(index, side * inner), path.points[index].height + 0.62), b = Frame.scene(path.offset(next, side * inner), path.points[next].height + 0.62)
                let c = Frame.scene(path.offset(next, side * outer), path.points[next].height + 0.85), d = Frame.scene(path.offset(index, side * outer), path.points[index].height + 0.85)
                if side > 0 { mesh.quad(a, b, c, d, color: color) } else { mesh.quad(d, c, b, a, color: color) }
                let e = c - SIMD3(0, 0.03, 0), f = d - SIMD3(0, 0.03, 0)
                if side > 0 { mesh.quad(d, c, e, f, color: color * 0.5) } else { mesh.quad(f, e, c, d, color: color * 0.5) }
            }
        }
        return mesh
    }

    private static func startLine(_ path: Ribbon, road: Double) -> Mesh {
        var mesh = Mesh()
        let point = path.points[0], along = SIMD2(point.side.y, -point.side.x) * 5
        let corners = [point.at - along + point.side * road, point.at - along - point.side * road, point.at + along - point.side * road, point.at + along + point.side * road]
        mesh.quad(Frame.scene(corners[0], point.height + 0.68), Frame.scene(corners[1], point.height + 0.68), Frame.scene(corners[2], point.height + 0.68), Frame.scene(corners[3], point.height + 0.68), across: 4, up: 2)
        return mesh
    }

    // MARK: The land

    /// The nearest point of the track, found through a coarse grid.
    struct Near {
        private let points: [Ribbon.Point], cell = 60.0
        private var cells: [SIMD2<Int32>: [Int]] = [:]

        init(_ points: [Ribbon.Point]) {
            self.points = points
            for (index, point) in points.enumerated() { self.cells[self.key(point.at), default: []].append(index) }
        }

        private func key(_ at: SIMD2<Double>) -> SIMD2<Int32> { return SIMD2(Int32((at.x / self.cell).rounded(.down)), Int32((at.y / self.cell).rounded(.down))) }

        /// Metres to the track, up to `limit`.
        func distance(_ at: SIMD2<Double>, limit: Double) -> Double {
            let middle = self.key(at), reach = Int32((limit / self.cell).rounded(.up))
            var best = limit * limit
            for x in middle.x - reach ... middle.x + reach {
                for y in middle.y - reach ... middle.y + reach {
                    for index in self.cells[SIMD2(x, y)] ?? [] { best = min(best, simd_distance_squared(self.points[index].at, at)) }
                }
            }
            return best.squareRoot()
        }
    }

    /// The ground: it follows the track's heights and stays under every road, also where one crosses another.
    struct Land {
        private let columns: Int, rows: Int, half: SIMD2<Double>
        private var heights: [Double] = []
        private let anchors: [(SIMD2<Double>, Double)], base: Double

        init(frame: Frame, path: Ribbon, pit: Ribbon?) {
            self.half = frame.half
            self.columns = max(48, min(200, Int(frame.half.x * 2 / 13)))
            self.rows = max(32, min(200, Int(frame.half.y * 2 / 13)))
            let step = max(1, Int(20 / max(1, path.length / Double(path.points.count))))
            self.anchors = stride(from: 0, to: path.points.count, by: step).map { (path.points[$0].at, path.points[$0].height) }
            self.base = -34
            var heights: [Double] = []
            heights.reserveCapacity((self.columns + 1) * (self.rows + 1))
            for row in 0 ... self.rows {
                for column in 0 ... self.columns { heights.append(Self.smooth(self.anchors, self.place(column, row))) }
            }
            // Vertices around a road never rise above it.
            var most = [Double](repeating: .infinity, count: heights.count)
            let limits = path.points.map { ($0.at, $0.height) } + (pit?.points.map { ($0.at, $0.height) } ?? [])
            let wide = max(self.half.x * 2 / Double(self.columns), self.half.y * 2 / Double(self.rows)) * 1.5 + F1TrackModel.road
            for (at, height) in limits {
                let across = Int(wide / (self.half.x * 2) * Double(self.columns)) + 2, down = Int(wide / (self.half.y * 2) * Double(self.rows)) + 2
                let column = Int((at.x / self.half.x + 1) / 2 * Double(self.columns)), row = Int((at.y / self.half.y + 1) / 2 * Double(self.rows))
                for r in max(0, row - down) ... min(self.rows, max(0, row + down)) {
                    for c in max(0, column - across) ... min(self.columns, max(0, column + across)) where simd_distance(self.place(c, r), at) < wide {
                        let index = r * (self.columns + 1) + c
                        most[index] = min(most[index], height - 0.5)
                    }
                }
            }
            for index in heights.indices { heights[index] = min(heights[index], most[index]) }
            // The steps this leaves between two roads on a slope become banks.
            let across = self.columns + 1
            for _ in 0 ..< 4 {
                let old = heights
                for row in 1 ..< self.rows {
                    for column in 1 ..< self.columns {
                        let i = row * across + column
                        let near = (old[i - 1] + old[i + 1] + old[i - across] + old[i + across]) / 4
                        heights[i] = min(most[i], old[i] * 0.35 + near * 0.65)
                    }
                }
            }
            self.heights = heights
        }

        private static func smooth(_ anchors: [(SIMD2<Double>, Double)], _ at: SIMD2<Double>) -> Double {
            var sum = 0.0, weight = 0.0
            for (place, height) in anchors {
                let d = simd_distance_squared(place, at) + 500, w = 1 / (d * d.squareRoot())
                sum += w * height
                weight += w
            }
            return sum / weight - 0.5
        }

        /// The base is a rectangle with softly rounded corners.
        private func place(_ column: Int, _ row: Int) -> SIMD2<Double> {
            let u = Double(column) / Double(self.columns) * 2 - 1, v = Double(row) / Double(self.rows) * 2 - 1, most = max(abs(u), abs(v))
            guard most > 0 else { return .zero }
            let round = most / pow(pow(abs(u), 14) + pow(abs(v), 14), 1.0 / 14)
            return SIMD2(u, v) * round * self.half
        }

        func height(at: SIMD2<Double>) -> Double { return Self.smooth(self.anchors, at) }

        private func vertex(_ column: Int, _ row: Int) -> SIMD3<Float> {
            return Frame.scene(self.place(column, row), self.heights[row * (self.columns + 1) + column])
        }

        func top() -> Mesh {
            var mesh = Mesh()
            for row in 0 ... self.rows {
                for column in 0 ... self.columns {
                    let place = self.place(column, row)
                    let dx = self.vertex(min(self.columns, column + 1), row) - self.vertex(max(0, column - 1), row), dy = self.vertex(column, min(self.rows, row + 1)) - self.vertex(column, max(0, row - 1))
                    let normal = simd_normalize(simd_cross(dx, dy))
                    mesh.add(self.vertex(column, row), normal, SIMD2(Float(place.x / self.half.x + 1) / 2, 1 - Float(place.y / self.half.y + 1) / 2))
                }
            }
            for row in 0 ..< self.rows {
                for column in 0 ..< self.columns {
                    let a = UInt32(row * (self.columns + 1) + column), b = a + UInt32(self.columns + 1)
                    mesh.indices += [a, a + 1, b + 1, a, b + 1, b]
                }
            }
            return mesh
        }

        private var border: [(Int, Int)] {
            return (0 ..< self.columns).map { ($0, 0) } + (0 ..< self.rows).map { (self.columns, $0) }
                + (0 ..< self.columns).map { (self.columns - $0, self.rows) } + (0 ..< self.rows).map { (0, self.rows - $0) }
        }

        private func wall(from top: Double?, to bottom: Double, out: Float = 1) -> Mesh {
            var mesh = Mesh()
            let border = self.border
            for index in border.indices {
                let a = border[index], b = border[(index + 1) % border.count]
                var c = self.vertex(a.0, a.1), d = self.vertex(b.0, b.1)
                if let top { c.y = Float(top * Frame.scale); d.y = c.y }
                var e = c, f = d
                e.y = Float(bottom * Frame.scale)
                f.y = e.y
                let grow = SIMD3(out, 1, out)
                mesh.quad(e * grow, f * grow, d * grow, c * grow)
            }
            return mesh
        }

        func sides() -> Mesh { return self.wall(from: nil, to: self.base) }
        /// A line of light around the foot of the base.
        func rim() -> Mesh { return self.wall(from: self.base + 5, to: self.base, out: 1.002) }
    }

    struct Random {
        private var state: UInt64
        init(seed: UInt64) { self.state = seed | 1 }
        mutating func next() -> Double {
            self.state = self.state &* 6364136223846793005 &+ 1442695040888963407
            return Double((self.state >> 33) & 0xffffff) / Double(0x1000000)
        }
        mutating func callAsFunction(_ range: ClosedRange<Double>) -> Double { return range.lowerBound + (range.upperBound - range.lowerBound) * self.next() }
    }

    /// Stands, pits, trees, buildings and lamps, and the shadows they throw.
    struct Props {
        var trees = Mesh(), solids = Mesh(), crowd = Mesh(), towers = Mesh(), lamps = Mesh()
        /// Outlines on the ground and how tall they are, for the shadows.
        private(set) var footprints: [([SIMD2<Double>], Double)] = []
        private(set) var treeSpots: [(SIMD2<Double>, Double)] = []
        private(set) var lampSpots: [SIMD2<Double>] = []
        /// The side of the track with the pits: 1 is the left.
        private(set) var pitSide = 1.0

        init(path: Ribbon, pit: Ribbon?, near: Near, land: Land, frame: Frame, around: Surroundings, road: Double, tint: UInt32, random: inout Random) {
            let n = path.points.count, step = path.length / Double(n)
            if let pit {
                let middle = pit.points[pit.points.count / 2].at
                let closest = path.points.min { simd_distance_squared($0.at, middle) < simd_distance_squared($1.at, middle) }
                if let closest { self.pitSide = simd_dot(middle - closest.at, closest.side) >= 0 ? 1 : -1 }
            }
            let accent = F1TrackModel.vector(tint)
            var taken: [(SIMD2<Double>, Double)] = []

            // The pit building runs along the straight part of the pit lane, on its far side.
            if let pit {
                let straight = pit.points.indices.filter { abs(pit.points[$0].bend) < 1 / 400.0 && $0 > 3 && $0 < pit.points.count - 4 }
                if let first = straight.first, let last = straight.last, last - first > 8 {
                    let trim = (last - first) / 6
                    for index in stride(from: first + trim, to: last - trim, by: 3) {
                        let a = pit.points[index], b = pit.points[min(index + 3, pit.points.count - 1)], forward = simd_normalize(b.at - a.at), long = simd_distance(a.at, b.at)
                        var side = SIMD2(-forward.y, forward.x)
                        let far = near.distance(a.at + side * 22, limit: 90) > near.distance(a.at - side * 22, limit: 90)
                        side = far ? side : -side
                        let centre = (a.at + b.at) / 2 + side * 17, height = min(a.height, b.height)
                        guard near.distance(centre, limit: 60) > road + 12 else { continue }
                        self.solids.box(centre, along: forward, long + 0.3, 17, from: height - 3, to: height + 10, color: SIMD3(0.80, 0.82, 0.85), roof: SIMD3(0.62, 0.65, 0.70))
                        self.solids.box(centre - side * 3, along: forward, long + 0.3, 13, from: height + 10, to: height + 11.6, color: accent, roof: SIMD3(0.90, 0.91, 0.93))
                        self.footprints.append((Self.corners(centre, forward, long, 17), 11))
                        taken.append((centre, 22))
                    }
                }
            }

            // Stands: along the start straight, and outside the slowest corners.
            func stand(_ index: Int, _ side: Double, count: Int, gap: Double) {
                for part in 0 ..< count {
                    let i = (index + part * 8 + n) % n, j = (i + 8) % n
                    let a = path.offset(i, side * gap), b = path.offset(j, side * gap), along = b - a, long = simd_length(along)
                    guard long > 20, long < 60 else { continue }
                    let forward = along / long, out = SIMD2(-forward.y, forward.x) * side, height = min(path.points[i].height, path.points[j].height), deep = 19.0, tall = 14.0
                    let back = (a + b) / 2 + out * deep
                    guard near.distance(back, limit: 60) > gap, near.distance((a + b) / 2 + out * 4, limit: 60) > gap - 3, !taken.contains(where: { simd_distance($0.0, back) < $0.1 }) else { continue }
                    let p = Frame.scene(a, height + 1.5), q = Frame.scene(b, height + 1.5), r = Frame.scene(b + out * deep, height + tall), s = Frame.scene(a + out * deep, height + tall)
                    let across = Float(long / 30)
                    if side > 0 { self.crowd.quad(p, q, r, s, across: across) } else { self.crowd.quad(q, p, s, r, across: across) }
                    let gray = SIMD3<Float>(0.52, 0.55, 0.60)
                    self.solids.box((a + b) / 2 + out * (deep + 0.6), along: forward, long, 1.2, from: height - 4, to: height + tall + 6, color: gray)
                    self.solids.box((a + b) / 2 + out * (deep - 5), along: forward, long, 13, from: height + tall + 5, to: height + tall + 6, color: SIMD3(0.88, 0.90, 0.93), roof: SIMD3(0.86, 0.88, 0.92))
                    self.footprints.append((Self.corners((a + b) / 2 + out * deep / 2, forward, long, deep), tall))
                    taken.append((back, 26))
                }
            }
            stand(-Int(170 / step), -self.pitSide, count: Int(340 / (step * 8)), gap: road + 15)
            var corners: [Int] = []
            for index in path.points.indices.sorted(by: { abs(path.points[$0].bend) > abs(path.points[$1].bend) }) where corners.count < 7 {
                if corners.allSatisfy({ min(abs($0 - index), n - abs($0 - index)) > Int(230 / step) }) { corners.append(index) }
            }
            for index in corners { stand(index - 8, path.points[index].bend > 0 ? -1 : 1, count: 2, gap: road + 30) }

            // The gantry over the start line.
            let start = path.points[0], beam = start.side, high = start.height
            for side in [1.0, -1.0] { self.solids.box(start.at + start.side * side * (road + 3), along: beam, 1.6, 1.6, from: high - 2, to: high + 13, color: SIMD3(0.16, 0.17, 0.20)) }
            self.solids.box(start.at, along: beam, road * 2 + 8, 2.4, from: high + 10, to: high + 14, color: accent)

            let half = frame.half - 14
            func inside(_ at: SIMD2<Double>) -> Bool { return pow(abs(at.x) / half.x, 10) + pow(abs(at.y) / half.y, 10) < 1 }

            // Blocks of houses on a street grid.
            if around.buildings > 0 {
                let block = 46.0
                for column in Int(-half.x / block) ... Int(half.x / block) {
                    for row in Int(-half.y / block) ... Int(half.y / block) {
                        let at = SIMD2(Double(column) * block + random(-5 ... 5), Double(row) * block + random(-5 ... 5)), long = random(20 ... 36), deep = random(20 ... 36), chance = random.next(), rise = random.next(), shade = Float(random(0.78 ... 1.05)), warm = Float(random(-0.05 ... 0.05))
                        guard chance < around.buildings * 0.52, inside(at) else { continue }
                        let reach = hypot(long, deep) / 2, free = near.distance(at, limit: 220)
                        guard free > reach + road + 9, !taken.contains(where: { simd_distance($0.0, at) < $0.1 + reach }) else { continue }
                        // Towers stand back from the track, so they do not hide it.
                        let height = 7 + around.height * pow(rise, 2.4) * 2 * min(1, max(0.04, (free - 25) / 190)), ground = land.height(at: at)
                        self.towers.box(at, along: SIMD2(1, 0), long, deep, from: ground - 6, to: ground + height, color: SIMD3(0.80 + warm, 0.80, 0.82 - warm) * shade, roof: SIMD3(0.70, 0.71, 0.74) * shade, window: 30)
                        self.footprints.append((Self.corners(at, SIMD2(1, 0), long, deep), height))
                        taken.append((at, reach))
                    }
                }
            }

            // Woods grow in groups: where a slow noise is high.
            if around.trees > 0 {
                let wood = (0 ..< 26).map { _ in (SIMD2(random(-half.x ... half.x), random(-half.y ... half.y)), random(60 ... 210)) }
                let tries = Int(half.x * half.y * 4 / 900 * min(2, around.trees))
                for _ in 0 ..< tries where self.treeSpots.count < 2600 {
                    let at = SIMD2(random(-half.x ... half.x), random(-half.y ... half.y)), size = random(1.0 ... 1.9), tone = Float(random(0.75 ... 1.2)), chance = random.next()
                    let dense = wood.reduce(0.0) { max($0, 1 - simd_distance($1.0, at) / $1.1) }
                    guard inside(at), chance < 0.05 + dense * 1.5, near.distance(at, limit: 60) > road + 26, !taken.contains(where: { simd_distance($0.0, at) < $0.1 + 4 }) else { continue }
                    self.tree(at, land.height(at: at), size, tone, isNight: around.isNight)
                    self.treeSpots.append((at, size * 6))
                }
            }

            if around.isNight {
                let gap = max(1, Int(75 / step))
                for index in stride(from: 0, to: n, by: gap) {
                    let side: Double = (index / gap) % 2 == 0 ? 1 : -1, at = path.offset(index, side * (road + 9)), height = path.points[index].height
                    guard near.distance(at, limit: 40) > road + 5 else { continue }
                    self.lampSpots.append(path.points[index].at)
                    self.solids.box(at, along: SIMD2(1, 0), 0.8, 0.8, from: height - 2, to: height + 17, color: SIMD3(0.25, 0.26, 0.30))
                    self.lamps.box(at, along: SIMD2(1, 0), 4, 4, from: height + 16, to: height + 18, color: SIMD3(repeating: 1))
                }
            }
        }

        private static func corners(_ centre: SIMD2<Double>, _ along: SIMD2<Double>, _ length: Double, _ depth: Double) -> [SIMD2<Double>] {
            let u = along * length / 2, v = SIMD2(-along.y, along.x) * depth / 2
            return [centre - u - v, centre + u - v, centre + u + v, centre - u + v]
        }

        /// Two leafy cones, six sides each.
        private mutating func tree(_ at: SIMD2<Double>, _ ground: Double, _ size: Double, _ tone: Float, isNight: Bool) {
            let green = (isNight ? SIMD3<Float>(0.06, 0.10, 0.055) : SIMD3<Float>(0.15, 0.27, 0.085)) * tone
            for (low, high, wide) in [(1.0, 11.0, 6.0), (6.5, 16.0, 4.3)] {
                let first = UInt32(self.trees.positions.count), top = Frame.scene(at, ground + high * size)
                for side in 0 ..< 6 {
                    let angle = Double(side) * .pi / 3 + size * 9, out = SIMD2(cos(angle), sin(angle))
                    self.trees.add(Frame.scene(at + out * wide * size, ground + low * size), simd_normalize(SIMD3(Float(out.x), 0.55, Float(-out.y))), .zero, green * 0.72)
                    self.trees.add(top, simd_normalize(SIMD3(Float(out.x), 1.1, Float(-out.y))), .zero, green * 1.45)
                }
                for side in 0 ..< UInt32(6) { self.trees.indices += [first + side * 2, first + (side * 2 + 2) % 12, first + side * 2 + 1] }
            }
        }
    }
}
