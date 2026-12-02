import AppKit
import SceneKit
import simd
import SwiftUI

enum KidrahFace: String {
    case ready, listening, thinking, waiting, happy, concerned, speaking, coding, sleepy, delighted, grooving, focused
    case sipping, bubbles, bashful, wink

    init(mood: KidrahMood) {
        switch mood {
        case .calm: self = .ready
        case .listening: self = .listening
        case .thinking: self = .thinking
        case .waiting: self = .waiting
        case .happy: self = .happy
        case .concerned: self = .concerned
        case .speaking: self = .speaking
        }
    }
}

enum KidrahPlay: String, CaseIterable {
    case boop = "Boop K"
    case tea = "Tea break"
    case bubbles = "Blow bubbles"
    case flower = "Give K a flower"
    case nap = "Take a nap"
    case dance = "Show me a dance"

    var face: KidrahFace {
        switch self {
        case .boop: .wink
        case .tea: .sipping
        case .bubbles: .bubbles
        case .flower: .bashful
        case .nap: .sleepy
        case .dance: .grooving
        }
    }

    static func parse(_ input: String) -> Self? {
        let text = input.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: #"[^\p{L}\p{M}\p{N}']+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"^(?:(?:please|can you|could you|would you|can we|shall we|let'?s|it'?s|time to) )+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?: (?:please|for me|now))+$"#, with: "", options: .regularExpression)
        switch text {
        case "boop", "boop k", "boop kidrah", "boop karo", "बूप करो":
            return .boop
        case "break", "break time", "take a break", "have a break", "coffee break", "coffee time", "coffee break time",
             "tea break", "tea time", "chai break", "chai time", "take a coffee break", "take a tea break", "have a coffee break",
             "time for a break", "time for coffee", "time for tea",
             "get some coffee", "have some coffee", "have some tea", "grab a coffee", "grab some coffee",
             "have a coffee", "coffee peete hain", "chai peete hain", "break lete hain", "break lo",
             "कॉफी ब्रेक", "चाय ब्रेक", "ब्रेक टाइम", "चाय पीते हैं", "कॉफी पीते हैं", "ब्रेक लेते हैं":
            return .tea
        case "sleep", "sleep time", "bedtime", "bed time", "go to bed", "go to sleep", "take a nap",
             "nap", "nap time", "have a nap", "get some sleep", "get some rest", "time for bed",
             "time for a nap", "good night", "goodnight", "so jao", "so ja", "chalo sote hain",
             "sone ka time", "सो जाओ", "सो जा", "चलो सोते हैं", "सोने का समय", "सोने का टाइम", "गुड नाइट":
            return .nap
        case "blow bubbles", "blow some bubbles", "make bubbles", "make some bubbles", "show me some bubbles",
             "bubble time", "bubbles banao", "बबल्स बनाओ":
            return .bubbles
        case "give k a flower", "give kidrah a flower", "here's a flower", "here is a flower",
             "this flower is for you", "a flower for you", "take this flower", "yeh phool tumhare liye hai",
             "यह फूल तुम्हारे लिए है", "ये फूल तुम्हारे लिए है":
            return .flower
        case "dance", "dance time", "show me a dance", "do a little dance", "do a dance", "show me your moves",
             "dance with me", "dance karo", "nacho", "नाचो", "डांस करो":
            return .dance
        default: return nil
        }
    }
}

struct KidrahCharacter: View {
    let face: KidrahFace
    var pose: KidrahPose = .standing
    var gaze = CGPoint.zero
    var micOn = false
    var animated = true
    var musicPlaying = false
    var groove = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(mood: KidrahMood, micOn: Bool = false, musicPlaying: Bool = false) {
        face = KidrahFace(mood: mood)
        self.micOn = micOn
        self.musicPlaying = musicPlaying
        animated = mood == .speaking
    }

    init(face: KidrahFace, pose: KidrahPose, gaze: CGPoint = .zero, micOn: Bool = false,
         musicPlaying: Bool = false, groove: Double = 0) {
        self.face = face
        self.pose = pose
        self.gaze = gaze
        self.micOn = micOn
        self.musicPlaying = musicPlaying
        self.groove = groove
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: [.speaking, .sipping, .bubbles, .bashful, .wink].contains(face) || musicPlaying || pose == .carried || pose == .walking ? 1.0 / 24 : 0.12,
                                paused: reduceMotion || !animated)) { timeline in
            RobotSceneView(face: face, pose: pose, gaze: gaze, micOn: micOn,
                           time: reduceMotion || !animated ? 0.6 : timeline.date.timeIntervalSinceReferenceDate,
                           animated: animated && !reduceMotion, musicPlaying: musicPlaying,
                           groove: reduceMotion ? 0 : groove)
        }
        .accessibilityHidden(true)
    }
}

private struct RobotSceneView: NSViewRepresentable {
    let face: KidrahFace
    let pose: KidrahPose
    let gaze: CGPoint
    let micOn: Bool
    let time: Double
    let animated: Bool
    let musicPlaying: Bool
    let groove: Double

    func makeCoordinator() -> KidrahRig { KidrahRig() }

    func makeNSView(context: Context) -> SCNView {
        let view = NoninteractiveSceneView()
        view.scene = context.coordinator.scene
        view.pointOfView = context.coordinator.camera
        view.backgroundColor = .clear
        view.wantsLayer = true
        view.layer?.isOpaque = false
        view.antialiasingMode = .multisampling4X
        view.preferredFramesPerSecond = 30
        view.allowsCameraControl = false
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        context.coordinator.update(face: face, pose: pose, gaze: gaze, micOn: micOn,
                                   time: time, animated: animated, musicPlaying: musicPlaying, groove: groove)
    }
}

