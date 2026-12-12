import UIKit
import GGCore
import Display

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
        let palette = self.dark ? self.style.flashVariant.palette : nil
        let accent = self.style.accent(dark: self.dark)
        let surface = self.dark ? UIColor(white: 0.045, alpha: 1) : UIColor(white: 0.97, alpha: 1)
        let rowColor = palette.map { UIColor(rgb: $0.raised) } ?? UIColor(white: self.dark ? 0.13 : 1, alpha: 1)
        let textColor: UIColor = self.dark ? .white : .black
        self.view.backgroundColor = palette.map { UIColor(rgb: $0.surface) } ?? surface
        self.overrideUserInterfaceStyle = self.dark ? .dark : .light
        if let palette {
            self.view.layer.borderWidth = 0.5
            self.view.layer.borderColor = UIColor(rgb: palette.border).withAlphaComponent(0.55).cgColor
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
            let button = GGMusicControlButton(frame: .zero)
            button.configuration = configuration
            button.addAction(UIAction { [weak self] _ in
                self?.dismiss(animated: true, completion: option.action)
            }, for: .touchUpInside)
            button.contentHorizontalAlignment = .leading
            button.isEnabled = option.enabled
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
            list.addArrangedSubview(button)
        }
        var cancel = UIButton.Configuration.filled()
        cancel.cornerStyle = .medium
        cancel.title = GGStrings.Music.cancel
        cancel.baseBackgroundColor = palette.map { UIColor(rgb: $0.action).mixedWith(rowColor, alpha: 0.45) } ?? rowColor
        cancel.baseForegroundColor = textColor
        let close = GGMusicControlButton(frame: .zero)
        close.configuration = cancel
        close.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        close.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        list.addArrangedSubview(close)
    }
}
