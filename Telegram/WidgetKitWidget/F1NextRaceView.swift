#if canImport(WidgetKit)
import GGFormula1Core
import SwiftUI
import WidgetKit

/// The next race on the Lock Screen, all of it in one widget: the circuit, the name and the start on the left, the days
/// that are left on the right.
@available(iOS 16.0, macOS 13.0, *)
struct F1NextRaceView: View {
    let title: String
    let moment: String
    let geometry: F1CircuitGeometry?
    /// Nil when there is no race to wait for; nothing is left on the day itself.
    let days: Int?
    let daysLabel: String
    let todayLabel: String

    var body: some View {
        GeometryReader { size in
            let side = min(size.size.height, size.size.width * 0.38)
            HStack(spacing: 7) {
                VStack(alignment: .leading, spacing: 0) {
                    if let geometry = self.geometry {
                        F1CircuitOutline(geometry: geometry).frame(width: size.size.height * 0.95, height: size.size.height * 0.46).padding(.bottom, 2)
                    }
                    Text(self.title).font(.system(size: 15, weight: .heavy, design: .rounded)).lineLimit(self.geometry == nil ? 2 : 1).minimumScaleFactor(0.6)
                    Text(self.moment).font(.system(size: 11.5, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.65).opacity(0.85)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                if let days = self.days {
                    self.count(days).frame(width: side, height: side)
                        .background { AccessoryWidgetBackground().clipShape(RoundedRectangle(cornerRadius: side * 0.27, style: .continuous)) }
                }
            }.frame(width: size.size.width, height: size.size.height)
        }.accessibilityElement(children: .combine)
    }

    private func count(_ days: Int) -> some View {
        VStack(spacing: -1) {
            if days > 0 {
                Text(String(days)).font(.system(size: 30, weight: .black, design: .rounded).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.5)
            } else {
                Image(systemName: "flag.checkered").font(.system(size: 21, weight: .bold)).padding(.bottom, 2)
            }
            Text(days > 0 ? self.daysLabel : self.todayLabel).font(.system(size: 10, weight: .bold, design: .rounded)).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.6)
        }.padding(.horizontal, 4)
    }
}

/// The two edges of the road, as on a map. A tall circuit lies down: a widget is wide.
@available(iOS 16.0, macOS 13.0, *)
private struct F1CircuitOutline: View {
    let geometry: F1CircuitGeometry
    private static let road: CGFloat = 4.4, between: CGFloat = 1.9

    private func path(in size: CGSize) -> Path {
        var points = self.geometry.points.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
        func span(_ value: (CGPoint) -> CGFloat) -> (low: CGFloat, length: CGFloat) {
            let values = points.map(value), low = values.min() ?? 0
            return (low, max(0.01, (values.max() ?? 1) - low))
        }
        if span(\.y).length > span(\.x).length { points = points.map { CGPoint(x: $0.y, y: -$0.x) } }
        let x = span(\.x), y = span(\.y), scale = min((size.width - Self.road) / x.length, (size.height - Self.road) / y.length)
        var path = Path()
        // From the left edge, where the name under it begins.
        path.addLines(points.map { CGPoint(x: ($0.x - x.low) * scale + Self.road / 2, y: ($0.y - y.low - y.length / 2) * scale + size.height / 2) })
        path.closeSubpath()
        return path
    }

    var body: some View {
        Canvas { context, size in
            let path = self.path(in: size)
            context.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: Self.road, lineCap: .round, lineJoin: .round))
            context.blendMode = .destinationOut
            context.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: Self.between, lineCap: .round, lineJoin: .round))
        }
    }
}
#endif
