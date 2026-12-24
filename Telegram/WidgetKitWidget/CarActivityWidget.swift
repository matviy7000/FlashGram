#if arch(arm64) || arch(x86_64)
import SwiftUI
import UIKit
import WidgetKit
import GGFormula1Artwork
import GGFormula1Core
import GGMusicCarCore
#if canImport(ActivityKit)
import ActivityKit

/// FlashGram beside the map of CarPlay: the car of a team, turning in the colours of Formula 1 (`GGCarActivityAttributes`).
/// The Flash themes stay out of it: they belong to the player.
@available(iOS 18.0, *)
struct GGCarActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: GGCarActivityAttributes.self) { context in
            GGCarActivityView(state: context.state)
                .activityBackgroundTint(GGCarActivityContent.ground)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let content = GGCarActivityContent(team: context.state.team)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) { content.island.frame(height: 92) }
            } compactLeading: {
                content.logo(22)
            } compactTrailing: {
                Text(content.car.chassis).font(.system(size: 13, weight: .black)).italic().foregroundColor(content.tint)
            } minimal: {
                content.logo(22)
            }
        }
        // The size of CarPlay, and of the watch.
        .supplementalActivityFamilies([.small])
        .contentMarginsDisabled()
    }
}

@available(iOS 18.0, *)
private struct GGCarActivityView: View {
    let state: GGCarActivityAttributes.ContentState
    @Environment(\.activityFamily) private var family
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @Environment(\.isLuminanceReduced) private var isDimmed

    var body: some View {
        let isSmall = self.family == .small
        GGCarActivityContent(team: self.state.team, isSmall: isSmall, isStill: self.reducesMotion || self.isDimmed)
            // 170 or 240 points by 78 to 100 in a car.
            .frame(minHeight: isSmall ? 78 : 112, idealHeight: isSmall ? 100 : 112, maxHeight: isSmall ? 100 : 112)
    }
}
#endif

@available(iOS 17.0, *)
struct GGCarActivityContent: View {
    /// The colour that the pictures of the turning car end in.
    static let ground = Color(red: 11.0 / 255, green: 13.0 / 255, blue: 18.0 / 255)

    private static let red = Color(red: 225.0 / 255, green: 6.0 / 255, blue: 0)

    let car: F1TeamCar
    let tint: Color
    private let isSmall: Bool
    private let isStill: Bool

    init(team: String, isSmall: Bool = false, isStill: Bool = false) {
        let car = F1TeamCar.car(team) ?? F1TeamCar.all[0]
        self.car = car
        let rgb = F1RacingPalette.teamRGB(car.id) ?? 0xff6a3c
        self.tint = Color(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
        self.isSmall = isSmall
        self.isStill = isStill
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            // The car is the largest thing that leaves room for its name.
            let height = min(size.height * 1.08, size.width * 0.36)
            ZStack {
                self.turning(height).position(x: size.width - height * 0.94, y: size.height * 0.52)
                self.words(size)
                    .padding(.leading, self.isSmall ? 11 : 16)
                    .padding(.top, size.height * 0.13)
                    .padding(.bottom, size.height * 0.11 + self.kerb)
                    .frame(width: size.width, height: size.height, alignment: .leading)
            }
            .frame(width: size.width, height: size.height)
            .background { self.track(size) }
            .clipped()
        }
        .background(Self.ground)
        .foregroundColor(.white)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(self.car.team + " " + self.car.chassis)
    }

