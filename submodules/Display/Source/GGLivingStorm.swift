import GGCore
import QuartzCore
import UIKit

/// The storm of `GGFlashStormView` that never stands still: clouds pass in front of clouds, lightning lights them from
/// inside and crawls through them, some of it reaches the city, sparks rise, and now and then a speedster runs by.
///
/// All of it is Core Animation over pictures made once (`GGLivingStormArt`); nothing is drawn while it plays. "Living
/// storm" in the settings turns it off and brings back the storm as it was before.
final class GGLivingStorm {
    private static let clock = CAFrameRateRange(minimum: 12, maximum: 24, preferred: 20)

    /// Between the sky and the skyline.
    let layer = CALayer()
    /// Lit clouds move with the sky they belong to.
    private let lights = CALayer()
    private let strike = CALayer()
    private let glow = CALayer()
    private let bank = CALayer()
    private let smoke = CALayer()
    private let embers = CALayer()
    private let streak = CALayer()
    private var cells: [(light: CALayer, arc: CALayer)] = []

    private var art: GGLivingStormArt?
    private var size: CGSize = .zero
    private var timer: Timer?
    private var intensity: Double = 0.0
    private var random = GGFlashStormRandom(seed: 0)
    private(set) var isRunning = false

    init(sky: CALayer) {
        sky.addSublayer(self.lights)
        for layer in [self.strike, self.glow, self.bank, self.smoke, self.embers, self.streak] {
            self.layer.addSublayer(layer)
        }
        self.strike.opacity = 0.0
        self.glow.opacity = 0.0
        self.streak.opacity = 0.0
    }

    deinit {
        self.timer?.invalidate()
    }

    /// Without implicit animations: the caller's transaction has them off.
    func show(_ art: GGLivingStormArt?, size: CGSize, isReverse: Bool) {
        guard self.art !== art || self.size != size else { return }
        self.stop()
        self.art = art
        self.size = size
        for cell in self.cells {
            cell.light.removeFromSuperlayer()
            cell.arc.removeFromSuperlayer()
        }
        self.cells = []
        self.layer.isHidden = art == nil
        self.lights.isHidden = art == nil
        self.layer.transform = CATransform3DIdentity
        self.layer.frame = CGRect(origin: .zero, size: size)
        guard let art else { return }
        self.cells = art.cells.map { cell in
            let light = CALayer(), arc = CALayer()
            light.contents = cell.light
            arc.contents = cell.arc
            for layer in [light, arc] {
                layer.frame = cell.frame
                layer.opacity = 0.0
                self.lights.addSublayer(layer)
            }
            return (light, arc)
        }
        self.fill(self.bank, with: art.bank, sideways: true)
        self.fill(self.smoke, with: art.smoke, sideways: true)
        self.fill(self.embers, with: art.embers, sideways: false)
        self.glow.contents = art.glow
        self.streak.contents = art.streak.image
        self.streak.bounds = CGRect(origin: .zero, size: art.streak.size)
        // The Reverse-Flash runs the other way.
        self.streak.transform = isReverse ? CATransform3DMakeScale(-1.0, 1.0, 1.0) : CATransform3DIdentity
    }

    /// Fits a window that is being resized, until there are pictures of its new size.
    func stretch(x: CGFloat, y: CGFloat) {
        self.layer.anchorPoint = .zero
        self.layer.position = .zero
        self.layer.transform = CATransform3DMakeScale(x, y, 1.0)
    }

    /// Two copies side by side: when the first has left, the second is where it was.
    private func fill(_ parent: CALayer, with tile: GGLivingStormArt.Tile, sideways: Bool) {
        while (parent.sublayers?.count ?? 0) < 2 { parent.addSublayer(CALayer()) }
        for (index, copy) in (parent.sublayers ?? []).enumerated() {
            copy.contents = tile.image
            let shift = CGFloat(index)
            copy.frame = CGRect(origin: CGPoint(x: sideways ? tile.size.width * shift : 0.0, y: sideways ? 0.0 : tile.size.height * shift), size: tile.size)
        }
    }

    // MARK: Motion

