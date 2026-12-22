import SwiftUI
import SceneKit
import UIKit
import simd
import GGCore
import GGFormula1Core

/// An original, detailed open-wheel vehicle mesh carrying the constructor's livery.
/// All geometry is built locally, so it works offline and can be viewed from every angle.
private struct F1CarLivery {
    let main: UIColor
    let accent: UIColor
    let text: UIColor
    let sponsor: String
    let secondarySponsor: String

    init(teamID: String) {
        func color(_ rgb: UInt32) -> UIColor { UIColor(Color.racing(rgb)) }
        switch teamID.lowercased() {
        case "red_bull": main = color(0x152b65); accent = color(0xf3cb21); text = .white; sponsor = "ORACLE"; secondarySponsor = "Red Bull"
        case "ferrari": main = color(0xe32029); accent = .white; text = .white; sponsor = "UniCredit"; secondarySponsor = "HP"
        case "mercedes": main = color(0x20242a); accent = color(0x46d9bc); text = .white; sponsor = "PETRONAS"; secondarySponsor = "AMG"
        case "mclaren": main = color(0xff7800); accent = .black; text = .black; sponsor = "Mastercard"; secondarySponsor = "McLaren"
        case "aston_martin": main = color(0x007a62); accent = color(0xd2ff35); text = .white; sponsor = "aramco"; secondarySponsor = "Honda"
        case "williams": main = color(0x0071c9); accent = .white; text = .white; sponsor = "ATLASSIAN"; secondarySponsor = "KOMATSU"
        case "alpine": main = color(0x1689d7); accent = color(0xef85c8); text = .white; sponsor = "BWT"; secondarySponsor = "Alpine"
        case "haas", "haas_f1": main = .white; accent = color(0xe5232b); text = .black; sponsor = "HAAS"; secondarySponsor = "GR"
        case "rb", "racing_bulls", "alphatauri": main = color(0xeceef3); accent = color(0x1b3b91); text = color(0x0b235f); sponsor = "VISA"; secondarySponsor = "Cash App"
        case "audi", "sauber", "kick_sauber": main = color(0x898b8f); accent = color(0xff282d); text = .black; sponsor = "Revolut"; secondarySponsor = "AUDI"
        case "cadillac": main = color(0xe8e8e8); accent = .black; text = .black; sponsor = "Cadillac"; secondarySponsor = "TWG"
        default: main = F1RacingPalette.teamRGB(teamID).map(color) ?? color(0x555b66); accent = .white; text = .white; sponsor = ""; secondarySponsor = ""
        }
    }
}

private enum F1CarGeometry {
    private struct Section {
        let z: Float
        let xRadius: Float
        let y: Float
        let yRadius: Float
        init(_ z: Float, _ xRadius: Float, _ y: Float, _ yRadius: Float) {
            self.z = z; self.xRadius = xRadius; self.y = y; self.yRadius = yRadius
        }
    }

