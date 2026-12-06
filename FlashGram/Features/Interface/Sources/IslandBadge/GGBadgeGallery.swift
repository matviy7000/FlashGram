import Foundation
import UIKit
import UniformTypeIdentifiers
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import ItemListUI
import PresentationDataUtils
import ZipArchive
import GGCore

/// «Бейджи»: the bundled Ghostgram badge plus the user's own, selection, the studio, sharing
/// (`.ggbadge` = the old Ghostgram's JSON package, `GGBadgePackage`; the zip of earlier builds is
/// still read), import from a file, a link or a chat. Thumbnails are
/// the badges' `render.png`, decoded once into the store's cache — never per rebuild.
enum GGBadgeGallery {
    static let bundledId = "telegram"
    private static let maxImportBytes = 8 * 1024 * 1024

    static func makeScreen(context: AccountContext) -> ViewController {
        weak var controllerRef: ViewController?
        let documents = Promise<[GGBadgeDocument]>([])
        documents.set(GGBadgeStore.shared.documents)
        let box = GGBadgeGalleryBox()
        let update = documents.get()
        |> deliverOnMainQueue
        |> map { value -> Void in
            box.documents = value
            return Void()
        }

        let actions = GGListActions(select: { id in
            switch id {
            case "create":
                GGBadgeGallery.openStudio(context: context, from: controllerRef, document: nil)
            case "importLink":
                GGBadgeGallery.importFromLink(context: context, from: controllerRef)
            case "importFile":
                GGBadgeGallery.importFromFile(context: context, from: controllerRef)
            default:
                GGBadgeGallery.presentBadgeActions(id: id, document: box.documents.first(where: { $0.id == id }), context: context, from: controllerRef)
            }
        })
        let controller = ggMakeInterfaceList(context: context, title: { GGStrings.Interface.Badge.galleryTitle }, update: update, sections: { _ in
            let selection = InterfaceSettings.islandBadgeSelection.value
            let isOn = InterfaceSettings.islandBadge.value
            var rows: [GGListRow] = [.header(GGStrings.Interface.Badge.galleryHeader)]
            let bundledLabel = (isOn && !GGBadgeStore.isValidId(selection)) ? GGStrings.Interface.Badge.selectedLabel : ""
            rows.append(.disclosure(id: GGBadgeGallery.bundledId, title: GGStrings.Interface.Badge.bundledName, label: bundledLabel, icon: GGBadgeGallery.thumbnail(selection: GGBadgeGallery.bundledId)))
            for document in box.documents {
                let label = (isOn && selection == document.id) ? GGStrings.Interface.Badge.selectedLabel : ""
                rows.append(.disclosure(id: document.id, title: document.name, label: label, icon: GGBadgeGallery.thumbnail(selection: document.id)))
            }
            rows.append(.footer(GGStrings.Interface.Badge.galleryFooter))
            return [
                GGListSection(rows),
                GGListSection([
                    .action(id: "create", title: GGStrings.Interface.Badge.create, isDestructive: false),
                    .action(id: "importFile", title: GGStrings.Interface.Badge.importFile, isDestructive: false),
                    .action(id: "importLink", title: GGStrings.Interface.Badge.importLink, isDestructive: false)
                ])
            ]
        }, actions: actions)
        controllerRef = controller
        return controller
    }

    /// 52 pt wide: what fits the icon column of a list row.
    private static let thumbnails = Atomic<[String: UIImage]>(value: [:])

    static func thumbnail(selection: String) -> UIImage? {
        guard let image = GGBadgeStore.shared.image(selection: selection) else {
            return nil
        }
        let key = "\(selection)|\(ObjectIdentifier(image).hashValue)"
        if let cached = GGBadgeGallery.thumbnails.with({ $0[key] }) {
            return cached
        }
        let width: CGFloat = 52.0
        let size = CGSize(width: width, height: floor(width * GGBadgeDocument.canvasSize.height / GGBadgeDocument.canvasSize.width))
        guard let thumbnail = generateImage(size, rotatedContext: { contextSize, context in
            let rect = CGRect(origin: CGPoint(), size: contextSize)
            context.clear(rect)
            // The island behind it, as on the phone.
            context.setFillColor(UIColor.black.cgColor)
            context.addPath(UIBezierPath(roundedRect: rect, cornerRadius: contextSize.height * 0.5).cgPath)
            context.fillPath()
            UIGraphicsPushContext(context)
            image.draw(in: rect)
            UIGraphicsPopContext()
        }) else {
            return nil
        }
        let _ = GGBadgeGallery.thumbnails.modify { current in
            var updated = current
            updated[key] = thumbnail
            return updated
        }
        return thumbnail
    }

