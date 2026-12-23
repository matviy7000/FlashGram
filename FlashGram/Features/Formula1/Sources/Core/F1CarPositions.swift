import Foundation

/// Where every car is at any moment, made smooth from telemetry that arrives a few times a second and
/// with uneven time stamps. Used from the rendering thread while downloads add to it.
public final class F1CarPositions: @unchecked Sendable {
    public struct Sample: Equatable, Sendable {
        /// Seconds since 1970, and metres.
        public let time: Double, x: Double, y: Double, z: Double
        public init(time: Double, x: Double, y: Double, z: Double) { self.time = time; self.x = x; self.y = y; self.z = z }
    }

    public struct Place: Sendable {
        public let x: Double, y: Double, z: Double
        /// Metres a second, east and north.
        public let vx: Double, vy: Double
        public var speed: Double { return (self.vx * self.vx + self.vy * self.vy).squareRoot() }
    }

    private let lock = NSLock()
    private var tracks: [Int: [Sample]] = [:]
    private var anchor = (time: 0.0, uptime: 0.0, rate: 0.0)

    public init() {}

    // MARK: Telemetry

    public func add(_ samples: [Int: [Sample]]) {
        self.lock.lock()
        defer { self.lock.unlock() }
        for (number, fresh) in samples where !fresh.isEmpty {
            var all = self.tracks[number] ?? []
            let isLater = all.last.map { $0.time < fresh[0].time } ?? true
            all += fresh
            if !isLater || zip(fresh, fresh.dropFirst()).contains(where: { $0.time > $1.time }) { all.sort { $0.time < $1.time } }
            // The same record can arrive twice, and two in one instant make no speed.
            var output: [Sample] = []
            output.reserveCapacity(all.count)
            for sample in all where output.last.map({ sample.time - $0.time > 0.015 }) ?? true { output.append(sample) }
            self.tracks[number] = output
        }
    }

    public func removeAll() {
        self.lock.lock()
        self.tracks = [:]
        self.lock.unlock()
    }

    /// Forgets what is far from the moment on screen.
    public func trim(to range: ClosedRange<Double>) {
        self.lock.lock()
        for (number, samples) in self.tracks {
            guard let first = samples.first, let last = samples.last, first.time < range.lowerBound || last.time > range.upperBound else { continue }
            self.tracks[number] = samples.filter { range.contains($0.time) }
        }
        self.lock.unlock()
    }

    public var latest: Double? {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.tracks.values.compactMap { $0.last?.time }.max()
    }

    public var numbers: [Int] {
        self.lock.lock()
        defer { self.lock.unlock() }
        return Array(self.tracks.keys)
    }

    /// Half the time over which positions are averaged, in seconds: about six samples on each side. Shorter,
    /// and the uneven time stamps show as jumps of speed; longer, and the cars cut the corners.
    private static let reach = 1.7