    func start(intensity: Double) {
        guard let art = self.art, !self.isRunning else { return }
        self.isRunning = true
        self.intensity = intensity
        let mirrored = self.streak.transform.m11 < 0.0
        self.flow(self.bank, "x", by: art.bank.size.width * (mirrored ? 1.0 : -1.0), speed: 20.0)
        self.flow(self.smoke, "x", by: art.smoke.size.width * (mirrored ? -1.0 : 1.0), speed: 30.0)
        self.flow(self.embers, "y", by: -art.embers.size.height, speed: 26.0)
        // The clouds breathe as well as pass: they thicken over one part of the sky and thin out over another.
        Self.breathe(self.bank, "opacity", from: 1.0, to: 0.80, period: 13.0)
        Self.breathe(self.smoke, "opacity", from: 0.60, to: 1.0, period: 9.0)
        if intensity > 0.0 { self.schedule(after: CACurrentMediaTime() + 0.30) }
    }

    func stop() {
        self.timer?.invalidate()
        self.timer = nil
        self.isRunning = false
        for layer in [self.strike, self.glow, self.bank, self.smoke, self.embers, self.streak] + self.cells.flatMap({ [$0.light, $0.arc] }) {
            layer.removeAllAnimations()
        }
    }

    private func flow(_ layer: CALayer, _ axis: String, by distance: CGFloat, speed: CGFloat) {
        let flow = CABasicAnimation(keyPath: "sublayerTransform.translation." + axis)
        // Towards zero the second copy would be missing on the left.
        flow.fromValue = distance < 0.0 ? 0.0 : -distance
        flow.toValue = distance < 0.0 ? distance : 0.0
        flow.duration = CFTimeInterval(abs(distance) / speed)
        flow.repeatCount = .infinity
        flow.preferredFrameRateRange = Self.clock
        // Wherever the last screen left off: the storm does not begin again with every chat.
        flow.followStormClock(on: layer)
        layer.add(flow, forKey: "flow")
    }

    /// The sky behind the clouds is wider than the screen by 8% on either side.
    static func breathe(_ sky: CALayer, width: CGFloat) {
        self.breathe(sky, "transform.translation.x", from: Float(width * 0.07), to: Float(-width * 0.07), period: 26.0)
    }

    private static func breathe(_ layer: CALayer, _ key: String, from: Float, to: Float, period: CFTimeInterval) {
        let breath = CABasicAnimation(keyPath: key)
        breath.fromValue = from
        breath.toValue = to
        breath.duration = period
        breath.autoreverses = true
        breath.repeatCount = .infinity
        breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        breath.preferredFrameRateRange = self.clock
        breath.followStormClock(on: layer)
        layer.add(breath, forKey: "breath")
    }

    // MARK: Lightning