    /// The Dynamic Island is black, and so is the ground here.
    var island: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                self.logo(48).padding(.bottom, 8)
                Text(self.car.team).font(.system(size: 17, weight: .black)).italic().lineLimit(2).minimumScaleFactor(0.7)
                Text(self.car.chassis).font(.system(size: 12, weight: .bold)).foregroundColor(self.tint)
            }
            Spacer(minLength: 0)
            self.turning(90)
        }
        .foregroundColor(.white)
        .environment(\.layoutDirection, .leftToRight)
    }

    private func words(_ size: CGSize) -> some View {
        let font = min(self.isSmall ? 17 : 20, size.width * 0.075, size.height * 0.17)
        return VStack(alignment: .leading, spacing: 0) {
            self.logo(size.height * (self.isSmall ? 0.46 : 0.5))
            Spacer(minLength: 0)
            Text(self.car.team).font(.system(size: font, weight: .black)).italic().lineLimit(2).minimumScaleFactor(0.7)
                .fixedSize(horizontal: false, vertical: true)
            Text(self.car.chassis).font(.system(size: font * 0.72, weight: .bold)).foregroundColor(self.tint)
        }
        .frame(width: size.width * 0.36, alignment: .leading)
    }

    // MARK: Pictures

    /// A Live Activity with a picture larger than itself may not come at all.
    private var stillWidth: CGFloat { return self.isSmall ? 300 : 600 }

    private func still(_ film: String) -> UIImage? {
        let size = CGSize(width: self.stillWidth, height: self.stillWidth / 2)
        return F1SpinningCar.still(film, clear: false).flatMap { $0.size.width > size.width ? $0.preparingThumbnail(of: size) : $0 }
    }

    /// The edges of the film go over into the track.
    @ViewBuilder private func turning(_ height: CGFloat) -> some View {
        Group {
            if !self.isStill {
                F1SpinningCar(team: self.car.id, height: height, hasStill: false)
            } else if let still = self.still(self.car.id) {
                Image(uiImage: still).resizable()
            }
        }
        .frame(width: height * 2, height: height)
        .mask {
            EllipticalGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.62), .init(color: .clear, location: 1)],
                               center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5)
        }
    }

    // MARK: Formula 1

    private var kerb: CGFloat { return self.isSmall ? 4 : 5 }

    private func track(_ size: CGSize) -> some View {
        ZStack(alignment: .bottom) {
            LinearGradient(colors: [Self.red.opacity(0.52), Self.red.opacity(0.14), .clear], startPoint: .topLeading, endPoint: UnitPoint(x: 0.72, y: 0.9))
            RadialGradient(colors: [self.tint.opacity(0.34), .clear], center: UnitPoint(x: 0.98, y: 0.02), startRadius: 0, endRadius: size.width * 0.42)
            F1SpeedLines().fill(LinearGradient(colors: [.white.opacity(0.10), .clear], startPoint: .topTrailing, endPoint: .bottomLeading))
            Color.white.overlay { F1KerbStripes().fill(Self.red) }.frame(height: self.kerb)
        }
    }

    /// Four times as wide as it is high.
    func logo(_ width: CGFloat) -> some View {
        F1Logo().fill(Self.red).frame(width: width, height: width / 4)
    }
}

/// The mark of Formula 1.
struct F1Logo: Shape {
    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width / 24, rect.height / 6)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { return CGPoint(x: rect.minX + x * unit, y: rect.minY + y * unit) }
        var path = Path()
        // The upper stroke of the F.
        path.move(to: point(9.6, 2.24))
        path.addLine(to: point(17.51, 2.24))
        path.addLine(to: point(19.75, 0))
        path.addLine(to: point(9.39, 0))
        path.addCurve(to: point(4.22, 1.81), control1: point(6.54, 0), control2: point(5.77, 0.34))
        path.addCurve(to: point(0, 6), control1: point(2.71, 3.3), control2: point(0, 6))
        path.addLine(to: point(3.38, 6))
        path.addCurve(to: point(6.23, 3.25), control1: point(4.15, 5.25), control2: point(5.58, 3.87))
        path.addCurve(to: point(9.6, 2.24), control1: point(7.15, 2.38), control2: point(7.6, 2.24))
        path.closeSubpath()
        // The lower one.
        path.move(to: point(17.14, 2.61))
        path.addLine(to: point(9.88, 2.61))
        path.addCurve(to: point(6.33, 3.68), control1: point(7.66, 2.61), control2: point(7.28, 2.73))
        path.addCurve(to: point(4, 6), control1: point(5.44, 4.57), control2: point(4, 6))
        path.addLine(to: point(7.15, 6))
        path.addLine(to: point(7.9, 5.25))
        path.addCurve(to: point(9.68, 4.7), control1: point(8.39, 4.76), control2: point(8.65, 4.7))
        path.addLine(to: point(15.05, 4.7))
        path.closeSubpath()
        // The one.
        path.move(to: point(20.39, 0))
        path.addLine(to: point(14.39, 6))
        path.addLine(to: point(18, 6))
        path.addLine(to: point(24, 0))
        path.closeSubpath()
        return path
    }
}

/// Every second stripe of a kerb.
private struct F1KerbStripes: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let stripe = rect.height * 2.6, lean = rect.height
        for x in stride(from: -lean, to: rect.width, by: stripe * 2) {
            path.addLines([CGPoint(x: x + lean, y: 0), CGPoint(x: x + lean + stripe, y: 0), CGPoint(x: x + stripe, y: rect.height), CGPoint(x: x, y: rect.height)])
            path.closeSubpath()
        }
        return path
    }
}
#endif