    public func place(of number: Int, at time: Double) -> Place? {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard let samples = self.tracks[number], let first = samples.first, let last = samples.last,
              time > first.time - 3, time < last.time + 12 else { return nil }
        var low = 0, high = samples.count
        while low < high {
            let middle = (low + high) / 2
            if samples[middle].time < time { low = middle + 1 } else { high = middle }
        }
        // Outside the samples a car waits where it was seen.
        guard low > 0 else { return Place(x: first.x, y: first.y, z: first.z, vx: 0, vy: 0) }
        guard low < samples.count else { return Place(x: last.x, y: last.y, z: last.z, vx: 0, vy: 0) }
        let a = samples[low - 1], b = samples[low], gap = b.time - a.time
        if gap > 12 { return time - a.time < 6 ? Place(x: a.x, y: a.y, z: a.z, vx: 0, vy: 0) : Place(x: b.x, y: b.y, z: b.z, vx: 0, vy: 0) }

        // A parabola through the neighbours, the nearest counting most: it moves on evenly although the
        // time stamps are uneven, and it does not cut the corners.
        let reach = max(Self.reach, gap * 1.4)
        var s0 = 0.0, s1 = 0.0, s2 = 0.0, s3 = 0.0, s4 = 0.0, x = (0.0, 0.0, 0.0), y = (0.0, 0.0, 0.0), z = (0.0, 0.0, 0.0), count = 0
        func take(_ sample: Sample) {
            let t = sample.time - time, u = abs(t) / reach
            guard u < 1 else { return }
            let k = 1 - u * u * u, w = k * k * k
            s0 += w; s1 += w * t; s2 += w * t * t; s3 += w * t * t * t; s4 += w * t * t * t * t
            x.0 += w * sample.x; x.1 += w * t * sample.x; x.2 += w * t * t * sample.x
            y.0 += w * sample.y; y.1 += w * t * sample.y; y.2 += w * t * t * sample.y
            z.0 += w * sample.z; z.1 += w * t * sample.z; z.2 += w * t * t * sample.z
            count += 1
        }
        var index = low - 1
        while index >= 0, time - samples[index].time < reach { take(samples[index]); index -= 1 }
        index = low
        while index < samples.count, samples[index].time - time < reach { take(samples[index]); index += 1 }
        let c0 = s2 * s4 - s3 * s3, c1 = s2 * s3 - s1 * s4, c2 = s1 * s3 - s2 * s2, determinant = s0 * c0 + s1 * c1 + s2 * c2
        if count >= 5, determinant > 1e-7 {
            func value(_ m: (Double, Double, Double)) -> Double { return (c0 * m.0 + c1 * m.1 + c2 * m.2) / determinant }
            let d1 = s0 * s4 - s2 * s2, d2 = s1 * s2 - s0 * s3
            func slope(_ m: (Double, Double, Double)) -> Double { return (c1 * m.0 + d1 * m.1 + d2 * m.2) / determinant }
            return Place(x: value(x), y: value(y), z: value(z), vx: slope(x), vy: slope(y))
        }
        let k = (time - a.time) / gap
        return Place(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k, z: a.z + (b.z - a.z) * k, vx: (b.x - a.x) / gap, vy: (b.y - a.y) / gap)
    }

    // MARK: The clock

    /// From now on the moment on screen is `time`, going on at `rate`.
    public func setClock(time: Double, uptime: Double, rate: Double) {
        self.lock.lock()
        self.anchor = (time, uptime, rate)
        self.lock.unlock()
    }

    public func time(at uptime: Double) -> Double {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.anchor.time + (uptime - self.anchor.uptime) * self.anchor.rate
    }

    // MARK: Reading

    private struct Row: Decodable {
        let date: String, driver_number: Int, x: Double?, y: Double?, z: Double?
    }

    /// Reads the service's `location` records. It sends zeros for a car that is not there.
    public static func read(_ data: Data) throws -> [Int: [Sample]] {
        var output: [Int: [Sample]] = [:]
        for row in try JSONDecoder().decode([Row].self, from: data) {
            guard let x = row.x, let y = row.y, x != 0 || y != 0, let time = self.seconds(row.date) else { continue }
            output[row.driver_number, default: []].append(Sample(time: time, x: x / 10, y: y / 10, z: (row.z ?? 0) / 10))
        }
        return output
    }

    /// "2026-10-25T20:20:00.094000+00:00", always UTC. Thousands arrive at once, and a date formatter is slow.
    static func seconds(_ text: String) -> Double? {
        var numbers = [0, 0, 0, 0, 0, 0], index = 0, fraction = 0.0, unit = 0.0
        for byte in text.utf8 {
            if byte >= 48, byte <= 57 {
                if unit > 0 { fraction += Double(byte - 48) * unit; unit /= 10 } else { numbers[index] = numbers[index] * 10 + Int(byte - 48) }
            } else if byte == 46, index == 5 {
                unit = 0.1
            } else if index < 5 {
                index += 1
            } else {
                break
            }
        }
        guard index == 5, numbers[0] > 1970, (1 ... 12).contains(numbers[1]) else { return nil }
        // Days since 1970, counted in years that begin in March.
        let year = numbers[1] > 2 ? numbers[0] : numbers[0] - 1, month = (numbers[1] + 9) % 12
        let days = 365 * year + year / 4 - year / 100 + year / 400 + (month * 306 + 5) / 10 + numbers[2] - 1 - 719_468
        return Double(days * 86_400 + numbers[3] * 3600 + numbers[4] * 60 + numbers[5]) + fraction
    }
}