    static func scene(teamID: String, number: String?) -> (SCNScene, SCNNode) {
        let scene = SCNScene()
        scene.background.contents = UIColor(red: 0.032, green: 0.038, blue: 0.05, alpha: 1)
        let livery = F1CarLivery(teamID: teamID)
        let paint = material(livery.main, metal: 0.48, roughness: 0.3)
        let trim = material(livery.accent, metal: 0.4, roughness: 0.28)
        let carbon = material(UIColor(white: 0.075, alpha: 1), metal: 0.28, roughness: 0.52)
        let rubber = material(UIColor(white: 0.035, alpha: 1), metal: 0, roughness: 0.82)
        let alloy = material(UIColor(white: 0.34, alpha: 1), metal: 0.75, roughness: 0.36)
        let rim = material(UIColor(white: 0.09, alpha: 1), metal: 0.72, roughness: 0.32)
        let car = SCNNode(); car.name = "Open-wheel car"; scene.rootNode.addChildNode(car)

        // Sculpted main chassis, tapered nose, sidepods, engine cover and floor.
        car.addChildNode(shell(sections: [Section(-2.48,0.07,0.28,0.055), Section(-2.24,0.18,0.32,0.10), Section(-1.68,0.23,0.43,0.13), Section(-1.03,0.31,0.49,0.17), Section(-0.48,0.36,0.53,0.22), Section(0.17,0.40,0.50,0.24), Section(0.95,0.31,0.52,0.23), Section(1.85,0.16,0.42,0.15), Section(2.12,0.11,0.37,0.06)], material: paint))
        addBox(to: car, width: 1.67, height: 0.055, length: 3.35, chamfer: 0.027, at: SCNVector3(0,0.145,0.19), material: carbon)
        addBox(to: car, width: 1.14, height: 0.075, length: 0.70, chamfer: 0.035, at: SCNVector3(0,0.16,1.83), material: carbon)
        for side: Float in [-1,1] {
            let pod = shell(sections: [Section(-0.75,0.10,0.39,0.10), Section(-0.51,0.25,0.46,0.21), Section(-0.10,0.28,0.50,0.24), Section(0.65,0.24,0.48,0.19), Section(1.30,0.14,0.39,0.13), Section(1.57,0.06,0.34,0.06)], material: paint)
            pod.position.x = side * 0.47; car.addChildNode(pod)
            addBox(to: car, width: 0.35, height: 0.13, length: 0.07, chamfer: 0.055, at: SCNVector3(side*0.48,0.49,-0.61), material: carbon)
            addBox(to: car, width: 0.55, height: 0.032, length: 1.74, chamfer: 0.016, at: SCNVector3(side*0.49,0.196,0.22), material: trim)
            addBox(to: car, width: 0.025, height: 0.10, length: 2.34, chamfer: 0.011, at: SCNVector3(side*0.82,0.18,0.22), material: carbon)
            if !livery.sponsor.isEmpty {
                let decal = label(livery.sponsor, color: livery.text, size: CGSize(width: 512,height: 112), physicalWidth: 1.06, physicalHeight: 0.18)
                decal.position = SCNVector3(side*0.778,0.51,0.18); decal.eulerAngles.y = side * .pi/2
                car.addChildNode(decal)
            }
        }
        car.addChildNode(shell(sections: [Section(0.32,0.17,0.65,0.13), Section(0.53,0.23,0.76,0.25), Section(0.81,0.22,0.79,0.25), Section(1.24,0.18,0.64,0.18), Section(1.92,0.07,0.45,0.075)], material: paint))
        addBox(to: car, width: 0.24, height: 0.13, length: 0.22, chamfer: 0.055, at: SCNVector3(0,0.91,0.59), material: carbon)
        addBox(to: car, width: 0.20, height: 0.07, length: 0.23, chamfer: 0.025, at: SCNVector3(0,1.02,0.67), material: trim)

        // A low dark cockpit, helmet and the three-point halo.
        let cockpit = SCNSphere(radius: 0.35); cockpit.firstMaterial = carbon
        let seat = SCNNode(geometry: cockpit); seat.scale = SCNVector3(0.85,0.21,1.06); seat.position = SCNVector3(0,0.74,-0.05); car.addChildNode(seat)
        let helmet = SCNSphere(radius: 0.16); helmet.firstMaterial = trim
        let head = SCNNode(geometry: helmet); head.scale = SCNVector3(0.88,0.98,0.95); head.position = SCNVector3(0,0.86,0.02); car.addChildNode(head)
        let visor = SCNSphere(radius: 0.139); visor.firstMaterial = carbon
        let visorNode = SCNNode(geometry: visor); visorNode.scale = SCNVector3(0.91,0.37,0.60); visorNode.position = SCNVector3(0,0.88,-0.105); car.addChildNode(visorNode)
        let halo = [SCNVector3(-0.31,0.79,0.35),SCNVector3(-0.32,0.91,-0.01),SCNVector3(-0.23,0.91,-0.31),SCNVector3(0,0.92,-0.40),SCNVector3(0.23,0.91,-0.31),SCNVector3(0.32,0.91,-0.01),SCNVector3(0.31,0.79,0.35)]
        for pair in zip(halo,halo.dropFirst()) { rod(to: car, from: pair.0, to: pair.1, radius: 0.037, material: carbon) }
        rod(to: car, from: SCNVector3(0,0.68,-0.64), to: halo[3], radius: 0.034, material: carbon)
        for side: Float in [-1,1] {
            rod(to: car, from: SCNVector3(side*0.22,0.65,-0.48), to: SCNVector3(side*0.41,0.72,-0.37), radius: 0.014, material: carbon)
            addBox(to: car, width: 0.13, height: 0.065, length: 0.10, chamfer: 0.025, at: SCNVector3(side*0.42,0.73,-0.37), material: paint)
        }

        // Multi-element front and rear wings, endplates and rear diffuser fins.
        for (z,y,width,length) in [(-2.57,0.16,1.93,0.22),(-2.40,0.21,1.89,0.25),(-2.24,0.27,1.82,0.18)] {
            let wing = addBox(to: car, width: CGFloat(width), height: 0.052, length: CGFloat(length), chamfer: 0.022, at: SCNVector3(0,Float(y),Float(z)), material: z == -2.40 ? paint : carbon)
            wing.eulerAngles.x = -0.12
        }
        for side: Float in [-1,1] {
            addBox(to: car, width: 0.045, height: 0.22, length: 0.53, chamfer: 0.018, at: SCNVector3(side*0.93,0.26,-2.40), material: paint)
            rod(to: car, from: SCNVector3(side*0.12,0.40,-2.03), to: SCNVector3(side*0.12,0.21,-2.40), radius: 0.032, material: carbon)
            rod(to: car, from: SCNVector3(side*0.15,0.42,2.05), to: SCNVector3(side*0.15,0.88,2.21), radius: 0.036, material: carbon)
            addBox(to: car, width: 0.05, height: 0.28, length: 0.41, chamfer: 0.020, at: SCNVector3(side*0.59,0.88,2.31), material: paint)
        }
        addBox(to: car, width: 1.18, height: 0.065, length: 0.33, chamfer: 0.028, at: SCNVector3(0,0.83,2.28), material: carbon)
        addBox(to: car, width: 1.19, height: 0.07, length: 0.23, chamfer: 0.025, at: SCNVector3(0,1.005,2.33), material: paint)
        for x: Float in [-0.44,-0.22,0,0.22,0.44] {
            addBox(to: car, width: 0.025, height: 0.11, length: 0.53, chamfer: 0.008, at: SCNVector3(x,0.19,2.02), material: carbon)
        }
        if !livery.secondarySponsor.isEmpty {
            let logo = label(livery.secondarySponsor, color: livery.text, size: CGSize(width: 512,height: 112), physicalWidth: 0.93, physicalHeight: 0.16)
            logo.position = SCNVector3(0,1.043,2.33); logo.eulerAngles.x = -.pi/2; car.addChildNode(logo)
        }
        if let number, !number.isEmpty {
            let noseNumber = label(number, color: livery.text, size: CGSize(width: 144,height: 144), physicalWidth: 0.22, physicalHeight: 0.22)
            noseNumber.position = SCNVector3(0,0.565,-1.60); noseNumber.eulerAngles.x = -.pi/2; car.addChildNode(noseNumber)
        }

        // Four physically present tires, forged rims, brake hubs and wishbones.
        for (z,width) in [(Float(-1.72),CGFloat(0.28)),(Float(1.66),CGFloat(0.36))] {
            for side: Float in [-1,1] {
                let x = side * 0.88
                let tire = SCNCylinder(radius: 0.35, height: width); tire.radialSegmentCount = 48; tire.firstMaterial = rubber
                let wheel = SCNNode(geometry: tire); wheel.position = SCNVector3(x,0.35,z); wheel.eulerAngles.z = .pi/2; car.addChildNode(wheel)
                let outside = x + side * Float(width/2+0.006)
                cylinder(to: car, radius: 0.22, width: 0.018, at: SCNVector3(outside,0.35,z), material: rim)
                cylinder(to: car, radius: 0.188, width: 0.019, at: SCNVector3(outside+side*0.008,0.35,z), material: alloy)
                cylinder(to: car, radius: 0.064, width: 0.027, at: SCNVector3(outside+side*0.027,0.35,z), material: carbon)
                for spoke in 0..<10 {
                    let angle = Float(spoke)*2 * .pi/10
                    let inner = SCNVector3(outside+side*0.026,0.35+0.063*cos(angle),z+0.063*sin(angle))
                    let outer = SCNVector3(outside+side*0.026,0.35+0.19*cos(angle),z+0.19*sin(angle))
                    rod(to: car, from: inner, to: outer, radius: 0.014, material: rim)
                }
                let sideRing = SCNTorus(ringRadius: 0.282, pipeRadius: 0.007); sideRing.ringSegmentCount = 48; sideRing.firstMaterial = trim
                let ring = SCNNode(geometry: sideRing); ring.eulerAngles.z = .pi/2; ring.position = SCNVector3(outside+side*0.002,0.35,z); car.addChildNode(ring)
                for anchor in [Float(-0.27),Float(0.27)] {
                    rod(to: car, from: SCNVector3(side*0.24,0.42,z+anchor), to: SCNVector3(x-side*0.11,0.40,z), radius: 0.023, material: carbon)
                    rod(to: car, from: SCNVector3(side*0.30,0.23,z+anchor), to: SCNVector3(x-side*0.11,0.22,z), radius: 0.019, material: carbon)
                }
            }
        }

        let floor = SCNFloor(); floor.reflectivity = 0.08; floor.firstMaterial = material(UIColor(white: 0.035, alpha: 1), metal: 0.08, roughness: 0.72)
        let floorNode = SCNNode(geometry: floor); floorNode.position.y = -0.012; scene.rootNode.addChildNode(floorNode)
        addLight(to: scene, type: .ambient, intensity: 210, color: UIColor(white: 0.8, alpha: 1), position: SCNVector3Zero)
        addLight(to: scene, type: .spot, intensity: 1100, color: .white, position: SCNVector3(2.8,5.8,-4.7), shadow: true)
        addLight(to: scene, type: .directional, intensity: 390, color: UIColor(red: 0.73, green: 0.84, blue: 1, alpha: 1), position: SCNVector3(-5,2.8,4.2))
        let camera = SCNNode(); camera.camera = SCNCamera(); camera.camera?.fieldOfView = 43; camera.camera?.projectionDirection = .horizontal; camera.camera?.zNear = 0.08; camera.camera?.zFar = 60
        scene.rootNode.addChildNode(camera); reset(camera: camera)
        return (scene,camera)
    }

