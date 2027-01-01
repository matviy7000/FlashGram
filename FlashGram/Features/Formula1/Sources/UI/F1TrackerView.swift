import GGCore
import GGFormula1Core
import SwiftUI
import UIKit

private extension F1LiveModel {
    var mapCars: [F1MapCar] {
        return self.drivers.map { F1MapCar(number: $0.number, code: $0.code, color: $0.color.flatMap { UInt32($0, radix: 16) } ?? 0xa0a4ad, rank: self.snapshot?.drivers[$0.number]?.position ?? 99) }
    }
}

/// The circuit's colour as a number, for the 3D model.
private func f1Tint(_ circuit: F1Circuit) -> UInt32 { return F1RacingPalette.circuitRGB(circuit.id) }

/// The map among the timing sections. It opens over the whole screen with a tap.
struct F1TrackCard: View {
    @ObservedObject var live: F1LiveModel
    @ObservedObject var tracker: F1Tracker
    let event: F1Event
    let colors: F1Colors
    let openMap: () -> Void
    let openCircuit: () -> Void

    var body: some View {
        F1Card(colors: self.colors) {
            Button(action: self.openMap) {
                ZStack {
                    F1Studio(tint: self.colors.circuit(self.event.circuit))
                    if let line = self.tracker.line {
                        F1TrackView(line: line, tint: f1Tint(self.event.circuit), positions: self.tracker.positions, cars: self.live.mapCars, isInteractive: false,
                                    insets: EdgeInsets(top: 26, leading: 0, bottom: 6, trailing: 0))
                    }
                    F1TrackerStatus(tracker: self.tracker, live: self.live)
                }
                .frame(height: GGCore.isMac ? 560 : 330).foregroundColor(.white)
                .overlay(alignment: .topTrailing) {
                    Label(GGStrings.Formula1.fullScreen, systemImage: "arrow.up.left.and.arrow.down.right").font(.caption.weight(.bold))
                        .padding(.horizontal, 11).padding(.vertical, 8).background(Capsule().fill(.black.opacity(0.5))).padding(10)
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .contentShape(Rectangle())
            }.buttonStyle(F1PressStyle()).accessibilityLabel(Text(GGStrings.Formula1.map))
            F1Action(title: self.event.circuit.name, symbol: "map", colors: self.colors, action: self.openCircuit)
        }
        .onAppear { self.tracker.appear() }.onDisappear { self.tracker.disappear() }
    }
}

/// What the map waits for, if it waits.
private struct F1TrackerStatus: View {
    @ObservedObject var tracker: F1Tracker
    @ObservedObject var live: F1LiveModel

    var body: some View {
        if self.tracker.hasFailed {
            Button { self.tracker.retry() } label: {
                Label(GGStrings.Formula1.retry, systemImage: "arrow.clockwise").font(.subheadline.weight(.semibold)).padding(.horizontal, 16).frame(height: 42).f1Glass(interactive: true)
            }.buttonStyle(F1PressStyle())
        } else if self.tracker.isEmpty {
            Label(GGStrings.Formula1.unavailable, systemImage: "antenna.radiowaves.left.and.right.slash").font(.caption.weight(.semibold))
                .padding(.horizontal, 14).frame(height: 36).background(Capsule().fill(.black.opacity(0.55))).allowsHitTesting(false)
        } else if self.tracker.isWaiting {
            HStack(spacing: 9) {
                ProgressView().tint(.white)
                Text(GGStrings.Formula1.loading).font(.caption.weight(.semibold))
            }.padding(.horizontal, 14).frame(height: 36).background(Capsule().fill(.black.opacity(0.55))).allowsHitTesting(false)
        }
    }
}

/// The race on the whole screen: follow a car, come closer, turn the model.
struct F1TrackerPage: View {
    @ObservedObject var live: F1LiveModel
    @ObservedObject var tracker: F1Tracker
    @ObservedObject var model: F1CenterModel
    let event: F1Event
    let session: F1Session
    @State private var followed: Int?
    @State private var isFlat = false
    @State private var overview = 0
    @State private var hasHint = true
    @Environment(\.f1ScreenInsets) private var insets