private final class NoninteractiveSceneView: SCNView {
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
final class KidrahRig {
    let scene = SCNScene()
    let camera = SCNNode()
    private let base = SCNNode()
    private let robot = SCNNode()
    private let head = SCNNode()
    private let headphones = SCNNode()
    private let aerials = SCNNode()
    private let scarf = SCNNode()
    private let scarfTail = SCNNode()
    private let bedding = SCNNode()
    private let quilt = SCNNode()
    private let dreams = [SCNNode(), SCNNode()]
    private var sleepBegan: Double?
    private let notes = [SCNNode(), SCNNode()]
    private let tea = SCNNode()
    private let seatCushion = SCNNode()
    private let flower = SCNNode()
    private let wand = SCNNode()
    private let steam = (0..<3).map { _ in SCNNode() }
    private let bubbles = (0..<4).map { _ in SCNNode() }
    private let footL = SCNNode()
    private let footR = SCNNode()
    private let armL = SCNNode()
    private let armR = SCNNode()
    private let faceMaterial = SCNMaterial()
    private let indicator = SCNMaterial()
    private var faceKey = ""
    private var frameCache: [String: CGImage] = [:]

    init() {
        scene.background.contents = NSColor.clear
        scene.rootNode.addChildNode(base)
        base.addChildNode(robot)
        robot.addChildNode(head)
        scene.rootNode.addChildNode(camera)
        camera.camera = SCNCamera()
        camera.camera?.usesOrthographicProjection = true
        camera.camera?.orthographicScale = 2.18
        camera.position = SCNVector3(0, 0.37, 6)
        camera.look(at: SCNVector3(0, 0.08, 0))

        light(.ambient, color: NSColor(srgbRed: 0.72, green: 0.83, blue: 1, alpha: 1), level: 350, at: SCNVector3Zero)
        light(.omni, color: NSColor(srgbRed: 1, green: 0.94, blue: 0.85, alpha: 1), level: 760, at: SCNVector3(-3, 4, 4))
        light(.omni, color: NSColor(srgbRed: 0.55, green: 0.96, blue: 1, alpha: 1), level: 500, at: SCNVector3(3, 2, -2))

        let shell = material(0.45, 0.68, 0.60, roughness: 0.25)
        let trim = material(0.18, 0.38, 0.37, roughness: 0.36)
        let pad = material(0.79, 0.91, 0.83, roughness: 0.31)
        let bezel = material(0.25, 0.43, 0.39, roughness: 0.23)
        let screen = material(0.021, 0.043, 0.056, roughness: 0.51)
        screen.lightingModel = .constant

        head.addChildNode(box(2.09, 1.91, 1.12, radius: 0.39, using: shell))
        add(box(1.85, 1.41, 0.17, radius: 0.24, using: bezel), to: head, at: SCNVector3(0, 0.05, 0.54))
        add(box(1.79, 1.34, 0.17, radius: 0.22, using: screen), to: head, at: SCNVector3(0, 0.05, 0.56))
        add(box(1.65, 1.20, 0.12, radius: 0.18, using: screen), to: head, at: SCNVector3(0, 0.05, 0.634))
        let display = SCNPlane(width: 1.36, height: 0.91)
        faceMaterial.lightingModel = .constant
        faceMaterial.diffuse.magnificationFilter = .nearest
        faceMaterial.diffuse.minificationFilter = .nearest
        faceMaterial.isDoubleSided = true
        display.firstMaterial = faceMaterial
        add(SCNNode(geometry: display), to: head, at: SCNVector3(0, 0.064, 0.699))

        head.addChildNode(aerials)
        head.addChildNode(headphones)
        let bandMaterial = material(0.55, 0.25, 0.27, roughness: 0.58)
        bandMaterial.isDoubleSided = true
        let lining = textile([ClothColor(0.30, 0.17, 0.22)])
        let cushion = textile([ClothColor(0.34, 0.22, 0.32)])
        let cup = material(0.49, 0.33, 0.47, roughness: 0.47)
        let accent = material(0.77, 0.55, 0.34, roughness: 0.43)
        for (radius, depth, finish) in [(1.18, 0.39, bandMaterial), (1.10, 0.34, lining)] {
            let arc = surface(columns: 44, rows: 8, using: finish) { u, v in
                let angle = .pi * (1 - u)
                let padding = sin(.pi * v) * 0.065
                return SCNVector3((radius + padding) * cos(angle),
                                  0.12 + (radius + 0.18 + padding) * sin(angle),
                                  0.22 + depth * (v - 0.5))
            }
            headphones.addChildNode(arc)
        }
        headphones.isHidden = true

        for side in [-1.0, 1.0] {
            let aerial = capsule(radius: 0.092, height: 0.53, using: trim)
            aerial.eulerAngles.z = CGFloat(-side * 0.21)
            add(aerial, to: aerials, at: SCNVector3(side * 0.50, 1.00, -0.06))
            add(sphere(0.136, using: pad), to: aerials, at: SCNVector3(side * 0.55, 1.25, -0.06))

            let ear = capsule(radius: 0.155, height: 0.60, using: trim)
            add(ear, to: head, at: SCNVector3(side * 1.035, -0.02, 0.02))
            add(sphere(0.094, using: pad), to: ear, at: SCNVector3(side * 0.09, 0.02, 0.10))
            let assembly = SCNNode()
            assembly.eulerAngles.y = CGFloat(side * 0.87)
            assembly.eulerAngles.z = CGFloat(side * 0.12)
            add(assembly, to: headphones, at: SCNVector3(side * 1.07, -0.045, 0.36))
            let seal = SCNTorus(ringRadius: 0.245, pipeRadius: 0.065)
            seal.firstMaterial = cushion
            let padRing = SCNNode(geometry: seal)
            padRing.eulerAngles.x = .pi / 2
            let padMount = SCNNode()
            padMount.scale.y = 1.24
            padMount.addChildNode(padRing)
            assembly.addChildNode(padMount)
            add(oval(0.255, 0.328, 0.104, using: cup), to: assembly, at: SCNVector3(0, 0, 0.081))
            add(oval(0.190, 0.250, 0.035, using: accent), to: assembly, at: SCNVector3(0, 0, 0.178))

        }

        indicator.lightingModel = .constant
        add(sphere(0.039, using: indicator), to: head, at: SCNVector3(0.63, -0.72, 0.555))
        for column in 0..<3 {
            add(box(0.11, 0.032, 0.015, radius: 0.012, using: trim), to: head,
                at: SCNVector3(-0.60 + Double(column) * 0.15, -0.72, 0.558))
        }

        for foot in [footL, footR] {
            robot.addChildNode(foot)
            add(capsule(radius: 0.12, height: 0.48, using: trim), to: foot, at: SCNVector3(0, -0.20, 0))
            add(box(0.40, 0.23, 0.56, radius: 0.10, using: pad), to: foot, at: SCNVector3(0, -0.41, 0.16))
        }
        for arm in [armL, armR] {
            robot.addChildNode(arm)
            add(capsule(radius: 0.105, height: 0.42, using: trim), to: arm, at: SCNVector3(0, -0.16, 0))
            add(sphere(0.132, using: pad), to: arm, at: SCNVector3(0, -0.33, 0.018))
        }
        buildCozyProps()
        buildPlayProps()
    }

