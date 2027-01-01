import SwiftUI
import SceneKit
import UIKit
import GGCore
import GGFormula1Core

/// Where the camera stands, in degrees around the car and above the ground.
enum F1CarAngle: CaseIterable {
    case hero, side, front, rear, top

    var title: String {
        switch self {
        case .hero: return GGStrings.Formula1.viewHero
        case .side: return GGStrings.Formula1.viewSide
        case .front: return GGStrings.Formula1.viewFront
        case .rear: return GGStrings.Formula1.viewRear
        case .top: return GGStrings.Formula1.viewTop
        }
    }

    var orbit: F1CarModel.Orbit {
        switch self {
        case .hero: return F1CarModel.hero
        case .side: return F1CarModel.Orbit(azimuth: 0, elevation: 5, distance: 9.4)
        case .front: return F1CarModel.Orbit(azimuth: -84, elevation: 9, distance: 6.2)
        case .rear: return F1CarModel.Orbit(azimuth: 58, elevation: 15, distance: 8.6)
        case .top: return F1CarModel.Orbit(azimuth: 0, elevation: 84, distance: 9.2)
        }
    }
}

private struct F1CarSceneView: UIViewRepresentable {
    let car: String
    let angle: F1CarAngle
    /// Grows with every tap on an angle, so that the same one can be asked for again.
    let request: Int
    let ready: (F1CarFile.Credit?) -> Void

    @MainActor final class Coordinator {
        private var stage: F1CarModel.Stage?
        private var ticket: Ticket?
        var car: String?
        var request = 0

        func load(_ id: String, into view: SCNView, ready: @escaping (F1CarFile.Credit?) -> Void) {
            self.cancel(view)
            self.car = id
            let ticket = Ticket()
            self.ticket = ticket
            Self.queue.async { [weak self, weak view] in
                let stage = F1CarLibrary.stage(id) { ticket.isCancelled }
                DispatchQueue.main.async { [weak self] in
                    guard let self, let view, !ticket.isCancelled else { return }
                    guard let stage else { ready(nil); return }
                    self.stage = stage
                    // Textures and shaders reach the GPU before the first frame, so it does not stutter.
                    view.prepare([stage.scene]) { _ in
                        DispatchQueue.main.async {
                            guard !ticket.isCancelled else { return }
                            view.scene = stage.scene
                            view.pointOfView = stage.camera
                            view.defaultCameraController.target = F1CarModel.target
                            ready(stage.credit)
                        }
                    }
                }
            }
        }

        func turn(to angle: F1CarAngle, in view: SCNView) {
            guard let camera = self.stage?.camera else { return }
            // Gestures move a camera of SceneKit's own: go on from where it is.
            if let current = view.pointOfView, current !== camera { camera.transform = current.presentation.worldTransform }
            view.defaultCameraController.stopInertia()
            view.pointOfView = camera
            F1CarModel.move(camera, to: angle.orbit, animated: !UIAccessibility.isReduceMotionEnabled)
        }

        func cancel(_ view: SCNView) {
            self.ticket?.cancel()
            self.ticket = nil
            // One car at a time: its textures take a few hundred megabytes.
            view.scene = nil
            self.stage = nil
        }

        private static let queue = DispatchQueue(label: "org.flashgram.formula1.garage", qos: .userInitiated)