    var body: some View {
        GeometryReader { geometry in
            let isWide = geometry.size.width > geometry.size.height
            ZStack {
                F1Studio(tint: self.model.colors.circuit(self.event.circuit))
                if let line = self.tracker.line {
                    F1TrackView(line: line, tint: f1Tint(self.event.circuit), positions: self.tracker.positions, cars: self.live.mapCars, followed: self.followed, isFlat: self.isFlat, overview: self.overview,
                                insets: EdgeInsets(top: self.insets.top + 64, leading: self.insets.leading, bottom: self.insets.bottom + (isWide ? 70 : 170), trailing: self.insets.trailing), picked: self.follow)
                }
                F1TrackerStatus(tracker: self.tracker, live: self.live)
                VStack(spacing: 10) {
                    F1MapHeader(title: self.event.name, subtitle: self.subtitle, isFlat: self.$isFlat) {
                        self.follow(nil)
                        self.overview += 1
                    }
                    Spacer(minLength: 0)
                    if let followed = self.followed, let driver = self.live.drivers.first(where: { $0.number == followed }) {
                        self.card(driver).transition(.move(edge: .bottom).combined(with: .opacity))
                    } else if self.hasHint {
                        Text(GGCore.isMac ? GGStrings.Formula1.mapHintMac : GGStrings.Formula1.mapHint).font(.caption.weight(.medium)).foregroundColor(.white.opacity(0.75)).multilineTextAlignment(.center).padding(.horizontal, 30)
                    }
                    if isWide {
                        HStack(spacing: 12) { self.playback.frame(width: min(560, geometry.size.width * 0.42)); self.strip }.padding(.leading, 16)
                    } else {
                        self.strip
                        self.playback.padding(.horizontal, 16)
                    }
                }.padding(.vertical, 8).padding(self.insets)
            }.frame(width: geometry.size.width, height: geometry.size.height)
        }
        .ignoresSafeArea().foregroundColor(.white)
        .onAppear { self.tracker.appear() }.onDisappear { self.tracker.disappear() }
    }

    private var subtitle: String {
        let lap = self.live.snapshot?.leaderLap.map { " · " + GGStrings.Formula1.laps + " \($0)" } ?? ""
        return self.session.title + lap
    }

    private func follow(_ number: Int?) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
            self.followed = number == self.followed ? nil : number
            self.hasHint = false
        }
    }

    private func color(_ driver: F1LiveDriver) -> Color { return self.model.colors.racingColor(driver.color) }

    private var strip: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(self.live.sortedDrivers) { driver in
                        let isFollowed = driver.number == self.followed
                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            self.follow(driver.number)
                        } label: {
                            HStack(spacing: 6) {
                                Text(self.live.snapshot?.drivers[driver.number]?.position.map(String.init) ?? "–").font(.caption.weight(.bold).monospacedDigit()).foregroundColor(.white.opacity(0.6))
                                Text(driver.code).font(.subheadline.weight(.heavy))
                            }
                            .padding(.leading, 13).padding(.trailing, 12).frame(height: 38)
                            .background(alignment: .leading) { self.color(driver).frame(width: 5) }
                            .background(isFollowed ? self.color(driver).opacity(0.5) : .black.opacity(0.45))
                            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(.white.opacity(isFollowed ? 0.7 : 0.1)))
                        }.buttonStyle(F1PressStyle()).id(driver.number).accessibilityAddTraits(isFollowed ? .isSelected : [])
                    }
                }.padding(.horizontal, 16)
            }
            .onChange(of: self.followed) { number in
                if let number { withAnimation(.easeInOut(duration: 0.25)) { scroll.scrollTo(number, anchor: .center) } }
            }
        }
    }

    private func card(_ driver: F1LiveDriver) -> some View {
        let timing = self.live.snapshot?.drivers[driver.number]
        let speed = self.tracker.positions.place(of: driver.number, at: self.live.displayDate.timeIntervalSince1970)?.speed
        return HStack(spacing: 14) {
            Text(timing?.position.map(String.init) ?? "–").font(.system(size: 34, weight: .black)).italic().foregroundColor(self.color(driver)).frame(minWidth: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(driver.name).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                Text([driver.team, timing?.compound?.capitalized].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundColor(.white.opacity(0.65)).lineLimit(1)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) {
                Text(self.model.speed(speed.map { ($0 * 3.6).rounded() })).font(.headline.monospacedDigit())
                Text(timing?.gap.display ?? "—").font(.caption.monospacedDigit()).foregroundColor(.white.opacity(0.65))
            }
            Button { self.follow(nil) } label: {
                Image(systemName: "xmark").font(.caption.weight(.heavy)).frame(width: 34, height: 34).background(Circle().fill(.white.opacity(0.12)))
            }.buttonStyle(F1PressStyle()).accessibilityLabel(Text(GGStrings.Formula1.wholeTrack))
        }
        .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 10).frame(maxWidth: 460)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.black.opacity(0.55)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(self.color(driver).opacity(0.6)))
        .padding(.horizontal, 16)
    }

    private var playback: some View {
        HStack(spacing: 10) {
            Button { self.live.togglePlaying() } label: {
                Image(systemName: self.live.playing ? "pause.fill" : "play.fill").font(.system(size: 17, weight: .bold)).frame(width: 44, height: 44).f1Glass(interactive: true)
            }.buttonStyle(F1PressStyle()).accessibilityLabel(Text(self.live.playing ? GGStrings.Formula1.pause : GGStrings.Formula1.play))
            Slider(value: Binding(get: { self.live.position }, set: { value in Task { await self.live.seek(value) } }), in: 0 ... max(1, self.live.duration)).tint(self.model.colors.accent)
            Menu {
                ForEach([0.5, 1, 2, 4], id: \.self) { value in Button(String(format: "%.1f×", value)) { self.live.setRate(value) } }
            } label: {
                Text(String(format: "%.1f×", self.live.rate)).font(.subheadline.weight(.bold).monospacedDigit()).frame(width: 52, height: 44).f1Glass(interactive: true)
            }
        }
    }
}

