import CoreGraphics

struct GGMusicNowPlayingLayout {
    let artwork: CGRect
    let panel: CGRect
    let title: CGRect
    let artist: CGRect
    let menu: CGRect
    let rhythm: CGRect
    let seek: CGRect
    let elapsed: CGRect
    let remaining: CGRect
    let transport: CGRect
    let volume: CGRect
    let volumeLow: CGRect
    let volumeHigh: CGRect
    let tools: CGRect
    let contentHeight: CGFloat
    let fadeStart: Double
    let fadeAtTitle: Double

    init(width: CGFloat, height: CGFloat, navigationBottom: CGFloat, safeLeft: CGFloat, safeRight: CGFloat,
         titleLine: CGFloat, artistLine: CGFloat) {
        let safeWidth = max(0, width - safeLeft - safeRight)
        let margin = min(32, safeWidth * 0.075)
        let panelWidth = min(520, safeWidth - margin * 2)
        let side = safeLeft + (safeWidth - panelWidth) / 2
        let menuWidth = min(44, panelWidth * 0.20)
        let titleWidth = max(0, panelWidth - menuWidth - 34)
        self.title = CGRect(x: 0, y: 0, width: titleWidth, height: titleLine.rounded(.up))
        self.artist = CGRect(x: 0, y: self.title.maxY + 2, width: titleWidth, height: artistLine.rounded(.up))
        let metadataHeight = max(44, self.artist.maxY)
        self.menu = CGRect(x: panelWidth - menuWidth, y: (metadataHeight - 44) / 2, width: menuWidth, height: 44)
        self.rhythm = CGRect(x: titleWidth + 4, y: (metadataHeight - 16) / 2, width: min(22, max(0, self.menu.minX - titleWidth - 8)), height: 16)
        self.seek = CGRect(x: 0, y: metadataHeight + 10, width: panelWidth, height: 36)
        self.elapsed = CGRect(x: 0, y: self.seek.maxY - 6, width: panelWidth / 2, height: 18)
        self.remaining = CGRect(x: self.elapsed.maxX, y: self.elapsed.minY, width: panelWidth / 2, height: 18)
        let transportWidth = min(332, panelWidth)
        self.transport = CGRect(x: (panelWidth - transportWidth) / 2, y: self.elapsed.maxY + 16, width: transportWidth, height: 66)
        let volumeY = self.transport.maxY + 25
        let volumeMargin = min(26, panelWidth / 4)
        self.volume = CGRect(x: volumeMargin, y: volumeY, width: panelWidth - volumeMargin * 2, height: 44)
        self.volumeLow = CGRect(x: 2, y: self.volume.midY - 8, width: max(0, volumeMargin - 10), height: 16)
        self.volumeHigh = CGRect(x: panelWidth - volumeMargin + 8, y: self.volume.midY - 8, width: max(0, volumeMargin - 10), height: 16)
        self.tools = CGRect(x: 0, y: self.volume.maxY + 18, width: panelWidth, height: 48)

        let panelHeight = self.tools.maxY
        let panelBottomGap: CGFloat = 16
        let panelY = max(navigationBottom + min(160, safeWidth * 0.38), height - panelHeight - panelBottomGap)
        let artworkHeight = max(1, panelY + min(104, safeWidth * 0.27))
        self.artwork = CGRect(x: 0, y: 0, width: width, height: artworkHeight)
        self.panel = CGRect(x: side, y: panelY, width: panelWidth, height: panelHeight)
        self.contentHeight = self.panel.maxY + panelBottomGap
        self.fadeStart = Double(max(0, panelY - min(128, safeWidth * 0.33)) / artworkHeight)
        self.fadeAtTitle = Double(panelY / artworkHeight)
    }
}
