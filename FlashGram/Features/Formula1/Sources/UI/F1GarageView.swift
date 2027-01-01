import SwiftUI
import UIKit
import GGCore
import GGFormula1Core

/// The season's cars side by side; a tap opens one in 3D.
struct F1GarageStrip: View {
    let colors: F1Colors
    @Environment(\.f1FullScreen) private var fullScreen

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            F1SectionTitle(GGStrings.Formula1.garage, detail: GGStrings.Formula1.garageInfo)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(F1CarLibrary.cars) { car in
                        Button { self.fullScreen?(F1CarViewer(car: car, colors: self.colors)) } label: { F1GarageCard(car: car, tint: self.colors.team(car.id)) }
                            .buttonStyle(F1PressStyle())
                            .accessibilityLabel(Text(car.team + ", " + car.chassis + ", " + GGStrings.Formula1.carModel))
                    }
                }.f1SnapTargets().padding(.horizontal, 16)
            }.f1Snapping().frame(height: 196).padding(.horizontal, -16)
        }
        .f1Reveal()
    }
}

private struct F1GarageCard: View {
    let car: F1CarLibrary.Car
    let tint: Color

    var body: some View {
        ZStack(alignment: .topLeading) {
            F1HeroBackground(tint: self.tint)
            Text(self.car.chassis).font(.system(size: 76, weight: .black)).italic().lineLimit(1).minimumScaleFactor(0.4)
                .foregroundColor(.white.opacity(0.07)).padding(.horizontal, 10).frame(maxWidth: .infinity, maxHeight: .infinity)
            F1CarStill(id: self.car.id, side: 900).frame(width: 292).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom).offset(y: 6).f1Drift(70)
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(self.car.team).f1Display(19).lineLimit(1)
                    Text(self.car.chassis).font(.system(size: 13, weight: .heavy, design: .monospaced)).foregroundColor(self.tint)
                }
                Spacer(minLength: 4)
                Label("3D", systemImage: "cube.transparent.fill").font(.caption.weight(.heavy))
                    .padding(.horizontal, 9).padding(.vertical, 6).background(Capsule().fill(.black.opacity(0.35)))
            }.padding(14)
        }
        .foregroundColor(.white).frame(width: 300, height: 196)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(self.tint.opacity(0.35)))
    }
}

/// Buttons made of whole cards sink a little under the finger.
struct F1PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        F1PointedLabel(isPressed: configuration.isPressed, label: configuration.label)
    }
}

/// What a button shows: it gives under the finger, and lights up under a pointer.
private struct F1PointedLabel<Label: View>: View {
    let isPressed: Bool
    let label: Label
    @State private var isPointed = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        self.label
            .brightness(self.isPointed && self.isEnabled ? 0.07 : 0)
            .scaleEffect(self.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.16), value: self.isPressed)
            .animation(.easeOut(duration: 0.12), value: self.isPointed)
            .onHover { self.isPointed = $0 }
    }
}

extension View {
    /// The racing headline: heavy, slanted and wide where the system has the wide face.
    @ViewBuilder func f1Display(_ size: CGFloat) -> some View {
        if #available(iOS 16.0, *) {
            self.font(.system(size: size, weight: .black).width(.expanded).italic())
        } else {
            self.font(.system(size: size, weight: .black).italic())
        }
    }
}

/// Slanted bands of light, like the kerbs at speed.
struct F1SpeedLines: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for (start, width) in [(0.46, 0.05), (0.56, 0.12), (0.76, 0.03), (0.84, 0.20)] {
            let x = rect.minX + rect.width * start, w = rect.width * width, lean = rect.height * 0.55
            path.move(to: CGPoint(x: x + lean, y: rect.minY))
            path.addLine(to: CGPoint(x: x + lean + w, y: rect.minY))
            path.addLine(to: CGPoint(x: x + w, y: rect.maxY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
            path.closeSubpath()
        }
        return path
    }
}

/// The three on the podium, the winner in the middle and higher. The steps rise third, second, first.
struct F1PodiumCard: View {
    struct Place {
        let id: String, name: String, article: String?, initials: String, detail: String, teamID: String?
    }

    let places: [Place]
    let colors: F1Colors
    let open: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isRisen = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            ForEach([1, 0, 2], id: \.self) { index in
                if self.places.indices.contains(index) {
                    let place = self.places[index], tint = self.colors.team(place.teamID), side: CGFloat = index == 0 ? 66 : 54, height: CGFloat = [104, 80, 66][index]
                    let visible = self.isRisen || self.reduceMotion
                    Button { self.open(place.id) } label: {
                        VStack(spacing: 6) {
                            F1DriverAvatar(article: place.article, fallback: place.initials, tint: tint)
                                .frame(width: side, height: side)
                                .overlay(Circle().strokeBorder(tint, lineWidth: 2))
                            Text(place.name.split(separator: " ").last.map(String.init) ?? place.name).font(.subheadline.weight(.heavy)).lineLimit(1).minimumScaleFactor(0.65)
                            VStack(spacing: 2) {
                                Text(String(index + 1)).f1Display(index == 0 ? 34 : 26)
                                Text(place.detail).font(.system(size: 15, weight: .bold, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.55)
                            }
                            .foregroundColor(.white).padding(.horizontal, 4)
                            .frame(maxWidth: .infinity).frame(height: height)
                            .background(LinearGradient(colors: [tint.opacity(0.85), tint.opacity(0.18)], startPoint: .top, endPoint: .bottom),
                                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(F1PressStyle()).accessibilityElement(children: .combine)
                    .offset(y: visible ? 0 : height).opacity(visible ? 1 : 0)
                    .animation(.spring(response: 0.55, dampingFraction: 0.8).delay(0.15 + 0.13 * Double(2 - index)), value: self.isRisen)
                }
            }
        }
        .frame(maxWidth: .infinity).clipped()
        .onAppear { self.isRisen = true }
    }
}
