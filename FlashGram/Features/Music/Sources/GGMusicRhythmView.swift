import UIKit
import QuartzCore
import SwiftSignalKit
import AudioFeatureExtraction

/// A small view of the current item's measured bass and overall power.
final class GGMusicRhythmView: UIView {
    private let bars = (0 ..< 7).map { _ in CALayer() }
    private let request = MetaDisposable()
    private var itemId: String?
    private var lastUpdate = 0.0
    private var levels = [CGFloat](repeating: 0, count: 7)

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.isUserInteractionEnabled = false
        self.accessibilityElementsHidden = true
        for bar in self.bars { self.layer.addSublayer(bar) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(session: GGMusicSession, active: Bool, color: UIColor) {
        guard active, !UIAccessibility.isReduceMotionEnabled, !ProcessInfo.processInfo.isLowPowerModeEnabled,
              let state = session.playerState, case .playing = state.status.status,
              let track = (state.item as? GGMusicPlaybackItem)?.track else {
            self.stop()
            return
        }
        self.isHidden = false
        for bar in self.bars { bar.backgroundColor = color.cgColor }
        guard self.itemId != track.id else { return }
        self.itemId = track.id
        let signal = session.context.sharedContext.mediaManager.filteredMusicPlayerAudioFeatures(
            accountId: session.context.account.id, playlistId: state.playlistId, itemId: state.item.id
        )
        self.request.set((signal |> deliverOnMainQueue).start(next: { [weak self] frames in
            guard let self, self.itemId == track.id, self.window != nil,
                  UIApplication.shared.applicationState == .active, let frame = frames.last else { return }
            self.show(frame)
        }))
    }

    func stop() {
        if self.itemId != nil {
            self.itemId = nil
            self.request.set(nil)
        }
        self.isHidden = true
    }

    private func show(_ frame: AudioFeatureFrame) {
        let now = CACurrentMediaTime()
        guard now - self.lastUpdate >= 0.05, frame.levelDB.isFinite, frame.bassDB.isFinite else { return }
        self.lastUpdate = now
        let bass = CGFloat(max(0, min(1, (frame.bassDB + 64) / 58)))
        let level = CGFloat(max(0, min(1, (frame.levelDB + 56) / 50)))
        for index in self.levels.indices {
            let weight = CGFloat(index) / CGFloat(self.levels.count - 1)
            let value = bass * (1 - weight) + level * weight
            self.levels[index] = self.levels[index] * 0.4 + value * 0.6
        }
        self.drawBars()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.drawBars()
    }

    private func drawBars() {
        let slot = self.bounds.width / CGFloat(self.bars.count)
        let width = max(1, slot * 0.60)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in self.bars.enumerated() {
            let height = max(2, self.bounds.height * self.levels[index])
            bar.frame = CGRect(x: CGFloat(index) * slot, y: self.bounds.midY - height * 0.5, width: width, height: height)
            bar.cornerRadius = width * 0.5
        }
        CATransaction.commit()
    }

    deinit { self.request.dispose() }
}
