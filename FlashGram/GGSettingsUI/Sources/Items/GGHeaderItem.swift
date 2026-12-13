import Foundation
import UIKit
import Display
import AsyncDisplayKit
import SwiftSignalKit
import TelegramPresentationData
import TelegramUIPreferences
import ItemListUI
import GGCore

struct GGDashboardTile: Equatable {
    let id: GGMenuEntryId
    let title: String
    let value: String
    let symbol: String
    let color: UInt32
    let highlighted: Bool
    var enabled = true
}

final class GGHeaderItem: ListViewItem, ItemListItem {
    let theme: PresentationTheme
    let fontSize: PresentationFontSize
    let title: String
    let version: String
    let variant: GGFlashThemeVariant
    let tiles: [GGDashboardTile]
    let activate: (GGMenuEntryId) -> Void
    let sectionId: ItemListSectionId
    let isAlwaysPlain: Bool = true

    init(theme: PresentationTheme, fontSize: PresentationFontSize, title: String, version: String, variant: GGFlashThemeVariant,
         tiles: [GGDashboardTile], sectionId: ItemListSectionId, activate: @escaping (GGMenuEntryId) -> Void) {
        self.theme = theme
        self.fontSize = fontSize
        self.title = title
        self.version = version
        self.variant = variant
        self.tiles = tiles
        self.activate = activate
        self.sectionId = sectionId
    }

    func nodeConfiguredForParams(async: @escaping (@escaping () -> Void) -> Void, params: ListViewItemLayoutParams, synchronousLoads: Bool, neighbors: ListViewItemNeighbors, completion: @escaping (ListViewItemNode, @escaping () -> (Signal<Void, NoError>?, (ListViewItemApply) -> Void)) -> Void) {
        async {
            let node = GGHeaderItemNode()
            let (layout, apply) = node.asyncLayout()(self, params)

            node.contentSize = layout.contentSize
            node.insets = layout.insets

            Queue.mainQueue().async {
                completion(node, {
                    return (nil, { _ in apply() })
                })
            }
        }
    }

    func updateNode(async: @escaping (@escaping () -> Void) -> Void, node: @escaping () -> ListViewItemNode, params: ListViewItemLayoutParams, neighbors: ListViewItemNeighbors, animation: ListViewItemUpdateAnimation, completion: @escaping (ListViewItemNodeLayout, @escaping (ListViewItemApply) -> Void) -> Void) {
        Queue.mainQueue().async {
            guard let nodeValue = node() as? GGHeaderItemNode else {
                return
            }
            let makeLayout = nodeValue.asyncLayout()
            async {
                let (layout, apply) = makeLayout(self, params)
                Queue.mainQueue().async {
                    completion(layout, { _ in
                        apply()
                    })
                }
            }
        }
    }
}

private final class GGHeaderItemNode: ListViewItemNode {
    private let card = ASDisplayNode()
    private let versionPill = ASDisplayNode()
    private let markNode: ASImageNode
    private let titleNode: TextNode
    private let versionNode: TextNode
    private var tiles: [UIButton] = []

    private var item: GGHeaderItem?

    init() {
        self.markNode = ASImageNode()
        self.markNode.isLayerBacked = true
        self.markNode.displaysAsynchronously = false
        self.markNode.displayWithoutProcessing = true

        self.titleNode = TextNode()
        self.titleNode.isUserInteractionEnabled = false
        self.titleNode.displaysAsynchronously = false

        self.versionNode = TextNode()
        self.versionNode.isUserInteractionEnabled = false
        self.versionNode.displaysAsynchronously = false

        super.init(layerBacked: false)

        self.card.isLayerBacked = true
        self.versionPill.isLayerBacked = true
        self.addSubnode(self.card)
        self.addSubnode(self.versionPill)
        self.addSubnode(self.markNode)
        self.addSubnode(self.titleNode)
        self.addSubnode(self.versionNode)
    }