    private static func select(_ id: String) {
        InterfaceSettings.islandBadgeSelection.set(id)
        InterfaceSettings.islandBadge.set(true)
    }

    private static func presentBadgeActions(id: String, document: GGBadgeDocument?, context: AccountContext, from controller: ViewController?) {
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        var buttons: [(title: String, isDestructive: Bool, action: () -> Void)] = []
        buttons.append((GGStrings.Interface.Badge.select, false, {
            GGBadgeGallery.select(id)
        }))
        if let document {
            buttons.append((GGStrings.Interface.Badge.edit, false, {
                GGBadgeGallery.openStudio(context: context, from: controller, document: document)
            }))
            buttons.append((GGStrings.Interface.Common.rename, false, {
                ggPresentTextPrompt(from: controller, title: GGStrings.Interface.Badge.namePrompt, text: document.name, placeholder: GGStrings.Interface.Badge.defaultName, cancel: presentationData.strings.Common_Cancel, done: presentationData.strings.Common_Done, completion: { text in
                    let trimmed = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
                    if trimmed.isEmpty {
                        return
                    }
                    var updated = document
                    updated.name = trimmed
                    guard let render = GGBadgeStore.shared.image(selection: document.id) else {
                        return
                    }
                    let _ = GGBadgeStore.shared.save(updated, render: render).start()
                })
            }))
            buttons.append((GGStrings.Interface.Badge.share, false, {
                GGBadgeGallery.share(document, from: controller)
            }))
            buttons.append((presentationData.strings.Common_Delete, true, {
                ggConfirmDestructive(context: context, from: controller, title: GGStrings.Interface.Badge.deleteTitle, text: GGStrings.Interface.Badge.deleteText(name: document.name), confirm: presentationData.strings.Common_Delete, action: {
                    if InterfaceSettings.islandBadgeSelection.value == document.id {
                        InterfaceSettings.islandBadgeSelection.reset()
                    }
                    let _ = GGBadgeStore.shared.delete(document.id).start()
                })
            }))
        }
        ggPresentActionSheet(context: context, from: controller, buttons: buttons)
    }

    /// The badge's pictures are read and decoded off the main thread first; the studio opens with them.
    static func openStudio(context: AccountContext, from controller: ViewController?, document: GGBadgeDocument?) {
        let _ = (Signal<[String: UIImage], NoError> { subscriber in
            var assets: [String: UIImage] = [:]
            if let document {
                for layer in document.layers {
                    if let name = layer.fileName, assets[name] == nil, let image = GGBadgeStore.shared.assetImage(name, badgeId: document.id) {
                        assets[name] = image
                    }
                }
            }
            subscriber.putNext(assets)
            subscriber.putCompletion()
            return EmptyDisposable
        }
        |> runOn(ggInterfaceQueue)
        |> deliverOnMainQueue).start(next: { [weak controller] assets in
            let studio = GGBadgeStudioController(context: context, document: document, assets: assets, completion: { saved in
                GGBadgeGallery.select(saved.id)
                GGIslandBadge.shared.reloadImage()
            })
            (controller?.navigationController as? NavigationController)?.pushViewController(studio)
        })
    }

    // MARK: Sharing

    private static func share(_ document: GGBadgeDocument, from controller: ViewController?) {
        let _ = (GGBadgeGallery.archive(document)
        |> deliverOnMainQueue).start(next: { url in
            guard let url else {
                return
            }
            let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            activity.completionWithItemsHandler = { _, _, _, _ in
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            }
            ggPresentNative(activity, from: controller)
        })
    }