    static func reset(camera: SCNNode) {
        camera.position = SCNVector3(4.5,3.0,-6.4); camera.look(at: SCNVector3(0,0.48,0))
    }

    private static func material(_ color: UIColor, metal: CGFloat, roughness: CGFloat) -> SCNMaterial {
        let m = SCNMaterial(); m.lightingModel = .physicallyBased; m.diffuse.contents = color
        m.metalness.contents = metal; m.roughness.contents = roughness; return m
    }

    private static func shell(sections: [Section], material: SCNMaterial) -> SCNNode {
        let count = 32
        var vertices: [SCNVector3] = [], normals: [SCNVector3] = [], indices: [UInt32] = []
        for section in sections {
            for index in 0..<count {
                let angle = Float(index)*2 * .pi/Float(count)
                let x = cos(angle), y = sin(angle)
                vertices.append(SCNVector3(section.xRadius*x,section.y+section.yRadius*y,section.z))
                let normal = simd_normalize(SIMD3<Float>(x/max(0.01,section.xRadius),y/max(0.01,section.yRadius),0))
                normals.append(SCNVector3(normal.x,normal.y,normal.z))
            }
        }
        for ring in 0..<(sections.count-1) {
            for i in 0..<count {
                let a = UInt32(ring*count+i), b = UInt32(ring*count+(i+1)%count), c = b+UInt32(count), d = a+UInt32(count)
                indices += [a,b,d,b,c,d]
            }
        }
        // Cap both ends so the mesh is solid when the camera goes around the nose or tail.
        for i in 1..<(count-1) {
            indices += [0,UInt32(i+1),UInt32(i)]
            let base = UInt32((sections.count-1)*count)
            indices += [base,base+UInt32(i),base+UInt32(i+1)]
        }
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices),SCNGeometrySource(normals: normals)], elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
        geometry.firstMaterial = material
        return SCNNode(geometry: geometry)
    }

    @discardableResult private static func addBox(to parent: SCNNode, width: CGFloat, height: CGFloat, length: CGFloat, chamfer: CGFloat, at position: SCNVector3, material: SCNMaterial) -> SCNNode {
        let shape = SCNBox(width: width, height: height, length: length, chamferRadius: chamfer); shape.firstMaterial = material
        let node = SCNNode(geometry: shape); node.position = position; parent.addChildNode(node); return node
    }

    private static func cylinder(to parent: SCNNode, radius: CGFloat, width: CGFloat, at position: SCNVector3, material: SCNMaterial) {
        let shape = SCNCylinder(radius: radius,height: width); shape.radialSegmentCount = 48; shape.firstMaterial = material
        let node = SCNNode(geometry: shape); node.position = position; node.eulerAngles.z = .pi/2; parent.addChildNode(node)
    }

    private static func rod(to parent: SCNNode, from a: SCNVector3, to b: SCNVector3, radius: CGFloat, material: SCNMaterial) {
        let start = SIMD3<Float>(a.x,a.y,a.z), end = SIMD3<Float>(b.x,b.y,b.z)
        let delta = end-start, length = simd_length(delta); guard length > 0.001 else { return }
        let shape = SCNCylinder(radius: radius,height: CGFloat(length)); shape.radialSegmentCount = 12; shape.firstMaterial = material
        let node = SCNNode(geometry: shape); node.simdPosition = (start+end)/2
        node.simdOrientation = simd_quatf(from: SIMD3<Float>(0,1,0),to: delta/length); parent.addChildNode(node)
    }

    private static func label(_ text: String, color: UIColor, size: CGSize, physicalWidth: CGFloat, physicalHeight: CGFloat) -> SCNNode {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = false
        let image = UIGraphicsImageRenderer(size: size,format: format).image { _ in
            let font = UIFont.systemFont(ofSize: size.height*0.66,weight: .heavy)
            let attributes: [NSAttributedString.Key: Any] = [.font: font,.foregroundColor: color]
            let measured = (text as NSString).size(withAttributes: attributes)
            let factor = min(1,(size.width-8)/max(1,measured.width))
            let final: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: font.pointSize*factor,weight: .heavy),.foregroundColor: color]
            let fit = (text as NSString).size(withAttributes: final)
            (text as NSString).draw(at: CGPoint(x: (size.width-fit.width)/2,y: (size.height-fit.height)/2),withAttributes: final)
        }
        let surface = SCNPlane(width: physicalWidth,height: physicalHeight)
        let m = SCNMaterial(); m.diffuse.contents = image; m.lightingModel = .constant; m.isDoubleSided = false; m.writesToDepthBuffer = false
        surface.firstMaterial = m
        let node = SCNNode(geometry: surface); node.renderingOrder = 2; return node
    }

    private static func addLight(to scene: SCNScene, type: SCNLight.LightType, intensity: CGFloat, color: UIColor, position: SCNVector3, shadow: Bool = false) {
        let light = SCNLight(); light.type = type; light.intensity = intensity; light.color = color
        light.castsShadow = shadow; light.shadowRadius = 9; light.shadowColor = UIColor.black.withAlphaComponent(0.62); light.spotOuterAngle = 76
        let node = SCNNode(); node.light = light; node.position = position; node.look(at: SCNVector3(0,0.3,0)); scene.rootNode.addChildNode(node)
    }
}