    func update(face: KidrahFace, pose: KidrahPose, gaze: CGPoint = .zero, micOn: Bool = false,
                time: Double, animated: Bool = true, musicPlaying: Bool = false, groove: Double = 0) {
        let sleeping = pose == .sleeping && face == .sleepy && !musicPlaying
        if sleeping {
            if sleepBegan == nil { sleepBegan = time }
        } else {
            sleepBegan = nil
        }
        let elapsedSleep = max(0, time - (sleepBegan ?? time))
        let settle = sleeping ? animated ? min(1, elapsedSleep / 0.95) : 1 : 0
        let tuck = settle * settle * (3 - 2 * settle)
        let breath = sleeping && animated ? (1 - cos(elapsedSleep * 1.9)) / 2 : 0.42
        let sipping = face == .sipping
        let seated = (pose == .sitting || pose == .perching || pose == .sleeping || sipping) && !musicPlaying
        let carried = pose == .carried
        let walking = pose == .walking
        let walkBeat = walking && animated ? sin(time * 15.5) : 0
        let heading = walking ? gaze.x : 0
        let bounce = animated ? sin(time * (face == .delighted ? 7 : 2.8)) * (face == .delighted ? 0.09 : 0.035) : 0
        let phase = animated ? sin(time * 6.2) : 0
        let beat = musicPlaying && animated ? groove : 0
        let dance = musicPlaying && animated
        let step = dance ? sin(time * 7) : 0
        headphones.isHidden = !musicPlaying
        aerials.position.y = musicPlaying ? 0.12 : 0
        scarf.isHidden = sleeping || musicPlaying
        bedding.isHidden = !sleeping
        bedding.opacity = CGFloat(tuck)
        for (index, note) in notes.enumerated() {
            note.isHidden = !musicPlaying
            let side = index == 0 ? -1.0 : 1.0
            let float = dance ? sin(time * 3.6 + Double(index) * 2) : 0
            note.position = SCNVector3(side * (1.62 + 0.07 * float), (index == 0 ? 0.71 : 1.04) + 0.19 * float, 0.5)
            note.eulerAngles.z = CGFloat(-side * 0.19 + 0.10 * float)
            note.opacity = CGFloat(0.83 + 0.15 * float)
        }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated ? 0.13 : 0
        camera.camera?.orthographicScale = sleeping || musicPlaying || face == .bubbles ? 2.40 : pose == .perching ? 2.33 : 2.18
        let height = sipping ? -0.22 : pose == .perching && !musicPlaying ? 0.05 : seated ? -0.39 : 0.015
        base.position = SCNVector3(sleeping ? -0.66 * tuck : step * 0.15,
                                   sleeping ? -0.61 * tuck + breath * 0.025 : height + bounce + 0.19 * beat + abs(walkBeat) * 0.075, 0)
        let sleepScale = 1 - 0.245 * tuck
        base.scale = SCNVector3(sleepScale, sleepScale, sleepScale)
        base.eulerAngles.z = CGFloat(sleeping ? 0.47 * tuck : carried ? -0.13 + phase * 0.11
                                    : step * (0.15 + 0.12 * beat) - heading * 0.13)
        robot.eulerAngles.y = heading * 0.29
        quilt.position.y = CGFloat(-0.96 + breath * 0.035 - (1 - tuck) * 0.38)
        quilt.scale.z = CGFloat(0.88 + breath * 0.14)
        for (index, dream) in dreams.enumerated() {
            dream.isHidden = !sleeping
            let drift = animated ? (elapsedSleep * 0.36 + Double(index) * 0.43).truncatingRemainder(dividingBy: 1)
                : Double(index + 1) * 0.26
            dream.opacity = CGFloat(tuck * min(1, drift * 5, (1 - drift) * 3))
            dream.position = SCNVector3(-0.28 + drift * 0.48, 0.27 + drift * 0.78, 0.64)
            let size = 0.65 + drift * 0.54
            dream.scale = SCNVector3(size, size, size)
        }
        scarfTail.eulerAngles.z = CGFloat(-0.23 + (animated ? 0.045 * phase : 0) + 0.07 * gaze.x)
        let eyeAim = sleeping ? CGPoint.zero : gaze
        head.eulerAngles = SCNVector3(-eyeAim.y * 0.15 + (sleeping ? 0.16 + breath * 0.035 : 0),
                                      eyeAim.x * 0.30 - 0.11, -eyeAim.x * 0.07 + beat * phase * 0.06)
        footL.position = SCNVector3(-0.46, seated ? -0.77 : -0.87 + 0.16 * max(step, 0), seated ? 0.39 : 0.02)
        footR.position = SCNVector3(0.46, seated ? -0.77 : -0.87 + 0.16 * max(-step, 0), seated ? 0.39 : 0.02)
        let legSwing = pose == .perching || carried ? phase * 0.28 : 0.0
        footL.eulerAngles.x = CGFloat((seated ? -0.85 : 0.04) + legSwing - max(step, 0) * 0.72 + walkBeat * 0.72)
        footR.eulerAngles.x = CGFloat((seated ? -0.85 : 0.04) - legSwing - max(-step, 0) * 0.72 - walkBeat * 0.72)
        footL.position.y += CGFloat(max(0, walkBeat) * 0.13)
        footR.position.y += CGFloat(max(0, -walkBeat) * 0.13)
        armL.position = SCNVector3(-0.92, -0.48, 0)
        armR.position = SCNVector3(0.92, -0.48, 0)
        armL.eulerAngles.z = CGFloat(carried ? -0.89 : -0.27 - beat * 0.45 - max(step, 0) * 0.5)
        armR.eulerAngles.z = CGFloat(face == .delighted ? 2.46 + phase * 0.53 : carried ? 1.05 : 0.27 + beat * 0.45 + max(-step, 0) * 0.5)
        armL.eulerAngles.x = -walkBeat * 0.45
        armR.eulerAngles.x = walkBeat * 0.45
        updatePlayProps(face: face, time: time, animated: animated)
        indicator.diffuse.contents = micOn ? (face == .speaking ? NSColor.systemOrange : NSColor.systemGreen)
            : NSColor(srgbRed: 0.21, green: 0.37, blue: 0.34, alpha: 1)
        SCNTransaction.commit()

        let blink = animated && time.truncatingRemainder(dividingBy: 4.1) > 3.93
        let mouth = face == .speaking && (animated ? sin(time * 15) > -0.10 : true)
        let key = "\(face.rawValue)-\(blink)-\(mouth)"
        if key != faceKey {
            faceKey = key
            if frameCache[key] == nil { frameCache[key] = pixels(face: face, blink: blink, mouth: mouth) }
            faceMaterial.diffuse.contents = frameCache[key]
        }
    }

