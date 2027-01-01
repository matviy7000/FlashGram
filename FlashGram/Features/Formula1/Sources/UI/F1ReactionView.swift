import SwiftUI
import UIKit
import GGCore
import GGFormula1Core

extension F1ReactionGrade {
    var title: String {
        switch self {
        case .pole: return GGStrings.Formula1.gradePole
        case .frontRow: return GGStrings.Formula1.gradeFrontRow
        case .points: return GGStrings.Formula1.gradePoints
        case .back: return GGStrings.Formula1.gradeBack
        }
    }
    var range: String {
        switch self {
        case .pole: return GGStrings.Formula1.gradeUnder(ms: "200")
        case .frontRow: return GGStrings.Formula1.gradeRange(from: "200", to: "249")
        case .points: return GGStrings.Formula1.gradeRange(from: "250", to: "300")
        case .back: return GGStrings.Formula1.gradeOver(ms: "300")
        }
    }
    func tint(_ colors: F1Colors) -> Color {
        switch self {
        case .pole: return .racing(colors.dark ? 0xa06dff : 0x6d35d6)
        case .frontRow: return .racing(colors.dark ? 0x55c46a : 0x1f7d38)
        case .points: return .racing(colors.dark ? 0xf5b13d : 0x96620a)
        case .back: return colors.secondary
        }
    }
}

/// The start of a race: five lights a second apart, then the dark. The last ten starts stand below with their grades.
struct F1ReactionView: View {
    private enum Phase: Equatable { case idle, lights, go, timed(F1ReactionStart), jumped }

    @ObservedObject var model: F1CenterModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var lights = 0
    @State private var phase = Phase.idle
    @State private var goAt: TimeInterval = 0
    @State private var round: Task<Void, Never>?
    @State private var share: F1ShareImage?

    private var isRunning: Bool { return phase == .lights || phase == .go }

