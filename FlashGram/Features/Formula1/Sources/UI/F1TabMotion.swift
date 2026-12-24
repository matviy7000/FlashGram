import Combine
import GGCore
import SwiftUI
import UIKit

/// Where the strip of tabs stands. The pages lie side by side: they go with the finger and a spring brings them to
/// rest, as the chat list's folders do. Only two are ever in sight, so a tap on a far tab passes no others.
@MainActor final class F1TabMotion: ObservableObject {
    struct Place: Equatable {
        var left: Int
        var right: Int
        /// 0 at the left tab, 1 at the right one.
        var turn: CGFloat

        /// The same place along the tab bar, in tabs.
        var index: CGFloat { CGFloat(self.left) + CGFloat(self.right - self.left) * self.turn }
    }

    @Published private(set) var place = Place(left: 0, right: 0, turn: 0)
    private(set) var selected = 0
    /// From the touch until the pages are at rest: the tab bar's lens goes with them.
    private(set) var followsFinger = false
    /// The pages that exist. They stay where they were scrolled to.
    private(set) var built: Set<Int> = [0]
    var width: CGFloat = 390
    private let count: Int
    private var grabbed: Place?
    private var link: CADisplayLink?
    /// It starts with the first frame that is drawn: a page that is opened for the first time takes a while to build.
    private var spring: (start: CFTimeInterval?, distance: Double, velocity: Double, end: CGFloat) = (nil, 0, 0, 0)

    init(count: Int) { self.count = count }

    /// How far a page is from the middle, in pages; nil when it is out of sight.
    func offset(of index: Int) -> CGFloat? {
        if index == self.place.left { return -self.place.turn }
        return index == self.place.right ? 1 - self.place.turn : nil
    }

    func show(_ index: Int, animated: Bool) {
        guard index != self.selected else { return }
        self.selected = index
        self.grabbed = nil
        self.followsFinger = false
        guard animated, !UIAccessibility.isReduceMotionEnabled else { self.rest(); return }
        var next = self.place
        if index != next.left, index != next.right {
            // The page nearest to the middle stays where it is, and the chosen one comes from its side of the bar.
            let isLeft = next.left == next.right || next.turn < 0.5
            let nearest = isLeft ? next.left : next.right, passed = isLeft ? next.turn : next.turn - 1
            next = index > nearest ? Place(left: nearest, right: index, turn: passed) : Place(left: index, right: nearest, turn: 1 + passed)
        }
        self.move(to: next)
        self.settle(at: index == next.right ? 1 : 0, velocity: 0)
    }

    func grab() {
        self.stop()
        self.grabbed = self.place
        self.followsFinger = true
    }

    /// `x` is the finger's way since it took the strip.
    func drag(_ x: CGFloat) {
        guard var next = self.grabbed else { return }
        next.turn -= x / max(1, self.width)
        if next.left != next.right {
            if next.turn > 1 { next = Place(left: next.right, right: next.right, turn: next.turn - 1) }
            if next.turn < 0 { next = Place(left: next.left, right: next.left, turn: next.turn) }
        }
        if next.left == next.right {
            if next.turn > 0, next.left < self.count - 1 {
                next.right += 1
            } else if next.turn < 0, next.left > 0 {
                next.left -= 1
                next.turn += 1
            } else {
                // Nothing is further on: the page gives way less and less.
                next.turn = (next.turn < 0 ? -1 : 1) * (1 - 1 / (abs(next.turn) * 0.55 + 1))
            }
        }
        self.move(to: next)
    }

    /// Lets go and returns the tab that the strip goes to. `speed` is the finger's, in points a second; nil when the
    /// touch was taken away.
    func release(speed: CGFloat?) -> Int {
        guard self.grabbed != nil else { return self.selected }
        self.grabbed = nil
        var goesRight = self.place.right == self.selected
        if let speed {
            goesRight = abs(speed) > 250 ? speed < 0 : self.place.turn > (goesRight ? 0.64 : 0.36)
        }
        self.selected = goesRight ? self.place.right : self.place.left
        self.settle(at: goesRight && self.place.left != self.place.right ? 1 : 0, velocity: -Double((speed ?? 0) / max(1, self.width)))
        return self.selected
    }

    /// Builds the pages beside the open one once it is quiet, or the first swipe to them would wait for that.
    func prepare(after delay: Double = 0.5) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.link == nil, self.grabbed == nil,
                  let next = [self.selected + 1, self.selected - 1].first(where: { $0 >= 0 && $0 < self.count && !self.built.contains($0) }) else { return }
            self.built.insert(next)
            self.objectWillChange.send()
            self.prepare()
        }
    }

    /// The spring is critically damped, from the finger's own speed.
    private func step(at time: CFTimeInterval, since began: CFTimeInterval) {
        let rate = 2 * Double.pi / 0.36, passed = max(0, time - began), start = self.spring.distance
        let distance = (start + (self.spring.velocity + rate * start) * passed) * exp(-rate * passed)
        if passed > 0.8 || distance * start <= 0 || abs(distance) * Double(self.width) < 0.4 {
            self.rest()
        } else {
            var next = self.place
            next.turn = self.spring.end + CGFloat(distance)
            self.move(to: next)
        }
    }

    private func settle(at end: CGFloat, velocity: Double) {
        self.spring = (nil, Double(self.place.turn - end), min(8, max(-8, velocity)), end)
        guard self.link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(self.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        let began = self.spring.start ?? link.timestamp
        self.spring.start = began
        self.step(at: link.targetTimestamp, since: began)
    }

    private func stop() {
        self.link?.invalidate()
        self.link = nil
    }

    private func rest() {
        self.stop()
        self.followsFinger = false
        self.move(to: Place(left: self.selected, right: self.selected, turn: 0))
        self.prepare()
    }

    private func move(to next: Place) {
        self.built.formUnion([next.left, next.right])
        self.place = next
    }
}

/// A tab's page in the strip.
struct F1TabSlot<Content: View>: View {
    @ObservedObject var motion: F1TabMotion
    let index: Int
    @ViewBuilder let content: Content

    var body: some View {
        if self.motion.built.contains(self.index) {
            // Offsets, unlike edges, do not turn around for right-to-left languages.
            let side: CGFloat = GGLocalization.shared.languageCode == "ar" ? -1 : 1
            let offset = self.motion.offset(of: self.index)
            self.content
                .opacity(offset == nil ? 0 : 1)
                .offset(x: side * (offset ?? 0) * self.motion.width)
        }
    }
}