    func asyncLayout() -> (_ item: GGHeaderItem, _ params: ListViewItemLayoutParams) -> (ListViewItemNodeLayout, () -> Void) {
        let makeTitleLayout = TextNode.asyncLayout(self.titleNode)
        let makeVersionLayout = TextNode.asyncLayout(self.versionNode)

        return { [weak self] item, params in
            let baseFontSize = item.fontSize.itemListBaseFontSize
            let titleFont = Font.semibold(floor(baseFontSize * 20.0 / 17.0))
            let versionFont = Font.regular(floor(baseFontSize * 14.0 / 17.0))
            let availableWidth = max(1, params.width - params.leftInset - params.rightInset)
            let cardWidth = min(availableWidth - min(20, availableWidth * 0.07), 530)
            let tileInset: CGFloat = 10
            let gap: CGFloat = 7
            let constrainedWidth = max(1, cardWidth - tileInset * 2)
            let tileTitleFont = Font.semibold(baseFontSize * 0.76)
            let titleWidth = item.tiles.map { ($0.title as NSString).size(withAttributes: [.font: tileTitleFont]).width }.max() ?? 0
            let columns = (constrainedWidth - gap) / 2 < ceil(titleWidth) + 52 || baseFontSize > 22 ? 1 : 2
            let rowHeight = max(46, floor(baseFontSize * 2.5))
            let tileCount = item.tiles.count
            let rows = (tileCount + columns - 1) / columns
            let dark = item.theme.overallDarkAppearance
            let flash = item.variant != .off && dark
            let outline = UIColor(rgb: item.variant == .reverseFlash ? 0xb99b23 : 0xc23444)
            let versionColor = flash ? UIColor(rgb: 0xffc33f) : item.theme.list.itemPrimaryTextColor

            let (titleLayout, titleApply) = makeTitleLayout(TextNodeLayoutArguments(attributedString: NSAttributedString(string: item.title, font: titleFont, textColor: item.theme.list.itemPrimaryTextColor), backgroundColor: nil, maximumNumberOfLines: 1, truncationType: .end, constrainedSize: CGSize(width: constrainedWidth, height: CGFloat.greatestFiniteMagnitude), alignment: .center, cutout: nil, insets: UIEdgeInsets()))
            let (versionLayout, versionApply) = makeVersionLayout(TextNodeLayoutArguments(attributedString: NSAttributedString(string: item.version, font: versionFont, textColor: versionColor), backgroundColor: nil, maximumNumberOfLines: 1, truncationType: .end, constrainedSize: CGSize(width: constrainedWidth, height: CGFloat.greatestFiniteMagnitude), alignment: .center, cutout: nil, insets: UIEdgeInsets()))

            let markSize = CGSize(width: ggSettingsHeaderMarkSide, height: ggSettingsHeaderMarkSide)
            let topInset: CGFloat = 24.0
            let startTiles = topInset + markSize.height + 14 + titleLayout.size.height + 15 + versionLayout.size.height + 19
            let height = startTiles + CGFloat(rows) * (rowHeight + gap) + 24
            let layout = ListViewItemNodeLayout(contentSize: CGSize(width: params.width, height: height), insets: UIEdgeInsets())

            return (layout, {
                guard let strongSelf = self else {
                    return
                }
                let previousItem = strongSelf.item
                strongSelf.item = item

                if previousItem?.theme !== item.theme || previousItem?.variant != item.variant {
                    strongSelf.markNode.image = ggSettingsHeaderMark(variant: item.variant)
                }
                let center = params.leftInset + availableWidth * 0.5
                let cardX = center - cardWidth * 0.5
                strongSelf.card.frame = CGRect(x: cardX, y: 6, width: cardWidth, height: height - 23)
                strongSelf.card.cornerRadius = 28
                strongSelf.card.backgroundColor = flash ? UIColor(rgb: item.variant.palette?.surface ?? 0x210b0b, alpha: 0.72) : item.theme.list.itemBlocksBackgroundColor
                strongSelf.card.layer.borderWidth = UIScreenPixel
                strongSelf.card.layer.borderColor = (flash ? outline : item.theme.list.itemBlocksSeparatorColor).cgColor
                let _ = titleApply()
                let _ = versionApply()

                strongSelf.markNode.frame = CGRect(origin: CGPoint(x: floor(center - markSize.width * 0.5), y: topInset), size: markSize)
                strongSelf.markNode.cornerRadius = 15
                strongSelf.markNode.clipsToBounds = true
                strongSelf.titleNode.frame = CGRect(origin: CGPoint(x: floor(center - titleLayout.size.width * 0.5), y: topInset + markSize.height + 14.0), size: titleLayout.size)
                strongSelf.versionNode.frame = CGRect(origin: CGPoint(x: floor(center - versionLayout.size.width * 0.5), y: strongSelf.titleNode.frame.maxY + 15), size: versionLayout.size)
                strongSelf.versionPill.frame = strongSelf.versionNode.frame.insetBy(dx: -10, dy: -4)
                strongSelf.versionPill.cornerRadius = strongSelf.versionPill.frame.height * 0.5
                strongSelf.versionPill.backgroundColor = versionColor.withAlphaComponent(0.13)
                strongSelf.versionPill.layer.borderWidth = UIScreenPixel
                strongSelf.versionPill.layer.borderColor = versionColor.withAlphaComponent(0.65).cgColor

                while strongSelf.tiles.count < tileCount {
                    let button = UIButton(type: .system)
                    button.contentHorizontalAlignment = .leading
                    strongSelf.tiles.append(button)
                    strongSelf.view.addSubview(button)
                }
                let tileWidth = max(1, (constrainedWidth - gap * CGFloat(columns - 1)) / CGFloat(columns))
                for (index, button) in strongSelf.tiles.enumerated() {
                    button.isHidden = index >= tileCount
                    guard item.tiles.indices.contains(index) else { continue }
                    let tile = item.tiles[index]
                    let accent = tile.highlighted ? UIColor(rgb: tile.color) : item.theme.list.itemSecondaryTextColor
                    var configuration = UIButton.Configuration.filled()
                    configuration.cornerStyle = .fixed
                    configuration.background.cornerRadius = 18
                    let symbol = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
                    configuration.image = UIImage(systemName: tile.symbol, withConfiguration: symbol)?.withTintColor(accent, renderingMode: .alwaysOriginal)
                    configuration.imagePadding = 7
                    var title = AttributedString(tile.title)
                    title.font = tileTitleFont
                    var subtitle = AttributedString(tile.value)
                    subtitle.font = Font.regular(baseFontSize * 0.74)
                    subtitle.foregroundColor = accent
                    configuration.attributedTitle = title
                    configuration.attributedSubtitle = subtitle
                    configuration.baseForegroundColor = item.theme.list.itemPrimaryTextColor
                    configuration.baseBackgroundColor = accent.withAlphaComponent(tile.highlighted ? 0.19 : 0.08)
                    configuration.background.strokeWidth = UIScreenPixel
                    configuration.background.strokeColor = accent.withAlphaComponent(tile.highlighted ? 0.70 : 0.30)
                    configuration.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 9, bottom: 5, trailing: 4)
                    button.configuration = configuration
                    button.isEnabled = tile.enabled
                    button.accessibilityLabel = tile.title
                    button.accessibilityValue = tile.value
                    button.addAction(UIAction(identifier: .init("dashboard")) { _ in item.activate(tile.id) }, for: .touchUpInside)
                    button.frame = CGRect(x: cardX + tileInset + CGFloat(index % columns) * (tileWidth + gap),
                                          y: startTiles + CGFloat(index / columns) * (rowHeight + gap), width: tileWidth, height: rowHeight)
                }
            })
        }
    }

    override func animateInsertion(_ currentTimestamp: Double, duration: Double, options: ListViewItemAnimationOptions) {
        self.layer.animateAlpha(from: 0.0, to: 1.0, duration: 0.4)
    }

    override func animateRemoved(_ currentTimestamp: Double, duration: Double) {
        self.layer.animateAlpha(from: 1.0, to: 0.0, duration: 0.15, removeOnCompletion: false)
    }
}