    var body: some View {
        let colors = model.colors
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 12) {
                    heading(GGStrings.Formula1.reactionGame, colors)
                    Text(GGStrings.Formula1.reaction.uppercased()).font(.system(size: 34, weight: .black)).italic().lineLimit(1).minimumScaleFactor(0.6)
                }.padding(.bottom, 10)
                stage(colors)
                // A round has the page to itself: the lights, what to do, and nothing else to look at.
                if !isRunning {
                    F1Action(title: phase == .idle ? GGStrings.Formula1.start : GGStrings.Formula1.reactionAgain, symbol: "flag.checkered", colors: colors, emphasized: true, action: start)
                    HStack(spacing: 12) {
                        figure(GGStrings.Formula1.best, model.fan.bestReaction, colors)
                        figure(GGStrings.Formula1.reactionAverage, model.fan.averageReaction, colors)
                    }
                    if !model.fan.starts.isEmpty { F1Card(colors: colors) { starts(colors) } }
                    F1Card(colors: colors) { scale(colors) }
                }
            }
            .padding(16).padding(.bottom, 68).frame(maxWidth: F1Wide.content).frame(maxWidth: .infinity)
        }
        // A round takes the touch wherever it lands, and the page holds still for it.
        .overlay { if isRunning { F1TouchPad(label: GGStrings.Formula1.reactionReady, touched: touched) } }
        .onDisappear { stop() }
        .onChange(of: scenePhase) { if $0 != .active { stop() } }
        .f1Share($share)
    }

    private func stage(_ colors: F1Colors) -> some View {
        VStack(spacing: 22) {
            F1StartGantry(lights: lights).frame(maxWidth: 520)
            VStack(spacing: 6) {
                switch phase {
                case .idle: Text(GGStrings.Formula1.reactionRule).font(.subheadline.weight(.medium)).foregroundColor(colors.secondary)
                case .lights: Text(GGStrings.Formula1.reactionReady).font(.system(size: 21, weight: .heavy)).foregroundColor(colors.secondary).padding(.horizontal, 24)
                case .go: Text(GGStrings.Formula1.reactionGo).font(.system(size: 34, weight: .black)).foregroundColor(F1ReactionGrade.frontRow.tint(colors))
                case let .timed(start):
                    Text(Self.time(start.seconds)).font(.system(size: 46, weight: .black).monospacedDigit())
                    if let grade = start.grade { Text(grade.title).font(.headline.weight(.heavy)).foregroundColor(grade.tint(colors)) }
                case .jumped:
                    Text(GGStrings.Formula1.falseStart).font(.system(size: 34, weight: .black)).foregroundColor(colors.accent)
                    Text(GGStrings.Formula1.reactionJumped).font(.subheadline.weight(.medium)).foregroundColor(colors.secondary)
                }
            }
            .multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 84)
            if case let .timed(start) = phase {
                Button {
                    share = F1ShareImage(title: GGStrings.Formula1.reaction, subtitle: start.grade?.title ?? "", lines: [Self.time(start.seconds), GGStrings.Formula1.best + " · " + Self.time(model.fan.bestReaction)], source: "FlashGram", colors: colors)
                    model.edit({ $0.sharedCount += 1 }, publish: false)
                } label: {
                    Label(GGStrings.Formula1.share, systemImage: "square.and.arrow.up").font(.subheadline.weight(.semibold)).padding(.vertical, 6)
                }.buttonStyle(F1PressStyle()).foregroundColor(colors.primary)
            }
        }
        .contentShape(Rectangle()).onTapGesture(perform: start)
    }

    private func figure(_ title: String, _ seconds: Double?, _ colors: F1Colors) -> some View {
        F1Card(colors: colors) {
            VStack(alignment: .leading, spacing: 7) {
                heading(title, colors)
                Text(Self.time(seconds)).font(.system(size: 29, weight: .black).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
            }
        }.accessibilityElement(children: .combine)
    }

    private func starts(_ colors: F1Colors) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            heading(GGStrings.Formula1.reactionLast, colors).padding(.bottom, 5)
            ForEach(Array(model.fan.starts.enumerated()), id: \.offset) { index, start in
                if index > 0 { Rectangle().fill(colors.subtle).frame(height: 1) }
                HStack(spacing: 14) {
                    Text(String(index + 1)).font(.footnote.weight(.heavy).monospacedDigit()).foregroundColor(colors.secondary.opacity(0.8)).frame(width: 22, alignment: .leading)
                    Text(start.seconds == nil ? GGStrings.Formula1.falseStart : Self.time(start.seconds)).font(.system(size: 19, weight: .heavy).monospacedDigit())
                        .foregroundColor(start.seconds == nil ? colors.accent : colors.primary)
                    Spacer(minLength: 8)
                    Text(start.grade?.title ?? GGStrings.Formula1.reactionNoTime).font(.subheadline.weight(.bold))
                        .foregroundColor(start.grade?.tint(colors) ?? colors.secondary).lineLimit(1).minimumScaleFactor(0.7)
                }.frame(minHeight: 45).accessibilityElement(children: .combine)
            }
        }
    }

    private func scale(_ colors: F1Colors) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            heading(GGStrings.Formula1.reactionScale, colors).padding(.bottom, 5)
            ForEach(F1ReactionGrade.allCases, id: \.self) { grade in
                HStack(spacing: 12) {
                    Circle().fill(grade.tint(colors)).frame(width: 11, height: 11)
                    Text(grade.title).font(.subheadline.weight(.bold))
                    Spacer(minLength: 8)
                    Text(grade.range).font(.subheadline.weight(.medium).monospacedDigit()).foregroundColor(colors.secondary)
                }.frame(minHeight: 42).accessibilityElement(children: .combine)
            }
            Text(GGStrings.Formula1.reactionScaleNote).font(.footnote).foregroundColor(colors.secondary).padding(.top, 6)
        }
    }

    private func heading(_ text: String, _ colors: F1Colors) -> some View {
        Text(text.uppercased()).font(.caption.weight(.heavy)).tracking(1.1).foregroundColor(colors.accent).lineLimit(1).minimumScaleFactor(0.6)
    }

    private static func time(_ seconds: Double?) -> String {
        return F1ReactionStart(seconds: seconds).milliseconds.map { GGStrings.Formula1.milliseconds(value: String($0)) } ?? "—"
    }

    private func start() {
        guard !isRunning else { return }
        round?.cancel(); phase = .lights; lights = 0
        round = Task { @MainActor in
            // The real procedure: a light a second, and once all five are on they go out after a moment nobody can guess.
            let start = ProcessInfo.processInfo.systemUptime
            for index in 1...5 {
                guard await Self.wait(until: start + Double(index)) else { return }
                lights = index
            }
            guard await Self.wait(until: start + 5 + Double.random(in: 0.6...3.2)) else { return }
            lights = 0; goAt = ProcessInfo.processInfo.systemUptime; phase = .go
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    private func touched(at time: TimeInterval) {
        guard isRunning else { return }
        let wasDark = phase == .go
        round?.cancel(); round = nil; lights = 0
        let seconds = time - goAt
        if wasDark, seconds >= F1FanState.fastestReaction {
            let start = F1ReactionStart(seconds: seconds)
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { phase = .timed(start) }
            model.edit { $0.recordReaction(seconds: seconds) }
        } else {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { phase = .jumped }
            model.edit({ $0.recordFalseStart() }, publish: false)
        }
    }

    private func stop() {
        round?.cancel(); round = nil
        if isRunning { lights = 0; phase = .idle }
    }

    /// Waits for a moment rather than a length, so the lights keep an even beat. False when the round is over.
    private static func wait(until time: TimeInterval) async -> Bool {
        let left = time - ProcessInfo.processInfo.systemUptime
        if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000)) }
        return !Task.isCancelled
    }
}

/// Tells when a finger came down by the screen's own clock, not when a tap was recognized after it left.
private struct F1TouchPad: UIViewRepresentable {
    let label: String
    let touched: (TimeInterval) -> Void

    func makeUIView(context: Context) -> Pad {
        let pad = Pad()
        // A layer with nothing to draw gets no touches.
        pad.layer.contents = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }.cgImage
        pad.isAccessibilityElement = true
        pad.accessibilityTraits = .button
        return pad
    }

    func updateUIView(_ pad: Pad, context: Context) {
        pad.touched = touched
        pad.accessibilityLabel = label
    }

    final class Pad: UIView {
        var touched: ((TimeInterval) -> Void)?

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            if let touch = touches.first { touched?(touch.timestamp) }
        }

        // The space bar of a Mac answers as a finger does.
        override var canBecomeFirstResponder: Bool { return GGCore.isMac }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil, GGCore.isMac { becomeFirstResponder() }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if let press = presses.first(where: { $0.key?.keyCode == .keyboardSpacebar }) { touched?(press.timestamp) } else { super.pressesBegan(presses, with: event) }
        }

        override func accessibilityActivate() -> Bool {
            touched?(ProcessInfo.processInfo.systemUptime)
            return true
        }
    }
}