    private func buildPlayProps() {
        let glaze = material(0.77, 0.44, 0.36, roughness: 0.42)
        let teaColor = material(0.31, 0.15, 0.084, roughness: 0.22)
        let mint = material(0.31, 0.58, 0.48, roughness: 0.48)
        let petal = material(0.88, 0.53, 0.52, roughness: 0.63)
        let gold = material(0.85, 0.61, 0.31, roughness: 0.61)
        let ringTint = material(0.53, 0.78, 0.72, roughness: 0.34)
        let steamTint = material(0.89, 0.85, 0.75, roughness: 0.65)
        let glass = material(0.73, 0.92, 0.96, roughness: 0.24)
        glass.transparency = 0.12
        let bubbleEdge = SCNMaterial()
        bubbleEdge.lightingModel = .constant
        bubbleEdge.diffuse.contents = NSColor(srgbRed: 0.38, green: 0.74, blue: 0.80, alpha: 0.75)
        let bubblePearl = SCNMaterial()
        bubblePearl.lightingModel = .constant
        bubblePearl.diffuse.contents = NSColor(srgbRed: 0.91, green: 0.55, blue: 0.70, alpha: 0.62)
        let reflection = material(0.80, 0.95, 0.92, roughness: 0.45)

        func loop(_ radius: CGFloat, pipe: CGFloat, material: SCNMaterial) -> SCNNode {
            let ring = SCNTorus(ringRadius: radius, pipeRadius: pipe)
            ring.firstMaterial = material
            let node = SCNNode(geometry: ring)
            node.eulerAngles.x = .pi / 2
            return node
        }

        robot.addChildNode(tea)
        tea.addChildNode(surface(columns: 36, rows: 12, using: glaze) { u, v in
            let angle = u * 2 * .pi
            let radius = 0.155 + 0.061 * pow(v, 0.55)
            return SCNVector3(radius * cos(angle), -0.15 + 0.32 * v, -radius * sin(angle))
        })
        let rim = SCNTorus(ringRadius: 0.209, pipeRadius: 0.013)
        rim.firstMaterial = glaze
        add(SCNNode(geometry: rim), to: tea, at: SCNVector3(0, 0.168, 0))
        add(oval(0.187, 0.009, 0.187, using: teaColor), to: tea, at: SCNVector3(0, 0.127, 0))
        let handle = loop(0.103, pipe: 0.027, material: glaze)
        handle.scale.y = 1.18
        add(handle, to: tea, at: SCNVector3(0.236, 0.02, 0))
        for wisp in steam {
            add(oval(0.021, 0.065, 0.016, using: steamTint), to: wisp, at: SCNVector3Zero)
            tea.addChildNode(wisp)
        }
        let cushion = oval(1.23, 0.17, 0.70, using: textile([ClothColor(0.75, 0.43, 0.38)]))
        add(cushion, to: seatCushion, at: SCNVector3(0, -1.32, 0.15))
        scene.rootNode.addChildNode(seatCushion)

        robot.addChildNode(flower)
        add(capsule(radius: 0.022, height: 0.54, using: mint), to: flower, at: SCNVector3(0, 0.16, 0))
        let leaf = oval(0.11, 0.040, 0.023, using: mint)
        leaf.eulerAngles.z = 0.47
        add(leaf, to: flower, at: SCNVector3(0.066, 0.19, 0.01))
        for petalIndex in 0..<5 {
            let angle = Double(petalIndex) * 2 * .pi / 5
            let node = oval(0.083, 0.119, 0.036, using: petal)
            node.eulerAngles.z = CGFloat(angle - .pi / 2)
            add(node, to: flower, at: SCNVector3(0.113 * cos(angle), 0.49 + 0.113 * sin(angle), 0.007))
        }
        add(oval(0.066, 0.066, 0.037, using: gold), to: flower, at: SCNVector3(0, 0.49, 0.033))

        robot.addChildNode(wand)
        add(capsule(radius: 0.030, height: 0.35, using: ringTint), to: wand, at: SCNVector3(0, 0.10, 0))
        add(loop(0.12, pipe: 0.020, material: ringTint), to: wand, at: SCNVector3(0, 0.37, 0))
        for (index, bubble) in bubbles.enumerated() {
            let radius = 0.09 + 0.022 * Double(index % 3)
            add(sphere(radius, using: glass), to: bubble, at: SCNVector3Zero)
            add(loop(radius, pipe: 0.008, material: index.isMultiple(of: 2) ? bubbleEdge : bubblePearl),
                to: bubble, at: SCNVector3(0, 0, 0.015))
            let glint = oval(0.025, 0.012, 0.006, using: reflection)
            glint.eulerAngles.z = 0.63
            add(glint, to: bubble, at: SCNVector3(-radius * 0.35, radius * 0.44, radius * 0.83))
            scene.rootNode.addChildNode(bubble)
        }
    }

