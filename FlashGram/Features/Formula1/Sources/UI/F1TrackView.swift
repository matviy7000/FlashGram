import GGCore
import GGFormula1Core
import SceneKit
import SwiftUI
import UIKit

/// A car on the map.
struct F1MapCar: Equatable {
    let number: Int, code: String, color: UInt32
    /// The place in the race: when labels crowd, the ones in front keep theirs.
    var rank: Int
}

/// A circuit as a scale model, with the cars on it. The camera moves on the rendering thread, so it stays
/// smooth while the rest of the screen works.
struct F1TrackView: UIViewRepresentable {
    let line: F1TrackLine
    let tint: UInt32
    var positions: F1CarPositions?
    var cars: [F1MapCar] = []
    /// A car to stay with.
    var followed: Int?
    var isFlat = false
    /// Off inside a scrolling page.
    var isInteractive = true
    /// Grows with every request to show the whole circuit again.
    var overview = 0
    /// What the controls cover: the circuit is centred in the rest.
    var insets = EdgeInsets()
    var ready: () -> Void = {}
    var picked: (Int?) -> Void = { _ in }

    func makeUIView(context: Context) -> F1TrackSceneView { return F1TrackSceneView(isInteractive: self.isInteractive) }

    func updateUIView(_ view: F1TrackSceneView, context: Context) {
        view.ready = self.ready
        view.picked = self.picked
        view.show(self.line, tint: self.tint, positions: self.positions)
        view.update(cars: self.cars, followed: self.followed, isFlat: self.isFlat, overview: self.overview,
                    insets: UIEdgeInsets(top: self.insets.top, left: self.insets.leading, bottom: self.insets.bottom, right: self.insets.trailing))
    }

    static func dismantleUIView(_ view: F1TrackSceneView, coordinator: ()) { view.stop() }
}

final class F1TrackSceneView: UIView, SCNSceneRendererDelegate, UIGestureRecognizerDelegate {
    var ready: () -> Void = {}
    var picked: (Int?) -> Void = { _ in }

    /// Where the camera looks and from where: metres on the model's own axes, radians, scene units.
    private struct Camera {
        var target = SIMD2<Double>.zero, height = 0.0
        var distance = 20.0, azimuth = 0.0, elevation = 0.75
    }

    /// Everything the rendering thread reads. Changed only under the lock.
    private struct State {
        var wanted = Camera(), shown = Camera()
        var followed: Int?
        var size = CGSize(width: 1, height: 1), insets = UIEdgeInsets.zero
        var needsJump = true
        /// Comes closer to the followed car as soon as its place is known.
        var needsApproach = false
        var cars: [F1MapCar] = []
        var positions: F1CarPositions?
        var spots: [Int: CGPoint] = [:]
        var last = 0.0
    }

    private let scene = SCNView(frame: .zero)
    private let cameraNode = SCNNode()
    private let lock = NSLock()
    private var state = State()
    private var model: F1TrackModel.Model?
    private var line: F1TrackLine?
    private var nodes: [Int: CarNode] = [:]
    private var ticket = 0
    private var isFlat = false
    private var overview = 0
    private let isInteractive: Bool
    private var isGone = false

    private static let queue = DispatchQueue(label: "org.flashgram.formula1.track", qos: .userInitiated)
    private static let fieldOfView = 34.0

    init(isInteractive: Bool) {
        self.isInteractive = isInteractive
        super.init(frame: .zero)
        self.clipsToBounds = true
        self.scene.isOpaque = false
        self.scene.backgroundColor = .clear
        self.scene.antialiasingMode = .multisampling4X
        self.scene.autoenablesDefaultLighting = false
        self.scene.preferredFramesPerSecond = 60
        self.scene.delegate = self
        self.scene.alpha = 0
        self.scene.isUserInteractionEnabled = false
        self.addSubview(self.scene)
        self.isUserInteractionEnabled = isInteractive
        if isInteractive { self.addGestures() }
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.scene.frame = self.bounds
        self.lock.lock()
        let changed = self.state.size != self.bounds.size
        self.state.size = self.bounds.size
        self.lock.unlock()
        if changed, self.model != nil { self.showAll(jump: true) }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        self.updatePlaying()
    }

