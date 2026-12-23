import GGFormula1Core
import SwiftUI

/// The upper edge of a drawn circuit, for lights and markers that follow it.
public struct F1CircuitTrack {
    public let points: [CGPoint]
    public let line: CGFloat
    public let depth: CGFloat
    public let path: Path

    public init?(geometry: F1CircuitGeometry, size: CGSize, dimensional: Bool) {
        let source = geometry.points
        guard source.count >= 3, size.width > 1, size.height > 1 else { return nil }
        let extent = min(size.width, size.height)
        let line = max(1.5, extent * (dimensional ? 0.058 : 0.034))
        let depth = dimensional ? extent * 0.19 : 0
        let rotated = source.map { point -> CGPoint in
            let x = CGFloat(point.x - 0.5)
            let y = CGFloat(point.y - 0.5)
            if dimensional {
                // Rotate the original map into the presentation plane, then tilt it.
                return CGPoint(x: x * 0.866 - y * 0.5, y: (x * 0.5 + y * 0.866) * 0.60)
            }
            return CGPoint(x: x, y: y)
        }
        guard let minX = rotated.map(\.x).min(), let maxX = rotated.map(\.x).max(),
              let minY = rotated.map(\.y).min(), let maxY = rotated.map(\.y).max() else { return nil }
        let scale = min((size.width - line * 2.4) / max(0.01, maxX - minX),
                        (size.height - depth - line * 2.7) / max(0.01, maxY - minY))
        guard scale > 0 else { return nil }
        let points = rotated.map { point in
            CGPoint(x: (point.x - (minX + maxX) / 2) * scale + size.width / 2,
                    y: (point.y - (minY + maxY) / 2) * scale + (size.height - depth) / 2)
        }
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        self.points = points
        self.line = line
        self.depth = depth
        self.path = path
    }

    /// The length of the closed line.
    public var length: CGFloat {
        return zip(self.points, self.points.dropFirst() + self.points.prefix(1)).reduce(0) { $0 + hypot($1.0.x - $1.1.x, $1.0.y - $1.1.y) }
    }
}

/// An orthographic view of an extruded circuit centerline. The same renderer is
/// used by the racing screens and WidgetKit, with the supplied track geometry.
public struct F1CircuitArt: View {
    public let geometry: F1CircuitGeometry?
    public let tint: Color
    public let dimensional: Bool

    public init(geometry: F1CircuitGeometry?, tint: Color, dimensional: Bool = true) {
        self.geometry = geometry
        self.tint = tint
        self.dimensional = dimensional
    }

    public var body: some View {
        if let geometry {
            Canvas { context, size in
                guard let track = F1CircuitTrack(geometry: geometry, size: size, dimensional: dimensional) else { return }
                let line = track.line, depth = track.depth
                func path(offset: CGFloat = 0) -> Path {
                    return offset == 0 ? track.path : track.path.offsetBy(dx: 0, dy: offset)
                }
                let stroke = StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round)
                if dimensional {
                    // Draw the contact shadow and the vertical walls in back-to-front order.
                    var shadow = context
                    shadow.addFilter(.blur(radius: line * 0.9))
                    shadow.stroke(path(offset: depth + line * 0.55), with: .color(.black.opacity(0.62)),
                                  style: StrokeStyle(lineWidth: line * 1.5, lineCap: .round, lineJoin: .round))
                    let layers = max(2, Int(ceil(depth)))
                    for index in stride(from: layers, through: 1, by: -1) {
                        let offset = depth * CGFloat(index) / CGFloat(layers)
                        let wall = path(offset: offset)
                        context.stroke(wall, with: .color(tint), style: stroke)
                        context.stroke(wall, with: .linearGradient(Gradient(colors: [.black.opacity(0.58), .black.opacity(0.28), .black.opacity(0.69)]),
                            startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)), style: stroke)
                    }
                    // The upper edge has a dark bevel, colored face and a narrow reflected light.
                    context.stroke(path(), with: .color(.black.opacity(0.56)), style: StrokeStyle(lineWidth: line * 1.13, lineCap: .round, lineJoin: .round))
                    context.stroke(path(), with: .color(tint), style: stroke)
                    context.stroke(path(offset: -line * 0.15), with: .linearGradient(Gradient(colors: [.white.opacity(0.55), .white.opacity(0.12), .clear]),
                        startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height * 0.8)),
                        style: StrokeStyle(lineWidth: line * 0.24, lineCap: .round, lineJoin: .round))
                } else {
                    context.stroke(path(), with: .color(tint), style: stroke)
                }
                // A small finish-line marker gives the layout a consistent orientation.
                if let first = track.points.first {
                    context.fill(Path(ellipseIn: CGRect(x: first.x - line * 0.41, y: first.y - line * 0.41,
                                                       width: line * 0.82, height: line * 0.82)), with: .color(.white))
                }
            }.accessibilityHidden(true)
        } else {
            Image(systemName: "flag.checkered").font(.system(size: 38, weight: .light))
                .foregroundColor(tint.opacity(0.65)).frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityHidden(true)
        }
    }
}
