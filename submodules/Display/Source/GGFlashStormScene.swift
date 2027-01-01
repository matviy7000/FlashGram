import ObjectiveC
import UIKit

/// The two sides of a split screen look at one storm: the clouds, the city and the lightning of the whole window, of which
/// each side shows its part. Every screen still draws its own storm, so a chat can slide over another one.
final class GGFlashStormScene {
    private(set) var size: CGSize = .zero
    /// What the left side darkens its storm with, for the texts of a list, if that is wanted in the settings. The right side
    /// fades it out from the edge between them, or the edge would show.
    private(set) var wash: UIColor?
    private let views = NSHashTable<GGFlashStormView>.weakObjects()

    func add(_ view: GGFlashStormView) { self.views.add(view) }
    func remove(_ view: GGFlashStormView) { self.views.remove(view) }

    /// The storm of the screen on the left is the theme's now; nil when the screen there has none.
    var hasStorm: Bool = false {
        didSet {
            if self.hasStorm != oldValue { self.hasStormChanged?(self.hasStorm) }
        }
    }
    var hasStormChanged: ((Bool) -> Void)?

    func update(size: CGSize) {
        guard self.size != size else { return }
        self.size = size
        for view in self.views.allObjects { view.setNeedsLayout() }
    }

    func setWash(_ wash: UIColor?) {
        guard self.wash != wash else { return }
        self.wash = wash
        for view in self.views.allObjects { view.sceneShadeChanged() }
    }
}

/// A side of a split screen, marked on its view.
final class GGFlashStormPane {
    let scene: GGFlashStormScene
    let isMaster: Bool
    var frame: CGRect = .zero

    init(scene: GGFlashStormScene, isMaster: Bool) {
        self.scene = scene
        self.isMaster = isMaster
    }

    private static var key: UInt8 = 0

    func mark(_ view: UIView) {
        objc_setAssociatedObject(view, &GGFlashStormPane.key, self, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    static func enclosing(_ view: UIView) -> GGFlashStormPane? {
        var current: UIView? = view.superview
        while let view = current {
            if let pane = objc_getAssociatedObject(view, &GGFlashStormPane.key) as? GGFlashStormPane { return pane }
            current = view.superview
        }
        return nil
    }
}

extension CABasicAnimation {
    /// Starts an endless animation as if it had been running since the clock began. Two storms then show the same clouds
    /// however long after one another they appeared.
    func followStormClock(on layer: CALayer) {
        let cycle = self.duration * (self.autoreverses ? 2.0 : 1.0)
        guard cycle > 0.0 else { return }
        let now = CACurrentMediaTime()
        self.beginTime = layer.convertTime(now - now.truncatingRemainder(dividingBy: cycle), from: nil)
    }
}

/// The storm's chances, the same for everybody who asks at the same time: two sides of a window see one lightning.
struct GGFlashStormRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { self.state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 0x1234_5678_9ABC_DEF1 }

    mutating func next() -> UInt64 {
        self.state &+= 0x9E37_79B9_7F4A_7C15
        var value = self.state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

/// Time cut into equal beats, with one lightning somewhere in each.
struct GGFlashStormBeat {
    let index: UInt64
    /// `CACurrentMediaTime` of the lightning.
    let time: CFTimeInterval

    /// The first beat whose lightning is still to come.
    static func next(after now: CFTimeInterval, period: CFTimeInterval) -> GGFlashStormBeat {
        var index = UInt64(max(0.0, now / period))
        while true {
            var random = GGFlashStormRandom(seed: index)
            let time = (Double(index) + Double.random(in: 0.0 ... 0.55, using: &random)) * period
            if time > now + 0.02 { return GGFlashStormBeat(index: index, time: time) }
            index += 1
        }
    }
}
