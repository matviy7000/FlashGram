import Display
import GGCore
import UIKit

/// The way between FlashGram and the racing mode, over the whole window.
///
/// In: slanted bands race across, the five start lights come on, and when they go out the racing page is there. Out: a bolt
/// of lightning splits the racing page, and FlashGram is behind it. The pages change places under the cover, so whatever
/// they take to build is not seen; everything that moves is run by Core Animation and does not wait for them either.
@MainActor final class F1Passage: UIView {
    private static weak var current: F1Passage?

    /// Lower at the bottom: the bands lean the way the cars go.
    private static let lean: CGFloat = 0.30
    private static let sweep = CAMediaTimingFunction(controlPoints: 0.55, 0.05, 0.25, 1)

    /// One at a time; without a window, or for those who asked for less motion, the pages change with a fade at most.
    /// `isDone` tells whether the page that `change` asked for has taken its place.
    static func enter(over navigation: NavigationController, change: @escaping () -> Void, isDone: @escaping () -> Bool) {
        guard let passage = self.make(over: navigation, change: change) else { return }
        passage.cover {
            change()
            passage.wait(until: isDone) { passage.uncover(navigation.view) }
        }
    }

    /// `page` is the racing page: it fills the window.
    static func leave(from navigation: NavigationController, page: UIView, change: @escaping () -> Void, isDone: @escaping () -> Bool) {
        guard let passage = self.make(over: navigation, change: change) else { return }
        var hasStruck = false, hasChanged = false
        let goOn = {
            guard hasStruck, hasChanged else { return }
            passage.wait(until: isDone) { passage.split(navigation.view) }
        }
        passage.strike(accent: self.accent) { hasStruck = true; goOn() }
        // The bolt is on its way before the page is drawn and the pages change: the press is answered at once.
        CATransaction.flush()
        DispatchQueue.main.async {
            passage.addHalves(of: page, accent: self.accent)
            change()
            hasChanged = true
            goOn()
        }
    }

    /// The lightning of the theme.
    private static var accent: UIColor {
        guard GGFlashStormView.isDesignEnabled else { return self.color(0xffc53d) }
        return self.color(GGFlashStormView.isReverseFlash ? 0xff3b46 : 0xffbf55)
    }