/// The title and the buttons of a full-screen map.
private struct F1MapHeader: View {
    let title: String, subtitle: String
    @Binding var isFlat: Bool
    let showAll: () -> Void
    @Environment(\.f1Close) private var close

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            VStack(alignment: .leading, spacing: 3) {
                Text(self.title).font(.system(size: 21, weight: .black)).italic().lineLimit(1).minimumScaleFactor(0.55)
                Text(self.subtitle).font(.caption.weight(.semibold).monospacedDigit()).foregroundColor(.white.opacity(0.7)).lineLimit(1)
            }.frame(minHeight: 44).accessibilityElement(children: .combine)
            Spacer(minLength: 2)
            Button { self.isFlat.toggle() } label: {
                Text(self.isFlat ? "3D" : "2D").font(.system(size: 14, weight: .heavy)).frame(width: 44, height: 44).f1Glass(interactive: true)
            }.buttonStyle(F1PressStyle())
            Button(action: self.showAll) {
                Image(systemName: "arrow.up.left.and.down.right.magnifyingglass").font(.system(size: 15, weight: .bold)).frame(width: 44, height: 44).f1Glass(interactive: true)
            }.buttonStyle(F1PressStyle()).accessibilityLabel(Text(GGStrings.Formula1.wholeTrack))
            Button(action: self.close) {
                Image(systemName: "xmark").font(.system(size: 16, weight: .bold)).frame(width: 44, height: 44).f1Glass(interactive: true)
            }.buttonStyle(F1PressStyle()).accessibilityLabel(Text(GGStrings.Formula1.done))
        }.padding(.horizontal, 16)
    }
}

/// A circuit by itself, with one car on a lap.
struct F1TrackPage: View {
    let circuit: F1Circuit, line: F1TrackLine, tint: Color
    @StateObject private var lap: F1LapOfHonour
    @State private var isFlat = false
    @State private var overview = 0
    @State private var isFollowing = false
    @Environment(\.f1ScreenInsets) private var insets

    init(circuit: F1Circuit, line: F1TrackLine, tint: Color) {
        self.circuit = circuit
        self.line = line
        self.tint = tint
        self._lap = StateObject(wrappedValue: F1LapOfHonour(line))
    }

    var body: some View {
        ZStack {
            F1Studio(tint: self.tint)
            F1TrackView(line: self.line, tint: f1Tint(self.circuit), positions: self.lap.positions, cars: [F1MapCar(number: 1, code: "F1", color: f1Tint(self.circuit), rank: 1)],
                        followed: self.isFollowing ? 1 : nil, isFlat: self.isFlat, overview: self.overview,
                        insets: EdgeInsets(top: self.insets.top + 64, leading: self.insets.leading, bottom: self.insets.bottom + 56, trailing: self.insets.trailing), picked: { self.isFollowing = $0 != nil && !self.isFollowing })
            VStack {
                F1MapHeader(title: self.circuit.name, subtitle: self.circuit.locality + " · " + self.circuit.country, isFlat: self.$isFlat) {
                    self.isFollowing = false
                    self.overview += 1
                }
                Spacer()
                Text(GGCore.isMac ? GGStrings.Formula1.mapHintMac : GGStrings.Formula1.mapHint).font(.caption.weight(.medium)).foregroundColor(.white.opacity(0.7)).multilineTextAlignment(.center).padding(.horizontal, 30)
            }.padding(.vertical, 8).padding(self.insets)
        }
        .ignoresSafeArea().foregroundColor(.white)
    }
}

/// Laps driven at the speeds the corners allow.
@MainActor final class F1LapOfHonour: ObservableObject {
    let positions = F1CarPositions()

    init(_ line: F1TrackLine) {
        let step = 10.0, path = line.path(step: step), n = path.count
        // As fast as the grip lets the car turn, then no more than the engine and the brakes can change it.
        var speeds = path.indices.map { index -> Double in
            let a = path[(index + n - 3) % n], b = path[index], c = path[(index + 3) % n]
            let turn = atan2((b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x), (b.x - a.x) * (c.x - b.x) + (b.y - a.y) * (c.y - b.y))
            return min(92, max(17, (32 / max(1e-4, abs(turn) / (3 * step))).squareRoot()))
        }
        for _ in 0 ..< 2 {
            for index in 0 ..< n { let next = (index + 1) % n; speeds[next] = min(speeds[next], (speeds[index] * speeds[index] + 2 * 11 * step).squareRoot()) }
            for index in (0 ..< n).reversed() { let next = (index + 1) % n; speeds[index] = min(speeds[index], (speeds[next] * speeds[next] + 2 * 38 * step).squareRoot()) }
        }
        var samples: [F1CarPositions.Sample] = [], time = 0.0
        for index in 0 ..< n * 30 {
            let point = path[index % n]
            if samples.last.map({ time - $0.time > 0.22 }) ?? true { samples.append(F1CarPositions.Sample(time: time, x: point.x, y: point.y, z: point.z)) }
            time += step / speeds[index % n]
        }
        self.positions.add([1: samples])
        self.positions.setClock(time: 2, uptime: ProcessInfo.processInfo.systemUptime, rate: 1)
    }
}