        /// A Mac: SceneKit's own gestures know neither the wheel nor two fingers on a trackpad.
        func addScrolling(to view: SCNView) {
            for (types, action) in [(UIScrollTypeMask.discrete, #selector(self.wheel(_:))), (.continuous, #selector(self.scroll(_:)))] {
                let gesture = UIPanGestureRecognizer(target: self, action: action)
                gesture.allowedScrollTypesMask = types
                gesture.allowedTouchTypes = []
                view.addGestureRecognizer(gesture)
            }
        }

        @objc private func wheel(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view as? SCNView else { return }
            let move = gesture.translation(in: view).y
            gesture.setTranslation(.zero, in: view)
            guard self.stage != nil, move != 0, let camera = view.pointOfView else { return }
            // As far as the pinch goes: not into the car, not out of the studio.
            let target = view.defaultCameraController.target, place = camera.presentation.worldPosition
            let distance = sqrtf(powf(place.x - target.x, 2) + powf(place.y - target.y, 2) + powf(place.z - target.z, 2))
            let step = distance * Float(max(-60, min(60, move))) * 0.01
            guard step > 0 ? distance - step > 3.2 : distance - step < 16 else { return }
            view.defaultCameraController.translateInCameraSpaceBy(x: 0, y: 0, z: -step)
        }

        @objc private func scroll(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view as? SCNView else { return }
            let move = gesture.translation(in: view)
            gesture.setTranslation(.zero, in: view)
            guard self.stage != nil else { return }
            view.defaultCameraController.rotateBy(x: Float(-move.x) * 0.4, y: Float(-move.y) * 0.3)
        }
    }

    final class Ticket: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool { self.lock.lock(); defer { self.lock.unlock() }; return self.cancelled }
        func cancel() { self.lock.lock(); self.cancelled = true; self.lock.unlock() }
    }

    func makeCoordinator() -> Coordinator { return Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.autoenablesDefaultLighting = false
        view.allowsCameraControl = true
        let controls = view.defaultCameraController
        controls.interactionMode = .orbitTurntable
        controls.inertiaEnabled = true
        controls.minimumVerticalAngle = 1
        controls.maximumVerticalAngle = 88
        if GGCore.isMac { context.coordinator.addScrolling(to: view) }
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        let coordinator = context.coordinator
        if coordinator.car != self.car {
            coordinator.request = self.request
            coordinator.load(self.car, into: view, ready: self.ready)
        } else if coordinator.request != self.request {
            coordinator.request = self.request
            coordinator.turn(to: self.angle, in: view)
        }
    }

    static func dismantleUIView(_ view: SCNView, coordinator: Coordinator) { coordinator.cancel(view) }
}

struct F1CarViewer: View {
    let colors: F1Colors
    @State private var car: F1CarLibrary.Car
    @State private var angle = F1CarAngle.hero
    @State private var request = 0
    @State private var isReady = false
    @State private var failed = false
    @State private var credit: F1CarFile.Credit?
    @Environment(\.f1Close) private var close
    @Environment(\.f1ScreenInsets) private var insets

    init(car: F1CarLibrary.Car, colors: F1Colors) {
        self.colors = colors
        self._car = State(initialValue: car)
    }

    var body: some View {
        let tint = self.colors.team(self.car.id)
        ZStack {
            F1Studio(tint: tint)
            Text(self.car.chassis).font(.system(size: 150, weight: .black)).italic().lineLimit(1).minimumScaleFactor(0.3)
                .foregroundColor(tint.opacity(0.13)).padding(.horizontal, 12).offset(y: -150).accessibilityHidden(true)
            ZStack {
                // The same shot as the scene's first frame: the picture stands in while the model loads.
                F1CarStill(id: self.car.id, side: 1536).opacity(self.isReady ? 0 : 1)
                F1CarSceneView(car: self.car.id, angle: self.angle, request: self.request) { credit in
                    withAnimation(.easeInOut(duration: 0.35)) { self.isReady = credit != nil; self.failed = credit == nil }
                    self.credit = credit
                }.opacity(self.isReady ? 1 : 0)
            }
            VStack(spacing: 14) {
                self.header(tint)
                Spacer()
                if self.isReady {
                    Text(GGCore.isMac ? GGStrings.Formula1.carModelGestureMac : GGStrings.Formula1.carModelGesture).font(.caption.weight(.medium)).foregroundColor(.white.opacity(0.6))
                } else {
                    HStack(spacing: 8) {
                        if !self.failed { ProgressView().tint(.white) }
                        Text(self.failed ? GGStrings.Formula1.unavailable : GGStrings.Formula1.loading).font(.caption.weight(.medium))
                    }.foregroundColor(.white.opacity(0.75))
                }
                self.angles(tint)
                self.garage
                self.credits
            }.padding(.vertical, 12).padding(self.insets)
        }
        .ignoresSafeArea().foregroundColor(.white)
    }