    /// By a clock and with chances that are the same for every storm on the screen: a lightning over both sides of a split
    /// window is one lightning. A weaker storm is a slower one, not only a paler one.
    private func schedule(after now: CFTimeInterval) {
        let beat = GGFlashStormBeat.next(after: now, period: 1.5 * (1.9 - 0.9 * self.intensity))
        let timer = Timer(timeInterval: max(0.0, beat.time - CACurrentMediaTime()), repeats: false) { [weak self] _ in self?.tick(beat) }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick(_ beat: GGFlashStormBeat) {
        guard self.isRunning, let art = self.art, !self.cells.isEmpty else { return }
        self.schedule(after: beat.time + 0.05)
        self.random = GGFlashStormRandom(seed: beat.index &+ 1)
        if beat.index.isMultiple(of: 3) {
            // Each strike in its turn, so that none comes twice in a row.
            self.hit(art, index: Int((beat.index / 3) % UInt64(art.strikes.count)))
        } else {
            let index = Int.random(in: 0 ..< self.cells.count, using: &self.random)
            self.light(index, art: art, strength: Double.random(in: 0.62 ... 0.95, using: &self.random), after: 0.0, hasArc: Double.random(in: 0.0 ... 1.0, using: &self.random) < 0.72)
        }
        if beat.index % 10 == 4 { self.run() }
    }

    /// One cloud from inside, and sometimes the one next to it as the discharge goes on.
    private func light(_ index: Int, art: GGLivingStormArt, strength: Double, after delay: Double, hasArc: Bool, goesOn: Bool = true) {
        let duration = Double.random(in: 0.75 ... 1.25, using: &self.random)
        self.flicker(self.cells[index].light, strength: strength, duration: duration, delay: delay)
        if hasArc { self.flicker(self.cells[index].arc, strength: min(1.0, strength + 0.15), duration: duration * 0.72, delay: delay + 0.04) }
        guard goesOn, Double.random(in: 0.0 ... 1.0, using: &self.random) < 0.55 else { return }
        let middle = CGPoint(x: art.cells[index].frame.midX, y: art.cells[index].frame.midY)
        let others = art.cells.indices.filter { $0 != index }.sorted { a, b in
            hypot(art.cells[a].frame.midX - middle.x, art.cells[a].frame.midY - middle.y) < hypot(art.cells[b].frame.midX - middle.x, art.cells[b].frame.midY - middle.y)
        }
        if let next = others.prefix(2).randomElement(using: &self.random) {
            self.light(next, art: art, strength: strength * 0.72, after: delay + Double.random(in: 0.12 ... 0.26, using: &self.random), hasArc: Bool.random(using: &self.random), goesOn: false)
        }
    }

    /// Down to the city, out of the cloud that it starts in.
    private func hit(_ art: GGLivingStormArt, index: Int) {
        let strike = art.strikes[index], mirrored = Bool.random(using: &self.random), width = self.size.width
        func side(_ x: CGFloat) -> CGFloat { return mirrored ? width - x : x }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.strike.transform = CATransform3DIdentity
        self.strike.contents = strike.image
        self.strike.frame = CGRect(x: mirrored ? width - strike.frame.maxX : strike.frame.minX, y: strike.frame.minY, width: strike.frame.width, height: strike.frame.height)
        self.strike.transform = mirrored ? CATransform3DMakeScale(-1.0, 1.0, 1.0) : CATransform3DIdentity
        let reach = width * 0.85
        self.glow.frame = CGRect(x: side(strike.end.x) - reach, y: strike.end.y - reach * 0.62, width: reach * 2.0, height: reach * 1.24)
        CATransaction.commit()
        // The cloud first, then the channel, and the ground lit by it.
        let inset = width * 0.08, origin = CGPoint(x: side(strike.start.x) + inset, y: strike.start.y)
        let cloud = art.cells.indices.min { a, b in
            hypot(art.cells[a].frame.midX - origin.x, art.cells[a].frame.midY - origin.y) < hypot(art.cells[b].frame.midX - origin.x, art.cells[b].frame.midY - origin.y)
        }
        if let cloud { self.light(cloud, art: art, strength: 0.95, after: 0.0, hasArc: true) }
        self.flicker(self.strike, strength: 0.96, duration: 1.15, delay: 0.10)
        self.flicker(self.glow, strength: 0.55, duration: 1.25, delay: 0.12)
    }

    /// Two or three peaks that die away. Never more: quick flashing is hard on the eyes, and for some people dangerous.
    private func flicker(_ layer: CALayer, strength: Double, duration: Double, delay: Double) {
        let peak = strength * (0.35 + 0.65 * self.intensity), second = Double.random(in: 0.45 ... 0.75, using: &self.random), third = Double.random(in: 0.12 ... 0.34, using: &self.random)
        let flicker = CAKeyframeAnimation(keyPath: "opacity")
        flicker.values = [0.0, peak, peak * 0.28, peak * second, peak * 0.20, peak * third, 0.0]
        flicker.keyTimes = [0.0, 0.07, 0.20, 0.36, 0.52, 0.66, 1.0]
        flicker.duration = duration
        flicker.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 60, preferred: 30)
        if delay > 0.0 { flicker.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay }
        layer.add(flicker, forKey: "lightning")
    }

    /// The speedster, behind the nearest houses.
    private func run() {
        guard let art = self.art else { return }
        let reach = art.streak.size.width, height = self.size.height * CGFloat.random(in: 0.80 ... 0.89, using: &self.random), mirrored = self.streak.transform.m11 < 0.0
        let from = CGPoint(x: -reach * 0.5, y: height), to = CGPoint(x: self.size.width + reach * 0.6, y: height - 10.0)
        let run = CABasicAnimation(keyPath: "position")
        run.fromValue = NSValue(cgPoint: mirrored ? CGPoint(x: self.size.width - from.x, y: from.y) : from)
        run.toValue = NSValue(cgPoint: mirrored ? CGPoint(x: self.size.width - to.x, y: to.y) : to)
        let light = CAKeyframeAnimation(keyPath: "opacity")
        light.values = [0.0, 0.95, 0.80, 0.0]
        light.keyTimes = [0.0, 0.15, 0.75, 1.0]
        let group = CAAnimationGroup()
        group.animations = [run, light]
        group.duration = 0.62
        group.timingFunction = CAMediaTimingFunction(name: .easeIn)
        group.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        self.streak.add(group, forKey: "run")
    }
}
