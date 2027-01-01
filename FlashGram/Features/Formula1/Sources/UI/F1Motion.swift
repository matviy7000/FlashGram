import GGCore
import GGFormula1Artwork
import GGFormula1Core
import SwiftUI
import UIKit

/// Counts the cards of a page as it opens, so that they rise one after another. Cards that are scrolled in
/// later show at once.
final class F1Entrance {
    private var started: CFTimeInterval?
    private var count = 0

    func next() -> Double? {
        let now = CACurrentMediaTime(), start = self.started ?? now
        self.started = start
        guard now - start < 0.7, self.count < 9 else { return nil }
        self.count += 1
        return Double(self.count - 1) * 0.045
    }
}

private struct F1EntranceKey: EnvironmentKey {
    static let defaultValue: F1Entrance? = nil
}

private struct F1IsShownKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// Whether the page this view is on is the one in sight.
    var f1IsShown: Bool {
        get { self[F1IsShownKey.self] }
        set { self[F1IsShownKey.self] = newValue }
    }

    var f1Entrance: F1Entrance? {
        get { self[F1EntranceKey.self] }
        set { self[F1EntranceKey.self] = newValue }
    }
}

private struct F1Reveal: ViewModifier {
    @Environment(\.f1Entrance) private var entrance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isShown = false

    func body(content: Content) -> some View {
        let visible = self.isShown || self.entrance == nil
        content
            .opacity(visible ? 1 : 0)
            .scaleEffect(visible ? 1 : 0.97, anchor: .top)
            .offset(y: visible ? 0 : 22)
            .onAppear {
                guard !self.isShown else { return }
                if !self.reduceMotion, let delay = self.entrance?.next() {
                    withAnimation(.spring(response: 0.5, dampingFraction: 0.86).delay(delay)) { self.isShown = true }
                } else {
                    self.isShown = true
                }
            }
    }
}

extension View {
    /// Rises into place when its page opens.
    func f1Reveal() -> some View { self.modifier(F1Reveal()) }

    /// Digits roll to their next value where the system can do it.
    @ViewBuilder func f1Rolling<Value: Equatable>(_ value: Value) -> some View {
        if #available(iOS 17.0, *) {
            self.contentTransition(.numericText(countsDown: true)).animation(.easeOut(duration: 0.35), value: value)
        } else {
            self
        }
    }

    /// Inside a horizontal strip the picture lags behind its card.
    @ViewBuilder func f1Drift(_ distance: CGFloat) -> some View {
        if #available(iOS 17.0, *) {
            self.scrollTransition(.interactive, axis: .horizontal) { content, phase in
                content.offset(x: phase.value * distance).scaleEffect(1 - abs(phase.value) * 0.08)
            }
        } else {
            self
        }
    }

    /// The strip comes to rest with a card at its edge.
    @ViewBuilder func f1Snapping() -> some View {
        if #available(iOS 17.0, *) { self.scrollTargetBehavior(.viewAligned) } else { self }
    }

    @ViewBuilder func f1SnapTargets() -> some View {
        if #available(iOS 17.0, *) { self.scrollTargetLayout() } else { self }
    }
}

/// One sweep of light when a hero card comes on screen.
struct F1Glint: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasPassed = false

    var body: some View {
        GeometryReader { size in
            LinearGradient(colors: [.clear, .white.opacity(0.20), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: size.size.width * 0.34, height: size.size.height * 1.7)
                .rotationEffect(.degrees(24))
                .position(x: size.size.width * (self.hasPassed ? 1.45 : -0.45), y: size.size.height / 2)
        }
        .opacity(self.reduceMotion ? 0 : 1)
        .allowsHitTesting(false).accessibilityHidden(true)
        .onAppear {
            guard !self.hasPassed else { return }
            withAnimation(.easeInOut(duration: 1.15).delay(0.4)) { self.hasPassed = true }
        }
    }
}

/// Counts up to its value once.
struct F1CountUp: View {
    let value: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress = 0.0

    private struct Digits: View, Animatable {
        let value: Double
        var progress: Double
        var animatableData: Double {
            get { self.progress }
            set { self.progress = newValue }
        }
        var body: some View { Text(f1Points(self.progress >= 1 ? self.value : (self.value * self.progress).rounded())) }
    }

    var body: some View {
        if let value = self.value {
            Digits(value: value, progress: self.reduceMotion ? 1 : self.progress)
                .accessibilityLabel(Text(f1Points(value)))
                .onAppear { withAnimation(.easeOut(duration: 0.9).delay(0.15)) { self.progress = 1 } }
        } else {
            Text("—")
        }
    }
}

/// A thin bar that grows to its share when it comes on screen.
struct F1Meter: View {
    let share: Double
    let tint: Color
    let track: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isFull = false

