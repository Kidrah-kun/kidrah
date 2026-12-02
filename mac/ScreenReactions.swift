import AppKit
import CoreImage
import ScreenCaptureKit
import Vision

enum ScreenCue: Equatable {
    case success, problem

    static func detect(lines: [String]) -> ScreenCue? {
        let problems = ["something went wrong", "could not connect", "connection failed", "page not found",
                        "validation failed", "failed to load", "access denied", "an error occurred"]
        let successes = ["submitted successfully", "completed successfully", "upload complete",
                         "installation complete", "changes saved successfully", "payment successful"]
        let normalized = lines.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
        if normalized.contains(where: { line in problems.contains(where: line.contains) }) { return .problem }
        if normalized.contains(where: { line in successes.contains(where: line.contains) }) { return .success }
        return nil
    }

    static func recognize(in image: CGImage) throws -> ScreenCue? {
        detect(lines: try lines(in: image))
    }

    static func lines(in image: CGImage) throws -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        return request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
    }
}

struct SharedWindowFrame: Sendable {
    let jpeg: Data
    let text: String
}

@MainActor
final class ScreenReactions: NSObject, ObservableObject, SCContentSharingPickerObserver {
    @Published private(set) var enabled = false
    @Published private(set) var choosingWindow = false
    @Published private(set) var cue: ScreenCue?
    @Published private(set) var status: String?
    private let picker = SCContentSharingPicker.shared
    private var stream: SCStream?
    private var output: ScreenReactionOutput?
    private(set) var sessionID: UUID?
    private(set) var ownerPID: pid_t?
    private(set) var windowTitle: String?
    private(set) var windowFrame: SharedWindowFrame?

    func toggle() {
        guard !choosingWindow else { return }
        if enabled {
            stop()
            return
        }

        var configuration = SCContentSharingPickerConfiguration()
        configuration.allowedPickerModes = [.singleWindow, .singleDisplay]
        configuration.allowsChangingSelectedContent = false
        if let bundleID = Bundle.main.bundleIdentifier {
            configuration.excludedBundleIDs = [bundleID]
        }
        status = nil
        choosingWindow = true
        picker.defaultConfiguration = configuration
        picker.add(self)
        picker.isActive = true
        picker.present()
    }

    private func start(with filter: SCContentFilter) async {
        guard choosingWindow, sessionID == nil else { return }
        let id = UUID()
        sessionID = id
        if #available(macOS 15.2, *), let window = filter.includedWindows.first {
            ownerPID = window.owningApplication?.processID
            windowTitle = window.title
        }
        let config = SCStreamConfiguration()
        let size = filter.contentRect.size
        let scale = min(1, 1600 / max(1, size.width, size.height))
        config.width = max(2, Int(size.width * scale) / 2 * 2)
        config.height = max(2, Int(size.height * scale) / 2 * 2)
        config.minimumFrameInterval = CMTime(seconds: 3, preferredTimescale: 60)
        config.queueDepth = 3
        config.showsCursor = false
        config.capturesAudio = false
        config.captureMicrophone = false
        let output = ScreenReactionOutput(onFrame: { [weak self] frame, cue in
            guard let self, sessionID == id else { return }
            windowFrame = frame
            self.cue = cue
        }, onStop: { [weak self] in
            guard let self, sessionID == id else { return }
            stop(message: "Window sharing ended. Choose a window to resume screen reactions.")
        })
        let stream = SCStream(filter: filter, configuration: config, delegate: output)
        self.stream = stream
        self.output = output
        do {
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
            try await stream.startCapture()
            guard sessionID == id else { return }
            choosingWindow = false
            enabled = true
        } catch {
            guard sessionID == id else { return }
            stop(message: "Kidrah couldn’t start sharing that window. Choose a window to try again.")
        }
    }

    private func stop(message: String? = nil) {
        let previous = stream
        sessionID = nil
        windowFrame = nil
        ownerPID = nil
        windowTitle = nil
        stream = nil
        output = nil
        enabled = false
        choosingWindow = false
        cue = nil
        status = message
        picker.remove(self)
        picker.isActive = false
        if let previous { Task { try? await previous.stopCapture() } }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        guard stream == nil else { return }
        let selection = WindowSelection(filter: filter)
        Task { @MainActor [weak self] in await self?.start(with: selection.filter) }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        guard stream == nil else { return }
        Task { @MainActor [weak self] in
            guard let self, choosingWindow, sessionID == nil else { return }
            stop()
        }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        Task { @MainActor [weak self] in
            guard let self, choosingWindow, sessionID == nil else { return }
            stop(message: "macOS couldn’t open the window picker. Try again when ready.")
        }
    }
}

// The picker supplies a snapshot of the selection. Kidrah only reads this filter.
private struct WindowSelection: @unchecked Sendable {
    let filter: SCContentFilter
}

private final class ScreenReactionOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "dev.kidrah.screen-reactions", qos: .utility)
    private let context = CIContext()
    private let onFrame: @MainActor @Sendable (SharedWindowFrame, ScreenCue?) -> Void
    private let onStop: @MainActor @Sendable () -> Void
    private var lastRead = -Double.infinity

    init(onFrame: @escaping @MainActor @Sendable (SharedWindowFrame, ScreenCue?) -> Void, onStop: @escaping @MainActor @Sendable () -> Void) {
        self.onFrame = onFrame
        self.onStop = onStop
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        let now = ProcessInfo.processInfo.systemUptime
        guard type == .screen, sample.isValid, now - lastRead >= 2.8 else { return }
        lastRead = now
        guard let pixels = sample.imageBuffer else { return }
        let image = CIImage(cvPixelBuffer: pixels)
        guard let cgImage = context.createCGImage(image, from: image.extent),
              let jpeg = NSBitmapImageRep(cgImage: cgImage).representation(using: .jpeg, properties: [.compressionFactor: 0.72]) else { return }
        let lines = (try? ScreenCue.lines(in: cgImage)) ?? []
        let frame = SharedWindowFrame(jpeg: jpeg, text: String(lines.joined(separator: "\n").prefix(6000)))
        let cue = ScreenCue.detect(lines: lines)
        Task { @MainActor [onFrame] in onFrame(frame, cue) }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Task { @MainActor [onStop] in onStop() }
    }
}
