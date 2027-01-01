import Combine
import SwiftUI
import UIKit
import ComponentFlow
import GlassBackgroundComponent
import LiquidLens
import GGCore

/// Uses the same UIKit glass background and moving lens as FlashGram's main tab bar.
struct F1NativeNavigationBar: UIViewRepresentable {
    let selection: F1Tab
    let turn: F1TabMotion
    let colors: F1Colors
    let reduceMotion: Bool
    let select: (F1Tab) -> Void
    let exit: () -> Void

    func makeUIView(context: Context) -> F1NativeNavigationView {
        F1NativeNavigationView(frame: .zero)
    }

    func updateUIView(_ view: F1NativeNavigationView, context: Context) {
        view.follow(turn)
        view.update(selection: selection, colors: colors, reduceMotion: reduceMotion, select: select, exit: exit)
    }
}

final class F1NativeNavigationView: UIView, UIGestureRecognizerDelegate {
    private let lens = LiquidLensView(kind: .builtinContainer, backgroundTintColor: .init(kind: .untinted))
    private let exitGlass = GlassBackgroundView()
    private let boltView = UIImageView()
    private let exitButton = UIButton(type: .custom)
    private var items: [F1NativeTabItem] = []
    private var highlightedItems: [F1NativeTabItem] = []
    private var buttons: [UIButton] = []
    private var selection: F1Tab = .home
    private var colors = F1Colors(dark: true)
    private var reduceMotion = false
    private var select: ((F1Tab) -> Void)?
    private var exit: (() -> Void)?
    private var dragOrigin: CGFloat?
    /// Where the lens is, in tabs, while a finger turns the pages.
    private var turned: CGFloat?
    private weak var turn: F1TabMotion?
    private var turnSubscription: AnyCancellable?
    private var laidOut = false
    private var needsSelectionAnimation = false
    private var tabFrame = CGRect.zero
    private var itemWidth: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false
        addSubview(lens)
        addSubview(exitGlass)
        lens.isUserInteractionEnabled = false
        exitGlass.isUserInteractionEnabled = false
        exitGlass.contentView.addSubview(boltView)
        boltView.contentMode = .scaleAspectFit
        boltView.image = UIImage(named: "Formula1FlashGramBolt") ?? UIImage(named: "F1Artwork/Formula1FlashGramBolt")
        if boltView.image == nil {
            boltView.image = UIImage(systemName: "bolt.fill")?.withTintColor(.systemYellow, renderingMode: .alwaysOriginal)
        }
        addSubview(exitButton)
        exitButton.accessibilityLabel = GGStrings.Menu.title
        exitButton.addTarget(self, action: #selector(didExit), for: .touchUpInside)
        for (index, tab) in F1Tab.allCases.enumerated() {
            let item = F1NativeTabItem(tab: tab)
            let highlighted = F1NativeTabItem(tab: tab)
            lens.contentView.addSubview(item)
            lens.selectedContentView.addSubview(highlighted)
            items.append(item)
            highlightedItems.append(highlighted)
            let button = UIButton(type: .custom)
            button.tag = index
            button.accessibilityLabel = tab.title
            button.addTarget(self, action: #selector(didSelect(_:)), for: .touchUpInside)
            addSubview(button)
            buttons.append(button)
        }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(didDrag(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        addGestureRecognizer(pan)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(selection: F1Tab, colors: F1Colors, reduceMotion: Bool, select: @escaping (F1Tab) -> Void, exit: @escaping () -> Void) {
        needsSelectionAnimation = laidOut && self.selection != selection
        self.selection = selection
        self.colors = colors
        self.reduceMotion = reduceMotion
        self.select = select
        self.exit = exit
        for index in items.indices {
            items[index].apply(color: UIColor(colors.primary), title: F1Tab.allCases[index].title)
            highlightedItems[index].apply(color: UIColor(colors.accent), title: F1Tab.allCases[index].title)
            buttons[index].accessibilityLabel = F1Tab.allCases[index].title
            buttons[index].accessibilityTraits = F1Tab.allCases[index] == selection ? [.button, .selected] : .button
        }
        setNeedsLayout()
    }

    /// The lens goes from icon to icon with the pages under the finger.
    func follow(_ turn: F1TabMotion) {
        guard self.turn !== turn else { return }
        self.turn = turn
        turnSubscription = turn.$place.sink { [weak self, weak turn] place in
            guard let self, let turn, turn.followsFinger || turned != nil else { return }
            turned = turn.followsFinger ? place.index : nil
            updateLens(transition: .immediate)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 160, bounds.height > 0 else { return }
        let exitSize = min(bounds.height, 50.0)
        let gap: CGFloat = 8
        let tabWidth = bounds.width - exitSize - gap
        tabFrame = CGRect(x: exitSize + gap, y: 0, width: tabWidth, height: bounds.height)
        lens.frame = tabFrame
        exitGlass.frame = CGRect(x: 0, y: (bounds.height-exitSize)/2, width: exitSize, height: exitSize)
        exitGlass.update(size: exitGlass.bounds.size, cornerRadius: exitSize / 2, isDark: colors.dark, tintColor: .init(kind: .untinted), isInteractive: true, transition: .immediate)
        boltView.frame = exitGlass.bounds.insetBy(dx: exitSize*0.13, dy: exitSize*0.13)
        exitButton.frame = exitGlass.frame
        let inset: CGFloat = 4
        itemWidth = (tabWidth - inset * 2) / CGFloat(items.count)
        for index in items.indices {
            let rect = CGRect(x: inset + CGFloat(index)*itemWidth, y: inset, width: itemWidth, height: bounds.height - inset*2)
            items[index].frame = rect
            highlightedItems[index].frame = rect
            buttons[index].frame = rect.offsetBy(dx: tabFrame.minX, dy: 0)
        }
        let animated = needsSelectionAnimation && !reduceMotion
        needsSelectionAnimation = false
        updateLens(transition: animated ? .spring(duration: 0.38) : .immediate)
        laidOut = true
    }

    private func updateLens(transition: ComponentTransition) {
        guard itemWidth > 0 else { return }
        let index = F1Tab.allCases.firstIndex(of: selection) ?? 0
        let origin = dragOrigin ?? (4 + (turned ?? CGFloat(index))*itemWidth)
        lens.update(size: tabFrame.size, selectionOrigin: CGPoint(x: origin, y: 4), selectionSize: CGSize(width: itemWidth, height: tabFrame.height-8), inset: 4, isDark: colors.dark, isLifted: dragOrigin != nil, transition: turned == nil || dragOrigin != nil ? transition : .immediate)
    }

    @objc private func didExit() {
        UISelectionFeedbackGenerator().selectionChanged()
        exit?()
    }

    @objc private func didSelect(_ button: UIButton) {
        guard F1Tab.allCases.indices.contains(button.tag) else { return }
        let tab = F1Tab.allCases[button.tag]
        if tab != selection { UISelectionFeedbackGenerator().selectionChanged() }
        select?(tab)
    }

    @objc private func didDrag(_ gesture: UIPanGestureRecognizer) {
        guard itemWidth > 0 else { return }
        let x = gesture.location(in: self).x - tabFrame.minX
        switch gesture.state {
        case .began, .changed:
            dragOrigin = max(4, min(tabFrame.width-4-itemWidth, x-itemWidth/2))
            updateLens(transition: gesture.state == .began && !reduceMotion ? .spring(duration: 0.25) : .immediate)
        case .ended, .cancelled, .failed:
            let newIndex = max(0, min(items.count-1, Int((x-4)/itemWidth)))
            dragOrigin = nil
            if gesture.state == .ended {
                let tab = F1Tab.allCases[newIndex]
                if tab != selection { UISelectionFeedbackGenerator().selectionChanged(); selection = tab; select?(tab) }
            }
            updateLens(transition: reduceMotion ? .immediate : .spring(duration: 0.35))
        default: break
        }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: self)
        return tabFrame.contains(pan.location(in: self)) && abs(velocity.x) > abs(velocity.y)
    }
}

/// An icon, and the tab's name beside it where there is room: a wide window, an iPad.
private final class F1NativeTabItem: UIView {
    static let namedWidth: CGFloat = 96
    private let image = UIImageView()
    private let name = UILabel()

    init(tab: F1Tab) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        image.contentMode = .center
        image.image = UIImage(systemName: tab.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 27, weight: .semibold))?.withRenderingMode(.alwaysTemplate)
        name.font = .systemFont(ofSize: 11, weight: .semibold)
        name.textAlignment = .center
        name.adjustsFontSizeToFitWidth = true
        name.minimumScaleFactor = 0.75
        addSubview(image)
        addSubview(name)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func apply(color: UIColor, title: String) {
        image.tintColor = color
        name.textColor = color
        name.text = title
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let isNamed = bounds.width >= Self.namedWidth
        name.isHidden = !isNamed
        // Bounds and a scale, not a frame: the icon keeps its drawing.
        image.transform = .identity
        image.frame = isNamed ? CGRect(x: 0, y: -7, width: bounds.width, height: bounds.height) : bounds
        if isNamed { image.transform = CGAffineTransform(scaleX: 0.78, y: 0.78) }
        name.frame = CGRect(x: 6, y: bounds.height - 17, width: bounds.width - 12, height: 14)
    }
}