    /// `<tmp>/<name>.ggbadge`: the JSON package the old Ghostgram reads and writes
    /// (`GGBadgePackage`), pictures inline; `render.png` is re-made on import.
    private static func archive(_ document: GGBadgeDocument) -> Signal<URL?, NoError> {
        let source = GGBadgeStore.shared.badgeDirectory(document.id)
        return Signal { subscriber in
            let imageLayers = document.layers.filter { $0.kind == .image }
            guard let source, GGSafeUnzip.isSafeTree(source),
                imageLayers.allSatisfy({ $0.fileName != nil }),
                let assets = GGPackageAssetFiles.read(Array(Set(imageLayers.compactMap { $0.fileName })),
                    from: URL(fileURLWithPath: source).appendingPathComponent("assets", isDirectory: true),
                    maximumCount: GGBadgeDocument.maxLayers, maximumFileBytes: GGBadgePackage.maxAssetBytes,
                    maximumTotalBytes: GGBadgePackage.maxPackageBytes) else {
                subscriber.putNext(nil)
                subscriber.putCompletion()
                return EmptyDisposable
            }
            guard let package = GGBadgePackage.encode(document, assets: assets) else {
                subscriber.putNext(nil)
                subscriber.putCompletion()
                return EmptyDisposable
            }
            let staging = (NSTemporaryDirectory() as NSString).appendingPathComponent("gg-badge-" + UUID().uuidString)
            try? FileManager.default.createDirectory(atPath: staging, withIntermediateDirectories: true, attributes: nil)
            let safeName = document.name.components(separatedBy: CharacterSet.alphanumerics.inverted).joined(separator: "_")
            let destination = (staging as NSString).appendingPathComponent((safeName.isEmpty ? "badge" : safeName) + "." + GGBadgePackage.fileExtension)
            if (try? package.write(to: URL(fileURLWithPath: destination), options: .atomic)) != nil {
                subscriber.putNext(URL(fileURLWithPath: destination))
            } else {
                try? FileManager.default.removeItem(atPath: staging)
                subscriber.putNext(nil)
            }
            subscriber.putCompletion()
            return EmptyDisposable
        }
        |> runOn(ggInterfaceQueue)
    }

    // MARK: Import

    private static func importFromLink(context: AccountContext, from controller: ViewController?) {
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        ggPresentTextPrompt(from: controller, title: GGStrings.Interface.Badge.importLink, message: GGStrings.Interface.Badge.importLinkText, text: "", placeholder: "https://", keyboard: .URL, cancel: presentationData.strings.Common_Cancel, done: presentationData.strings.Common_Done, completion: { text in
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            // HTTPS only: an http link to a badge would be fetched in the clear and could be swapped
            // on the way. `GGNetwork` itself refuses http; refusing here says so in the right place.
            guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "https", url.host != nil else {
                GGBadgeGallery.showError(context: context, from: controller, text: GGStrings.Interface.Badge.errorLink)
                return
            }
            let _ = (GGNetwork.shared.fetch(GGNetworkRequest(url: url, maxBytes: GGBadgeGallery.maxImportBytes))
            |> deliverOnMainQueue).start(next: { response in
                guard let data = response.data else {
                    GGBadgeGallery.showError(context: context, from: controller, text: GGStrings.Interface.Badge.errorDownload)
                    return
                }
                GGBadgeGallery.importData(data, name: url.deletingPathExtension().lastPathComponent, context: context, from: controller)
            }, error: { error in
                GGBadgeGallery.showError(context: context, from: controller, text: error == .tooLarge ? GGStrings.Interface.Badge.errorTooLarge : GGStrings.Interface.Badge.errorDownload)
            })
        })
    }

    private static func importFromFile(context: AccountContext, from controller: ViewController?) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        let delegate = GGBadgeDocumentPickerDelegate(completion: { url in
            GGBadgeGallery.importFile(url, context: context, from: controller)
        })
        picker.delegate = delegate
        objc_setAssociatedObject(picker, &ggBadgePickerDelegateKey, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        ggPresentNative(picker, from: controller)
    }

    /// A local file: from the document picker, or a `.ggbadge` tapped in a chat. Read off the main thread.
    static func importFile(_ url: URL, context: AccountContext, from controller: ViewController?) {
        let _ = (Signal<Result<Data, GGPackageAssetFiles.ReadError>, NoError> { subscriber in
            subscriber.putNext(GGPackageAssetFiles.readFile(url, maximumBytes: GGBadgeGallery.maxImportBytes))
            subscriber.putCompletion()
            return EmptyDisposable
        }
        |> runOn(ggInterfaceQueue)
        |> deliverOnMainQueue).start(next: { result in
            switch result {
            case let .success(data):
                GGBadgeGallery.importData(data, name: url.deletingPathExtension().lastPathComponent, context: context, from: controller)
            case let .failure(error):
                GGBadgeGallery.showError(context: context, from: controller, text: error == .tooLarge ? GGStrings.Interface.Badge.errorTooLarge : GGStrings.Interface.Badge.errorInvalid)
            }
        })
    }