    private func updatePlayProps(face: KidrahFace, time: Double, animated: Bool) {
        let sipping = face == .sipping
        let blowing = face == .bubbles
        let bashful = face == .bashful
        tea.isHidden = !sipping
        seatCushion.isHidden = !sipping
        flower.isHidden = !bashful
        wand.isHidden = !blowing
        let beat = animated ? sin(time * 3.1) : 0
        if sipping {
            let sip = animated ? pow(max(0, beat), 3) : 0
            tea.position = SCNVector3(0.37 - sip * 0.14, -0.77 + sip * 0.27, 0.86)
            tea.eulerAngles.x = CGFloat(-sip * 0.20)
            armL.eulerAngles.z = -1.0
            armR.eulerAngles.z = CGFloat(-1.19 - sip * 0.34)
            head.eulerAngles.x -= CGFloat(sip * 0.14)
            for (index, wisp) in steam.enumerated() {
                let rise = animated ? (time * 0.60 + Double(index) / 3).truncatingRemainder(dividingBy: 1)
                    : Double(index + 1) / 4
                wisp.position = SCNVector3(0.037 * sin(rise * 7), 0.20 + rise * 0.34, 0.02)
                wisp.opacity = CGFloat((1 - rise) * 0.64)
                wisp.eulerAngles.z = CGFloat(sin(rise * 6) * 0.38)
            }
        }
        if bashful {
            flower.position = SCNVector3(0.81, -0.71 + 0.05 * beat, 0.64)
            flower.eulerAngles.z = CGFloat(-0.42 + beat * 0.15)
            armR.eulerAngles.z = -0.66
            head.eulerAngles.z += CGFloat(-0.09 + beat * 0.034)
        }
        if blowing {
            wand.position = SCNVector3(0.50, -0.66, 0.79)
            wand.eulerAngles.z = CGFloat(0.22 + beat * 0.14)
            armR.eulerAngles.z = -1.12
            head.eulerAngles.y += CGFloat(0.18 + beat * 0.10)
        }
        for (index, bubble) in bubbles.enumerated() {
            bubble.isHidden = !blowing
            guard blowing else { continue }
            let rise = animated ? (time * 0.52 + Double(index) / 4).truncatingRemainder(dividingBy: 1)
                : Double(index + 1) / 5
            bubble.position = SCNVector3(0.59 + rise * 1.04 + sin(rise * 6 + Double(index)) * 0.15,
                                         -0.22 + rise * 1.50, 0.94 + rise * 0.13)
            bubble.opacity = CGFloat(min(1, rise * 8, (1 - rise) * 6))
        }
        if face == .wink {
            head.eulerAngles.z += CGFloat(-0.10 + beat * 0.04)
            base.position.y += CGFloat(abs(beat) * 0.11)
            armR.eulerAngles.z = CGFloat(2.38 + beat * 0.28)
        }
    }

