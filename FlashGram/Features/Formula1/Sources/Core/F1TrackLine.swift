import Foundation

/// The line the cars drive on a circuit, measured from their position telemetry: metres, with the real
/// heights, in the coordinates that the timing service gives the cars. Made by Tools/TrackPacker.
public struct F1TrackLine: Sendable {
    public struct Point: Sendable, Equatable {
        /// East, north and up, in metres.
        public var x: Double, y: Double, z: Double
        public init(x: Double, y: Double, z: Double) { self.x = x; self.y = y; self.z = z }
    }

    public let id: String
    /// Closed: the last point is one step before the first, which is on the start line.
    public let points: [Point]
    /// Open, from the pit entry to the exit. Empty when it was not measured.
    public let pit: [Point]
    /// The distance from the start line at each point.
    public let distances: [Double]
    public let length: Double

    public init?(id: String, points: [Point], pit: [Point] = []) {
        guard points.count >= 16 else { return nil }
        self.id = id
        self.points = points
        self.pit = pit
        var distances = [0.0], total = 0.0
        for index in points.indices {
            let a = points[index], b = points[(index + 1) % points.count]
            total += (((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)).squareRoot())
            if index + 1 < points.count { distances.append(total) }
        }
        guard total > 500, total < 40_000 else { return nil }
        self.distances = distances
        self.length = total
    }

    /// A smooth curve through the points, `step` metres apart or a little less.
    public func path(step: Double) -> [Point] {
        let count = max(16, Int((self.length / step).rounded(.up)))
        var output: [Point] = [], segment = 0
        output.reserveCapacity(count)
        for index in 0 ..< count {
            let distance = self.length * Double(index) / Double(count)
            while segment + 1 < self.points.count, self.distances[segment + 1] <= distance { segment += 1 }
            let end = segment + 1 < self.points.count ? self.distances[segment + 1] : self.length
            output.append(Self.curve(self.points, segment, (distance - self.distances[segment]) / max(1e-6, end - self.distances[segment])))
        }
        return output
    }

    /// Where a car is after `distance` metres from the start line.
    public func point(at distance: Double) -> Point {
        var distance = distance.truncatingRemainder(dividingBy: self.length)
        if distance < 0 { distance += self.length }
        var low = 0, high = self.points.count
        while high - low > 1 {
            let middle = (low + high) / 2
            if self.distances[middle] <= distance { low = middle } else { high = middle }
        }
        let end = low + 1 < self.points.count ? self.distances[low + 1] : self.length
        return Self.curve(self.points, low, (distance - self.distances[low]) / max(1e-6, end - self.distances[low]))
    }

    private static func curve(_ points: [Point], _ index: Int, _ t: Double) -> Point {
        let n = points.count, a = points[(index + n - 1) % n], b = points[index], c = points[(index + 1) % n], d = points[(index + 2) % n]
        func mix(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double {
            return b + 0.5 * t * (c - a + t * (2 * a - 5 * b + 4 * c - d + t * (3 * (b - c) + d - a)))
        }
        return Point(x: mix(a.x, b.x, c.x, d.x), y: mix(a.y, b.y, c.y, d.y), z: mix(a.z, b.z, c.z, d.z))
    }

    /// The angle, in radians, that lays the circuit's longer side along x.
    public var bearing: Double {
        let n = Double(self.points.count), mx = self.points.reduce(0) { $0 + $1.x } / n, my = self.points.reduce(0) { $0 + $1.y } / n
        var xx = 0.0, yy = 0.0, xy = 0.0
        for point in self.points {
            xx += (point.x - mx) * (point.x - mx)
            yy += (point.y - my) * (point.y - my)
            xy += (point.x - mx) * (point.y - my)
        }
        return 0.5 * atan2(2 * xy, xx - yy)
    }

    // MARK: The bundled file

    private struct File: Decodable {
        struct Track: Decodable { let id: String, line: [Int], pit: [Int] }
        let tracks: [Track]
    }

    public static let fileName = "Formula1Tracks.json"

    /// Every circuit of the file, by the identifiers of `F1CircuitGeometry`.
    public static func read(_ data: Data) -> [String: F1TrackLine] {
        guard let file = try? JSONDecoder().decode(File.self, from: data) else { return [:] }
        func points(_ values: [Int]) -> [Point] {
            return stride(from: 0, to: values.count - values.count % 3, by: 3).map {
                Point(x: Double(values[$0]) / 10, y: Double(values[$0 + 1]) / 10, z: Double(values[$0 + 2]) / 10)
            }
        }
        var output: [String: F1TrackLine] = [:]
        for track in file.tracks { output[track.id] = F1TrackLine(id: track.id, points: points(track.line), pit: points(track.pit)) }
        return output
    }
}
