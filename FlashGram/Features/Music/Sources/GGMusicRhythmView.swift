import UIKit
import AVFoundation
import QuartzCore
import AccountContext
import Display
import SwiftSignalKit

/// A small view of the current item's measured bass and overall power.
final class GGMusicRhythmView: UIView {
    private let bars = (0 ..< GGMusicRhythmSamples.barCount).map { _ in CALayer() }
    private let request = MetaDisposable()
    private weak var session: GGMusicSession?
    private var playbackState: SharedMediaPlayerItemPlaybackState?
    private var subscription: UUID?
    private var samples = GGMusicRhythmSamples()
    private var outputLatency = 0.0
    private var color: UIColor?
    private var lastUpdate = 0.0
    private var levels = [CGFloat](repeating: 0, count: GGMusicRhythmSamples.barCount)
    private lazy var animator = ConstantDisplayLinkAnimator { [weak self] in self?.tick() }

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.isUserInteractionEnabled = false
        self.accessibilityElementsHidden = true
        self.isHidden = true
        for bar in self.bars { self.layer.addSublayer(bar) }
        let notifications = NotificationCenter.default
        notifications.addObserver(self, selector: #selector(self.resumeIfPlaying), name: UIApplication.didBecomeActiveNotification, object: nil)
        notifications.addObserver(self, selector: #selector(self.suspend), name: UIApplication.willResignActiveNotification, object: nil)
        notifications.addObserver(self, selector: #selector(self.resumeIfPlaying), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        notifications.addObserver(self, selector: #selector(self.resumeIfPlaying), name: .NSProcessInfoPowerStateDidChange, object: nil)
        notifications.addObserver(self, selector: #selector(self.updateOutputLatency), name: AVAudioSession.routeChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(session: GGMusicSession, active: Bool, color: UIColor) {
        self.session = active ? session : nil
        if active, self.color != color {
            self.color = color
            for bar in self.bars { bar.backgroundColor = color.cgColor }
        }
        self.resumeIfPlaying()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        self.resumeIfPlaying()
    }

    @objc private func resumeIfPlaying() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.resumeIfPlaying() }
            return
        }
        guard let session = self.session, self.window != nil, UIApplication.shared.applicationState == .active,
              !UIAccessibility.isReduceMotionEnabled, !ProcessInfo.processInfo.isLowPowerModeEnabled,
              let state = session.playerState, case .playing = state.status.status,
              state.item is GGMusicPlaybackItem else {
            self.suspend()
            return
        }
        let previous = self.playbackState
        self.playbackState = state
        if let previous, previous.playlistId.isEqual(to: state.playlistId), previous.item.id.isEqual(to: state.item.id),
           previous.status.seekId == state.status.seekId { return }

        self.updateOutputLatency()
        self.samples.reset()
        self.levels = [CGFloat](repeating: 0, count: self.bars.count)
        self.lastUpdate = 0
        self.drawBars()
        self.isHidden = false
        let subscription = UUID()
        self.subscription = subscription
        let signal = session.context.sharedContext.mediaManager.filteredMusicPlayerAudioFeatures(
            accountId: session.context.account.id, playlistId: state.playlistId, itemId: state.item.id
        )
        self.request.set((signal |> deliverOnMainQueue).startStrict(next: { [weak self] frames in
            guard let self, self.subscription == subscription else { return }
            self.samples.append(frames)
        }))
        self.animator.isPaused = false
    }

    @objc private func updateOutputLatency() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.updateOutputLatency() }
            return
        }
        if self.playbackState != nil {
            self.outputLatency = AVAudioSession.sharedInstance().outputLatency
        }
    }

    func stop() {
        self.session = nil
        self.suspend()
    }

    @objc private func suspend() {
        guard self.subscription != nil else { return }
        self.subscription = nil
        self.playbackState = nil
        self.animator.isPaused = true
        self.request.set(nil)
        self.samples.reset()
        self.isHidden = true
    }

    private func tick() {
        let now = CACurrentMediaTime()
        guard let status = self.playbackState?.status, now - self.lastUpdate >= 1.0 / 35.0 else { return }
        self.lastUpdate = now
        // Decode frames arrive ahead of playback. Sample at the position that reaches the speaker.
        let elapsed = max(0, now - status.generationTimestamp)
        let position = max(0, status.timestamp + (elapsed - self.outputLatency) * status.baseRate)
        let frame = self.samples.sample(at: position)
        for index in self.levels.indices {
            let target = GGMusicRhythmSamples.level(for: index, frame: frame)
            self.levels[index] += (target - self.levels[index]) * (target > self.levels[index] ? 0.65 : 0.34)
        }
        self.drawBars()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.drawBars()
    }

    private func drawBars() {
        guard !self.bounds.isEmpty else { return }
        let slot = self.bounds.width / CGFloat(self.bars.count)
        let width = max(1, slot * 0.60)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in self.bars.enumerated() {
            let height = max(2, self.bounds.height * self.levels[index])
            bar.frame = CGRect(x: CGFloat(index) * slot + (slot - width) * 0.5, y: self.bounds.midY - height * 0.5, width: width, height: height)
            bar.cornerRadius = width * 0.5
        }
        CATransaction.commit()
    }

    deinit {
        self.request.dispose()
        NotificationCenter.default.removeObserver(self)
    }
}