    private func buildCozyProps() {
        let rust = ClothColor(0.68, 0.36, 0.31)
        let apricotTone = ClothColor(0.78, 0.47, 0.38)
        let oatTone = ClothColor(0.78, 0.65, 0.43)
        let sage = ClothColor(0.38, 0.59, 0.49)
        let cream = ClothColor(0.78, 0.69, 0.55)
        let apricot = textile([apricotTone])
        let oat = textile([oatTone])
        head.addChildNode(scarf)
        scarf.position = SCNVector3(0, -0.72, 0.59)
        let knit = textile([rust, cream, sage, oatTone, rust, cream, sage, oatTone], columns: 8)
        scarf.addChildNode(surface(columns: 48, rows: 9, using: knit) { u, v in
            let angle = (u - 0.5) * 2.87
            let fold = sin(v * .pi) * 0.055 + sin(v * .pi * 3) * 0.012
            return SCNVector3(1.045 * sin(angle), (v - 0.5) * 0.24 + 0.078 * pow(abs(u - 0.5) * 2, 2),
                              0.315 * cos(angle) - 0.15 + fold)
        })
        let knot = oval(0.13, 0.11, 0.088, using: apricot)
        knot.eulerAngles.z = -0.41
        add(knot, to: scarf, at: SCNVector3(0.68, -0.03, 0.17))
        add(scarfTail, to: scarf, at: SCNVector3(0.69, -0.04, 0.20))
        let tailKnit = textile([rust, cream, sage, oatTone, rust], rows: 5)
        scarfTail.addChildNode(surface(columns: 12, rows: 28, using: tailKnit) { u, v in
            let side = (u - 0.5) * 2
            let width = 0.10 + 0.022 * sin(v * .pi)
            return SCNVector3(side * width + 0.04 * sin(v * 4), -0.61 * v + 0.024 * side * v,
                              0.07 * sin(v * .pi * 1.3) + 0.025 * cos(side * .pi * 1.3 + v * 4))
        })
        for index in 0..<7 {
            let strand = capsule(radius: 0.009, height: 0.080 + Double(index % 3) * 0.013, using: oat)
            strand.eulerAngles.z = CGFloat(0.056 * Double(index - 3))
            add(strand, to: scarfTail, at: SCNVector3(-0.126 + Double(index) * 0.032, -0.635, -0.038))
        }

        scene.rootNode.addChildNode(bedding)
        let mattress = oval(1.75, 0.18, 0.70, using: apricot)
        add(mattress, to: bedding, at: SCNVector3(0.02, -1.42, 0.31))
        let pillow = oval(0.83, 0.44, 0.27, using: textile([cream]))
        pillow.eulerAngles.z = 0.18
        add(pillow, to: bedding, at: SCNVector3(-1.02, -0.75, 0.14))
        add(quilt, to: bedding, at: SCNVector3(0.48, -0.93, 0.80))
        quilt.eulerAngles.z = -0.08
        let linen = textile([cream])
        let patches = [sage, cream, apricotTone, sage, oatTone, sage,
                       cream, apricotTone, sage, oatTone, sage, cream]
        let quiltCloth = textile(patches, columns: 4, rows: 3, stitched: true)
        func blanket(_ u: Double, _ v: Double) -> SCNVector3 {
            let x = (u - 0.5) * 2
            let pinch = 1 - 0.11 * pow(abs(2 * v - 1), 4)
            let top = 0.33 + 0.27 * sin(.pi * u) - 0.25 * u
            let bottom = -0.56 + 0.12 * pow(abs(x), 3)
            let y = bottom + (top - bottom) * v
            let fold = 0.12 * sin(.pi * u) + 0.08 * sin(14 * u + 3 * v) * (1 - 0.67 * v)
            let loft = 0.018 * abs(sin(u * .pi * 4) * sin(v * .pi * 3))
            let depth = fold + loft + 0.12 * sin(.pi * v) - 0.14 * (1 - v) - 0.12 * pow(u, 3)
            return SCNVector3(x * 1.15 * pinch + (1 - v) * 0.19, y, depth)
        }
        quilt.addChildNode(surface(columns: 64, rows: 42, using: quiltCloth, position: blanket))
        quilt.addChildNode(surface(columns: 48, rows: 8, using: linen) { u, v in
            let point = blanket(u, 0.88 + 0.12 * v)
            return SCNVector3(point.x, point.y, point.z + 0.018 + 0.034 * sin(.pi * v))
        })
        let dreamTint = material(0.76, 0.84, 0.77, roughness: 0.66)
        dreamTint.lightingModel = .constant
        for dream in dreams {
            add(box(0.16, 0.021, 0.02, radius: 0.008, using: dreamTint), to: dream, at: SCNVector3(0, 0.065, 0))
            let diagonal = box(0.20, 0.021, 0.02, radius: 0.008, using: dreamTint)
            diagonal.eulerAngles.z = 0.73
            dream.addChildNode(diagonal)
            add(box(0.16, 0.021, 0.02, radius: 0.008, using: dreamTint), to: dream, at: SCNVector3(0, -0.065, 0))
            bedding.addChildNode(dream)
        }
        let starPath = NSBezierPath()
        for point in 0..<10 {
            let angle = .pi / 2 + Double(point) * .pi / 5
            let radius = point.isMultiple(of: 2) ? 0.25 : 0.145
            let position = CGPoint(x: cos(angle) * radius, y: sin(angle) * radius)
            if point == 0 { starPath.move(to: position) }
            else { starPath.line(to: position) }
        }
        starPath.close()
        let starShape = SCNShape(path: starPath, extrusionDepth: 0.13)
        starShape.chamferRadius = 0.035
        starShape.firstMaterial = oat
        let star = SCNNode(geometry: starShape)
        add(star, to: bedding, at: SCNVector3(-1.43, -1.24, 0.86))
        star.eulerAngles.z = 0.16
        let thread = material(0.35, 0.21, 0.16, roughness: 0.89)
        for x in [-0.059, 0.059] {
            add(sphere(0.017, using: thread), to: star, at: SCNVector3(x, -0.015, 0.079))
        }
        bedding.isHidden = true

        for (index, note) in notes.enumerated() {
            scene.rootNode.addChildNode(note)
            let tint = index == 0 ? apricot : oat
            add(oval(0.091, 0.061, 0.037, using: tint), to: note, at: SCNVector3Zero)
            add(box(0.045, 0.25, 0.038, radius: 0.013, using: tint), to: note, at: SCNVector3(0.072, 0.120, 0))
            let flag = box(0.12, 0.052, 0.038, radius: 0.018, using: tint)
            flag.eulerAngles.z = -0.44
            add(flag, to: note, at: SCNVector3(0.111, 0.225, 0))
            note.isHidden = true
        }
    }

