import SwiftUI
import UIKit
import GGCore
import GGFormula1Core

/// The season's cars side by side; a tap opens one in 3D.
struct F1GarageStrip: View {
    let colors: F1Colors
    @State private var opened: F1CarLibrary.Car?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            F1SectionTitle(GGStrings.Formula1.garage, detail: GGStrings.Formula1.garageInfo)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(F1CarLibrary.cars) { car in
                        Button { self.opened = car } label: { F1GarageCard(car: car, tint: self.colors.team(car.id)) }
                            .buttonStyle(F1PressStyle())
                            .accessibilityLabel(Text(car.team + ", " + car.chassis + ", " + GGStrings.Formula1.carModel))
                    }
                }.padding(.horizontal, 16)
            }.frame(height: 196).padding(.horizontal, -16)
        }
        .fullScreenCover(item: self.$opened) { F1CarViewer(car: $0, colors: self.colors) }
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
            F1CarStill(id: self.car.id, side: 900).frame(width: 292).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom).offset(y: 6)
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
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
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

/// The three on the podium, the winner in the middle and higher.
struct F1PodiumCard: View {
    let entries: [F1Standing]
    let colors: F1Colors
    let open: (F1Standing) -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            ForEach([1, 0, 2], id: \.self) { place in
                if self.entries.indices.contains(place) {
                    let entry = self.entries[place], tint = self.colors.team(entry.teams.last?.id)
                    Button { self.open(entry) } label: {
                        VStack(spacing: 6) {
                            F1DriverAvatar(article: entry.driver?.infoURL, fallback: entry.driver?.initials ?? "", tint: tint)
                                .frame(width: place == 0 ? 66 : 54, height: place == 0 ? 66 : 54)
                                .overlay(Circle().strokeBorder(tint, lineWidth: 2))
                            Text(entry.name.split(separator: " ").last.map(String.init) ?? entry.name).font(.subheadline.weight(.heavy)).lineLimit(1).minimumScaleFactor(0.65)
                            VStack(spacing: 2) {
                                Text(String(place + 1)).f1Display(place == 0 ? 34 : 26)
                                Text(f1Points(entry.points)).font(.system(size: 15, weight: .bold, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.7)
                            }
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity).frame(height: [104, 80, 66][place])
                            .background(LinearGradient(colors: [tint.opacity(0.85), tint.opacity(0.18)], startPoint: .top, endPoint: .bottom),
                                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }.contentShape(Rectangle())
                    }.buttonStyle(F1PressStyle()).accessibilityElement(children: .combine)
                }
            }
        }.frame(maxWidth: .infinity)
    }
}
