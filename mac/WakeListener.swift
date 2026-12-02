import AVFoundation
import AppKit
import Speech
import OSLog

private let wakeLog = Logger(subsystem: "dev.kidrah.local", category: "WakeListening")

func wakeCommand(in transcript: String) -> String? {
    let pattern = #"(?i)^\s*(?:(?:um+|uh+|erm)[\s,]+)?(?:(?:hey|hi|हे)[\s,]+)?(?:kid\s*rah?|किडराह?|k|kay|के|केय)\b[\s,.:!?।-]*"#
    guard let wake = transcript.range(of: pattern, options: .regularExpression) else { return nil }
    return String(transcript[wake.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
}

func transcribeWake(_ wave: Data, with offline: OfflineSpeech, needsWakeName: Bool) throws -> OfflineSpeech.Transcript {
    let primary = try offline.transcribe(wave)
    // With little speech to work from, verify a missed single-syllable wake with the full model window.
    if needsWakeName, wave.count < 44 + 32_000 * 3 / 2, wakeCommand(in: primary.text) == nil,
       let retry = try? offline.transcribe(wave, fullContext: true), wakeCommand(in: retry.text) != nil {
        return retry
    }
    return primary
}

enum WakeLanguage: String, CaseIterable, Identifiable {
    case automatic = "Auto"
    case english = "English"
    case hindi = "Hindi"
    case hinglish = "Hinglish"

    var id: String { rawValue }
    var locales: [String] {
        switch self {
        case .automatic: []
        case .english: ["en-IN", "en-US", "en-GB"]
        case .hindi: ["hi-IN"]
        case .hinglish: ["hi-IN", "en-IN", "en-US"]
        }
    }
}

@MainActor
final class WakeListener: ObservableObject {
    private static let launchPreference = "kidrahRestoreWakeListening"
    @Published private(set) var enabled = false
    @Published private(set) var status: String?
    @Published private(set) var needsMicrophonePermission = false
    var onWake: ((String, Bool, String?) -> Void)?
    var onInterrupt: (() -> Void)?
    @Published private(set) var interrupting = false
    @Published private(set) var language = UserDefaults.standard.string(forKey: "wakeLanguageV2")
        .flatMap(WakeLanguage.init(rawValue:)) ?? .automatic

    func selectLanguage(_ option: WakeLanguage) {
        guard language != option, !starting else { return }
        language = option
        UserDefaults.standard.set(option.rawValue, forKey: "wakeLanguageV2")
        if enabled {
            stop()
            beginListening(requestPermission: true)
        }
    }


    private let engine = AVAudioEngine()
    private lazy var interruptionEngine = AVAudioEngine()
    private let offline = OfflineSpeech(workspace: KidrahWorkspace.root)
    private var recognizer: SFSpeechRecognizer?
    private var recognition: SFSpeechRecognitionTask?
    private var settle: Task<Void, Never>?
    private var restart: Task<Void, Never>?
    private var listeningID: UUID?
    private weak var tappedEngine: AVAudioEngine?
    private var starting = false
    private var pausedForReply = false
    private var awaitingFollowUp = false
    private var followUpUntil: ContinuousClock.Instant?
    private var latest = ""
    private var consecutiveFailures = 0
    private var listeningSince = ContinuousClock.now

    func toggle() {
        if enabled {
            UserDefaults.standard.set(false, forKey: Self.launchPreference)
            stop()
        } else {
            UserDefaults.standard.set(true, forKey: Self.launchPreference)
            beginListening(requestPermission: true)
        }
    }

    func restoreListening() {
        guard UserDefaults.standard.object(forKey: Self.launchPreference) as? Bool ?? true else { return }
        let microphone = AVCaptureDevice.authorizationStatus(for: .audio)
        let needsSystemPrompt = microphone == .notDetermined ||
            (microphone == .authorized && language != .automatic && SFSpeechRecognizer.authorizationStatus() == .notDetermined)
        beginListening(requestPermission: needsSystemPrompt)
    }

    func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    private func beginListening(requestPermission: Bool) {
        guard !enabled, !starting else { return }
        starting = true
        Task {
            defer { starting = false }
            await enable(requestPermission: requestPermission)
        }
    }

    func expectFollowUp() {
        guard enabled else { return }
        awaitingFollowUp = true
        if !pausedForReply { armFollowUp() }
    }

    func listenNow() {
        awaitingFollowUp = true
        if pausedForReply { onInterrupt?() }
        if enabled {
            armFollowUp()
            if !pausedForReply && !interrupting {
                restart?.cancel()
                startListening()
            }
        } else {
            UserDefaults.standard.set(true, forKey: Self.launchPreference)
            beginListening(requestPermission: true)
        }
    }

    private func armFollowUp() {
        guard awaitingFollowUp else { return }
        followUpUntil = ContinuousClock.now.advanced(by: .seconds(8))
    }

    func setPausedForReply(_ paused: Bool) {
        guard pausedForReply != paused else { return }
        pausedForReply = paused
        guard enabled else { return }
        restart?.cancel()
        if paused {
            if interrupting {
                onInterrupt?()
                return
            }
            clearAudio()
            if offline.ready, (try? listenForInterruption()) != nil {
                status = "Listening for an interruption"
            } else {
                clearAudio()
                status = "Listening paused while Kidrah speaks"
            }
        } else {
            guard !interrupting else { return }
            clearAudio()
            armFollowUp()
            scheduleRestart()
        }
    }

    private func enable(requestPermission: Bool) async {
        needsMicrophonePermission = false
        guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") is String else {
            status = "Open Kidrah.app to enable voice."
            return
        }
        if language == .automatic && !offline.ready {
            status = "Auto needs the local speech model. Run npm run speech:install, or choose a language."
            return
        }
        if requestPermission { status = "Requesting microphone access…" }
        let authorized = requestPermission ? await AVCaptureDevice.requestAccess(for: .audio)
            : AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        guard authorized else {
            needsMicrophonePermission = true
            status = "In System Settings → Privacy & Security → Microphone, turn on Kidrah. Then click the mic button to retry."
            return
        }
        if language != .automatic {
            if requestPermission {
                _ = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
                    SFSpeechRecognizer.requestAuthorization { @Sendable authorization in
                        continuation.resume(returning: authorization)
                    }
                }
            }
            guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
                status = "Allow speech recognition in Privacy & Security."
                return
            }
            recognizer = language.locales.lazy.compactMap { SFSpeechRecognizer(locale: Locale(identifier: $0)) }
                .first { $0.supportsOnDeviceRecognition && $0.isAvailable }
            guard recognizer != nil else {
                status = "On-device speech for this language is unavailable. Try a different language or type below."
                return
            }
        }
        enabled = true
        wakeLog.notice("Microphone permission verified; starting wake listening.")
        if language == .automatic {
            Task.detached(priority: .userInitiated) { [offline] in offline.prepare() }
        }
        consecutiveFailures = 0
        if !pausedForReply { armFollowUp() }
        if pausedForReply {
            status = "Listening paused while Kidrah speaks"
        } else {
            startListening()
        }
    }

    private func startListening() {
        do {
            try listen()
            status = "Listening on-device for “K” · \(language.rawValue)"
        } catch {
            wakeLog.error("Wake audio engine could not start: \(error.localizedDescription, privacy: .public)")
            stop()
            status = "Microphone unavailable. Click Listen now to retry."
        }
    }

    private func listen() throws {
        clearAudio()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw CocoaError(.featureUnsupported)
        }
        let id = UUID()
        listeningID = id
        listeningSince = .now
        if language == .automatic {
            let audio = UtteranceAudioSink(rate: format.sampleRate) { [weak self] wave in
                Task { @MainActor in await self?.transcribe(wave, id: id) }
            }
            try startTap(engine, format: format, receive: audio.append)
            return
        }
        guard let recognizer, recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            throw CocoaError(.featureUnsupported)
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.contextualStrings = ["K", "Kay", "Hey K", "Kidrah", "के", "हे के"]
        request.taskHint = .dictation

        let audio = SpeechAudioSink(request: request)
        try startTap(engine, format: format, receive: audio.append)
        recognition = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
            let transcript = result?.bestTranscription.formattedString
            let failed = error != nil
            let ended = result?.isFinal == true || failed
            Task { @MainActor in
                self?.receive(transcript, ended: ended, failed: failed, id: id)
            }
        }
    }

    private func listenForInterruption() throws {
        let input = interruptionEngine.inputNode
        if !input.isVoiceProcessingEnabled { try input.setVoiceProcessingEnabled(true) }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CocoaError(.featureUnsupported) }
        let id = UUID()
        listeningID = id
        let audio = UtteranceAudioSink(rate: format.sampleRate, onSpeech: { [weak self] in
            Task { @MainActor in self?.beginInterruption(id: id) }
        }) { [weak self] wave in
            Task { @MainActor in await self?.transcribe(wave, id: id) }
        }
        try startTap(interruptionEngine, format: format, receive: audio.append)
    }

    private func beginInterruption(id: UUID) {
        guard enabled, pausedForReply, listeningID == id else { return }
        interrupting = true
        status = "Listening to you…"
        onInterrupt?()
    }

    func interruptManually() {
        onInterrupt?()
        expectFollowUp()
    }

    private func startTap(_ audioEngine: AVAudioEngine, format: AVAudioFormat,
                          receive: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        audioEngine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in receive(buffer) }
        tappedEngine = audioEngine
        audioEngine.prepare()
        try audioEngine.start()
    }

    private func transcribe(_ wave: Data, id: UUID) async {
        guard enabled, !pausedForReply, id == listeningID else { return }
        let inFollowUp = interrupting || followUpUntil.map { ContinuousClock.now < $0 } == true
        status = "Recognizing speech on-device…"
        wakeLog.info("Utterance captured for offline recognition.")
        let capturedAt = ContinuousClock.now
        let result = await Task.detached(priority: .userInitiated) { [offline] in
            try? transcribeWake(wave, with: offline, needsWakeName: !inFollowUp)
        }.value
        guard enabled, !pausedForReply, id == listeningID else { return }
        let milliseconds = capturedAt.duration(to: .now).components
        let totalMilliseconds = milliseconds.seconds * 1_000 + milliseconds.attoseconds / 1_000_000_000_000_000
        wakeLog.info("Offline recognition took \(totalMilliseconds, privacy: .public) ms.")
        let wasInterrupted = interrupting
        interrupting = false
        if let result {
            consecutiveFailures = 0
            if wasInterrupted && ["stop", "stop talking", "shush", "chup", "चुप"].contains(
                result.text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))) {
                latest = ""
                complete(capturedInFollowUp: false)
                return
            }
            latest = result.text
            if result.text.isEmpty { wakeLog.info("Offline recognition returned no words.") }
            complete(detectedLanguage: result.language, capturedInFollowUp: inFollowUp)
        } else {
            wakeLog.error("Offline recognition failed.")
            consecutiveFailures += 1
            if consecutiveFailures >= 3 {
                stop()
                status = "Auto speech stopped. Check the local model or select a speech language."
            } else {
                complete()
            }
        }
    }

    private func receive(_ transcript: String?, ended: Bool, failed: Bool, id: UUID) {
        guard enabled, id == listeningID else { return }
        if let transcript, latest != transcript {
            latest = transcript
            consecutiveFailures = 0
            settle?.cancel()
            settle = Task {
                try? await Task.sleep(for: .milliseconds(1250))
                guard !Task.isCancelled, id == listeningID else { return }
                complete()
            }
        }
        if ended {
            if failed && latest.isEmpty && listeningSince.duration(to: .now) < .seconds(2) {
                consecutiveFailures += 1
                if consecutiveFailures >= 3 {
                    stop()
                    status = "Speech recognition paused. Use the microphone button to retry."
                    return
                }
            } else {
                consecutiveFailures = 0
            }
            complete()
        }
    }

    private func complete(detectedLanguage: String? = nil, capturedInFollowUp: Bool? = nil) {
        let transcript = latest.trimmingCharacters(in: .whitespacesAndNewlines)
        let inFollowUp = capturedInFollowUp ?? (followUpUntil.map { ContinuousClock.now < $0 } ?? false)
        let calledByName = wakeCommand(in: transcript)
        let command = calledByName ?? (inFollowUp && !transcript.isEmpty ? transcript : nil)
        clearAudio()
        if let command {
            if calledByName != nil { wakeLog.notice("Wake name accepted.") }
            else { wakeLog.notice("Follow-up accepted.") }
            awaitingFollowUp = false
            followUpUntil = nil
            onWake?(command, calledByName != nil, detectedLanguage ?? (language == .hindi ? "hi" : nil))
        } else if !inFollowUp {
            if !transcript.isEmpty { wakeLog.info("Speech detected without a recognized wake name.") }
            awaitingFollowUp = false
            followUpUntil = nil
        }
        if !pausedForReply { scheduleRestart() }
    }

    private func scheduleRestart() {
        restart?.cancel()
        restart = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, enabled, !pausedForReply else { return }
            startListening()
        }
    }

    private func stop() {
        enabled = false
        interrupting = false
        needsMicrophonePermission = false
        awaitingFollowUp = false
        followUpUntil = nil
        restart?.cancel()
        clearAudio()
        status = nil
    }

    private func clearAudio() {
        listeningID = nil
        latest = ""
        settle?.cancel()
        recognition?.cancel()
        recognition = nil
        if let tappedEngine {
            tappedEngine.inputNode.removeTap(onBus: 0)
            tappedEngine.stop()
            self.tappedEngine = nil
        }
    }
}


// AVAudioEngine serializes buffer callbacks for this tap.
private final class SpeechAudioSink: @unchecked Sendable {
    private let request: SFSpeechAudioBufferRecognitionRequest
    init(request: SFSpeechAudioBufferRecognitionRequest) { self.request = request }
    func append(_ buffer: AVAudioPCMBuffer) { request.append(buffer) }
}