    /// A `.ggbadge` becomes a badge as it was made — the JSON package of the old Ghostgram (and of
    /// this one, `GGBadgePackage`) or the zip archive of earlier builds; a picture becomes a
    /// one-picture badge that fills the pill. Either way it is re-rendered here, nothing from the
    /// file is trusted as a finished image.
    private static func importData(_ data: Data, name: String, context: AccountContext, from controller: ViewController?) {
        let isZip = data.count > 4 && data.prefix(4) == Data([0x50, 0x4B, 0x03, 0x04])
        if !isZip, let first = data.first(where: { !($0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D || $0 == 0xEF || $0 == 0xBB || $0 == 0xBF) }), first == UInt8(ascii: "{") {
            let _ = (Signal<(document: GGBadgeDocument, assets: [(String, UIImage)])?, NoError> { subscriber in
                subscriber.putNext(GGBadgePackage.decode(data))
                subscriber.putCompletion()
                return EmptyDisposable
            }
            |> runOn(ggInterfaceQueue)
            |> deliverOnMainQueue).start(next: { result in
                guard let result else {
                    GGBadgeGallery.showError(context: context, from: controller, text: GGStrings.Interface.Badge.errorInvalid)
                    return
                }
                GGBadgeGallery.finishImport(result.document, assets: result.assets, context: context, from: controller)
            })
            return
        }
        if isZip {
            let _ = (GGBadgeGallery.unpack(data)
            |> deliverOnMainQueue).start(next: { result in
                guard let (document, assets) = result else {
                    GGBadgeGallery.showError(context: context, from: controller, text: GGStrings.Interface.Badge.errorInvalid)
                    return
                }
                GGBadgeGallery.finishImport(document, assets: assets, context: context, from: controller)
            })
            return
        }
        // A picture: decoded off the main thread, at most 900 px, never whole.
        let _ = (Signal<UIImage?, NoError> { subscriber in
            subscriber.putNext(GGBadgeImages.decode(data))
            subscriber.putCompletion()
            return EmptyDisposable
        }
        |> runOn(ggInterfaceQueue)
        |> deliverOnMainQueue).start(next: { image in
            guard let image else {
                GGBadgeGallery.showError(context: context, from: controller, text: GGStrings.Interface.Badge.errorInvalid)
                return
            }
            let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
            var document = GGBadgeDocument.new(name: trimmed.isEmpty ? GGStrings.Interface.Badge.defaultName : trimmed, text: "")
            document.layers = []
            GGBadgeGallery.finishImport(document, assets: [("picture", image)], context: context, from: controller)
        })
    }

    /// Stores the assets under the new badge (PNG files, off the main thread), renders and saves it,
    /// selects it.
    private static func finishImport(_ source: GGBadgeDocument, assets: [(String, UIImage)], context: AccountContext, from controller: ViewController?) {
        var document = source
        document.id = "custom." + UUID().uuidString.lowercased()
        var renamed: [String: String] = [:]
        var images: [String: UIImage] = [:]
        for (oldName, image) in assets {
            let name = UUID().uuidString.lowercased() + ".png"
            renamed[oldName] = name
            images[name] = image
        }
        if document.layers.isEmpty, let stored = renamed["picture"] {
            document.layers = [.makeImage(stored, fitMode: .fill)]
        } else {
            for index in document.layers.indices where document.layers[index].kind == .image {
                guard let old = document.layers[index].fileName, let stored = renamed[old] else {
                    GGBadgeGallery.showError(context: context, from: controller, text: GGStrings.Interface.Badge.errorInvalid)
                    return
                }
                document.layers[index].fileName = stored
            }
        }
        guard let render = GGBadgeRenderer.render(document, assets: { images[$0] }) else {
            GGBadgeGallery.showError(context: context, from: controller, text: GGStrings.Interface.Badge.errorInvalid)
            return
        }
        let _ = (GGBadgeStore.shared.importDocument(document, render: render, assets: images)
        |> deliverOnMainQueue).start(next: { success in
            guard success else {
                GGBadgeGallery.showError(context: context, from: controller, text: GGStrings.Interface.Badge.errorInvalid)
                return
            }
            GGBadgeGallery.select(document.id)
            GGIslandBadge.shared.reloadImage()
            controller?.present(ggToast(context: context, text: GGStrings.Interface.Badge.imported), in: .window(.root))
        })
    }

