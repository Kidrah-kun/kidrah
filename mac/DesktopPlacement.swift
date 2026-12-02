import AppKit

enum KidrahPose: String {
    case standing, sitting, perching, carried, sleeping, walking
}

struct DesktopPlacement {
    struct Ledge {
        let id: Int
        let frame: CGRect
        var title: String? = nil
    }

    static let characterSize = CGSize(width: 142, height: 150)
    static let ledgeInset: CGFloat = 36
    static let bottomInset: CGFloat = 4

    let frame: CGRect
    let pose: KidrahPose
    var ledge: Int? = nil

    static func clamp(_ frame: CGRect, to screen: CGRect) -> CGRect {
        let x = min(max(screen.minX, frame.minX), max(screen.minX, screen.maxX - frame.width))
        let y = min(max(screen.minY, frame.minY), max(screen.minY, screen.maxY - frame.height))
        return CGRect(origin: CGPoint(x: x, y: y), size: frame.size)
    }

    static func drop(_ proposed: CGRect, on screen: CGRect, ledges: [Ledge]) -> DesktopPlacement {
        let frame = clamp(proposed, to: screen)
        if frame.minY - screen.minY < 24 {
            let seated = CGRect(x: frame.minX, y: screen.minY + bottomInset, width: frame.width, height: frame.height)
            return DesktopPlacement(frame: clamp(seated, to: screen), pose: .sitting)
        }

        let nearby = ledges.filter {
            frame.midX >= $0.frame.minX + 24 && frame.midX <= $0.frame.maxX - 24 &&
            abs(frame.minY + ledgeInset - $0.frame.maxY) < 29 &&
            $0.frame.maxY - ledgeInset + frame.height <= screen.maxY &&
            $0.frame.maxY - ledgeInset >= screen.minY
        }.min { abs(frame.minY + ledgeInset - $0.frame.maxY) < abs(frame.minY + ledgeInset - $1.frame.maxY) }
        if let nearby {
            var perch = frame
            perch.origin.y = nearby.frame.maxY - ledgeInset
            return DesktopPlacement(frame: perch, pose: .perching, ledge: nearby.id)
        }
        return DesktopPlacement(frame: frame, pose: .standing)
    }

    static func ledges(for pid: pid_t?) -> [Ledge] {
        guard let pid, let displayTop = NSScreen.screens.first?.frame.maxY,
              let visible = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                  as? [[String: Any]] else { return [] }
        return visible.compactMap { info in
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let id = (info[kCGWindowNumber as String] as? NSNumber)?.intValue,
                  let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dictionary as CFDictionary),
                  bounds.width > 180, bounds.height > 100 else { return nil }
            return Ledge(id: id, frame: CGRect(x: bounds.minX, y: displayTop - bounds.maxY,
                                              width: bounds.width, height: bounds.height),
                         title: info[kCGWindowName as String] as? String)
        }
    }
}

struct DesktopWalk {
    let start: CGRect
    let destination: CGRect
    let direction: CGFloat
    let duration: TimeInterval

    init(destination: CGRect, display: CGRect, entersFromLeft: Bool, fromDisplayEdge: Bool, currentFrame: CGRect? = nil) {
        self.destination = destination
        direction = entersFromLeft ? 1 : -1
        let x = if let currentFrame {
            currentFrame.minX
        } else if fromDisplayEdge {
            entersFromLeft ? display.minX - destination.width : display.maxX
        } else {
            destination.minX - direction * 145
        }
        start = CGRect(x: x, y: currentFrame?.minY ?? destination.minY, width: destination.width, height: destination.height)
        duration = min(2.0, max(0.55, hypot(x - destination.minX, start.minY - destination.minY) / 320))
    }

    func frame(after elapsed: TimeInterval) -> CGRect {
        let progress = min(1, max(0, elapsed / duration))
        let easing = sin(progress * .pi / 2)
        return start.offsetBy(dx: (destination.minX - start.minX) * easing,
                              dy: (destination.minY - start.minY) * easing)
    }
}
