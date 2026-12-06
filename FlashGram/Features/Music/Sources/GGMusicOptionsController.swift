import UIKit
import GGCore

struct GGMusicOption {
    let title: String
    let icon: String
    var enabled = true
    var destructive = false
    let action: () -> Void
}

final class GGMusicOptionsController: UIViewController {
    private let heading: String
    private let choices: [GGMusicOption]
    private let dark: Bool
    private let style: GGMusicThemeStyle

    init(title: String, options: [GGMusicOption], dark: Bool) {
        self.heading = title
        self.choices = options
        self.dark = dark
        self.style = GGMusicAppearance.current
        super.init(nibName: nil, bundle: nil)
        self.modalPresentationStyle = .pageSheet
        if let sheet = self.sheetPresentationController {
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 24
            if #available(iOS 16.0, *) {
                let height = CGFloat(options.count + 1) * 58 + 76
                sheet.detents = [.custom { min(height, $0.maximumDetentValue) }]
            } else {
                sheet.detents = [.medium(), .large()]
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        let flash = self.style.flashVariant != .off
        let accent = flash && self.dark ? UIColor(red: 1, green: 0.75, blue: 0.04, alpha: 1) : self.style.accent(dark: self.dark)
        let surface = self.dark ? UIColor(white: 0.045, alpha: 1) : UIColor(white: 0.97, alpha: 1)
        let rowColor = flash && self.dark ? UIColor(red: 0.15, green: 0.055, blue: 0.075, alpha: 1) : UIColor(white: self.dark ? 0.13 : 1, alpha: 1)
        let textColor: UIColor = self.dark ? .white : .black
        self.view.backgroundColor = flash && self.dark ? UIColor(red: 0.08, green: 0.036, blue: 0.046, alpha: 1) : surface
        self.overrideUserInterfaceStyle = self.dark ? .dark : .light
        if flash {
            self.view.layer.borderWidth = 0.5
            self.view.layer.borderColor = accent.withAlphaComponent(0.35).cgColor
        }

        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = false
        let list = UIStackView()
        list.axis = .vertical
        list.spacing = 8
        self.view.addSubview(scroll)
        scroll.addSubview(list)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        list.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.topAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.bottomAnchor),
            list.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
            list.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -12),
            list.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            list.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            list.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])

        let title = UILabel()
        title.text = self.heading
        title.textColor = textColor
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 0
        title.accessibilityTraits.insert(.header)
        list.addArrangedSubview(title)
        list.setCustomSpacing(16, after: title)
        for option in self.choices {
            var configuration = UIButton.Configuration.filled()
            configuration.cornerStyle = .medium
            configuration.baseBackgroundColor = rowColor
            configuration.baseForegroundColor = option.destructive ? .systemRed : textColor
            configuration.title = option.title
            configuration.imagePadding = 14
            configuration.image = UIImage(systemName: option.icon)?.withTintColor(option.destructive ? .systemRed : accent, renderingMode: .alwaysOriginal)
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 12)
            let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true, completion: option.action)
            })
            button.contentHorizontalAlignment = .leading
            button.isEnabled = option.enabled
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
            list.addArrangedSubview(button)
        }
        var cancel = UIButton.Configuration.filled()
        cancel.cornerStyle = .medium
        cancel.title = GGStrings.Music.cancel
        cancel.baseBackgroundColor = flash && self.dark ? UIColor(red: 0.32, green: 0.05, blue: 0.10, alpha: 1) : rowColor
        cancel.baseForegroundColor = textColor
        let close = UIButton(configuration: cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        close.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        list.addArrangedSubview(close)
    }
}