    /// Limits: ≤ 64 entries, each ≤ 4 MB, ≤ 12 MB unpacked, compression ≤ 250×, `badge.json` ≤ 256 KB,
    /// assets are PNG/JPEG pictures referenced by the document.
    private static func unpack(_ data: Data) -> Signal<(GGBadgeDocument, [(String, UIImage)])?, NoError> {
        return Signal { subscriber in
            let staging = (NSTemporaryDirectory() as NSString).appendingPathComponent("gg-badge-in-" + UUID().uuidString)
            defer {
                try? FileManager.default.removeItem(atPath: staging)
            }
            try? FileManager.default.createDirectory(atPath: staging, withIntermediateDirectories: true, attributes: nil)
            let archivePath = (staging as NSString).appendingPathComponent("in.zip")
            let content = (staging as NSString).appendingPathComponent("content")
            func fail() {
                subscriber.putNext(nil)
                subscriber.putCompletion()
            }
            guard (try? data.write(to: URL(fileURLWithPath: archivePath))) != nil, let entries = SSZipArchive.getEntriesForFile(atPath: archivePath), entries.count <= 64 else {
                fail()
                return EmptyDisposable
            }
            var total = 0
            for entry in entries {
                if entry.uncompressedSize > 4 * 1024 * 1024 {
                    fail()
                    return EmptyDisposable
                }
                total += Int(entry.uncompressedSize)
            }
            if total > 12 * 1024 * 1024 || Double(total) / Double(max(1, data.count)) > 250.0 {
                fail()
                return EmptyDisposable
            }
            // Never through a symbolic link, never out of the directory (GGSafeUnzip).
            guard GGSafeUnzip.unzip(archive: archivePath, to: content) else {
                fail()
                return EmptyDisposable
            }
            var root = content
            if !FileManager.default.fileExists(atPath: (root as NSString).appendingPathComponent("badge.json")), let items = try? FileManager.default.contentsOfDirectory(atPath: root), items.count == 1 {
                root = (root as NSString).appendingPathComponent(items[0])
            }
            let jsonPath = (root as NSString).appendingPathComponent("badge.json")
            guard let json = try? Data(contentsOf: URL(fileURLWithPath: jsonPath)), json.count <= 256 * 1024,
                var document = try? JSONDecoder().decode(GGBadgeDocument.self, from: json),
                document.version == GGBadgeDocument.formatVersion, !document.layers.isEmpty,
                document.layers.count <= GGBadgeDocument.maxLayers else {
                fail()
                return EmptyDisposable
            }
            GGBadgePackage.normalize(&document)
            document.name = String(document.name.prefix(40))
            var assets: [(String, UIImage)] = []
            let names = Set(document.layers.filter { $0.kind == .image }.compactMap { $0.fileName })
            guard GGPackageAssetNames.areValid(Array(names), maximumCount: GGBadgeDocument.maxLayers) else {
                fail()
                return EmptyDisposable
            }
            for layer in document.layers where layer.kind == .image {
                guard let name = layer.fileName, GGPackageAssetNames.isValid(name) else {
                    fail()
                    return EmptyDisposable
                }
                if assets.contains(where: { $0.0 == name }) {
                    continue
                }
                let path = ((root as NSString).appendingPathComponent("assets") as NSString).appendingPathComponent(name)
                guard let image = GGBadgeImages.decode(url: URL(fileURLWithPath: path)) else {
                    fail()
                    return EmptyDisposable
                }
                assets.append((name, image))
            }
            subscriber.putNext((document, assets))
            subscriber.putCompletion()
            return EmptyDisposable
        }
        |> runOn(ggInterfaceQueue)
    }

    private static func showError(context: AccountContext, from controller: ViewController?, text: String) {
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        controller?.present(textAlertController(context: context, title: nil, text: text, actions: [TextAlertAction(type: .defaultAction, title: presentationData.strings.Common_OK, action: {})]), in: .window(.root))
    }
}

private final class GGBadgeGalleryBox {
    var documents: [GGBadgeDocument] = []
}

private var ggBadgePickerDelegateKey: UInt8 = 0

final class GGBadgeDocumentPickerDelegate: NSObject, UIDocumentPickerDelegate {
    private let completion: (URL) -> Void

    init(completion: @escaping (URL) -> Void) {
        self.completion = completion
        super.init()
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else {
            return
        }
        self.completion(url)
    }
}

enum GGBadgeImages {
    /// Pictures are kept at most 900 px on the long side: the pill is 279×66 px at 3x.
    static let maxPixelSize = 900

    /// A picture from outside (a `.ggbadge`, a file, a link, the photo library) decoded straight to at
    /// most 900 px — never whole, so a 30000×30000 PNG neither hangs nor kills the app — and refused
    /// past 100 MP. Off the main thread.
    static func decode(_ data: Data) -> UIImage? {
        return GGImageDecoding.thumbnail(data: data, maxPixelSize: GGBadgeImages.maxPixelSize, maxSourcePixels: GGImageDecoding.maxPictureSourcePixels)
    }

    static func decode(url: URL) -> UIImage? {
        return GGImageDecoding.thumbnail(url: url, maxPixelSize: GGBadgeImages.maxPixelSize, maxSourcePixels: GGImageDecoding.maxPictureSourcePixels)
    }
}
