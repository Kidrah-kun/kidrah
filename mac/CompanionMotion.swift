import AppKit
import ApplicationServices
import SwiftUI

@MainActor
final class CompanionMotion: ObservableObject {
    @Published private(set) var pose: KidrahPose = .standing
    @Published private(set) var gaze = CGPoint.zero
    @Published private(set) var ambientFace: KidrahFace = .ready
    @Published private(set) var preview: KidrahFace?
    @Published private(set) var walkingDirection: CGFloat = 0
    @Published var followsWindows = UserDefaults.standard.object(forKey: "kidrahFollowsWindows") as? Bool ?? true {
        didSet { UserDefaults.standard.set(followsWindows, forKey: "kidrahFollowsWindows") }
    }
    private(set) var frame = CGRect.zero

    private var heldAt: CGPoint?
    var isCarrying: Bool { heldAt != nil }
    private var perch: (id: Int, pid: pid_t)?
    private var activeApp = ""
    private var lastInteraction = Date.now
    private var noticedUntil = Date.distantPast
    private var playUntil = Date.distantPast
    private var previewUntil = Date.distantPast
    private var isNear = false
    private var settledPose: KidrahPose = .standing
    private var visibleContext: WindowContext?
    private var nextContextCheck = Date.distantPast
    private var needsSpaceArrival = false
    private var tabDirection: Int?
    private var chromeTitleFollowAt: Date?
    private var lastFollow = Date.distantPast
    private var walk: (path: DesktopWalk, began: Date, arrival: DesktopPlacement, pid: pid_t)?

    private struct WindowContext: Equatable {
        let pid: pid_t
        let id: Int?
        let title: String?
        let bounds: CGRect?
    }

