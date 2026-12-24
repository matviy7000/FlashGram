import Foundation
import ImageIO

/// Writes a TrueType font in which the end of a clock's text is a picture. The digits themselves are empty: only the
/// substitution of the last one, or of the last two with the point between them, brings a picture. So whatever fails,
/// nothing wrong is drawn.
struct PictureFont {
    let name: String
    /// The size of a picture in pixels. Its height is one em.
    let width: Int, height: Int
    /// A JPEG for each last digit, or nothing. A hundred of them: for the seconds and tenths of "1:23.4", from 0.0 to 9.9.
    let pictures: [Data?]
    /// Instead of pictures, a solid block for these.
    var blocks: Set<Int> = []

    private static let em = 1000

    private struct Bytes {
        var data = Data()
        mutating func u8(_ v: Int) { self.data.append(UInt8(v)) }
        mutating func u16(_ v: Int) { self.data.append(contentsOf: [UInt8((v >> 8) & 255), UInt8(v & 255)]) }
        mutating func u32(_ v: Int) { self.u16((v >> 16) & 0xffff); self.u16(v & 0xffff) }
        mutating func tag(_ v: String) { self.data.append(contentsOf: Array(v.utf8)) }
        mutating func pad(_ n: Int) { while self.data.count % n != 0 { self.data.append(0) } }
    }

    // Glyphs: 0 nothing, 1 colon and other signs, 2–11 digits, 12 the decimal point, 13 and on the pictures.
    private static let sign = 1, digit = 2, point = 12, last = 13
    private var count: Int { return Self.last + self.pictures.count }

    /// Ten seconds of pictures as the fonts that `F1SpinningCar` plays. Returns their size.
    static func write(film: String, frames: [Data], rate: Int, width: Int, height: Int, to out: URL) throws -> Int {
        var total = 0
        for phase in 0 ..< rate {
            // Two fonts for a phase: one has the even seconds, the other the odd ones.
            for half in 0 ..< 2 {
                let name = "F1Spin-\(film)-\(phase)\(half == 0 ? "a" : "b")"
                let font = PictureFont(name: name, width: width, height: height, pictures: (0 ..< 10).map { $0 % 2 == half ? frames[$0 * rate + phase] : nil }).data()
                total += font.count
                try font.write(to: out.appendingPathComponent(name + ".ttf"))
            }
        }
        return total
    }

    /// The same for clocks with tenths of a second: `rate` is ten times the number of clocks in a half.
    static func writeTenths(film: String, frames: [Data], rate: Int, width: Int, height: Int, to out: URL) throws -> Int {
        var total = 0
        for phase in 0 ..< rate / 10 {
            for half in 0 ..< 2 {
                let name = "F1Spin-\(film)-\(phase)\(half == 0 ? "a" : "b")"
                let font = PictureFont(name: name, width: width, height: height, pictures: (0 ..< 100).map { $0 % 2 == half ? frames[$0 * rate / 10 + phase] : nil }).data()
                total += font.count
                try font.write(to: out.appendingPathComponent(name + ".ttf"))
            }
        }
        return total
    }

