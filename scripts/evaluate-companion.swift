import AppKit
import Metal
import SceneKit
import SwiftUI

@main
enum CompanionEvaluation {
    @MainActor
    static func main() throws {
        for question in ["Who is your parent?", "Who's your father?", "Could you tell me who your dad is?",
                         "Who created you?", "What’s your father’s name?"] {
            precondition(KidrahIdentity.reply(to: question) == "My parent is Hardik Hathwal.")
        }
        precondition(KidrahIdentity.reply(to: "Who is my father?") == nil)
        precondition(KidrahIdentity.reply(to: "Write a story about your father") == nil)
        print("PASS Kidrah answers parent and father questions locally.")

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
        ]
        for (phrase, action) in playAliases {
            precondition(KidrahPlay.parse(phrase) == action, "Missed play command: \(phrase)")
        }
        for phrase in ["Tell me about flowers", "I didn't sleep well", "How do bubbles form?",
                       "Coffee break timer for 5 minutes", "Don't dance", "What's my break time?"] {
            precondition(KidrahPlay.parse(phrase) == nil, "Unexpected play command: \(phrase)")
        }
        print("PASS English play commands, casual phrases, and unrelated chat.")

        try verifyRig()
        if CommandLine.arguments.contains("--motion-preview") {
            try writeMotionFrames()
            return
        }
        if CommandLine.arguments.contains("--avatar-preview") {
            try writeAvatarPreview()
            return
        }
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

        try writeAvatarPreview()
    }

    @MainActor
    private static func verifyRig() throws {
        let rig = KidrahRig()
        func node(_ name: String) throws -> SCNNode {
            guard let node = rig.scene.rootNode.childNode(withName: name, recursively: true) else {
                throw CocoaError(.coderInvalidValue)
            }
            return node
        }
        let mug = try node("Coffee mug")
        let elbow = try node("Right elbow")
        rig.update(face: .sipping, pose: .sitting, time: 0)
        let start = mug.position.y
        let elbowStart = elbow.simdWorldOrientation
        rig.update(face: .sipping, pose: .sitting, time: 1.14)
        precondition(!mug.isHidden && mug.position.y > start + 0.5)
        precondition(elbow.simdWorldOrientation.vector != elbowStart.vector)
        rig.update(face: .sipping, pose: .sitting, time: 2.9)
        precondition(abs(mug.position.y - start) < 0.01)
        rig.update(face: .sipping, pose: .sitting, time: 1.14, animated: false)
        precondition(abs(mug.position.y - start) < 0.01)
        let left = try node("Left foot")
        let right = try node("Right foot")
        rig.update(face: .ready, pose: .walking, time: 0.10)
        precondition(left.position.y > right.position.y)
        rig.update(face: .ready, pose: .walking, time: 0.29)
        precondition(right.position.y > left.position.y)
        let horns = try node("Devil horns")
        let headphones = try node("Headphones")
        let bed = try node("Bed")
        rig.update(face: .ready, pose: .standing, time: 0, unhinged: true)
        precondition(!horns.isHidden && mug.isHidden)
        rig.update(face: .grooving, pose: .standing, time: 0.6, musicPlaying: true)
        precondition(!headphones.isHidden && horns.isHidden)
        rig.update(face: .sleepy, pose: .sleeping, time: 1.5)
        precondition(!bed.isHidden && headphones.isHidden)
        print("PASS articulated coffee mug and elbow motion, alternating footsteps, Reduce Motion, naps and costumes.")
    }

    @MainActor
    private static func writeMotionFrames() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw CocoaError(.featureUnsupported) }
        let rig = KidrahRig()
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = rig.scene
        renderer.pointOfView = rig.camera
        rig.scene.background.contents = NSColor(srgbRed: 0.13, green: 0.17, blue: 0.23, alpha: 1)
        let folder = URL(fileURLWithPath: ".build/kidrah-motion-frames", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clips: [(KidrahFace, KidrahPose, Int)] = [(.sipping, .sitting, 76), (.grooving, .standing, 48), (.hugging, .standing, 36)]
        var frame = 0
        for (face, pose, length) in clips {
            for i in 0..<length {
                let elapsed = Double(i) / 24
                rig.update(face: face, pose: pose, time: elapsed,
                           musicPlaying: face == .grooving, groove: face == .grooving ? 0.45 : 0)
                let image = renderer.snapshot(atTime: Double(frame) / 24,
                                              with: CGSize(width: 384, height: 384), antialiasingMode: .multisampling4X)
                guard let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data),
                      let png = bitmap.representation(using: .png, properties: [:]) else {
                    throw CocoaError(.coderInvalidValue)
                }
                try png.write(to: folder.appending(path: String(format: "frame-%03d.png", frame)))
                frame += 1
            }
        }
        print("Rendered \(frame) frames from the live 3D rig.")
    }

    @MainActor
    private static func writeAvatarPreview() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw CocoaError(.featureUnsupported) }
        let rig = KidrahRig()
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = rig.scene
        renderer.pointOfView = rig.camera
        let looks: [(String, KidrahFace, KidrahPose, Double, Bool)] = [
            ("Idle", .ready, .standing, 0.8, false), ("Walking", .ready, .walking, 0.10, false),
            ("Holding the mug", .sipping, .sitting, 0.1, false), ("Taking a sip", .sipping, .sitting, 1.1, false),
            ("Dancing", .grooving, .standing, 0.26, false), ("Nap", .sleepy, .sleeping, 1.7, false),
            ("Bubbles", .bubbles, .standing, 0.65, false), ("Flower", .bashful, .standing, 0.4, false),
            ("Boop", .wink, .standing, 0.67, false), ("Hug", .hugging, .standing, 1.2, false),
            ("Thinking", .thinking, .standing, 0.7, false), ("Unhinged", .ready, .standing, 0.7, true),
        ]
        let frames = looks.map { label, face, pose, time, devil in
            rig.update(face: face, pose: pose, time: time, musicPlaying: face == .grooving, groove: 0.5, unhinged: devil)
            return (label, renderer.snapshot(atTime: time, with: CGSize(width: 284, height: 300), antialiasingMode: .multisampling4X))
        }
        let gallery = LazyVGrid(columns: Array(repeating: GridItem(.fixed(142), spacing: 8), count: 4), spacing: 10) {
            ForEach(Array(frames.enumerated()), id: \.offset) { _, frame in
                VStack(spacing: 4) {
                    Image(nsImage: frame.1).resizable().frame(width: 142, height: 150)
                    Text(frame.0).font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                }
            }
        }
        .padding(12)
        .background(Color(red: 0.13, green: 0.17, blue: 0.23))
        let galleryRenderer = ImageRenderer(content: gallery)
        galleryRenderer.scale = 2
        guard let image = galleryRenderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CocoaError(.coderInvalidValue)
        }
        try png.write(to: URL(fileURLWithPath: ".build/companion-preview.png"))
        print("Rendered twelve poses from the live 3D rig.")
    }
}
