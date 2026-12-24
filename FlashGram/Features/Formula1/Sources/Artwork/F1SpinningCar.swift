import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// A car turning on its stand, for widgets. The system never lets a widget draw by itself, but it keeps the
/// clocks in it going. So the film is made of clocks: each has a font whose digits are pictures of the car
/// (Tools/CarSpinner makes them), and each is a twelfth of a second behind the one before it.
public struct F1SpinningCar: View {
    /// Pictures a second. A turn takes ten seconds: the last digit of a clock.
    static let rate = 12
    private let team: String, height: CGFloat, start: Date, hasStill: Bool

    /// Nothing but the still is drawn without the team's fonts. A Live Activity with a picture larger than itself may not
    /// come at all, so there the film goes without one.
    public init(team: String, height: CGFloat, now: Date = Date(), hasStill: Bool = true) {
        self.team = team
        self.height = height
        self.hasStill = hasStill
        // In the past, so that every clock counts up.
        self.start = Date(timeIntervalSinceReferenceDate: (now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60 - 120)
    }

    /// Another film made in the same way: the storm of the music widget (FlashGram/Features/Music/Tools/StormFilm).
    public init(film: String, height: CGFloat, now: Date = Date(), hasStill: Bool = true) { self.init(team: film, height: height, now: now, hasStill: hasStill) }

    /// The size of a picture for a height.
    public static func size(_ height: CGFloat) -> CGSize { return CGSize(width: height * 2, height: height) }

    #if canImport(UIKit)
    public static func still(_ team: String, clear: Bool) -> UIImage? {
        guard let url = Bundle.main.url(forResource: "F1Spin-" + team, withExtension: clear ? "heic" : "jpg") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    private var hasFonts: Bool {
        return UIFont(name: "F1Spin-Blink", size: 12) != nil && UIFont(name: "F1Spin-\(self.team)-0a", size: 12) != nil && UIFont(name: "F1Spin-\(self.team)-\(Self.rate - 1)b", size: 12) != nil
    }
    #else
    private var hasFonts: Bool { return true }
    #endif

    public var body: some View {
        let size = Self.size(self.height)
        ZStack {
            #if canImport(UIKit)
            if self.hasStill, let still = Self.still(self.team, clear: false) { Image(uiImage: still).resizable() }
            #endif
            if self.hasFonts {
                // The end of an odd second, for the instant in which the clocks above change hands.
                self.clock("\(self.team)-\(Self.rate - 1)b", behind: Double(Self.rate - 1) / Double(Self.rate))
                // Even seconds. A clock that is not at an even digit shows nothing, so the last one to change is on top.
                ForEach(0 ..< Self.rate, id: \.self) { phase in self.clock("\(self.team)-\(phase)a", behind: Double(phase) / Double(Self.rate)) }
                // Odd seconds, over the even ones.
                ZStack {
                    ForEach(0 ..< Self.rate, id: \.self) { phase in self.clock("\(self.team)-\(phase)b", behind: Double(phase) / Double(Self.rate)) }
                }
                .mask { self.clock("Blink", behind: 0) }
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .environment(\.locale, Locale(identifier: "en_US_POSIX"))
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }

    private func clock(_ font: String, behind: Double) -> some View {
        let size = Self.size(self.height)
        // The clock is given more room than a picture needs: it stands at the right edge, whatever its length.
        return Text(self.start.addingTimeInterval(behind), style: .timer)
            .font(.custom("F1Spin-" + font, fixedSize: self.height))
            .multilineTextAlignment(.trailing)
            .lineLimit(1)
            .frame(width: size.width * 2, height: size.height, alignment: .trailing)
            .offset(x: -size.width / 2)
            .frame(width: size.width, height: size.height)
    }
}