    func stop() {
        self.isGone = true
        self.ticket += 1
        self.scene.delegate = nil
        self.scene.isPlaying = false
        self.scene.rendersContinuously = false
        self.scene.scene = nil
    }

    /// The model stands still without cars: then it is drawn only when the camera moves.
    private func updatePlaying() {
        let isPlaying = self.window != nil && self.model != nil && !self.isGone
        self.scene.isPlaying = isPlaying
        self.scene.rendersContinuously = isPlaying
    }

    // MARK: What to show

    func show(_ line: F1TrackLine, tint: UInt32, positions: F1CarPositions?) {
        self.lock.lock()
        self.state.positions = positions
        self.lock.unlock()
        guard self.line?.id != line.id || self.line?.length != line.length else { return }
        self.line = line
        self.ticket += 1
        let ticket = self.ticket, detail = F1CarLibrary.isRoomy && self.isInteractive ? 3072 : 2048
        Self.queue.async { [weak self] in
            let model = F1TrackModel.build(line, tint: tint, detail: detail)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.ticket == ticket else { return }
                // The textures go to the GPU before the first frame.
                self.scene.prepare([model.scene]) { [weak self] _ in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.ticket == ticket else { return }
                        self.start(model)
                    }
                }
            }
        }
    }

    private func start(_ model: F1TrackModel.Model) {
        self.cameraNode.removeFromParentNode()
        let camera = SCNCamera()
        camera.fieldOfView = CGFloat(Self.fieldOfView)
        camera.projectionDirection = .vertical
        camera.zNear = 0.05
        camera.zFar = 150
        self.cameraNode.camera = camera
        model.scene.rootNode.addChildNode(self.cameraNode)
        self.lock.lock()
        self.nodes = [:]
        self.model = model
        let cars = self.state.cars
        self.state.cars = []
        self.lock.unlock()
        self.setCars(cars)
        self.showAll(jump: true)
        self.scene.scene = model.scene
        self.scene.pointOfView = self.cameraNode
        self.updatePlaying()
        UIView.animate(withDuration: 0.35) { self.scene.alpha = 1 }
        self.ready()
    }

    func update(cars: [F1MapCar], followed: Int?, isFlat: Bool, overview: Int, insets: UIEdgeInsets) {
        self.lock.lock()
        let isNew = self.state.followed != followed, moved = self.state.insets != insets
        self.state.insets = insets
        self.state.followed = followed
        if isNew { self.state.needsApproach = followed != nil }
        self.lock.unlock()
        self.setCars(cars)
        if self.isFlat != isFlat {
            self.isFlat = isFlat
            self.lock.lock()
            self.state.wanted.elevation = isFlat ? .pi / 2 - 0.001 : 0.75
            if isFlat { self.state.wanted.azimuth = 0 }
            self.lock.unlock()
        }
        if self.overview != overview {
            self.overview = overview
            self.showAll(jump: false)
        } else if moved, self.model != nil {
            self.showAll(jump: true)
        }
    }

    private func setCars(_ cars: [F1MapCar]) {
        self.lock.lock()
        let isSame = self.state.cars == cars
        self.lock.unlock()
        guard !isSame else { return }
        var nodes = self.nodes
        if let root = self.model?.scene.rootNode {
            for car in cars where nodes[car.number]?.car.code != car.code || nodes[car.number]?.car.color != car.color {
                nodes[car.number]?.root.removeFromParentNode()
                let node = CarNode(car)
                root.addChildNode(node.root)
                nodes[car.number] = node
            }
        }
        self.lock.lock()
        self.nodes = nodes
        self.state.cars = cars
        self.lock.unlock()
    }

    /// Fits the whole circuit between the controls.
    private func showAll(jump: Bool) {
        guard let model = self.model else { return }
        self.lock.lock()
        defer { self.lock.unlock() }
        let size = self.state.size, insets = self.state.insets
        let width = max(60, Double(size.width - insets.left - insets.right)), height = max(60, Double(size.height - insets.top - insets.bottom))
        let slope = tan(Self.fieldOfView * .pi / 360), elevation = self.isFlat ? Double.pi / 2 - 0.001 : 0.75
        // On a whole screen the wide margin of the base may leave the edges.
        let margin = self.isInteractive ? -1.0 : 0.15, halfX = Double(model.half.x) + margin, halfY = Double(model.half.y) + margin
        // A long circuit stands upright on an upright screen.
        let isTall = width < height * 0.9 && halfX > halfY * 1.15
        let across = isTall ? halfY : halfX, deep = isTall ? halfX : halfY
        let forWidth = across / (slope * width / Double(size.height)) + deep * cos(elevation) * 0.55
        let forHeight = deep * sin(elevation) / (slope * height / Double(size.height)) + deep * cos(elevation) * 0.55
        let azimuth = isTall ? Double.pi / 2 : self.isFlat ? 0 : -0.3
        var distance = max(forWidth, forHeight)
        if width > height * 2 {
            // In a strip the height decides, and there the nearest corner of the turned base comes far to the front.
            let near = halfX * abs(sin(azimuth)) + halfY * abs(cos(azimuth))
            distance = max(distance, near * sin(elevation) / (slope * height / Double(size.height)) + near * cos(elevation))
        }
        self.state.wanted = Camera(target: .zero, height: model.height(.zero), distance: distance, azimuth: azimuth, elevation: elevation)
        if jump { self.state.needsJump = true }
    }

    // MARK: Every frame, on the rendering thread

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard let model = self.model, self.scene.scene === model.scene else { return }
        let now = ProcessInfo.processInfo.systemUptime, step = min(0.1, max(0, now - self.state.last))
        self.state.last = now

        var places: [Int: (point: SIMD3<Float>, heading: Float, speed: Double)] = [:]
        if let positions = self.state.positions {
            let moment = positions.time(at: now)
            for car in self.state.cars {
                guard let place = positions.place(of: car.number, at: moment) else { continue }
                let point = model.frame.scene(F1TrackLine.Point(x: place.x, y: place.y, z: place.z), lift: 0.7)
                let turn = model.frame.turn, east = place.vx * turn.x - place.vy * turn.y, north = place.vx * turn.y + place.vy * turn.x
                places[car.number] = (point, Float(atan2(north, east)), place.speed)
            }
        }
        if let followed = self.state.followed, let place = places[followed] {
            if self.state.needsApproach {
                self.state.needsApproach = false
                self.state.wanted.distance = min(self.state.wanted.distance, 5.5)
            }
            self.state.wanted.target = SIMD2(Double(place.point.x), Double(-place.point.z)) / F1TrackModel.Frame.scale
            self.state.wanted.height = Double(place.point.y) / F1TrackModel.Frame.scale
        }

        // The camera glides to where it should be.
        if self.state.needsJump {
            self.state.needsJump = false
            self.state.shown = self.state.wanted
        } else {
            let k = 1 - exp(-step * 9), wanted = self.state.wanted
            self.state.shown.target += (wanted.target - self.state.shown.target) * k
            self.state.shown.height += (wanted.height - self.state.shown.height) * k
            self.state.shown.distance *= pow(wanted.distance / self.state.shown.distance, k)
            self.state.shown.elevation += (wanted.elevation - self.state.shown.elevation) * k
            self.state.shown.azimuth += (wanted.azimuth - self.state.shown.azimuth) * k
        }
        let view = View(self.state.shown, size: self.state.size, insets: self.state.insets, fieldOfView: Self.fieldOfView)
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        self.cameraNode.simdTransform = view.transform
        self.placeCars(places, view, step)
        SCNTransaction.commit()
    }

    private func placeCars(_ places: [Int: (point: SIMD3<Float>, heading: Float, speed: Double)], _ view: View, _ step: Double) {
        var spots: [Int: CGPoint] = [:], taken: [CGRect] = []
        let followed = self.state.followed
        for car in self.state.cars.sorted(by: { ($0.number == followed ? 0 : 1, $0.rank) < ($1.number == followed ? 0 : 1, $1.rank) }) {
            guard let node = self.nodes[car.number] else { continue }
            guard let place = places[car.number], let seen = view.project(place.point) else { node.root.isHidden = true; continue }
            node.root.isHidden = false
            let isPicked = car.number == followed
            // Real cars vanish from far away: they never get smaller than a few points.
            let points = seen.unit, size = max(1.35, points * (isPicked ? 24 : 19) / 0.055)
            node.root.simdPosition = place.point
            node.body.simdScale = SIMD3(repeating: size)
            if place.speed > 2 { node.turn(to: place.heading, step) }
            node.ring.isHidden = !isPicked
            if isPicked {
                node.ring.simdScale = SIMD3(repeating: points * 17)
                node.ring.opacity = CGFloat(0.55 + 0.35 * sin(self.state.last * 4))
            }

            spots[car.number] = seen.spot
            let label = CGRect(x: seen.spot.x - node.width / 2 - 1, y: seen.spot.y - 33, width: node.width + 2, height: 19)
            let isFree = isPicked || !taken.contains { $0.intersects(label) }
            if isFree { taken.append(label) }
            node.fade += ((isFree ? 1 : 0) - node.fade) * min(1, step * 10)
            node.label.isHidden = node.fade < 0.02
            node.label.opacity = CGFloat(node.fade)
            node.label.simdOrientation = self.cameraNode.simdOrientation
            node.label.simdScale = SIMD3(repeating: points)
            node.label.simdPosition = view.up * points * 23
        }
        self.state.spots = spots
    }

    /// The camera of one frame.
    private struct View {
        let transform: simd_float4x4, eye: SIMD3<Float>, right: SIMD3<Float>, up: SIMD3<Float>, front: SIMD3<Float>
        let slope: Float, size: CGSize

        init(_ camera: Camera, size: CGSize, insets: UIEdgeInsets, fieldOfView: Double) {
            let scale = F1TrackModel.Frame.scale
            let ground = SIMD3<Float>(Float(camera.target.x * scale), Float(camera.height * scale), Float(-camera.target.y * scale))
            let across = cos(camera.elevation), out = SIMD3<Float>(Float(across * sin(camera.azimuth)), Float(sin(camera.elevation)), Float(across * cos(camera.azimuth)))
            self.front = -out
            self.right = SIMD3(Float(cos(camera.azimuth)), 0, Float(-sin(camera.azimuth)))
            self.up = simd_normalize(simd_cross(self.right, self.front))
            self.slope = Float(tan(fieldOfView * .pi / 360))
            self.size = size
            // The controls take more room below than above: look past the target by half the difference.
            let unit = 2 * Float(camera.distance) * self.slope / Float(max(1, size.height))
            let aim = ground - self.up * unit * Float(insets.bottom - insets.top) / 2 + self.right * unit * Float(insets.right - insets.left) / 2
            self.eye = aim + out * Float(camera.distance)
            self.transform = simd_float4x4(SIMD4(self.right, 0), SIMD4(self.up, 0), SIMD4(out, 0), SIMD4(self.eye, 1))
        }

        /// Where a point is on the screen, and how many scene units one screen point covers there.
        func project(_ point: SIMD3<Float>) -> (spot: CGPoint, unit: Float)? {
            let relative = point - self.eye, depth = simd_dot(relative, self.front)
            guard depth > 0.05 else { return nil }
            let unit = 2 * depth * self.slope / Float(max(1, self.size.height))
            return (CGPoint(x: self.size.width / 2 + CGFloat(simd_dot(relative, self.right) / unit), y: self.size.height / 2 - CGFloat(simd_dot(relative, self.up) / unit)), unit)
        }

        /// The place on level ground under a point of the screen, in metres.
        func ground(at spot: CGPoint, height: Double) -> SIMD2<Double>? {
            let unit = 2 * self.slope / Float(max(1, self.size.height))
            let ray = self.front + self.right * unit * Float(spot.x - self.size.width / 2) - self.up * unit * Float(spot.y - self.size.height / 2)
            let level = Float(height * F1TrackModel.Frame.scale)
            guard ray.y < -0.02 else { return nil }
            let hit = self.eye + ray * ((level - self.eye.y) / ray.y)
            return SIMD2(Double(hit.x), Double(-hit.z)) / F1TrackModel.Frame.scale
        }
    }

    // MARK: Fingers

    private var grip: SIMD2<Double>?

    private func addGestures() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(self.pan(_:)))
        pan.maximumNumberOfTouches = 1
        let tilt = UIPanGestureRecognizer(target: self, action: #selector(self.tilt(_:)))
        tilt.minimumNumberOfTouches = 2
        tilt.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(self.pinch(_:)))
        let turn = UIRotationGestureRecognizer(target: self, action: #selector(self.turn(_:)))
        let twice = UITapGestureRecognizer(target: self, action: #selector(self.doubleTap(_:)))
        twice.numberOfTapsRequired = 2
        let tap = UITapGestureRecognizer(target: self, action: #selector(self.tap(_:)))
        tap.require(toFail: twice)
        var gestures = [pan, tilt, pinch, turn, twice, tap]
        if GGCore.isMac {
            // Two fingers on a trackpad move the map, as a drag does; the wheel of a mouse comes closer.
            pan.allowedScrollTypesMask = .continuous
            let wheel = UIPanGestureRecognizer(target: self, action: #selector(self.wheel(_:)))
            wheel.allowedScrollTypesMask = .discrete
            wheel.allowedTouchTypes = []
            gestures.append(wheel)
        }
        for gesture in gestures {
            gesture.delegate = self
            self.addGestureRecognizer(gesture)
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        return !(gestureRecognizer is UITapGestureRecognizer) && !(other is UITapGestureRecognizer)
    }

    private func change(_ body: (inout Camera, View) -> Void) {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard let model = self.model else { return }
        // A copy: `body` reads the state, and Swift stops the app when that happens while a part of it is being changed.
        var camera = self.state.wanted
        body(&camera, View(camera, size: self.state.size, insets: self.state.insets, fieldOfView: Self.fieldOfView))
        let half = SIMD2(Double(model.half.x), Double(model.half.y)) / F1TrackModel.Frame.scale
        camera.target = simd_clamp(camera.target, -half, half)
        camera.distance = min(46, max(1.1, camera.distance))
        if self.state.followed == nil { camera.height = model.height(camera.target) }
        self.state.wanted = camera
    }

    @objc private func pan(_ gesture: UIPanGestureRecognizer) {
        let move = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        guard gesture.state == .changed else { return }
        // With one button and no second finger, Option turns and tilts the model.
        let isTurning = gesture.modifierFlags.contains(.alternate)
        self.change { camera, view in
            if self.state.followed != nil || isTurning {
                // The camera stays with the car, so the finger goes around it.
                camera.azimuth -= Double(move.x) * 0.008
                if !self.isFlat { camera.elevation = min(1.45, max(0.16, camera.elevation + Double(move.y) * 0.005)) }
            } else {
                let middle = CGPoint(x: self.bounds.midX, y: self.bounds.midY)
                if let a = view.ground(at: middle, height: camera.height), let b = view.ground(at: CGPoint(x: middle.x + move.x, y: middle.y + move.y), height: camera.height) {
                    camera.target += a - b
                }
            }
        }
    }

    @objc private func wheel(_ gesture: UIPanGestureRecognizer) {
        let move = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        guard gesture.state == .changed || gesture.state == .began else { return }
        self.zoom(by: exp(max(-60, min(60, Double(move.y))) * 0.012), at: gesture.location(in: self))
    }

    @objc private func tilt(_ gesture: UIPanGestureRecognizer) {
        let move = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        guard gesture.state == .changed, !self.isFlat else { return }
        self.change { camera, _ in camera.elevation = min(1.5, max(0.16, camera.elevation + Double(move.y) * 0.004)) }
    }

    @objc private func pinch(_ gesture: UIPinchGestureRecognizer) {
        let scale = Double(gesture.scale), spot = gesture.location(in: self)
        gesture.scale = 1
        guard gesture.state == .changed, scale > 0 else { return }
        self.zoom(by: scale, at: spot)
    }

    /// The place under the fingers stays under them.
    private func zoom(by scale: Double, at spot: CGPoint) {
        self.change { camera, view in
            let distance = min(46, max(1.1, camera.distance / scale))
            if self.state.followed == nil, let place = view.ground(at: spot, height: camera.height) {
                camera.target = place + (camera.target - place) * (distance / camera.distance)
            }
            camera.distance = distance
        }
    }

    @objc private func turn(_ gesture: UIRotationGestureRecognizer) {
        let angle = Double(gesture.rotation)
        gesture.rotation = 0
        guard gesture.state == .changed else { return }
        self.change { camera, _ in camera.azimuth += angle }
    }

    @objc private func doubleTap(_ gesture: UITapGestureRecognizer) { self.zoom(by: 2.4, at: gesture.location(in: self)) }

    @objc private func tap(_ gesture: UITapGestureRecognizer) {
        let spot = gesture.location(in: self)
        self.lock.lock()
        let nearest = self.state.spots.map { ($0.key, hypot($0.value.x - spot.x, $0.value.y - 14 - spot.y)) }.min { $0.1 < $1.1 }
        self.lock.unlock()
        if let nearest, nearest.1 < 32 {
            UISelectionFeedbackGenerator().selectionChanged()
            self.picked(nearest.0)
        } else {
            self.picked(nil)
        }
    }

    // MARK: The cars

    private final class CarNode {
        let car: F1MapCar
        let root = SCNNode(), body = SCNNode(), ring = SCNNode(), label = SCNNode()
        let width: CGFloat
        var fade = 0.0
        private var heading: Float?

        init(_ car: F1MapCar) {
            self.car = car
            self.body.geometry = Self.shape(car.color)
            self.root.addChildNode(self.body)

            let disc = SCNPlane(width: 2, height: 2)
            disc.firstMaterial = Self.flat(Self.halo(car.color))
            self.ring.geometry = disc
            self.ring.eulerAngles.x = -.pi / 2
            self.ring.renderingOrder = 900
            self.ring.isHidden = true
            self.root.addChildNode(self.ring)

            let picture = Self.plate(car)
            self.width = picture.size.width
            let plane = SCNPlane(width: picture.size.width, height: picture.size.height)
            plane.firstMaterial = Self.flat(picture)
            self.label.geometry = plane
            self.label.renderingOrder = 1000 - min(99, car.rank)
            self.root.addChildNode(self.label)
            self.root.isHidden = true
        }

        func turn(to angle: Float, _ step: Double) {
            guard let now = self.heading else { self.heading = angle; self.body.simdEulerAngles.y = angle; return }
            var way = (angle - now).truncatingRemainder(dividingBy: 2 * .pi)
            if way > .pi { way -= 2 * .pi } else if way < -.pi { way += 2 * .pi }
            let next = now + way * Float(1 - exp(-step * 12))
            self.heading = next
            self.body.simdEulerAngles.y = next
        }

        /// Drawn over everything: a hill never hides who is where.
        private static func flat(_ image: UIImage) -> SCNMaterial {
            let material = SCNMaterial()
            material.lightingModel = .constant
            material.diffuse.contents = image
            material.diffuse.mipFilter = .linear
            material.isDoubleSided = true
            material.readsFromDepthBuffer = false
            material.writesToDepthBuffer = false
            material.blendMode = .alpha
            return material
        }

        private static func halo(_ color: UInt32) -> UIImage {
            return UIGraphicsImageRenderer(size: CGSize(width: 96, height: 96)).image { context in
                let tint = UIColor(cgColor: F1TrackModel.color(color))
                tint.withAlphaComponent(0.28).setFill()
                context.cgContext.fillEllipse(in: CGRect(x: 6, y: 6, width: 84, height: 84))
                UIColor.white.setStroke()
                context.cgContext.setLineWidth(5)
                context.cgContext.strokeEllipse(in: CGRect(x: 6, y: 6, width: 84, height: 84))
            }
        }

        private static func plate(_ car: F1MapCar) -> UIImage {
            let text = NSAttributedString(string: car.code, attributes: [.font: UIFont.systemFont(ofSize: 11, weight: .heavy), .foregroundColor: UIColor.white])
            let size = CGSize(width: ceil(text.size().width) + 17, height: 17)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 4
            return UIGraphicsImageRenderer(size: size, format: format).image { context in
                let bounds = CGRect(origin: .zero, size: size), shape = UIBezierPath(roundedRect: bounds, cornerRadius: 5)
                shape.addClip()
                UIColor(red: 0.05, green: 0.055, blue: 0.075, alpha: 0.9).setFill()
                context.fill(bounds)
                UIColor(cgColor: F1TrackModel.color(car.color)).setFill()
                context.fill(CGRect(x: 0, y: 0, width: 5, height: size.height))
                text.draw(at: CGPoint(x: 10, y: (size.height - text.size().height) / 2))
            }
        }

        /// A small racing car, five and a half metres long, its nose towards +x.
        private static func shape(_ rgb: UInt32) -> SCNGeometry {
            var mesh = F1TrackModel.Mesh()
            let paint = F1TrackModel.vector(rgb), dark = SIMD3<Float>(0.045, 0.045, 0.055)
            func box(_ x: ClosedRange<Double>, _ side: ClosedRange<Double>, _ up: ClosedRange<Double>, _ color: SIMD3<Float>) {
                mesh.box(SIMD2((x.lowerBound + x.upperBound) / 2, (side.lowerBound + side.upperBound) / 2), along: SIMD2(1, 0), x.upperBound - x.lowerBound, side.upperBound - side.lowerBound,
                         from: up.lowerBound, to: up.upperBound, color: color, roof: color * 1.12)
            }
            box(-2.1 ... 1.2, -0.8 ... 0.8, 0.05 ... 0.16, dark)
            box(-2.0 ... 0.9, -0.34 ... 0.34, 0.16 ... 0.62, paint)
            box(-1.5 ... 0.3, -0.75 ... 0.75, 0.16 ... 0.5, paint)
            box(0.9 ... 2.5, -0.19 ... 0.19, 0.18 ... 0.42, paint)
            box(-0.5 ... 0.1, -0.26 ... 0.26, 0.62 ... 0.86, dark)
            box(-1.7 ... -0.5, -0.16 ... 0.16, 0.62 ... 0.95, paint)
            box(2.2 ... 2.75, -0.95 ... 0.95, 0.08 ... 0.17, paint)
            box(-2.75 ... -2.3, -0.62 ... 0.62, 0.78 ... 0.94, paint)
            for side in [-0.6, 0.58] { box(-2.72 ... -2.3, side ... side + 0.03, 0.2 ... 0.94, dark) }
            for (x, half) in [(1.55, 0.36), (-1.75, 0.37)] {
                for side in [-0.98, 0.6] { box(x - half ... x + half, side ... side + 0.38, 0 ... half * 2, dark) }
            }
            let geometry = mesh.geometry()
            geometry.firstMaterial = F1TrackModel.material(UIColor.white, roughness: 0.75, clearCoat: 0.15)
            // A little light of its own, so the colours can be told apart at night.
            geometry.firstMaterial?.shaderModifiers = [.surface: "_surface.emission = float4(_surface.diffuse.rgb * 0.3, 1.0);"]
            return geometry
        }
    }
}