private struct F1CarSceneView: UIViewRepresentable {
    let teamID: String
    let number: String?
    let resetToken: Int
    final class Coordinator {
        var camera: SCNNode?
        var resetToken = 0
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> SCNView {
        let built = F1CarGeometry.scene(teamID: teamID,number: number)
        let view = SCNView(frame: .zero)
        view.scene = built.0; view.pointOfView = built.1; view.allowsCameraControl = true
        view.autoenablesDefaultLighting = false; view.antialiasingMode = .multisampling4X
        view.backgroundColor = .clear
        view.defaultCameraController.interactionMode = .orbitArcball
        view.defaultCameraController.inertiaEnabled = true
        view.defaultCameraController.target = SCNVector3(0,0.48,0)
        context.coordinator.camera = built.1
        return view
    }
    func updateUIView(_ view: SCNView, context: Context) {
        guard context.coordinator.resetToken != resetToken, let camera = context.coordinator.camera else { return }
        context.coordinator.resetToken = resetToken
        SCNTransaction.begin(); SCNTransaction.animationDuration = UIAccessibility.isReduceMotionEnabled ? 0 : 0.35
        F1CarGeometry.reset(camera: camera); view.pointOfView = camera; view.defaultCameraController.target = SCNVector3(0,0.48,0)
        SCNTransaction.commit()
    }
    static func dismantleUIView(_ uiView: SCNView, coordinator: Coordinator) { uiView.scene = nil; coordinator.camera = nil }
}

struct F1CarViewer: View {
    let teamID: String
    let name: String
    let number: String?
    let colors: F1Colors
    @Environment(\.dismiss) private var dismiss
    @State private var resetToken = 0
    var body: some View {
        ZStack {
            Color.racing(0x090b10).ignoresSafeArea()
            F1CarSceneView(teamID: teamID, number: number, resetToken: resetToken).ignoresSafeArea(edges: .bottom)
            VStack(spacing: 12) {
                HStack {
                    Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 16,weight: .bold)).frame(width: 42,height: 42).f1Glass(interactive: true) }.buttonStyle(.plain)
                    Spacer()
                    Button { resetToken += 1 } label: { Image(systemName: "arrow.counterclockwise").font(.system(size: 19,weight: .semibold)).frame(width: 42,height: 42).f1Glass(interactive: true) }.buttonStyle(.plain).accessibilityLabel(Text(GGStrings.Formula1.reset))
                }
                Text(name).font(.system(size: 30,weight: .heavy)).frame(maxWidth: .infinity,alignment: .leading)
                Label(GGStrings.Formula1.carModel,systemImage: "cube.transparent.fill").font(.subheadline.weight(.semibold)).foregroundColor(colors.team(teamID)).frame(maxWidth: .infinity,alignment: .leading)
                Spacer()
                Text(GGStrings.Formula1.carModelGesture).font(.caption.weight(.medium)).multilineTextAlignment(.center).foregroundColor(.white.opacity(0.72))
            }.padding(20)
        }.foregroundColor(.white).preferredColorScheme(.dark)
    }
}