    private static func make(over navigation: NavigationController, change: () -> Void) -> F1Passage? {
        guard self.current == nil else { return nil }
        guard let window = navigation.view.window, window.bounds.width > 60, window.bounds.height > 60 else { change(); return nil }
        guard !UIAccessibility.isReduceMotionEnabled else {
            let old = window.snapshotView(afterScreenUpdates: false)
            change()
            if let old {
                window.addSubview(old)
                UIView.animate(withDuration: 0.25, animations: { old.alpha = 0 }, completion: { _ in old.removeFromSuperview() })
            }
            return nil
        }
        let passage = F1Passage(frame: window.bounds)
        window.addSubview(passage)
        passage.becomeFirstResponder()
        self.current = passage
        // Whatever happens, the window is never left covered.
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak passage] in passage?.finish() }
        return passage
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.isAccessibilityElement = false
        // A layer with nothing to draw lets the touches through.
        self.layer.contents = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }.cgImage
    }

    required init?(coder: NSCoder) { return nil }

    // The keys pressed on the way are for neither page: a second Esc would open the search of the chats.
    override var canBecomeFirstResponder: Bool { return true }
    override var keyCommands: [UIKeyCommand]? {
        let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(self.ignore))
        escape.wantsPriorityOverSystemBehavior = true
        return [escape]
    }
    @objc private func ignore() {}
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {}
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {}

    private func finish() {
        // Said here, not left to the memory: the window goes on holding the last view that took the keys.
        if Self.current === self { Self.current = nil }
        self.resignFirstResponder()
        self.removeFromSuperview()
    }

    private func wait(until isDone: @escaping () -> Bool, left: Int = 40, then body: @escaping () -> Void) {
        // One more turn of the run loop, for the first frame of the new page.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in
            if isDone() || left == 0 { DispatchQueue.main.async { body() } } else { self?.wait(until: isDone, left: left - 1, then: body) }
        }
    }

    // MARK: In

    private let body = CALayer(), badge = CALayer()
    private var lights: [CALayer] = []
    private var bands: [(layer: CALayer, width: CGFloat)] = []

    /// How far a leaning edge goes sideways on its way down.
    private var slant: CGFloat { return self.bounds.height * Self.lean }

    private func slab(width: CGFloat, colors: [UInt32]) -> CALayer {
        let size = CGSize(width: width + self.slant, height: self.bounds.height), path = UIBezierPath()
        path.move(to: CGPoint(x: self.slant, y: 0))
        path.addLine(to: CGPoint(x: size.width, y: 0))
        path.addLine(to: CGPoint(x: width, y: size.height))
        path.addLine(to: CGPoint(x: 0, y: size.height))
        path.close()
        let slab = CAGradientLayer(), mask = CAShapeLayer()
        slab.anchorPoint = .zero
        slab.frame = CGRect(origin: CGPoint(x: -size.width, y: 0), size: size)
        slab.colors = colors.map { Self.color($0).cgColor }
        slab.startPoint = CGPoint(x: 0, y: 0.5)
        slab.endPoint = CGPoint(x: 1, y: 0.5)
        mask.path = path.cgPath
        slab.mask = mask
        return slab
    }

    private static func color(_ rgb: UInt32, _ alpha: CGFloat = 1) -> UIColor {
        return UIColor(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: alpha)
    }

    /// Moves a slab from one place to another. Its last place stays.
    private func run(_ layer: CALayer, _ key: String, from: CGFloat, to: CGFloat, after delay: Double = 0, _ duration: Double, _ timing: CAMediaTimingFunction? = nil) {
        let animation = CABasicAnimation(keyPath: key)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
        animation.timingFunction = timing ?? Self.sweep
        animation.fillMode = .both
        animation.isRemovedOnCompletion = false
        layer.add(animation, forKey: key)
    }

    private func cover(then done: @escaping () -> Void) {
        let width = self.bounds.width, slant = self.slant
        let slab = self.slab(width: width + slant, colors: [0x07080b, 0x12151c, 0x0c0e13])
        self.body.anchorPoint = .zero
        self.body.frame = slab.bounds
        slab.position = .zero
        self.body.addSublayer(slab)
        self.bands = [(self.slab(width: width * 0.13, colors: [0x9c1210, 0xe0201b]), width * 0.13), (self.slab(width: width * 0.05, colors: [0xff6a3c, 0xff8a4c]), width * 0.05),
                      (self.slab(width: max(5, width * 0.012), colors: [0xffffff, 0xffffff]), max(5, width * 0.012))]
        for band in self.bands { self.layer.addSublayer(band.layer) }
        self.layer.addSublayer(self.body)
        // Only now: a layer's own time is known once it is in the window.
        self.addWind(to: slab)
        self.addBadge()

        CATransaction.begin()
        CATransaction.setCompletionBlock(done)
        // The white line leads, the dark one covers everything.
        for (index, band) in self.bands.enumerated() {
            self.run(band.layer, "position.x", from: -(band.width + slant), to: width + slant, after: 0.055 - Double(index) * 0.0275, 0.38)
        }
        self.run(self.body, "position.x", from: -(width + 2 * slant), to: -slant, after: 0.095, 0.36)
        self.run(self.badge, "transform.translation.x", from: -min(220, width * 0.3), to: 0, after: 0.22, 0.32, CAMediaTimingFunction(controlPoints: 0.1, 0.8, 0.2, 1))
        self.run(self.badge, "opacity", from: 0, to: 1, after: 0.22, 0.16)
        CATransaction.commit()
        for (index, light) in self.lights.enumerated() {
            self.run(light, "opacity", from: 0, to: 1, after: 0.27 + Double(index) * 0.065, 0.05)
            self.run(light, "transform.scale", from: 0.6, to: 1, after: 0.27 + Double(index) * 0.065, 0.12)
        }
    }

    /// Lines of light that fly by while the page behind is being built.
    private func addWind(to layer: CALayer) {
        let size = layer.bounds.size
        // Nobody sees the same line twice, and still they are the same every time.
        for (index, place) in [0.09, 0.17, 0.24, 0.35, 0.44, 0.58, 0.66, 0.73, 0.84, 0.93].enumerated() {
            let line = CAGradientLayer(), length = size.width * [0.30, 0.18, 0.42][index % 3]
            line.colors = [UIColor.clear.cgColor, (index % 4 == 1 ? Self.color(0xff5a36, 0.75) : UIColor(white: 1, alpha: 0.32)).cgColor, UIColor.clear.cgColor]
            line.startPoint = CGPoint(x: 0, y: 0.5)
            line.endPoint = CGPoint(x: 1, y: 0.5)
            line.frame = CGRect(x: -length, y: size.height * place, width: length, height: index % 3 == 0 ? 2.5 : 1.5)
            layer.addSublayer(line)
            let flight = CABasicAnimation(keyPath: "position.x")
            flight.fromValue = -length / 2
            flight.toValue = size.width + length / 2
            flight.duration = [0.34, 0.46, 0.40, 0.52][index % 4]
            flight.beginTime = line.convertTime(CACurrentMediaTime(), from: nil) + Double((index * 7) % 10) * 0.035
            flight.repeatCount = .infinity
            flight.isRemovedOnCompletion = false
            line.add(flight, forKey: "flight")
        }
    }

    /// The mark, and under it the five lights of the start.
    private func addBadge() {
        let side = min(300, min(self.bounds.width * 0.56, self.bounds.height * 0.5))
        var markHeight: CGFloat = 0
        self.badge.frame = CGRect(x: (self.bounds.width - side) / 2, y: (self.bounds.height - side * 0.56) / 2, width: side, height: side * 0.56)
        self.badge.opacity = 0
        if let image = UIImage(named: "Formula1Mark"), image.size.width > 0 {
            markHeight = side * image.size.height / image.size.width
            let mark = CALayer()
            mark.contents = image.cgImage
            mark.contentsGravity = .resizeAspect
            mark.frame = CGRect(x: 0, y: 0, width: side, height: markHeight)
            mark.shadowColor = Self.color(0xff2a1f).cgColor
            mark.shadowRadius = side * 0.09
            mark.shadowOpacity = 0.55
            mark.shadowOffset = .zero
            self.badge.addSublayer(mark)
        }
        let dot = side * 0.075, gap = side * 0.055, row = dot * 5 + gap * 4
        for index in 0 ..< 5 {
            let place = CGRect(x: (side - row) / 2 + CGFloat(index) * (dot + gap), y: markHeight + side * 0.13, width: dot, height: dot)
            let socket = CALayer(), light = CALayer()
            socket.frame = place
            socket.cornerRadius = dot / 2
            socket.backgroundColor = Self.color(0x2a1311).cgColor
            light.frame = place
            light.cornerRadius = dot / 2
            light.backgroundColor = Self.color(0xff2a1f).cgColor
            light.shadowColor = Self.color(0xff2a1f).cgColor
            light.shadowRadius = dot * 0.7
            light.shadowOpacity = 1
            light.shadowOffset = .zero
            light.opacity = 0
            self.badge.addSublayer(socket)
            self.badge.addSublayer(light)
            self.lights.append(light)
        }
        self.layer.addSublayer(self.badge)
    }

    /// Lights out: the cover goes on in the same direction, and the page comes with it.
    private func uncover(_ page: UIView) {
        // Not before the last light has been on for a moment.
        guard let last = self.lights.last?.animation(forKey: "opacity"), let light = self.lights.last else { return self.reveal(page) }
        let left = last.beginTime + 0.16 - light.convertTime(CACurrentMediaTime(), from: nil)
        guard left > 0 else { return self.reveal(page) }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in self?.reveal(page) }
        self.run(self.badge, "zPosition", from: 0, to: 0, left)
        CATransaction.commit()
    }

    private func reveal(_ page: UIView) {
        let width = self.bounds.width, slant = self.slant
        if !GGCore.isMac { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in self?.finish() }
        for light in self.lights { self.run(light, "opacity", from: 1, to: 0, 0.06) }
        self.run(self.badge, "transform.translation.x", from: 0, to: width * 0.7, after: 0.03, 0.36, CAMediaTimingFunction(controlPoints: 0.7, 0, 0.9, 0.5))
        self.run(self.badge, "opacity", from: 1, to: 0, after: 0.09, 0.17)
        self.run(self.body, "position.x", from: -slant, to: width + slant, after: 0.04, 0.44)
        for (index, band) in self.bands.enumerated() {
            self.run(band.layer, "position.x", from: -(band.width + slant), to: width + slant, after: 0.065 + Double(index) * 0.03, 0.44)
        }
        CATransaction.commit()
        let arrival = CABasicAnimation(keyPath: "transform.translation.x")
        arrival.fromValue = -width * 0.07
        arrival.toValue = 0
        arrival.duration = 0.55
        arrival.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.2, 1)
        page.layer.add(arrival, forKey: "f1Passage")
    }

    // MARK: Out

    private let bolt = CALayer(), glow = CALayer()
    private var halves: [(layer: CALayer, edge: CAShapeLayer)] = []

    /// From above the top edge to below the bottom one, never straight.
    private func crack() -> [CGPoint] {
        let size = self.bounds.size, side = min(size.width, size.height)
        let jags: [(CGFloat, CGFloat)] = [(-0.03, 0.02), (0.15, -0.045), (0.21, 0.035), (0.37, -0.055), (0.45, 0.05), (0.60, -0.03), (0.68, 0.06), (0.85, -0.035), (1.03, 0)]
        return jags.map { CGPoint(x: size.width * (0.57 - 0.12 * $0.0) + side * $0.1, y: size.height * $0.0) }
    }

    private func line(_ points: [CGPoint]) -> UIBezierPath {
        let line = UIBezierPath()
        for (index, point) in points.enumerated() { if index == 0 { line.move(to: point) } else { line.addLine(to: point) } }
        return line
    }

    /// The page as it is on the screen, in two parts that meet at the crack.
    private func addHalves(of page: UIView, accent: UIColor) {
        let size = self.bounds.size, crack = self.crack(), line = self.line(crack)
        let picture = UIGraphicsImageRenderer(bounds: page.bounds).image { _ in page.drawHierarchy(in: page.bounds, afterScreenUpdates: false) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for isLeft in [true, false] {
            let half = CALayer(), mask = CAShapeLayer(), edge = CAShapeLayer(), shape = UIBezierPath()
            // The halves overlap by a hair, so that the page behind does not shine through before they part.
            let hair: CGFloat = isLeft ? 1 : 0, outer = isLeft ? -size.width : size.width * 2
            shape.move(to: CGPoint(x: outer, y: -size.height * 0.03))
            for point in crack { shape.addLine(to: CGPoint(x: point.x + hair, y: point.y)) }
            shape.addLine(to: CGPoint(x: outer, y: size.height * 1.03))
            shape.close()
            mask.path = shape.cgPath
            half.frame = self.bounds
            half.backgroundColor = page.backgroundColor?.cgColor ?? UIColor.black.cgColor
            half.contents = picture.cgImage
            half.mask = mask
            self.style(edge, line, accent.cgColor, 7)
            edge.opacity = 0
            half.addSublayer(edge)
            self.layer.insertSublayer(half, below: self.glow)
            self.halves.append((half, edge))
        }
        CATransaction.commit()
    }

    private func strike(accent: UIColor, then done: @escaping () -> Void) {
        let size = self.bounds.size, crack = self.crack(), line = self.line(crack)
        self.glow.frame = self.bounds
        self.glow.backgroundColor = accent.cgColor
        self.glow.opacity = 0
        self.layer.addSublayer(self.glow)

        let halo = CAShapeLayer(), core = CAShapeLayer(), side = min(size.width, size.height)
        self.style(halo, line, accent.cgColor, max(9, side * 0.017))
        halo.shadowColor = accent.cgColor
        halo.shadowRadius = max(14, side * 0.035)
        halo.shadowOpacity = 1
        halo.shadowOffset = .zero
        self.style(core, line, UIColor.white.cgColor, max(3, side * 0.0055))
        self.bolt.frame = self.bounds
        self.bolt.addSublayer(halo)
        self.bolt.addSublayer(core)
        // Two branches that die away before they reach anything.
        for (index, reach, drop) in [(2, 0.17, 0.10), (5, -0.20, 0.13)] as [(Int, CGFloat, CGFloat)] {
            let branch = CAShapeLayer(), path = UIBezierPath(), start = crack[index]
            path.move(to: start)
            path.addLine(to: CGPoint(x: start.x + side * reach * 0.45, y: start.y + side * drop * 0.75))
            path.addLine(to: CGPoint(x: start.x + side * reach * 0.60, y: start.y + side * drop * 0.55))
            path.addLine(to: CGPoint(x: start.x + side * reach, y: start.y + side * drop * 1.35))
            self.style(branch, path, UIColor.white.cgColor, max(2, side * 0.003))
            branch.shadowColor = accent.cgColor
            branch.shadowRadius = 8
            branch.shadowOpacity = 1
            branch.shadowOffset = .zero
            self.bolt.addSublayer(branch)
            self.run(branch, "strokeEnd", from: 0, to: 1, after: 0.05 + Double(index) * 0.014, 0.08, CAMediaTimingFunction(name: .easeOut))
        }
        self.layer.addSublayer(self.bolt)

        CATransaction.begin()
        CATransaction.setCompletionBlock(done)
        for layer in [halo, core] { self.run(layer, "strokeEnd", from: 0, to: 1, 0.17, CAMediaTimingFunction(name: .easeIn)) }
        CATransaction.commit()
    }

    private func style(_ layer: CAShapeLayer, _ path: UIBezierPath, _ color: CGColor, _ width: CGFloat) {
        layer.path = path.cgPath
        layer.fillColor = nil
        layer.strokeColor = color
        layer.lineWidth = width
        layer.lineJoin = .miter
        layer.lineCap = .round
    }

    /// The racing page comes apart along the bolt.
    private func split(_ page: UIView) {
        let width = self.bounds.width
        if !GGCore.isMac { UIImpactFeedbackGenerator(style: .rigid).impactOccurred() }
        // One soft breath of light, not a flash.
        let light = CAKeyframeAnimation(keyPath: "opacity")
        light.values = [0, 0.20, 0]
        light.keyTimes = [0, 0.25, 1]
        light.duration = 0.42
        self.glow.add(light, forKey: "light")
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in self?.finish() }
        self.run(self.bolt, "opacity", from: 1, to: 0, after: 0.03, 0.16)
        for (index, half) in self.halves.enumerated() {
            let way: CGFloat = index == 0 ? -1 : 1
            self.run(half.edge, "opacity", from: 1, to: 0, after: 0.12, 0.34)
            self.run(half.layer, "transform.translation.x", from: 0, to: way * width * 0.86, 0.52, CAMediaTimingFunction(controlPoints: 0.6, 0, 0.2, 1))
            self.run(half.layer, "transform.rotation.z", from: 0, to: way * 0.055, 0.52, CAMediaTimingFunction(controlPoints: 0.6, 0, 0.2, 1))
        }
        CATransaction.commit()
        let arrival = CABasicAnimation(keyPath: "transform.scale")
        arrival.fromValue = 1.07
        arrival.toValue = 1
        arrival.duration = 0.60
        arrival.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.2, 1)
        page.layer.add(arrival, forKey: "f1Passage")
    }
}