    var body: some View {
        GeometryReader { size in
            ZStack(alignment: .leading) {
                Capsule().fill(self.track)
                Capsule().fill(LinearGradient(colors: [self.tint.opacity(0.65), self.tint], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(3, size.size.width * CGFloat(min(1, max(0, self.share)))))
                    .scaleEffect(x: self.isFull || self.reduceMotion ? 1 : 0.02, anchor: .leading)
            }
        }
        .accessibilityHidden(true)
        .onAppear { withAnimation(.easeOut(duration: 0.7).delay(0.12)) { self.isFull = true } }
    }
}

/// A light that laps the circuit. Core Animation runs it, so it costs the app nothing per frame.
struct F1CircuitLap: UIViewRepresentable {
    let geometry: F1CircuitGeometry
    let dimensional: Bool

    final class LapView: UIView {
        var geometry: F1CircuitGeometry?
        var dimensional = true
        private let light = CAShapeLayer()
        private var drawn = CGSize.zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            self.isUserInteractionEnabled = false
            self.light.fillColor = nil
            self.light.strokeColor = UIColor.white.cgColor
            self.light.lineCap = .round
            self.light.lineJoin = .round
            self.layer.addSublayer(self.light)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // The system drops the animations of a view that leaves the window.
            self.drawn = .zero
            self.setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard self.window != nil, self.bounds.size != self.drawn, let geometry = self.geometry,
                  let track = F1CircuitTrack(geometry: geometry, size: self.bounds.size, dimensional: self.dimensional) else { return }
            self.drawn = self.bounds.size
            let length = track.length, tail = length * 0.07
            self.light.frame = self.bounds
            self.light.path = track.path.cgPath
            self.light.lineWidth = track.line * 0.42
            self.light.lineDashPattern = [NSNumber(value: Double(tail)), NSNumber(value: Double(length - tail))]
            let lap = CABasicAnimation(keyPath: "lineDashPhase")
            lap.fromValue = length
            lap.toValue = 0
            lap.duration = 6.5
            lap.repeatCount = .infinity
            lap.isRemovedOnCompletion = false
            self.light.add(lap, forKey: "lap")
        }
    }

    func makeUIView(context: Context) -> LapView {
        let view = LapView()
        view.geometry = self.geometry
        view.dimensional = self.dimensional
        return view
    }

    func updateUIView(_ view: LapView, context: Context) {
        guard view.geometry?.id != self.geometry.id || view.dimensional != self.dimensional else { return }
        view.geometry = self.geometry
        view.dimensional = self.dimensional
        view.didMoveToWindow()
    }
}

/// The circuit with the light on it.
struct F1LivingCircuit: View {
    let geometry: F1CircuitGeometry?
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        F1CircuitArt(geometry: self.geometry, tint: self.tint)
            .overlay {
                if let geometry = self.geometry, !self.reduceMotion { F1CircuitLap(geometry: geometry, dimensional: true) }
            }
    }
}

/// How far the finger has pulled the open page towards the one below it.
@MainActor final class F1PageMotion: ObservableObject {
    @Published var offset: CGFloat = 0
    var width: CGFloat = 390
    private(set) var isSettling = false

    static var page: Animation? {
        return UIAccessibility.isReduceMotionEnabled ? nil : .spring(response: 0.36, dampingFraction: 0.92)
    }

    /// Lets go of the page: it leaves, and `pop` removes it, or it returns.
    func release(leaving: Bool, pop: @escaping () -> Void) {
        guard leaving, !UIAccessibility.isReduceMotionEnabled else {
            withAnimation(Self.page) { self.offset = 0 }
            if leaving { pop() }
            return
        }
        self.isSettling = true
        withAnimation(.easeOut(duration: 0.2)) { self.offset = self.width }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.21) {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                pop()
                self.offset = 0
                self.objectWillChange.send()
            }
            self.isSettling = false
        }
    }
}

/// A page of the stack: the top one follows the finger, the one below comes back from the side.
struct F1StackPage<Content: View>: View {
    @ObservedObject var motion: F1PageMotion
    let isCovered: Bool
    @ViewBuilder let content: Content
    @State private var entrance = F1Entrance()

    var body: some View {
        // Offsets, unlike edges, do not turn around for right-to-left languages.
        let side: CGFloat = GGLocalization.shared.languageCode == "ar" ? -1 : 1
        let pulled = min(1, self.motion.offset / max(1, self.motion.width))
        self.content
            .environment(\.f1Entrance, self.entrance)
            .overlay(Color.black.opacity(self.isCovered ? 0.45 * (1 - pulled) : 0).allowsHitTesting(false))
            .offset(x: side * (self.isCovered ? -self.motion.width * 0.24 * (1 - pulled) : self.motion.offset))
            .allowsHitTesting(!self.isCovered)
            .accessibilityHidden(self.isCovered)
    }
}

/// The background of every page: near black with a breath of the accent below its top edge, which meets the
/// plain background of the header.
struct F1Backdrop: View {
    let colors: F1Colors

    var body: some View {
        ZStack {
            self.colors.background
            LinearGradient(stops: [
                .init(color: .clear, location: 0), .init(color: self.colors.accent.opacity(self.colors.dark ? 0.12 : 0.06), location: 0.13), .init(color: .clear, location: 0.46)
            ], startPoint: .top, endPoint: .bottom)
        }
    }
}