    private func pixels(face: KidrahFace, blink: Bool, mouth: Bool) -> CGImage? {
        let screen = NSColor(srgbRed: 0.021, green: 0.045, blue: 0.067, alpha: 1).cgColor
        let mint = NSColor(srgbRed: 0.51, green: 1, blue: 0.94, alpha: 1).cgColor
        let peach = NSColor(srgbRed: 1, green: 0.63, blue: 0.64, alpha: 1).cgColor
        let amber = NSColor(srgbRed: 1, green: 0.79, blue: 0.45, alpha: 1).cgColor
        let tone = face == .concerned || face == .sipping ? amber
            : face == .delighted || face == .bashful ? peach : mint
        guard let bitmap = CGContext(data: nil, width: 240, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        bitmap.setFillColor(screen)
        bitmap.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
        let eye: [String] = switch face {
        case .happy, .grooving, .sipping: ["..#..", ".#.#.", "#...#"]
        case .delighted, .bashful: [".#.#.", "#####", ".###.", "..#.."]
        case .bubbles: ["..#..", ".###.", "#####", ".###.", "..#.."]
        case .concerned: [".##..", "#..#.", "#..#.", ".##.."]
        case .coding: ["..#.", ".#..", "#...", ".#..", "..#."]
        case .thinking, .waiting: [".....", ".###.", ".###."]
        case .focused: [".....", ".###.", "#####", ".###."]
        case .sleepy: ["#...#", ".###.", "....."]
        default: [".###.", "#####", "#####", "#####", ".###."]
        }
        let mouthPixels: [String] = switch face {
        case .speaking where mouth: [".###.", "#####", "#...#", ".###."]
        case .delighted, .happy, .grooving: ["#...#", ".###."]
        case .concerned: [".###.", "#...#"]
        case .thinking, .waiting, .coding: [".....", "#.#.#"]
        case .focused: [".....", ".###."]
        case .sleepy, .bubbles: [".#.", "#.#", ".#."]
        case .bashful: [".#.#.", "..#.."]
        case .sipping: ["#.#.#", ".#.#."]
        default: ["#...#", ".###."]
        }
        func pattern(_ rows: [String], atX: Int, top: Int, color: CGColor) {
            bitmap.saveGState()
            bitmap.setShadow(offset: .zero, blur: 4, color: color.copy(alpha: 0.52))
            bitmap.setFillColor(color)
            for (row, line) in rows.enumerated() {
                for (column, dot) in line.enumerated() where dot == "#" {
                    bitmap.fill(CGRect(x: atX + column * 8, y: 160 - top - (row + 1) * 8,
                                       width: 6, height: 6))
                }
            }
            bitmap.restoreGState()
        }
        let eyes = blink && face != .delighted ? [".....", ".....", "#####"] : eye
        if [.ready, .happy, .sleepy, .delighted, .grooving, .sipping, .bashful, .wink, .bubbles].contains(face) {
            bitmap.setFillColor(peach.copy(alpha: 0.54) ?? peach)
            bitmap.fillEllipse(in: CGRect(x: 33, y: 61, width: 17, height: 8))
            bitmap.fillEllipse(in: CGRect(x: 190, y: 61, width: 17, height: 8))
        }
        pattern(eyes, atX: 44, top: 39, color: tone)
        let rightEye = face == .wink ? [".....", "#...#", ".###."]
            : face == .coding ? eyes.map { String($0.reversed()) } : eyes
        pattern(rightEye, atX: 156, top: 39, color: tone)
        pattern(mouthPixels, atX: 120 - (mouthPixels.first?.count ?? 5) * 4, top: 97, color: mint)
        return bitmap.makeImage()
    }

    private func material(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, roughness: Double) -> SCNMaterial {
        let value = SCNMaterial()
        value.lightingModel = .physicallyBased
        value.diffuse.contents = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        value.metalness.contents = 0.05
        value.roughness.contents = roughness
        return value
    }

    private struct ClothColor: Hashable {
        let red: Double
        let green: Double
        let blue: Double

        init(_ red: Double, _ green: Double, _ blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }
    }

    private struct ClothPattern: Hashable {
        let palette: [ClothColor]
        let columns: Int
        let rows: Int
        let stitched: Bool
    }

    private static var clothTextures: [ClothPattern: CGImage] = [:]

    private func textile(_ palette: [ClothColor], columns: Int = 1, rows: Int = 1,
                         stitched: Bool = false) -> SCNMaterial {
        let finish = SCNMaterial()
        finish.lightingModel = .lambert
        finish.isDoubleSided = true
        finish.diffuse.mipFilter = .linear
        let pattern = ClothPattern(palette: palette, columns: columns, rows: rows, stitched: stitched)
        if let image = Self.clothTextures[pattern] {
            finish.diffuse.contents = image
            return finish
        }
        let width = 256
        let height = 128
        var rgba = [UInt8]()
        rgba.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let u = (Double(x) + 0.5) / Double(width)
                let v = (Double(y) + 0.5) / Double(height)
                let across = u * Double(columns) + sin(v * 9) * 0.025
                let down = v * Double(rows) + sin(u * 9 + 1.7) * 0.035
                let col = min(columns - 1, max(0, Int(floor(across))))
                let row = min(rows - 1, max(0, Int(floor(down))))
                let color = palette[row * columns + col]
                let weave = Double((x + y / 2) % 4 < 2 ? 2 : -2) * 0.015
                    + Double(y % 4 == 0 ? -1 : 1) * 0.022
                var shade = 0.97 + weave + 0.040 * sin(u * 34 + v * 15)
                if stitched {
                    let seam = min(abs(across - across.rounded()), abs(down - down.rounded()))
                    if seam < 0.041 { shade *= 0.79 + seam * 4 }
                    if seam < 0.015 && (x + y) % 9 < 5 { shade += 0.12 }
                }
                for channel in [color.red, color.green, color.blue] {
                    rgba.append(UInt8(clamping: Int(channel * shade * 255)))
                }
                rgba.append(255)
            }
        }
        if let provider = CGDataProvider(data: Data(rgba) as CFData),
           let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                               bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
            finish.diffuse.contents = image
            Self.clothTextures[pattern] = image
        }
        return finish
    }

    private func surface(columns: Int, rows: Int, using material: SCNMaterial,
                         position: (Double, Double) -> SCNVector3) -> SCNNode {
        let stride = columns + 1
        var vertices = [SCNVector3]()
        var coordinates = [CGPoint]()
        var indices = [UInt16]()
        for row in 0...rows {
            let v = Double(row) / Double(rows)
            for col in 0...columns {
                let u = Double(col) / Double(columns)
                vertices.append(position(u, v))
                coordinates.append(CGPoint(x: u, y: v))
                if row < rows && col < columns {
                    let i = UInt16(row * stride + col)
                    let next = i + UInt16(stride)
                    indices.append(contentsOf: [i, i + 1, next, i + 1, next + 1, next])
                }
            }
        }
        func vector(_ index: Int) -> SIMD3<Float> {
            let vertex = vertices[index]
            return SIMD3(Float(vertex.x), Float(vertex.y), Float(vertex.z))
        }
        let normals = vertices.indices.map { index in
            let row = index / stride
            let col = index % stride
            let right = vector(row * stride + min(columns, col + 1))
            let left = vector(row * stride + max(0, col - 1))
            let top = vector(min(rows, row + 1) * stride + col)
            let bottom = vector(max(0, row - 1) * stride + col)
            let normal = simd_normalize(simd_cross(right - left, top - bottom))
            return SCNVector3(normal.x, normal.y, normal.z)
        }
        let geometry = SCNGeometry(sources: [
            SCNGeometrySource(vertices: vertices),
            SCNGeometrySource(normals: normals),
            SCNGeometrySource(textureCoordinates: coordinates),
        ], elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
        geometry.firstMaterial = material
        return SCNNode(geometry: geometry)
    }

    private func add(_ node: SCNNode, to parent: SCNNode, at position: SCNVector3) {
        node.position = position
        parent.addChildNode(node)
    }

    private func box(_ w: CGFloat, _ h: CGFloat, _ d: CGFloat, radius: CGFloat, using material: SCNMaterial) -> SCNNode {
        let geometry = SCNBox(width: w, height: h, length: d, chamferRadius: radius)
        geometry.chamferSegmentCount = 8
        geometry.firstMaterial = material
        return SCNNode(geometry: geometry)
    }

    private func capsule(radius: CGFloat, height: CGFloat, using material: SCNMaterial) -> SCNNode {
        let geometry = SCNCapsule(capRadius: radius, height: height)
        geometry.firstMaterial = material
        return SCNNode(geometry: geometry)
    }

    private func sphere(_ radius: CGFloat, using material: SCNMaterial) -> SCNNode {
        let geometry = SCNSphere(radius: radius)
        geometry.firstMaterial = material
        return SCNNode(geometry: geometry)
    }

    private func oval(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat, using material: SCNMaterial) -> SCNNode {
        let node = sphere(1, using: material)
        node.scale = SCNVector3(x, y, z)
        return node
    }

    private func light(_ type: SCNLight.LightType, color: NSColor, level: CGFloat, at position: SCNVector3) {
        let node = SCNNode()
        let emitter = SCNLight()
        emitter.type = type
        emitter.color = color
        emitter.intensity = level
        node.light = emitter
        add(node, to: scene.rootNode, at: position)
    }
}
