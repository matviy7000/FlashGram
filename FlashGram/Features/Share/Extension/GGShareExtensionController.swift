import UIKit
import UniformTypeIdentifiers
import GGShareLink

/// «Share → FlashGram» in other apps. It only collects what is shared and hands it to the app, where the chat is chosen: the
/// accounts are in the app's own storage, which an extension cannot open.
@objc(GGShareExtensionController)
final class GGShareExtensionController: UIViewController {
    private let card = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private let indicator = UIActivityIndicatorView(style: .medium)
    private let label = UILabel()
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FlashGram-Share-" + UUID().uuidString, isDirectory: true)
    private var sender_: GGShareSender?
    private var didStart = false
    private var didFinish = false

    override func viewDidLoad() {
        super.viewDidLoad()
        self.view.backgroundColor = UIColor.black.withAlphaComponent(0.25)
        self.card.layer.cornerRadius = 24
        self.card.layer.cornerCurve = .continuous
        self.card.clipsToBounds = true
        self.label.text = Self.text(.opening)
        self.label.font = .preferredFont(forTextStyle: .subheadline)
        self.label.textAlignment = .center
        self.label.numberOfLines = 0
        self.indicator.startAnimating()
        let stack = UIStackView(arrangedSubviews: [self.indicator, self.label])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        self.card.translatesAutoresizingMaskIntoConstraints = false
        self.view.addSubview(self.card)
        self.card.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            self.card.centerXAnchor.constraint(equalTo: self.view.centerXAnchor),
            self.card.centerYAnchor.constraint(equalTo: self.view.centerYAnchor),
            self.card.widthAnchor.constraint(lessThanOrEqualToConstant: 280),
            self.card.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
            stack.topAnchor.constraint(equalTo: self.card.contentView.topAnchor, constant: 22),
            stack.bottomAnchor.constraint(equalTo: self.card.contentView.bottomAnchor, constant: -22),
            stack.leadingAnchor.constraint(equalTo: self.card.contentView.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: self.card.contentView.trailingAnchor, constant: -20)
        ])
        self.view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.close)))
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !self.didStart else { return }
        self.didStart = true
        let providers = (self.extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        GGShareCollector(folder: self.folder).collect(Array(providers.prefix(GGShareManifest.maximumItems))) { [weak self] manifest, files in
            DispatchQueue.main.async { self?.send(manifest, files: files) }
        }
    }

    private func send(_ manifest: GGShareManifest, files: [URL]) {
        guard !self.didFinish else { return }
        guard !manifest.items.isEmpty else { self.fail(.nothing); return }
        let sender = GGShareSender(manifest: manifest, files: files, key: GGShareLink.key())
        self.sender_ = sender
        // iOS suspends this process as soon as FlashGram comes to the front, and the app still has to fetch the files.
        let done = DispatchSemaphore(value: 0)
        ProcessInfo.processInfo.performExpiringActivity(withReason: "FlashGram.Share") { expired in
            if expired { done.signal() } else { _ = done.wait(timeout: .now() + 60.0) }
        }
        sender.start(started: { [weak self] port in
            DispatchQueue.main.async {
                guard let self, let port, let url = GGShareLink.url(id: sender.id, port: port), self.openApp(url) else {
                    sender.cancel()
                    return
                }
            }
        }, finished: { [weak self] success in
            done.signal()
            DispatchQueue.main.async {
                if success { self?.finish() } else { self?.fail(.failed) }
            }
        })
        // The app did not come: it is being replaced, or nobody is signed in.
        DispatchQueue.main.asyncAfter(deadline: .now() + 55.0) { sender.cancel() }
    }

    /// A share extension has no method of its own for this. Telegram's opens links the same way (`ShareRootController`).
    private func openApp(_ url: URL) -> Bool {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(url, options: [:], completionHandler: nil)
                return true
            }
            responder = current.next
        }
        return false
    }

    private func fail(_ text: Text) {
        guard !self.didFinish else { return }
        self.indicator.stopAnimating()
        self.indicator.isHidden = true
        self.label.text = Self.text(text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.close() }
    }

    @objc private func close() {
        self.sender_?.cancel()
        self.finish()
    }

    private func finish() {
        guard !self.didFinish else { return }
        self.didFinish = true
        try? FileManager.default.removeItem(at: self.folder)
        self.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    // MARK: Texts

    private enum Text { case opening, nothing, failed }

    /// The extension does not link the app's string tables: these three lines are all it shows.
    private static func text(_ text: Text) -> String {
        let language = Locale.preferredLanguages.first.map { String($0.prefix(2)) } ?? "en"
        switch (text, language) {
        case (.opening, "uk"): return "Відкриваю FlashGram…"
        case (.opening, "ru"): return "Открываю FlashGram…"
        case (.opening, "ar"): return "جارٍ فتح FlashGram…"
        case (.opening, _): return "Opening FlashGram…"
        case (.nothing, "uk"): return "Цим поділитися не вдасться."
        case (.nothing, "ru"): return "Этим поделиться не получится."
        case (.nothing, "ar"): return "لا يمكن مشاركة هذا."
        case (.nothing, _): return "This can’t be shared."
        case (.failed, "uk"): return "FlashGram не відповів. Відкрийте його й спробуйте ще раз."
        case (.failed, "ru"): return "FlashGram не ответил. Откройте его и попробуйте ещё раз."
        case (.failed, "ar"): return "لم يستجب FlashGram. افتحه وحاول مرة أخرى."
        case (.failed, _): return "FlashGram did not answer. Open it and try again."
        }
    }
}