    func restore() {
        guard frame.isEmpty, NSScreen.main != nil else { return }
        if let saved = UserDefaults.standard.array(forKey: "kidrahCharacterOrigin") as? [Double], saved.count == 2 {
            let proposed = CGRect(origin: CGPoint(x: saved[0], y: saved[1]), size: DesktopPlacement.characterSize)
            if let display = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: proposed.midX, y: proposed.midY)) }) {
                settle(proposed, on: display)
                return
            }
        }
        resetPosition()
    }

    func resetPosition() {
        walk = nil
        walkingDirection = 0
        guard let screen = NSScreen.main else { return }
        let visible = screen.visibleFrame
        let size = DesktopPlacement.characterSize
        let proposed = CGRect(x: visible.maxX - size.width - 16, y: visible.minY + 4,
                              width: size.width, height: size.height)
        settle(proposed, on: screen)
    }

    func carry(at pointer: CGPoint, grabbedAt offset: CGPoint) {
        if heldAt == nil {
            walk = nil
            walkingDirection = 0
            preview = nil
            heldAt = offset
            perch = nil
            pose = .carried
        }
        guard let heldAt, let display = screen(at: pointer) else { return }
        var next = frame
        next.origin = CGPoint(x: pointer.x - heldAt.x, y: pointer.y - heldAt.y)
        frame = DesktopPlacement.clamp(next, to: display.visibleFrame)
        lastInteraction = .now
        refreshFace(app: activeApp)
    }

    func release(at pointer: CGPoint) {
        guard heldAt != nil else { return }
        heldAt = nil
        if let display = screen(at: pointer) { settle(frame, on: display) }
    }

    func play() {
        preview = nil
        lastInteraction = .now
        playUntil = .now.addingTimeInterval(3.2)
        refreshFace(app: activeApp)
    }

    func preview(_ face: KidrahFace) {
        playUntil = .distantPast
        lastInteraction = .now
        preview = face
        previewUntil = .now.addingTimeInterval(face == .sleepy ? 12 : face == .wink ? 2.5 : 8)
        refreshFace(app: activeApp)
    }

    func desktopSpaceChanged() {
        needsSpaceArrival = true
        nextContextCheck = .now
    }

    func chromeTabChanged(direction: Int) {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.google.Chrome",
              Date.now.timeIntervalSince(lastFollow) >= 0.8 else { return }
        tabDirection = direction
        chromeTitleFollowAt = nil
        nextContextCheck = .now
    }

    func comeHere(near point: CGPoint) {
        guard !frame.isEmpty, !isCarrying, let display = screen(at: point) else { return }
        let size = frame.size
        let proposed = CGRect(x: point.x - size.width * 0.5, y: point.y - size.height - 15,
                              width: size.width, height: size.height)
        let arrival = DesktopPlacement.drop(proposed, on: display.visibleFrame, ledges: [])
        let sameDisplay = display.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
        let path = DesktopWalk(destination: arrival.frame, display: display.visibleFrame,
                               entersFromLeft: frame.midX <= arrival.frame.midX, fromDisplayEdge: !sameDisplay,
                               currentFrame: sameDisplay ? frame : nil)
        beginWalk(path, arrival: arrival, pid: 0, at: .now)
    }

    func tick(pointer: CGPoint, lively: Bool) {
        let now = Date.now
        if now >= nextContextCheck {
            nextContextCheck = now.addingTimeInterval(0.20)
            updateWindowContext(now: now)
        }
        if let walk {
            let elapsed = now.timeIntervalSince(walk.began)
            frame = walk.path.frame(after: elapsed)
            if elapsed < walk.path.duration { return }
            self.walk = nil
            walkingDirection = 0
            settledPose = walk.arrival.pose
            if let ledge = walk.arrival.ledge { perch = (ledge, walk.pid) }
            noticedUntil = now.addingTimeInterval(1.25)
            playUntil = now.addingTimeInterval(0.5)
        }
        if preview != nil && now >= previewUntil { preview = nil }
        let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        if app != activeApp, !app.isEmpty, app != Bundle.main.bundleIdentifier {
            if !activeApp.isEmpty { noticedUntil = now.addingTimeInterval(1.8) }
            activeApp = app
            lastInteraction = now
        }

        let delta = CGPoint(x: pointer.x - frame.midX, y: pointer.y - frame.midY)
        let nearby = abs(delta.x) < 145 && abs(delta.y) < 125
        if nearby {
            if !isNear {
                noticedUntil = now.addingTimeInterval(1.5)
                if ambientFace == .sleepy { playUntil = now.addingTimeInterval(1.3) }
            }
            lastInteraction = now
        }
        isNear = nearby
        if lively { lastInteraction = now }
        let aim = nearby ? CGPoint(x: max(-1, min(1, delta.x / 118)), y: max(-1, min(1, delta.y / 95))) : .zero
        if abs(gaze.x - aim.x) > 0.04 || abs(gaze.y - aim.y) > 0.04 { gaze = aim }
        maintainPerch()
        refreshFace(app: activeApp)
    }

    private func updateWindowContext(now: Date) {
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        let ledge = DesktopPlacement.ledges(for: app.processIdentifier).first
        let browsers = ["com.google.Chrome", "com.apple.Safari", "org.mozilla.firefox", "com.brave.Browser", "com.microsoft.edgemac"]
        var title: String?
        if ledge != nil, browsers.contains(app.bundleIdentifier ?? "") {
            title = ledge?.title
            if title == nil, AXIsProcessTrusted() {
                let root = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(root, 0.12)
                var window: CFTypeRef?
                if AXUIElementCopyAttributeValue(root, kAXFocusedWindowAttribute as CFString, &window) == .success,
                   let window, CFGetTypeID(window) == AXUIElementGetTypeID() {
                    var value: CFTypeRef?
                    _ = AXUIElementCopyAttributeValue(unsafeDowncast(window, to: AXUIElement.self),
                                                      kAXTitleAttribute as CFString, &value)
                    title = value as? String
                }
            }
        }
        let next = WindowContext(pid: app.processIdentifier, id: ledge?.id, title: title, bounds: ledge?.frame)
        let previous = visibleContext
        visibleContext = next
        let changedSpace = needsSpaceArrival
        needsSpaceArrival = false
        var tab = tabDirection
        tabDirection = nil
        let switchedWindow = previous?.pid != next.pid ||
            (previous?.id != nil && next.id != nil && previous?.id != next.id)
        let changedTitle = previous?.title != nil && next.title != nil && previous?.title != next.title
        let isChrome = app.bundleIdentifier == "com.google.Chrome"
        if switchedWindow || changedSpace || !isChrome {
            chromeTitleFollowAt = nil
        } else if changedTitle, tab == nil {
            chromeTitleFollowAt = now.addingTimeInterval(0.75)
        }
        if let readyAt = chromeTitleFollowAt, now >= readyAt {
            tab = 0
            chromeTitleFollowAt = nil
        }
        guard let previous, followsWindows, !isCarrying, !frame.isEmpty,
              tab != nil || changedSpace || switchedWindow || (changedTitle && !isChrome) else { return }
        let oldScreen = screen(at: CGPoint(x: frame.midX, y: frame.midY))
        let nextScreen = next.bounds.flatMap { bounds in screen(at: CGPoint(x: bounds.midX, y: bounds.midY)) } ?? oldScreen
        guard let nextScreen else { return }
        let visible = nextScreen.visibleFrame
        let changedDisplay = oldScreen?.frame != nextScreen.frame
        let positioned = walk?.path.destination ?? frame
        var target = DesktopPlacement.clamp(positioned, to: visible)
        if let bounds = next.bounds, perch != nil {
            target.origin.x = min(max(bounds.minX + 8, target.minX), bounds.maxX - target.width - 8)
            target.origin.y = bounds.maxY - DesktopPlacement.ledgeInset
        }
        let arrival = DesktopPlacement.drop(target, on: visible, ledges: ledge.map { [$0] } ?? [])
        let oldX = previous.bounds?.midX ?? positioned.midX
        let newX = next.bounds?.midX ?? arrival.frame.midX
        let fromLeft = if let tab, tab != 0 { tab > 0 }
            else { abs(oldX - newX) > 18 ? oldX < newX : arrival.frame.midX > visible.midX }
        let path = DesktopWalk(destination: arrival.frame, display: visible, entersFromLeft: fromLeft,
                               fromDisplayEdge: changedDisplay || changedSpace)
        lastFollow = now
        beginWalk(path, arrival: arrival, pid: next.pid, at: now)
    }

    private func beginWalk(_ path: DesktopWalk, arrival: DesktopPlacement, pid: pid_t, at now: Date) {
        perch = nil
        lastInteraction = now
        preview = nil
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            frame = arrival.frame
            settledPose = arrival.pose
            pose = arrival.pose
            if let ledge = arrival.ledge { perch = (ledge, pid) }
            walk = nil
            walkingDirection = 0
            return
        }
        walk = (path, now, arrival, pid)
        frame = path.start
        pose = .walking
        walkingDirection = path.direction
        gaze = CGPoint(x: path.direction, y: 0)
    }

    private func settle(_ proposed: CGRect, on display: NSScreen) {
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let placement = DesktopPlacement.drop(proposed, on: display.visibleFrame, ledges: DesktopPlacement.ledges(for: pid))
        frame = placement.frame
        settledPose = placement.pose
        pose = settledPose
        if let id = placement.ledge, let pid {
            perch = (id, pid)
        } else {
            perch = nil
        }
        lastInteraction = .now
        UserDefaults.standard.set([Double(frame.minX), Double(frame.minY)], forKey: "kidrahCharacterOrigin")
        refreshFace(app: activeApp)
    }

    private func maintainPerch() {
        guard heldAt == nil, let perch else { return }
        guard let edge = DesktopPlacement.ledges(for: perch.pid).first(where: { $0.id == perch.id }),
              let display = screen(at: CGPoint(x: edge.frame.midX, y: edge.frame.midY)) else {
            self.perch = nil
            settledPose = .standing
            return
        }
        let x = max(edge.frame.minX + 24, min(frame.midX, edge.frame.maxX - 24))
        let proposal = CGRect(x: x - frame.width / 2, y: edge.frame.maxY - DesktopPlacement.ledgeInset,
                              width: frame.width, height: frame.height)
        let next = DesktopPlacement.drop(proposal, on: display.visibleFrame, ledges: [edge])
        frame = next.frame
        settledPose = next.pose
        if next.ledge == nil { self.perch = nil }
    }

    private func refreshFace(app: String) {
        let next: KidrahFace
        if heldAt != nil || Date.now < playUntil {
            next = .delighted
        } else if Date.now.timeIntervalSince(lastInteraction) >= 45 {
            next = .sleepy
        } else if Date.now < noticedUntil {
            next = .listening
        } else if ["code", "xcode", "terminal", "iterm", "cursor", "codex", "antigravity", "todesktop"]
            .contains(where: app.localizedCaseInsensitiveContains) {
            next = .coding
        } else {
            next = .ready
        }
        if ambientFace != next { ambientFace = next }
        let nextPose: KidrahPose = heldAt != nil ? .carried : next == .sleepy && settledPose != .perching ? .sleeping : settledPose
        if pose != nextPose { pose = nextPose }
    }

    private func screen(at point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
    }
}
