import AppKit
import SceneKit
import SwiftUI

enum KidrahFace: String, CaseIterable {
    case ready, listening, thinking, waiting, happy, concerned, speaking, coding, sleepy, delighted, grooving, focused
    case sipping, bubbles, bashful, wink, hugging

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
    case hug = "Give K a hug"

    var face: KidrahFace {
        switch self {
        case .boop: .wink
        case .tea: .sipping
        case .bubbles: .bubbles
        case .flower: .bashful
        case .nap: .sleepy
        case .dance: .grooving
        case .hug: .hugging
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
        case "boop", "boop k", "boop kidrah":
            return .boop
        case "break", "break time", "take a break", "have a break", "coffee break", "coffee time", "coffee break time",
             "tea break", "tea time", "take a coffee break", "take a tea break", "have a coffee break",
             "time for a break", "time for coffee", "time for tea",
             "get some coffee", "have some coffee", "have some tea", "grab a coffee", "grab some coffee",
             "have a coffee":
            return .tea
        case "sleep", "sleep time", "bedtime", "bed time", "go to bed", "go to sleep", "take a nap",
             "nap", "nap time", "have a nap", "get some sleep", "get some rest", "time for bed",
             "time for a nap", "good night", "goodnight":
            return .nap
        case "blow bubbles", "blow some bubbles", "make bubbles", "make some bubbles", "show me some bubbles",
             "bubble time":
            return .bubbles
        case "give k a flower", "give kidrah a flower", "here's a flower", "here is a flower",
             "this flower is for you", "a flower for you", "take this flower":
            return .flower
        case "dance", "dance time", "show me a dance", "do a little dance", "do a dance", "show me your moves",
             "dance with me":
            return .dance
        case "hug", "hug k", "hug kidrah", "give k a hug", "give kidrah a hug", "give me a hug":
            return .hug
        default: return nil
        }
    }
}

enum KidrahAvatar: Int, CaseIterable {
    // Reading order in the bundled four-by-four atlas.
    case robot, pondering, headphones, seated
    case bubbles, wink, crown, focus
    case flower, bedtime, coffeeCup
    case explorer, devil, angel, computer

    var name: String {
        switch self {
        case .robot: "Kidrah"
        case .pondering: "Thinking"
        case .headphones: "Music"
        case .seated: "Waiting"
        case .bubbles: "Bubbles"
        case .wink: "Wink"
        case .crown: "Success"
        case .focus: "Focus"
        case .flower: "Flower"
        case .bedtime: "Sleep"
        case .coffeeCup: "Coffee break"
        case .explorer: "Explorer"
        case .devil: "Unhinged"
        case .angel: "Hug and reassurance"
        case .computer: "Coding"
        }
    }

    static func select(face: KidrahFace, pose: KidrahPose = .standing, musicPlaying: Bool = false,
                       unhinged: Bool = false) -> Self {
        if unhinged && ![.sipping, .sleepy, .bubbles, .bashful, .wink, .hugging, .grooving].contains(face) {
            return .devil
        }
        switch face {
        case .ready, .listening, .speaking, .grooving:
            if pose == .walking { return .explorer }
            if musicPlaying || face == .grooving { return .headphones }
            return face == .listening ? .explorer : .robot
        case .thinking: return .pondering
        case .waiting: return .seated
        case .happy: return .crown
        case .concerned: return .angel
        case .coding: return .computer
        case .sleepy: return .bedtime
        case .delighted: return .crown
        case .focused: return .focus
        case .sipping: return .coffeeCup
        case .bubbles: return .bubbles
        case .bashful: return .flower
        case .wink: return .wink
        case .hugging: return .angel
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
    var unhinged = false
    @State private var beganPose = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(mood: KidrahMood, micOn: Bool = false, musicPlaying: Bool = false, unhinged: Bool = false) {
        face = KidrahFace(mood: mood)
        self.micOn = micOn
        self.musicPlaying = musicPlaying
        self.unhinged = unhinged
        animated = mood == .speaking || musicPlaying
    }

    init(face: KidrahFace, pose: KidrahPose, gaze: CGPoint = .zero, micOn: Bool = false,
         musicPlaying: Bool = false, groove: Double = 0, unhinged: Bool = false) {
        self.face = face
        self.pose = pose
        self.gaze = gaze
        self.micOn = micOn
        self.musicPlaying = musicPlaying
        self.groove = groove
        self.unhinged = unhinged
    }

    var body: some View {
        let movesQuickly = musicPlaying || [.walking, .carried, .sleeping].contains(pose)
            || [.speaking, .sipping, .bubbles, .bashful, .wink, .hugging, .delighted].contains(face)
        TimelineView(.animation(minimumInterval: movesQuickly ? 1.0 / 30 : 1.0 / 15,
                                paused: reduceMotion || !animated)) { timeline in
            RobotSceneView(face: face, pose: pose, gaze: reduceMotion ? .zero : gaze, micOn: micOn,
                           time: max(0, timeline.date.timeIntervalSince(beganPose)), animated: animated && !reduceMotion,
                           musicPlaying: musicPlaying || face == .grooving, groove: reduceMotion ? 0 : groove,
                           unhinged: unhinged)
        }
        .onChange(of: face) { _, _ in beganPose = Date() }
        .onChange(of: pose) { _, _ in beganPose = Date() }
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
    let unhinged: Bool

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
                                   time: time, animated: animated, musicPlaying: musicPlaying, groove: groove, unhinged: unhinged)
        view.needsDisplay = true
    }
}

private final class NoninteractiveSceneView: SCNView {
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