    func data() -> Data {
        let advance = self.width * Self.em / self.height
        var tables: [(String, Data)] = []

        var glyf = Bytes(), loca = Bytes()
        for glyph in 0 ..< self.count {
            loca.u32(glyf.data.count)
            guard glyph >= Self.last, self.blocks.contains(glyph - Self.last) else { continue }
            glyf.u16(1); for v in [0, 0, advance, Self.em] { glyf.u16(v) }
            glyf.u16(3); glyf.u16(0)
            for _ in 0 ..< 4 { glyf.u8(1) }
            for v in [0, 0, advance, 0] { glyf.u16(v) }
            for v in [0, Self.em, 0, -Self.em] { glyf.u16(v) }
            glyf.pad(4)
        }
        loca.u32(glyf.data.count)
        if glyf.data.isEmpty { glyf.u32(0) }

        var head = Bytes()
        head.u32(0x10000); head.u32(0x10000); head.u32(0); head.u32(0x5F0F3CF5); head.u16(3); head.u16(Self.em)
        for _ in 0 ..< 2 { head.u32(0); head.u32(0xE0000000) }
        for v in [0, 0, advance, Self.em, 0, 8, 2, 1, 0] { head.u16(v) }

        var hhea = Bytes()
        hhea.u32(0x10000)
        for v in [Self.em, 0, 0, advance, 0, 0, advance, 1, 0, 0, 0, 0, 0, 0, 0, self.count] { hhea.u16(v) }

        var hmtx = Bytes()
        for glyph in 0 ..< self.count { hmtx.u16(glyph >= Self.last ? advance : 0); hmtx.u16(0) }

        var maxp = Bytes()
        maxp.u32(0x10000)
        for v in [self.count, 4, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0] { maxp.u16(v) }

        var os2 = Bytes()
        for v in [4, advance, 400, 5, 0, 650, 600, 0, 75, 650, 600, 0, 350, 50, 300, 0] { os2.u16(v) }
        for _ in 0 ..< 10 { os2.u8(0) }
        for _ in 0 ..< 4 { os2.u32(0) }
        os2.tag("FLGR")
        for v in [0x40, 0x20, 0x6F9, Self.em, 0, 0, Self.em, 0] { os2.u16(v) }
        os2.u32(1); os2.u32(0)
        for v in [500, 700, 0, 0x20, 2] { os2.u16(v) }

        var name = Bytes(), texts = Bytes()
        let names = [(1, self.name), (2, "Regular"), (3, self.name), (4, self.name), (6, self.name)]
        name.u16(0); name.u16(names.count); name.u16(6 + names.count * 12)
        for (id, text) in names {
            let bytes = text.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 255)] }
            for v in [3, 1, 0x409, id, bytes.count, texts.data.count] { name.u16(v) }
            texts.data.append(contentsOf: bytes)
        }
        name.data.append(texts.data)

        var post = Bytes()
        post.u32(0x30000); post.u32(0); post.u16(-100 & 0xffff); post.u16(50); post.u32(1)
        for _ in 0 ..< 4 { post.u32(0) }

        // Characters: western and both kinds of Arabic digits, and the signs of a clock.
        var groups = [0x20, 0x2D, 0x3A, 0x2026, 0x202F, 0xA0, 0x2212, 0x200E, 0x200F].map { ($0, $0, Self.sign) } + [0x2C, 0x2E, 0x66B].map { ($0, $0, Self.point) } + [0x30, 0x660, 0x6F0].map { ($0, $0 + 9, Self.digit) }
        groups.sort { $0.0 < $1.0 }
        var cmap = Bytes(), short = Bytes()
        let segments = groups.map { ($0.0, $0.1, ($0.2 - $0.0) & 0xffff) } + [(0xffff, 0xffff, 1)]
        let n = segments.count, power = 1 << Int(log2(Double(n)))
        for v in [4, 16 + n * 8, 0, n * 2, power * 2, Int(log2(Double(power))), (n - power) * 2] { short.u16(v) }
        for s in segments { short.u16(s.1) }
        short.u16(0)
        for s in segments { short.u16(s.0) }
        for s in segments { short.u16(s.2) }
        for _ in segments { short.u16(0) }
        for v in [0, 1, 3, 1] { cmap.u16(v) }
        cmap.u32(12)
        cmap.data.append(short.data)

        tables = [("GSUB", self.pictures.count == 100 ? self.ligatures() : self.substitution()), ("OS/2", os2.data), ("cmap", cmap.data), ("glyf", glyf.data), ("head", head.data), ("hhea", hhea.data), ("hmtx", hmtx.data),
                  ("loca", loca.data), ("maxp", maxp.data), ("name", name.data), ("post", post.data)]
        if self.blocks.isEmpty { tables.append(("sbix", self.bitmaps())) }
        return Self.file(tables)
    }

    private func bitmaps() -> Data {
        var strike = Bytes(), body = Bytes()
        strike.u16(self.height); strike.u16(72)
        let start = 4 + (self.count + 1) * 4
        for glyph in 0 ..< self.count {
            strike.u32(start + body.data.count)
            guard glyph >= Self.last, let picture = self.pictures[glyph - Self.last] else { continue }
            body.u16(0); body.u16(0); body.tag("jpg ")
            body.data.append(picture)
            body.pad(4)
        }
        strike.u32(start + body.data.count)
        var table = Bytes()
        table.u16(1); table.u16(1); table.u32(1); table.u32(12)
        table.data.append(strike.data)
        table.data.append(body.data)
        return table.data
    }

    private static func coverage(_ range: ClosedRange<Int>) -> Bytes {
        var b = Bytes()
        for v in [2, 1, range.lowerBound, range.upperBound, 0] { b.u16(v) }
        return b
    }

    /// A digit, the point and a digit become one picture.
    private func ligatures() -> Data {
        var sets = Bytes(), offsets: [Int] = []
        for second in 0 ..< 10 {
            offsets.append(6 + 10 * 2 + sets.data.count)
            sets.u16(10)
            for tenth in 0 ..< 10 { sets.u16(2 + 10 * 2 + tenth * 8) }
            for tenth in 0 ..< 10 { for v in [Self.last + second * 10 + tenth, 3, Self.point, Self.digit + tenth] { sets.u16(v) } }
        }
        var table = Bytes()
        table.u16(1); table.u16(6 + 10 * 2 + sets.data.count); table.u16(10)
        for offset in offsets { table.u16(offset) }
        table.data.append(sets.data)
        table.data.append(Self.coverage(Self.digit ... Self.digit + 9).data)
        var lookups = Bytes()
        for v in [1, 4, 4, 0, 1, 8] { lookups.u16(v) }
        lookups.data.append(table.data)
        return Self.composition(lookups)
    }

    /// A digit with no digit or sign behind it becomes a picture.
    private func substitution() -> Data {
        // First subtable: a digit that something follows. It stays.
        var stay = Bytes()
        for v in [3, 0, 1, 14, 1, 24, 0] { stay.u16(v) }
        stay.data.append(Self.coverage(Self.digit ... Self.digit + 9).data)
        stay.data.append(Self.coverage(Self.sign ... self.count - 1).data)
        var change = Bytes()
        for v in [3, 0, 1, 16, 0, 1, 0, 1] { change.u16(v) }
        change.data.append(Self.coverage(Self.digit ... Self.digit + 9).data)
        var single = Bytes()
        for v in [1, 6, Self.last - Self.digit] { single.u16(v) }
        single.data.append(Self.coverage(Self.digit ... Self.digit + 9).data)

        var chain = Bytes()
        for v in [6, 0, 2, 10, 10 + stay.data.count] { chain.u16(v) }
        chain.data.append(stay.data); chain.data.append(change.data)
        var plain = Bytes()
        for v in [1, 0, 1, 8] { plain.u16(v) }
        plain.data.append(single.data)
        var lookups = Bytes()
        for v in [2, 6, 6 + chain.data.count] { lookups.u16(v) }
        lookups.data.append(chain.data); lookups.data.append(plain.data)
        return Self.composition(lookups)
    }

    /// `ccmp`, the feature that is always on, with the first of the lookups.
    private static func composition(_ lookups: Bytes) -> Data {
        var scripts = Bytes()
        let tags = ["DFLT", "arab", "latn"]
        scripts.u16(tags.count)
        for tag in tags { scripts.tag(tag); scripts.u16(2 + tags.count * 6) }
        for v in [4, 0, 0, 0xffff, 1, 0] { scripts.u16(v) }
        var features = Bytes()
        features.u16(1); features.tag("ccmp"); features.u16(8)
        for v in [0, 1, 0] { features.u16(v) }

        var table = Bytes()
        table.u32(0x10000)
        table.u16(10); table.u16(10 + scripts.data.count); table.u16(10 + scripts.data.count + features.data.count)
        table.data.append(scripts.data); table.data.append(features.data); table.data.append(lookups.data)
        return table.data
    }

    private static func sum(_ data: Data) -> Int {
        var total: UInt32 = 0
        var padded = data
        while padded.count % 4 != 0 { padded.append(0) }
        padded.withUnsafeBytes { raw in for word in raw.bindMemory(to: UInt32.self) { total = total &+ word.bigEndian } }
        return Int(total)
    }

    private static func file(_ tables: [(String, Data)]) -> Data {
        var out = Bytes(), body = Bytes()
        let n = tables.count, power = 1 << Int(log2(Double(n)))
        out.u32(0x10000); out.u16(n); out.u16(power * 16); out.u16(Int(log2(Double(power)))); out.u16((n - power) * 16)
        var headAt = 0
        for (tag, data) in tables {
            let at = 12 + n * 16 + body.data.count
            if tag == "head" { headAt = at }
            out.tag(tag); out.u32(self.sum(data)); out.u32(at); out.u32(data.count)
            body.data.append(data); body.pad(4)
        }
        out.data.append(body.data)
        var adjust = Bytes()
        adjust.u32((0xB1B0AFBA - self.sum(out.data)) & 0xffffffff)
        out.data.replaceSubrange(headAt + 8 ..< headAt + 12, with: adjust.data)
        return out.data
    }
}

func encode(_ image: CGImage, _ type: String, _ quality: Double) -> Data {
    let data = NSMutableData(), target = CGImageDestinationCreateWithData(data, type as CFString, 1, nil)!
    CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    CGImageDestinationFinalize(target)
    return data as Data
}

/// Without the colour profile and the camera's notes: they would repeat in every picture.
func bare(_ jpeg: Data) -> Data {
    let bytes = [UInt8](jpeg)
    var out = Array(bytes[0 ..< 2]), at = 2
    while at + 4 <= bytes.count, bytes[at] == 0xff {
        let marker = bytes[at + 1], length = Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
        if marker == 0xda { break }
        if !(0xe1 ... 0xef).contains(marker) { out += bytes[at ..< at + 2 + length] }
        at += 2 + length
    }
    return Data(out + bytes[at...])
}
