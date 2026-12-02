import AppKit
import SwiftUI
import Metal
import SceneKit

@main
enum CompanionEvaluation {
    @MainActor
    static func main() throws {
        let idle = RunState(stage: "idle", message: "Ready")
        let queued = RunState(stage: "queued", message: "Fill form")
        let missingDate = Suggestion(label: "Availability", status: "missing", value: nil)
        let address = Suggestion(label: "Email", status: "ready", value: "person@example.test")
        let result = RunResult(filled: ["Name", "Country"], failed: [],
                               suggestions: [missingDate, address], trace: [], limitReached: false)
        let done = RunState(stage: "done", message: "Review the form", result: result)

        precondition(queued.reply(after: idle) == "I’m ready. Click Kidrah once in Chrome to connect the form tab.")
        precondition(queued.reply(after: queued) == nil)
        precondition(queued.reply(after: queued, acknowledged: true) != nil)
        precondition(done.reply(after: queued) == "I filled and checked 2 fields. I have one suggestion for you. One field needs your input.")
        precondition(done.reply(after: done) == nil)
        precondition(result.spokenSuggestions == "Email: person@example.test.")
        precondition(result.spokenSummary.contains("example.test") == false)

        precondition(idle.mood(working: false, listening: true, speaking: false, hasError: false) == .listening)
        precondition(idle.mood(working: true, listening: true, speaking: false, hasError: false) == .thinking)
        precondition(queued.mood(working: false, listening: true, speaking: false, hasError: false) == .waiting)
        precondition(done.mood(working: false, listening: true, speaking: false, hasError: false) == .concerned)
        precondition(done.mood(working: false, listening: true, speaking: true, hasError: false) == .speaking)
        let complete = RunState(stage: "done", message: "Finished")
        precondition(complete.mood(working: false, listening: false, speaking: false, hasError: false) == .happy)
        print("PASS companion dialogue, review summaries, mood changes, and suppression of duplicate polling replies.")

        let screen = CGRect(x: 0, y: 35, width: 1200, height: 760)
        let ledge = DesktopPlacement.Ledge(id: 5, frame: CGRect(x: 185, y: 90, width: 700, height: 440))
        let size = DesktopPlacement.characterSize
        let low = DesktopPlacement.drop(CGRect(origin: CGPoint(x: 150, y: 24), size: size), on: screen, ledges: [ledge])
        precondition(low.pose == .sitting && low.frame.minY == screen.minY + DesktopPlacement.bottomInset)
        let raised = DesktopPlacement.drop(CGRect(origin: CGPoint(x: 302, y: 498), size: size), on: screen, ledges: [ledge])
        precondition(raised.pose == .perching && raised.ledge == 5)
        precondition(raised.frame.minY + DesktopPlacement.ledgeInset == ledge.frame.maxY)
        let free = DesktopPlacement.drop(CGRect(origin: CGPoint(x: 1000, y: 310), size: size), on: screen, ledges: [ledge])
        precondition(free.pose == .standing && free.ledge == nil)
        let otherScreen = CGRect(x: -900, y: 30, width: 900, height: 610)
        precondition(DesktopPlacement.clamp(CGRect(origin: CGPoint(x: -70, y: 501), size: size), to: otherScreen).minX == -size.width)
        let walkFromLeft = DesktopWalk(destination: free.frame, display: screen, entersFromLeft: true, fromDisplayEdge: true)
        precondition(walkFromLeft.start.maxX == screen.minX)
        precondition(walkFromLeft.frame(after: walkFromLeft.duration / 2).minX < free.frame.minX)
        precondition(walkFromLeft.frame(after: walkFromLeft.duration) == free.frame)
        let walkFromRight = DesktopWalk(destination: free.frame, display: screen, entersFromLeft: false, fromDisplayEdge: true)
        precondition(walkFromRight.start.minX == screen.maxX && walkFromRight.direction == -1)
        let summoned = DesktopWalk(destination: free.frame, display: screen, entersFromLeft: true, fromDisplayEdge: false, currentFrame: low.frame)
        precondition(summoned.frame(after: 0) == low.frame && summoned.frame(after: summoned.duration) == free.frame)
        precondition(ScreenCue.detect(lines: ["Upload complete"]) == .success)
        precondition(ScreenCue.detect(lines: ["An error occurred", "Upload complete"]) == .problem)
        precondition(ScreenCue.detect(lines: ["Email address", "Help center"]) == nil)
        print("PASS desktop placement, monitor bounds, and local text cues.")
        for action in KidrahPlay.allCases {
            precondition(KidrahPlay.parse(action.rawValue + "!") == action)
        }
        precondition(KidrahPlay.parse("Here's a flower") == .flower)
        let playAliases: [(String, KidrahPlay)] = [
            ("Break time!", .tea), ("Please, let's grab a coffee.", .tea), ("Coffee break", .tea),
            ("Lets sleep.", .nap), ("Sleep time", .nap), ("Sleep", .nap), ("It’s time to go to bed.", .nap),
            ("Could you make some bubbles for me, please?", .bubbles),
            ("This flower is for you.", .flower), ("Show me your moves!", .dance), ("Boop!", .boop),
            ("Chai peete hain", .tea), ("ब्रेक टाइम।", .tea), ("Chalo sote hain", .nap), ("सो जाओ।", .nap),
            ("नाचो!", .dance)
        ]
        for (phrase, action) in playAliases {
            precondition(KidrahPlay.parse(phrase) == action, "Missed play command: \(phrase)")
        }
        for phrase in ["Tell me about flowers", "I didn't sleep well", "How do bubbles form?",
                       "Coffee break timer for 5 minutes", "Don't dance", "What's my break time?"] {
            precondition(KidrahPlay.parse(phrase) == nil, "Unexpected play command: \(phrase)")
        }
        print("PASS play commands, casual phrases, Hindi and Hinglish phrases, and unrelated chat.")
        let romanReply = romanizedHindi("Hey, आप क्या कर रहे हो?")
        precondition(romanReply.hasPrefix("Hey, ") && romanReply.hasSuffix("?"))
        precondition(romanReply.range(of: #"\p{Script=Devanagari}"#, options: .regularExpression) == nil)
        precondition(romanizedHindi("Aap kya kar rahe ho?") == "Aap kya kar rahe ho?")
        print("PASS Roman Hindi display fallback and intact Latin text.")

        guard !CommandLine.arguments.contains("--logic-only") else { return }
        let textFixture = ImageRenderer(content: Text("Upload complete")
            .font(.system(size: 48, weight: .semibold))
            .foregroundStyle(.black)
            .padding(24)
            .background(.white))
        guard let textImage = textFixture.cgImage else { throw CocoaError(.coderInvalidValue) }
        let cueFromImage = try ScreenCue.recognize(in: textImage)
        precondition(cueFromImage == .success)
        print("PASS local OCR recognized a visible completion message.")

        guard let device = MTLCreateSystemDefaultDevice() else {
            throw CocoaError(.featureUnsupported)
        }
        let rig = KidrahRig()
        let offscreen = SCNRenderer(device: device, options: nil)
        offscreen.scene = rig.scene
        offscreen.pointOfView = rig.camera
        let looks: [(String, KidrahFace, KidrahPose, CGPoint)] = [
            ("Standing", .ready, .standing, .zero),
            ("Perched", .listening, .perching, CGPoint(x: 0.8, y: 0.1)),
            ("Held", .delighted, .carried, CGPoint(x: -0.45, y: 0.5)),
            ("Speaking", .speaking, .standing, .zero),
            ("Sitting", .happy, .sitting, .zero),
            ("Error", .concerned, .standing, .zero),
            ("Asleep", .sleepy, .sleeping, .zero),
            ("Grooving", .grooving, .sitting, .zero),
            ("Tea break", .sipping, .sitting, .zero),
            ("Bubbles", .bubbles, .standing, .zero),
            ("Flower", .bashful, .standing, .zero),
            ("Boop", .wink, .standing, .zero),
        ]
        let previews = looks.map { label, face, pose, gaze in
            rig.update(face: face, pose: pose, gaze: gaze, micOn: face == .listening, time: 0.24,
                       animated: false, musicPlaying: face == .grooving)
            return (label, offscreen.snapshot(atTime: 0.6, with: CGSize(width: 284, height: 300), antialiasingMode: .multisampling4X))
        }
        let gallery = LazyVGrid(columns: Array(repeating: GridItem(.fixed(142), spacing: 5), count: 6), spacing: 12) {
            ForEach(Array(previews.enumerated()), id: \.offset) { _, preview in
                VStack(spacing: 6) {
                    Image(nsImage: preview.1)
                        .resizable()
                        .frame(width: 142, height: 150)
                    Text(preview.0)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white)
                }
            }
        }
        .padding(14)
        .background(Color(red: 0.13, green: 0.17, blue: 0.23))

        let renderer = ImageRenderer(content: gallery)
        renderer.scale = 2
        guard let image = renderer.cgImage else { throw CocoaError(.coderInvalidValue) }
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: URL(fileURLWithPath: ".build/companion-preview.png"))
        print("Rendered twelve 3D expressions and poses, including the interactive accessories.")
    }
}