/// Copies the shared files to the extension's folder, one after another: a dozen videos must not be read at once.
private final class GGShareCollector {
    private let folder: URL
    private var items: [GGShareManifest.Item] = []
    private var files: [URL] = []

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func collect(_ providers: [NSItemProvider], completion: @escaping (GGShareManifest, [URL]) -> Void) {
        guard let provider = providers.first else {
            completion(GGShareManifest(items: self.items), self.files)
            return
        }
        self.load(provider) {
            DispatchQueue.main.async { self.collect(Array(providers.dropFirst()), completion: completion) }
        }
    }

    private func load(_ provider: NSItemProvider, completion: @escaping () -> Void) {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        // A web page and a text offer data too, and have to arrive as a link and a message.
        for wanted in [UTType.movie, .audio, .image] {
            if let type = types.first(where: { $0.conforms(to: wanted) }) {
                self.loadFile(provider, type: type, completion: completion)
                return
            }
        }
        if let type = types.first(where: { $0.conforms(to: .data) && !$0.conforms(to: .url) && !$0.conforms(to: .text) }) {
            self.loadFile(provider, type: type, completion: completion)
        } else if types.contains(where: { $0.conforms(to: .fileURL) }) {
            self.loadItem(provider, type: .fileURL, completion: completion)
        } else if types.contains(where: { $0.conforms(to: .url) }) {
            self.loadItem(provider, type: .url, completion: completion)
        } else if let type = types.first(where: { $0.conforms(to: .text) }) {
            // A plain text is a message; a contact or a source file stays a file.
            if type.conforms(to: .plainText) && !type.conforms(to: .sourceCode) && provider.suggestedName == nil {
                self.loadItem(provider, type: type, completion: completion)
            } else {
                self.loadFile(provider, type: type, completion: completion)
            }
        } else {
            completion()
        }
    }

    private func loadFile(_ provider: NSItemProvider, type: UTType, completion: @escaping () -> Void) {
        provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
            // The file is gone once this returns.
            if let url, self.add(url, name: self.name(of: provider, url: url, type: type), type: type) {
                completion()
            } else {
                self.loadItem(provider, type: type, completion: completion)
            }
        }
    }

    /// An app may give an object, for one a screenshot that was not saved, rather than a file.
    private func loadItem(_ provider: NSItemProvider, type: UTType, completion: @escaping () -> Void) {
        provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
            defer { completion() }
            if let url = item as? URL {
                if url.isFileURL {
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    let fileType = UTType(filenameExtension: url.pathExtension) ?? (type.conforms(to: .url) ? .data : type)
                    _ = self.add(url, name: url.lastPathComponent, type: fileType)
                } else {
                    self.items.append(.init(.url, text: url.absoluteString))
                }
            } else if let image = item as? UIImage {
                if let data = image.pngData() { self.add(data, name: self.name(of: provider, url: nil, type: .png), type: .png) }
            } else if let text = (item as? String) ?? (item as? NSAttributedString)?.string {
                if !text.isEmpty { self.items.append(.init(.text, text: text)) }
            } else if let data = item as? Data, !data.isEmpty {
                if type.conforms(to: .plainText), let text = String(data: data, encoding: .utf8) {
                    self.items.append(.init(.text, text: text))
                } else if type.conforms(to: .url), !type.conforms(to: .fileURL), let url = URL(dataRepresentation: data, relativeTo: nil) {
                    self.items.append(.init(.url, text: url.absoluteString))
                } else {
                    self.add(data, name: self.name(of: provider, url: nil, type: type), type: type)
                }
            }
        }
    }

    private func name(of provider: NSItemProvider, url: URL?, type: UTType) -> String {
        var name = provider.suggestedName ?? url?.lastPathComponent ?? "file"
        if (name as NSString).pathExtension.isEmpty,
           let ext = url.map(\.pathExtension).flatMap({ $0.isEmpty ? nil : $0 }) ?? type.preferredFilenameExtension {
            name += "." + ext
        }
        return GGShareManifest.safeName(name)
    }

    private func add(_ url: URL, name: String, type: UTType) -> Bool {
        let copy = self.folder.appendingPathComponent(String(self.files.count))
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              (try? FileManager.default.copyItem(at: url, to: copy)) != nil,
              let size = (try? copy.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return false }
        self.files.append(copy)
        self.items.append(.init(file: name, type: type.identifier, size: Int64(size)))
        return true
    }

    private func add(_ data: Data, name: String, type: UTType) {
        let copy = self.folder.appendingPathComponent(String(self.files.count))
        guard (try? data.write(to: copy)) != nil else { return }
        self.files.append(copy)
        self.items.append(.init(file: name, type: type.identifier, size: Int64(data.count)))
    }
}
