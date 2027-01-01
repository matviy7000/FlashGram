import UIKit

/// The storm behind a view once more, in front of what scrolls there. An edge of a bar made of it lets the rows fade out under
/// the bar, and nothing gets darker: in front of them or behind them it is the same picture. It is a storm of its own that
/// follows the one behind. A portal to that one was drawn without its motion at times, and the edge showed.
public final class GGFlashStormMirror: UIView {
    private let stormContainer = UIView()
    private let washView = UIView()
    private weak var storm: GGFlashStormView?
    private var follower: GGFlashStormView?
    private var link: CADisplayLink?
    private var followsUntil: CFTimeInterval = 0.0
    /// It can tell only in a window what is behind it.
    public var enteredWindow: (() -> Void)?

    /// What the rows have over the storm, if they have anything.
    public var wash: UIColor? {
        didSet { self.washView.backgroundColor = self.wash }
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        self.isUserInteractionEnabled = false
        self.clipsToBounds = true
        self.addSubview(self.stormContainer)
        self.addSubview(self.washView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { self.link?.invalidate() }

    public static func isPossible(behind view: UIView) -> Bool {
        return GGFlashStormView.behind(view) != nil
    }

    /// Shows the storm that `view` has behind it. False when there is none.
    @discardableResult
    public func show(behind view: UIView) -> Bool {
        let storm = GGFlashStormView.behind(view)
        if self.storm !== storm || (storm != nil && self.follower == nil) {
            self.storm = storm
            self.follower?.removeFromSuperview()
            self.follower = nil
            self.stormContainer.backgroundColor = nil
            if let storm {
                let follower = GGFlashStormView(following: storm)
                self.follower = follower
                self.stormContainer.addSubview(follower)
                follower.follow()
            }
        }
        self.place()
        self.followMotion()
        return storm != nil
    }

    /// The storm stays where it is while the bar moves over it, with the keyboard for example.
    private func followMotion() {
        guard self.follower != nil, self.window != nil else { return }
        self.followsUntil = CACurrentMediaTime() + 0.8
        guard self.link == nil else { return }
        let link = CADisplayLink(target: LinkTarget(self), selector: #selector(LinkTarget.tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private final class LinkTarget: NSObject {
        private weak var mirror: GGFlashStormMirror?
        init(_ mirror: GGFlashStormMirror) { self.mirror = mirror }
        @objc func tick() { self.mirror?.tick() }
    }

    private func tick() {
        let moved = self.place()
        if moved { self.followsUntil = max(self.followsUntil, CACurrentMediaTime() + 0.2) }
        if self.window == nil || CACurrentMediaTime() > self.followsUntil {
            self.link?.invalidate()
            self.link = nil
        }
    }

    @discardableResult
    private func place() -> Bool {
        guard let storm = self.storm, let follower = self.follower, let window = self.window, storm.window === window else { return false }
        let frame: CGRect
        if let shown = storm.layer.presentation(), let own = self.layer.presentation() {
            frame = shown.convert(storm.bounds, to: own)
        } else {
            frame = storm.convert(storm.bounds, to: self)
        }
        guard abs(follower.frame.minX - frame.minX) > 0.05 || abs(follower.frame.minY - frame.minY) > 0.05
                || follower.bounds.size != storm.bounds.size else { return false }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation {
            follower.frame = CGRect(origin: frame.origin, size: storm.bounds.size)
            follower.layoutIfNeeded()
        }
        CATransaction.commit()
        return true
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        guard self.window != nil else {
            self.link?.invalidate()
            self.link = nil
            return
        }
        self.enteredWindow?()
        self.setNeedsLayout()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        self.stormContainer.frame = self.bounds
        self.washView.frame = self.bounds
        self.place()
        self.followMotion()
    }
}