    private func header(_ tint: Color) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(self.car.team).font(.system(size: 30, weight: .black)).italic().lineLimit(1).minimumScaleFactor(0.6)
                Text(self.car.chassis).font(.system(size: 16, weight: .heavy, design: .monospaced)).foregroundColor(tint)
            }.accessibilityElement(children: .combine)
            Spacer()
            Button { self.close() } label: {
                Image(systemName: "xmark").font(.system(size: 16, weight: .bold)).frame(width: 44, height: 44).f1Glass(interactive: true)
            }.buttonStyle(.plain).accessibilityLabel(Text(GGStrings.Formula1.done))
        }.padding(.horizontal, 20)
    }

    private func angles(_ tint: Color) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(F1CarAngle.allCases, id: \.self) { item in
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        self.angle = item
                        self.request += 1
                    } label: {
                        Text(item.title).font(.subheadline.weight(.bold)).padding(.horizontal, 14).frame(height: 38)
                            .background(Capsule().fill(item == self.angle ? tint.opacity(0.85) : .white.opacity(0.09)))
                    }.buttonStyle(.plain).accessibilityAddTraits(item == self.angle ? .isSelected : [])
                }
            }.padding(.horizontal, 20)
        }.disabled(!self.isReady).opacity(self.isReady ? 1 : 0.5)
    }

    private var garage: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 9) {
                    ForEach(F1CarLibrary.cars) { item in
                        Button { self.show(item) } label: {
                            F1CarStill(id: item.id, side: 360).frame(width: 112).padding(.vertical, 7).padding(.horizontal, 5)
                                .background(RoundedRectangle(cornerRadius: 15).fill(self.colors.team(item.id).opacity(item == self.car ? 0.34 : 0.12)))
                                .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(item == self.car ? self.colors.team(item.id) : .white.opacity(0.07), lineWidth: item == self.car ? 2 : 1))
                        }.buttonStyle(.plain).id(item.id).accessibilityLabel(Text(item.team)).accessibilityAddTraits(item == self.car ? .isSelected : [])
                    }
                }.padding(.horizontal, 20)
            }
            .onAppear { scroll.scrollTo(self.car.id, anchor: .center) }
            .onChange(of: self.car) { car in withAnimation(.easeInOut(duration: 0.25)) { scroll.scrollTo(car.id, anchor: .center) } }
        }
    }

    /// The models' licences ask for the author, the source and a note that they were adapted.
    @ViewBuilder private var credits: some View {
        if let credit = self.credit, let source = URL(string: credit.source) {
            Link(destination: source) {
                Text(Self.line(credit))
                    .font(.caption2).foregroundColor(.white.opacity(0.5)).lineLimit(2).multilineTextAlignment(.center)
            }.padding(.horizontal, 20).frame(minHeight: 28)
        } else {
            Color.clear.frame(height: 28)
        }
    }

    private static func line(_ credit: F1CarFile.Credit) -> String {
        let parts = [credit.author, credit.license].map { $0.components(separatedBy: " (").first ?? $0 }
        return GGStrings.Formula1.modelCredit + ": " + (parts + [GGStrings.Formula1.modelAdapted]).joined(separator: " · ")
    }

    private func show(_ car: F1CarLibrary.Car) {
        guard car != self.car else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        self.isReady = false
        self.failed = false
        self.credit = nil
        self.angle = .hero
        self.car = car
    }
}

/// The dark studio behind a car: a tinted light on the wall that fades to the floor.
struct F1Studio: View {
    let tint: Color
    var body: some View {
        ZStack {
            LinearGradient(colors: [.racing(0x0b0d12), .racing(0x14171e), .racing(0x07080b)], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [self.tint.opacity(0.42), self.tint.opacity(0.10), .clear], center: UnitPoint(x: 0.5, y: 0.40), startRadius: 0, endRadius: 420)
        }
    }
}
