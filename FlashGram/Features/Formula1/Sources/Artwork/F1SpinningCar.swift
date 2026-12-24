import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// A car turning on its stand, for widgets. The system never lets a widget draw by itself, but it keeps the
/// clocks in it going. So the film is made of clocks: each has a font whose digits are pictures of the car
/// (Tools/CarSpinner makes them), and each is a little behind the one before it. A film takes ten seconds.
public struct F1SpinningCar: View {
    /// What the clocks of a film show, and so how often each of them changes its picture.
    private enum Clocks {
        /// Whole seconds, for every iOS: twelve pictures a second.
        case seconds
        /// Tenths of a second, from iOS 18: sixty pictures with half as many clocks.
        case tenths

        /// The clocks in one of the two halves, and the pictures a second.
        var count: Int { return self == .seconds ? 12 : 6 }
        var rate: Double { return self == .seconds ? 12 : 60 }
        var blink: String { return self == .seconds ? "Blink" : "BlinkTenths" }
    }

    private let film: String, clocks: Clocks, height: CGFloat, start: Date, hasStill: Bool

    /// Nothing but the still is drawn without the team's fonts, and before iOS 18. A Live Activity with a picture larger
    /// than itself may not come at all, so there the film goes without one.
    public init(team: String, height: CGFloat, now: Date = Date(), hasStill: Bool = true) {
        self.init(film: team, clocks: .tenths, height: height, now: now, hasStill: hasStill)
    }

    /// Another film made in the same way: the storm of the music widget (FlashGram/Features/Music/Tools/StormFilm).
    public init(film: String, height: CGFloat, now: Date = Date(), hasStill: Bool = true) {
        self.init(film: film, clocks: .seconds, height: height, now: now, hasStill: hasStill)
    }

    private init(film: String, clocks: Clocks, height: CGFloat, now: Date, hasStill: Bool) {
        self.film = film
        self.clocks = clocks
        self.height = height
        self.hasStill = hasStill
        // In the past, so that every clock counts up.
        self.start = Date(timeIntervalSinceReferenceDate: (now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60 - 120)
    }

    /// The size of a picture for a height.
    public static func size(_ height: CGFloat) -> CGSize { return CGSize(width: height * 2, height: height) }

    #if canImport(UIKit)
    public static func still(_ team: String, clear: Bool) -> UIImage? {
        guard let url = Bundle.main.url(forResource: "F1Spin-" + team, withExtension: clear ? "heic" : "jpg") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    private var hasFonts: Bool {
        return [self.clocks.blink, self.film + "-0a", "\(self.film)-\(self.clocks.count - 1)b"].allSatisfy { UIFont(name: "F1Spin-" + $0, size: 12) != nil }
    }
    #else
    private var hasFonts: Bool { return true }
    #endif

    private var isTurning: Bool {
        if self.clocks == .tenths {
            guard #available(iOS 18.0, macOS 15.0, *) else { return false }
        }
        return self.hasFonts
    }

    public var body: some View {
        let size = Self.size(self.height), count = self.clocks.count, isTurning = self.isTurning
        ZStack {
            #if canImport(UIKit)
            if self.hasStill || !isTurning, let still = Self.still(self.film, clear: false) { Image(uiImage: still).resizable() }
            #endif
            if isTurning {
                // The end of an odd second, or tenth, for the instant in which the clocks above change hands.
                self.clock("\(self.film)-\(count - 1)b", phase: count - 1)
                // The even ones. A clock that is not at an even digit shows nothing, so the last one to change is on top.
                ForEach(0 ..< count, id: \.self) { phase in self.clock("\(self.film)-\(phase)a", phase: phase) }
                // The odd ones, over them.
                ZStack {
                    ForEach(0 ..< count, id: \.self) { phase in self.clock("\(self.film)-\(phase)b", phase: phase) }
                }
                .mask { self.clock(self.clocks.blink, phase: 0) }
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .environment(\.locale, Locale(identifier: "en_US_POSIX"))
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }

    private func time(_ phase: Int) -> Text {
        let start = self.start.addingTimeInterval(Double(phase) / self.clocks.rate)
        if self.clocks == .tenths, #available(iOS 18.0, macOS 15.0, *) {
            return Text(.currentDate, format: .stopwatch(startingAt: start, showsHours: false, maxPrecision: .milliseconds(100)))
        }
        return Text(start, style: .timer)
    }

    private func clock(_ font: String, phase: Int) -> some View {
        let size = Self.size(self.height)
        // The clock is given more room than a picture needs: it stands at the right edge, whatever its length.
        return self.time(phase)
            .font(.custom("F1Spin-" + font, fixedSize: self.height))
            .multilineTextAlignment(.trailing)
            .lineLimit(1)
            .frame(width: size.width * 2, height: size.height, alignment: .trailing)
            .offset(x: -size.width / 2)
            .frame(width: size.width, height: size.height)
    }
}
