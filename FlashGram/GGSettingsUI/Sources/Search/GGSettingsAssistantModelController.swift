import UIKit
import AsyncDisplayKit
import Display
import GGCore
import SwiftSignalKit
import TelegramPresentationData

final class GGSettingsAssistantModelController: ViewController {
    private let presentationData: PresentationData
    private let model = GGLocalAssistantModel.shared
    private let storm = GGFlashStormView(style: .settings)
    private let scroll = UIScrollView()
    private let status = UILabel()
    private let progress = UIProgressView(progressViewStyle: .default)
    private let download = UIButton(type: .system)
    private var observation: Disposable?

    init(presentationData: PresentationData) {
        self.presentationData = presentationData
        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationData: presentationData))
        self.title = GGStrings.Menu.Assistant.modelTitle
        self.statusBar.statusBarStyle = presentationData.theme.rootController.statusBarStyle.style
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { self.observation?.dispose() }

    override func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.displayNodeDidLoad()

        let theme = self.presentationData.theme
        let variant = theme.overallDarkAppearance ? GGFlashStormView.currentVariant : .off
        let palette = variant.palette
        let accent = palette.map { UIColor(rgb: $0.action) } ?? theme.list.itemCheckColors.fillColor
        self.displayNode.backgroundColor = GGFlashStormView.fallbackColor(for: variant) ?? theme.list.blocksBackgroundColor
        self.storm.configure(active: variant != .off, animate: GGFlashStormView.isAnimationsEnabled, variant: variant)
        self.displayNode.view.addSubview(self.storm)

        let modelName = UILabel()
        modelName.font = .preferredFont(forTextStyle: .headline)
        modelName.adjustsFontForContentSizeCategory = true
        modelName.textColor = theme.list.itemPrimaryTextColor
        modelName.text = "Qwen 2.5 · 0.5B"
        modelName.accessibilityTraits.insert(.header)
        modelName.numberOfLines = 0

        self.status.font = .preferredFont(forTextStyle: .body)
        self.status.adjustsFontForContentSizeCategory = true
        self.status.textColor = theme.list.itemSecondaryTextColor
        self.status.numberOfLines = 0

        self.progress.progressTintColor = palette.map { UIColor(rgb: $0.accent) } ?? theme.list.itemAccentColor
        self.progress.trackTintColor = self.progress.progressTintColor?.withAlphaComponent(0.23)
        self.progress.accessibilityLabel = GGStrings.Menu.Assistant.modelTitle

        var configuration = UIButton.Configuration.filled()
        configuration.cornerStyle = .medium
        configuration.baseBackgroundColor = accent
        configuration.baseForegroundColor = theme.list.itemCheckColors.foregroundColor
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 13, leading: 14, bottom: 13, trailing: 14)
        self.download.configuration = configuration
        self.download.addTarget(self, action: #selector(self.downloadPressed), for: .touchUpInside)

        let card = UIView()
        card.backgroundColor = palette.map { UIColor(rgb: $0.surface, alpha: 0.80) } ?? theme.list.itemBlocksBackgroundColor
        card.layer.cornerRadius = 20
        card.layer.cornerCurve = .continuous
        if let palette {
            card.layer.borderColor = UIColor(rgb: palette.border, alpha: 0.65).cgColor
            card.layer.borderWidth = UIScreenPixel
        }
        let content = UIStackView(arrangedSubviews: [modelName, self.status, self.progress, self.download])
        content.axis = .vertical
        content.spacing = 14
        content.translatesAutoresizingMaskIntoConstraints = false
        card.translatesAutoresizingMaskIntoConstraints = false
        self.scroll.contentInsetAdjustmentBehavior = .never
        self.displayNode.view.addSubview(self.scroll)
        self.scroll.addSubview(card)
        card.addSubview(content)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: self.scroll.contentLayoutGuide.topAnchor, constant: 16),
            card.leadingAnchor.constraint(equalTo: self.scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: self.scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            card.bottomAnchor.constraint(equalTo: self.scroll.contentLayoutGuide.bottomAnchor, constant: -16),
            card.widthAnchor.constraint(equalTo: self.scroll.frameLayoutGuide.widthAnchor, constant: -32),
            content.topAnchor.constraint(equalTo: card.topAnchor, constant: 18),
            content.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            content.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
            content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -18),
            self.download.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])

        self.update(.checking)
        self.observation = (self.model.state |> deliverOnMainQueue).start(next: { [weak self] state in
            self?.update(state)
        })
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        self.storm.frame = CGRect(origin: .zero, size: layout.size)
        let top = self.navigationLayout(layout: layout).navigationFrame.maxY
        self.scroll.frame = CGRect(x: layout.safeInsets.left, y: top,
                                   width: max(0, layout.size.width - layout.safeInsets.left - layout.safeInsets.right),
                                   height: max(0, layout.size.height - top - layout.intrinsicInsets.bottom))
    }

    @objc private func downloadPressed() {
        self.model.downloadConfirmed()
    }

    private func update(_ state: GGLocalAssistantModel.State) {
        var fraction: Float?
        var buttonTitle: String?
        if !GGLocalAssistantInference.isAvailable {
            self.status.text = GGStrings.Menu.Assistant.modelUnavailable
        } else {
            switch state {
            case .checking:
                self.status.text = GGStrings.Menu.Assistant.modelChecking
            case .missing:
                self.status.text = GGStrings.Menu.Assistant.modelDescription
                buttonTitle = GGStrings.Menu.Assistant.modelDownload
            case let .downloading(bytes):
                let progress = min(1, max(0, Float(bytes) / Float(GGLocalAssistantModel.expectedBytes)))
                fraction = progress
                self.status.text = GGStrings.Menu.Assistant.modelProgress(percent: String(Int(progress * 100)))
            case .verifying:
                fraction = 1
                self.status.text = GGStrings.Menu.Assistant.modelVerifying
            case .ready:
                fraction = 1
                self.status.text = GGStrings.Menu.Assistant.modelReady
            case let .failed(failure):
                switch failure {
                case .proxy: self.status.text = GGStrings.Menu.Assistant.modelErrorProxy
                case .network: self.status.text = GGStrings.Menu.Assistant.modelErrorNetwork
                case let .server(status): self.status.text = GGStrings.Menu.Assistant.modelErrorServer(status: String(status))
                case .integrity: self.status.text = GGStrings.Menu.Assistant.modelErrorIntegrity
                case .diskSpace: self.status.text = GGStrings.Menu.Assistant.modelErrorDiskSpace
                case .storage: self.status.text = GGStrings.Menu.Assistant.modelErrorStorage
                }
                buttonTitle = GGStrings.Menu.Assistant.modelRetry
            }
        }
        self.progress.isHidden = fraction == nil
        self.progress.setProgress(fraction ?? 0, animated: false)
        self.progress.accessibilityValue = fraction.map { String(Int($0 * 100)) + "%" }
        self.download.isHidden = buttonTitle == nil
        self.download.isEnabled = buttonTitle != nil
        self.download.configuration?.title = buttonTitle
    }
}
