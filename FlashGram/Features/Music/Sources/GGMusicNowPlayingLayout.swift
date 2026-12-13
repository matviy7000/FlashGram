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
    let playBackground: CGRect
    let volume: CGRect
    let volumeIcon: CGRect
    let tools: CGRect
    let contentHeight: CGFloat

    init(width: CGFloat, height: CGFloat, titleLine: CGFloat, artistLine: CGFloat) {
        let panelWidth = max(0, min(width - 20, 500))
        let inset: CGFloat = 18
        let innerWidth = max(0, panelWidth - inset * 2)
        let titleWidth = max(0, innerWidth - 80)
        self.title = CGRect(x: inset, y: 19, width: titleWidth, height: titleLine.rounded(.up))
        self.artist = CGRect(x: inset, y: self.title.maxY, width: titleWidth, height: artistLine.rounded(.up))
        self.menu = CGRect(x: max(inset, panelWidth - inset - 44), y: 18, width: 44, height: 44)
        self.rhythm = CGRect(x: max(inset, self.menu.minX - 32), y: 30, width: 24, height: 20)
        self.seek = CGRect(x: inset, y: self.artist.maxY + 8, width: innerWidth, height: 32)
        self.elapsed = CGRect(x: inset, y: self.seek.maxY - 5, width: innerWidth / 2, height: 18)
        self.remaining = CGRect(x: self.elapsed.maxX, y: self.elapsed.minY, width: innerWidth / 2, height: 18)
        let transportWidth = min(320, innerWidth)
        self.transport = CGRect(x: (panelWidth - transportWidth) / 2, y: self.elapsed.maxY + 9, width: transportWidth, height: 64)
        let playWidth = min(70, transportWidth / 3)
        self.playBackground = CGRect(x: self.transport.midX - playWidth / 2, y: self.transport.minY + 2, width: playWidth, height: 60)
        self.volumeIcon = CGRect(x: inset, y: self.transport.maxY + 17, width: 18, height: 18)
        self.volume = CGRect(x: self.volumeIcon.maxX + 10, y: self.volumeIcon.midY - 22,
                             width: max(0, innerWidth - 28), height: 44)
        self.tools = CGRect(x: inset, y: self.volume.maxY + 5, width: innerWidth, height: 48)

        let panelHeight = self.tools.maxY + 12
        let overlap: CGFloat = 36
        let panelBottomGap: CGFloat = 8
        let artworkHeight = max(164, height - panelHeight - panelBottomGap + overlap)
        let artWidth = min(width, panelWidth + 16)
        self.artwork = CGRect(x: (width - artWidth) / 2, y: 0, width: artWidth, height: artworkHeight)
        self.panel = CGRect(x: (width - panelWidth) / 2, y: artworkHeight - overlap, width: panelWidth, height: panelHeight)
        self.contentHeight = self.panel.maxY + panelBottomGap
    }
}
