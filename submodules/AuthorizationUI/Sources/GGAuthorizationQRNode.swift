import Foundation
import UIKit
import AsyncDisplayKit
import Display
import GGCore
import SwiftSignalKit
import TelegramPresentationData
import QrCode

/// Logging in with a phone that is logged in already: the code it scans, and how to get there.
final class GGAuthorizationQRNode: ASDisplayNode {
    private let theme: PresentationTheme
    private let titleNode = ImmediateTextNode()
    private let cardNode = ASDisplayNode()
    private let codeNode = ASImageNode()
    private let spinner: UIActivityIndicatorView
    private let stepNodes: [ImmediateTextNode]
    private let numberNodes: [ImmediateTextNode]
    private let generation = MetaDisposable()

    init(theme: PresentationTheme) {
        self.theme = theme
        self.spinner = UIActivityIndicatorView(style: .large)
        let steps = [GGStrings.Login.qrStepOpen, GGStrings.Login.qrStepDevices, GGStrings.Login.qrStepScan]
        self.stepNodes = steps.map { text in
            let node = ImmediateTextNode()
            node.displaysAsynchronously = false
            node.maximumNumberOfLines = 0
            node.lineSpacing = 0.12
            node.attributedText = NSAttributedString(string: text, font: Font.regular(16.0), textColor: theme.list.itemPrimaryTextColor)
            return node
        }
        self.numberNodes = steps.indices.map { index in
            let node = ImmediateTextNode()
            node.displaysAsynchronously = false
            node.attributedText = NSAttributedString(string: "\(index + 1)", font: Font.bold(14.0), textColor: theme.list.itemPrimaryTextColor)
            return node
        }

        super.init()

        self.titleNode.displaysAsynchronously = false
        self.titleNode.maximumNumberOfLines = 0
        self.titleNode.textAlignment = .center
        self.titleNode.attributedText = NSAttributedString(string: GGStrings.Login.qrTitle, font: Font.bold(28.0), textColor: theme.list.itemPrimaryTextColor, paragraphAlignment: .center)
        self.titleNode.accessibilityTraits = [.staticText, .header]
        self.cardNode.backgroundColor = .white
        self.cardNode.cornerRadius = 28.0
        self.codeNode.displaysAsynchronously = false
        self.codeNode.isAccessibilityElement = true
        self.codeNode.accessibilityLabel = GGStrings.Login.qrTitle
        self.addSubnode(self.titleNode)
        self.addSubnode(self.cardNode)
        self.cardNode.addSubnode(self.codeNode)
        for (number, step) in zip(self.numberNodes, self.stepNodes) {
            self.addSubnode(number)
            self.addSubnode(step)
        }
    }

    deinit {
        self.generation.dispose()
    }

    override func didLoad() {
        super.didLoad()
        self.spinner.color = .black
        self.spinner.startAnimating()
        self.cardNode.view.addSubview(self.spinner)
    }

    /// A code is good for half a minute; the next one takes its place without a flicker.
    func show(url: String) {
        self.generation.set((qrCode(string: url, color: .black, backgroundColor: .white, icon: .none)
        |> deliverOnMainQueue).startStrict(next: { [weak self] _, generate in
            guard let self else { return }
            let size = CGSize(width: 240.0, height: 240.0)
            let context = generate(TransformImageArguments(corners: ImageCorners(), imageSize: size, boundingSize: size, intrinsicInsets: UIEdgeInsets()))
            guard let image = context?.generateImage() else { return }
            if self.codeNode.image != nil, let snapshot = self.codeNode.view.snapshotView(afterScreenUpdates: false) {
                snapshot.frame = self.codeNode.frame
                self.cardNode.view.addSubview(snapshot)
                snapshot.layer.animateAlpha(from: 1.0, to: 0.0, duration: 0.25, removeOnCompletion: false, completion: { [weak snapshot] _ in
                    snapshot?.removeFromSuperview()
                })
            }
            self.codeNode.image = image
            self.spinner.stopAnimating()
        }))
    }

    /// Lays the panel out in `size` and centres it there.
    func updateLayout(size: CGSize, transition: ContainedViewLayoutTransition) {
        let width = min(360.0, size.width - 48.0)
        let titleSize = self.titleNode.updateLayout(CGSize(width: width, height: .greatestFiniteMagnitude))
        let numberWidth: CGFloat = 34.0
        let stepSizes = self.stepNodes.map { $0.updateLayout(CGSize(width: width - numberWidth, height: .greatestFiniteMagnitude)) }
        let stepsHeight = stepSizes.reduce(0.0) { $0 + $1.height } + 12.0 * CGFloat(stepSizes.count - 1)
        let cardSide = min(256.0, max(168.0, size.height - titleSize.height - stepsHeight - 24.0 - 28.0 - 16.0))
        let height = titleSize.height + 24.0 + cardSide + 28.0 + stepsHeight
        var y = max(0.0, floor((size.height - height) / 2.0))
        transition.updateFrame(node: self.titleNode, frame: CGRect(origin: CGPoint(x: floor((size.width - titleSize.width) / 2.0), y: y), size: titleSize))
        y += titleSize.height + 24.0
        let cardFrame = CGRect(x: floor((size.width - cardSide) / 2.0), y: y, width: cardSide, height: cardSide)
        transition.updateFrame(node: self.cardNode, frame: cardFrame)
        self.codeNode.frame = CGRect(origin: CGPoint(), size: cardFrame.size).insetBy(dx: 18.0, dy: 18.0)
        self.spinner.center = CGPoint(x: cardSide / 2.0, y: cardSide / 2.0)
        y += cardSide + 28.0
        let left = floor((size.width - width) / 2.0)
        for (index, stepSize) in stepSizes.enumerated() {
            let numberSize = self.numberNodes[index].updateLayout(CGSize(width: numberWidth, height: 40.0))
            transition.updateFrame(node: self.numberNodes[index], frame: CGRect(origin: CGPoint(x: left + 8.0, y: y + 1.0), size: numberSize))
            transition.updateFrame(node: self.stepNodes[index], frame: CGRect(origin: CGPoint(x: left + numberWidth, y: y), size: stepSize))
            y += stepSize.height + 12.0
        }
    }
}
