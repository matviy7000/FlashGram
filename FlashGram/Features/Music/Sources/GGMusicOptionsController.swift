import UIKit
import GGCore
import Display

struct GGMusicOption {
    let title: String
    let icon: String
    /// A smaller second line.
    var details: String? = nil
    var enabled = true
    var destructive = false
    let action: () -> Void
}

final class GGMusicOptionsController: UIViewController, UITextFieldDelegate {
    enum Content {
        case message(String)
        case url(initial: String, submit: (String) -> Void)
    }

    private let heading: String
    private let choices: [GGMusicOption]
    private let dark: Bool
    private let style: GGMusicThemeStyle
    private let content: Content?
    /// A window as large as its contents in the middle of the screen. The choices of a phone come from below instead.
    private let isPanel: Bool
    private let shade = UIControl()
    private var urlField: UITextField?
    private var submitButton: UIButton?
    private var focusedURL = false
    private var closing = false

    init(title: String, options: [GGMusicOption], dark: Bool, content: Content? = nil) {
        self.heading = title
        self.choices = options
        self.dark = dark
        self.style = GGMusicAppearance.current
        self.content = content
        self.isPanel = content != nil || isRunningOnMac
        super.init(nibName: nil, bundle: nil)
        if self.isPanel {
            self.modalPresentationStyle = .overFullScreen
            self.modalTransitionStyle = .crossDissolve
        } else {
            self.modalPresentationStyle = .pageSheet
        }
        if let sheet = self.sheetPresentationController {
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 24
            if content == nil, #available(iOS 16.0, *) {
                let height = options.reduce(CGFloat(58 + 76)) { $0 + ($1.details == nil ? 58 : 96) }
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
        let accent = palette.map { UIColor(rgb: $0.accent) } ?? self.style.accent(dark: self.dark)
        let surface = self.dark ? UIColor(white: 0.045, alpha: 1) : UIColor(white: 0.97, alpha: 1)
        let rowColor = palette.map { UIColor(rgb: $0.raised) } ?? UIColor(white: self.dark ? 0.13 : 1, alpha: 1)
        let textColor: UIColor = self.dark ? .white : .black
        self.overrideUserInterfaceStyle = self.dark ? .dark : .light
        let container: UIView
        let verticalGuide: UILayoutGuide
        if self.isPanel {
            self.view.accessibilityViewIsModal = true
            self.shade.backgroundColor = UIColor.black.withAlphaComponent(0.57)
            self.shade.frame = self.view.bounds
            self.shade.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            // A click beside the window closes it, unless a link is being typed.
            if self.content == nil { self.shade.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside) }
            self.view.addSubview(self.shade)
            let panel = UIView()
            panel.translatesAutoresizingMaskIntoConstraints = false
            panel.layer.cornerRadius = 24
            panel.layer.cornerCurve = .continuous
            panel.clipsToBounds = true
            self.view.addSubview(panel)
            let safeArea = self.view.safeAreaLayoutGuide
            let preferredWidth = panel.widthAnchor.constraint(equalTo: safeArea.widthAnchor, constant: -24)
            preferredWidth.priority = .defaultHigh
            var constraints = [
                preferredWidth,
                panel.widthAnchor.constraint(lessThanOrEqualToConstant: self.content == nil ? 380 : 480),
                panel.centerXAnchor.constraint(equalTo: safeArea.centerXAnchor),
                panel.topAnchor.constraint(greaterThanOrEqualTo: safeArea.topAnchor, constant: 8)
            ]
            if case .url? = self.content, !isRunningOnMac {
                constraints.append(panel.bottomAnchor.constraint(equalTo: self.view.keyboardLayoutGuide.topAnchor, constant: -10))
            } else {
                constraints.append(panel.centerYAnchor.constraint(equalTo: safeArea.centerYAnchor))
                constraints.append(panel.bottomAnchor.constraint(lessThanOrEqualTo: safeArea.bottomAnchor, constant: -8))
            }
            NSLayoutConstraint.activate(constraints)
            container = panel
            verticalGuide = panel.layoutMarginsGuide
            panel.insetsLayoutMarginsFromSafeArea = false
            panel.directionalLayoutMargins = .zero
        } else {
            container = self.view
            verticalGuide = self.view.safeAreaLayoutGuide
        }
        container.backgroundColor = palette.map { UIColor(rgb: $0.surface) } ?? surface
        if let palette {
            container.layer.borderWidth = 0.5
            container.layer.borderColor = UIColor(rgb: palette.border).withAlphaComponent(0.55).cgColor
        }

        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = false
        let list = UIStackView()
        list.axis = .vertical
        list.spacing = 8
        container.addSubview(scroll)
        scroll.addSubview(list)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        list.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: verticalGuide.topAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: verticalGuide.bottomAnchor),
            list.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
            list.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -12),
            list.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            list.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            list.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
        if self.isPanel {
            let fit = scroll.heightAnchor.constraint(equalTo: list.heightAnchor, constant: 24)
            fit.priority = .defaultHigh
            fit.isActive = true
        }

        let title = UILabel()
        title.text = self.heading
        title.textColor = textColor
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 0
        title.accessibilityTraits.insert(.header)
        list.addArrangedSubview(title)
        list.setCustomSpacing(16, after: title)
        switch self.content {
        case let .message(message):
            let label = UILabel()
            label.text = message
            label.textColor = textColor.withAlphaComponent(self.dark ? 0.88 : 0.78)
            label.font = .preferredFont(forTextStyle: .body)
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
            list.addArrangedSubview(label)
            list.setCustomSpacing(16, after: label)
        case let .url(initial, _):
            let field = UITextField()
            field.text = initial
            field.attributedPlaceholder = NSAttributedString(string: "https://…", attributes: [
                .foregroundColor: textColor.withAlphaComponent(self.dark ? 0.65 : 0.60)
            ])
            field.accessibilityLabel = self.heading
            field.textColor = textColor
            field.backgroundColor = rowColor
            field.tintColor = accent
            field.font = .preferredFont(forTextStyle: .body)
            field.adjustsFontForContentSizeCategory = true
            field.layer.cornerRadius = 14
            field.layer.cornerCurve = .continuous
            field.layer.borderWidth = 0.5
            field.layer.borderColor = accent.withAlphaComponent(0.52).cgColor
            field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 1))
            field.leftViewMode = .always
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.textContentType = .URL
            field.clearButtonMode = .whileEditing
            field.returnKeyType = .go
            field.enablesReturnKeyAutomatically = true
            field.delegate = self
            field.addTarget(self, action: #selector(self.updateSubmit), for: .editingChanged)
            self.urlField = field
            field.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
            list.addArrangedSubview(field)

            var configuration = UIButton.Configuration.filled()
            configuration.cornerStyle = .medium
            configuration.title = GGStrings.Music.save
            configuration.baseBackgroundColor = palette.map { UIColor(rgb: $0.action) } ?? accent
            configuration.baseForegroundColor = .white
            let submit = GGMusicControlButton(frame: .zero)
            submit.configuration = configuration
            submit.addTarget(self, action: #selector(self.submitURL), for: .touchUpInside)
            submit.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
            self.submitButton = submit
            list.addArrangedSubview(submit)
            self.updateSubmit()
        case nil:
            break
        }
        for option in self.choices {
            var configuration = UIButton.Configuration.filled()
            configuration.cornerStyle = .medium
            let isConfirmation: Bool
            if case .message = self.content { isConfirmation = true } else { isConfirmation = false }
            configuration.baseBackgroundColor = isConfirmation ? (palette.map { UIColor(rgb: $0.action) } ?? accent) : rowColor
            configuration.baseForegroundColor = isConfirmation ? .white : option.destructive ? .systemRed : textColor
            configuration.title = option.title
            configuration.subtitle = option.details
            configuration.imagePadding = 14
            configuration.image = UIImage(systemName: option.icon)?.withTintColor(isConfirmation ? .white : option.destructive ? .systemRed : accent, renderingMode: .alwaysOriginal)
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 12)
            let button = GGMusicControlButton(frame: .zero)
            button.configuration = configuration
            button.addAction(UIAction { [weak self] _ in
                self?.close(completion: option.action)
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
        close.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside)
        close.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        list.addArrangedSubview(close)
    }

    override var canBecomeFirstResponder: Bool { return true }

    /// Escape closes the window, as everywhere on a Mac.
    override var keyCommands: [UIKeyCommand]? {
        return [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(self.escapePressed))]
    }

    @objc private func escapePressed() { self.close() }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if self.urlField == nil, isRunningOnMac { self.becomeFirstResponder() }
        if !self.focusedURL, let field = self.urlField {
            self.focusedURL = true
            field.becomeFirstResponder()
        }
    }

    @objc private func updateSubmit() {
        self.submitButton?.isEnabled = self.urlField?.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    @objc private func submitURL() {
        guard case let .url(_, submit) = self.content, let value = self.urlField?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, self.submitButton?.isEnabled == true else { return }
        self.submitButton?.isEnabled = false
        self.close { submit(value) }
    }

    private func close(completion: (() -> Void)? = nil) {
        guard !self.closing else { return }
        self.closing = true
        self.view.endEditing(true)
        self.dismiss(animated: true, completion: completion)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        self.submitURL()
        return false
    }
}
