import AVFoundation
import AppKit
import Combine
import OSLog

private let wakeLog = Logger(subsystem: "dev.kidrah.local", category: "WakeListening")

func wakeCommand(in transcript: String) -> String? {
    let pattern = #"(?i)^\s*(?:(?:um+|uh+|erm)[\s,]+)?(?:(?:hey|hi|hello|okay|ok)[\s,.]+)?(?:kid[ -]*rah?|k|kay)\b[\s,.:!?-]*"#
    guard let wake = transcript.range(of: pattern, options: .regularExpression) else { return nil }
    return String(transcript[wake.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
}

enum SpokenWake: Equatable {
    case name, command(String)

    static func match(_ transcript: String) -> Self? {
        // Transcribers render the spoken letter as “K” or “Kay”.
        var text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = text.first, let last = text.last,
           text.count > 1, (first == "“" && last == "”" || first == "\"" && last == "\"") {
            text = String(text.dropFirst().dropLast())
        }
        // Whisper can decorate a standalone name as a heading. Never strip markup from commands.
        if text.hasPrefix("=="), text.hasSuffix("=="), text.count >= 5 {
            let name = text.dropFirst(2).dropLast(2).trimmingCharacters(in: .whitespaces).lowercased()
            if name == "k" || name == "kay" { return .name }
        }
        let pattern = #"(?i)^\s*(?:k|kay)(?!-(?!(?:open|launch|play|pause|resume|scroll|break time|type|mute|unmute)\b)\w)(?=$|[\s,.:!?…–—-])[\s,.:!?…–—-]*"#
        guard let wake = text.range(of: pattern, options: .regularExpression) else { return nil }
        let command = text[wake.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        // Whisper sometimes joins the verb and app name. Keep dictation untouched.
        let request = command.replacingOccurrences(
            of: #"(?i)^(open|launch)(finder|calculator|textedit|preview|safari|chrome|notes|dictionary|terminal|calendar|mail|reminders)(?=[.!?]*$)"#,
            with: "$1 $2", options: .regularExpression)
        return request.isEmpty ? .name : .command(request)
    }
}

struct WakeTurn {
    private var expires: ContinuousClock.Instant?
    private var capture: UUID?

    mutating func arm(at now: ContinuousClock.Instant = .now) {
        expires = now.advanced(by: .seconds(3))
        capture = nil
    }

    mutating func begin(_ id: UUID, at now: ContinuousClock.Instant = .now) {
        guard capture == nil, expires.map({ now < $0 }) == true else { return }
        capture = id
        expires = nil
    }

    func includes(_ id: UUID) -> Bool { capture == id }
}

func spokenWakeCommand(in transcript: String) -> String? {
    guard case .command(let command) = SpokenWake.match(transcript) else { return nil }
    return command
}

func correctSpokenMusicVerb(_ command: String) -> String {
    // Restrict the correction to a recognized service suffix.
    let pattern = #"(?i)^(?:flay|plai)(?= .+\s+(?:on|in|from)\s+(?:spotify|apple music|youtube(?: music)?|kidrah music)[.!?]*$)"#
    return command.replacingOccurrences(of: pattern, with: "play", options: .regularExpression)
}

func isCompleteShortVoiceCommand(_ text: String) -> Bool {
    let command = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    if ["what time is it", "what day is it", "pause", "pause music", "resume", "unpause", "unpause music", "next track", "previous track", "mute", "unmute",
        "break time", "coffee break", "take a nap", "come here", "go to the top", "go to the bottom"].contains(command) {
        return true
    }
    return command.range(of: #"^(?:open|launch|switch to) (?:finder|calculator|textedit|text edit|dictionary|activity monitor|preview|quicktime player)$"#,
                         options: .regularExpression) != nil
}

enum MicrophoneActivity {
    case off, starting, waiting, checking, heard, armed, missed, paused, unavailable, standby, held

    var label: String {
        switch self {
        case .off: "Mic off"
        case .starting: "Starting mic"
        case .waiting: "Listening for K"
        case .checking: "Checking for K"
        case .heard: "Heard K"
        case .armed: "Heard K · speak now"
        case .missed: "K wasn’t heard"
        case .paused: "Mic paused"
        case .unavailable: "Mic unavailable"
        case .standby: "Hold ⌃⌥K to talk"
        case .held: "Listening · hold to talk"
        }
    }

    var capturesAudio: Bool {
        switch self {
        case .waiting, .checking, .heard, .armed, .missed, .held: true
        default: false
        }
    }
}

@MainActor
final class WakeListener: ObservableObject {
    private static let launchPreference = "kidrahRestoreWakeListening"
    @Published private(set) var enabled = false
    @Published private(set) var status: String?
    @Published private(set) var microphoneActivity: MicrophoneActivity = .off
    @Published private var recentReceipt: MicrophoneActivity?
    private var receiptTimer: Task<Void, Never>?
    private var turn = WakeTurn()
    var visibleMicrophoneActivity: MicrophoneActivity {
        if microphoneActivity == .standby, recentReceipt == .missed { return .missed }
        return microphoneActivity == .waiting ? recentReceipt ?? .waiting : microphoneActivity
    }
    var avatarIsListening: Bool {
        microphoneActivity == .heard || microphoneActivity == .held
    }

    @Published private(set) var needsMicrophonePermission = false
    var onWake: ((String, UUID) -> Void)?
    var previewOpening: ((String) -> String?)?
    var onEarlyOpen: ((String, UUID) -> Void)?
    @Published private(set) var lastHeard: String?
    @Published private(set) var speechEngineLabel = "On-device English"
    @Published private(set) var microphoneID = UserDefaults.standard.string(forKey: "kidrahMicrophoneID") ?? ""
    @Published private(set) var availableMicrophones: [VoiceInput.Device] = []

    @Published private(set) var holdOnly = UserDefaults.standard.bool(forKey: "kidrahHoldOnly")

    func setHoldOnly(_ value: Bool) {
        guard value != holdOnly else { return }
        holdOnly = value
        UserDefaults.standard.set(value, forKey: "kidrahHoldOnly")
        turn = WakeTurn()
        receiptTimer?.cancel()
        recentReceipt = nil
        if enabled, !pausedForReply { startListening() }
    }

    func refreshMicrophones() { availableMicrophones = VoiceInput.devices() }

    func selectMicrophone(_ id: String) {
        guard microphoneID != id else { return }
        microphoneID = id
        UserDefaults.standard.set(id, forKey: "kidrahMicrophoneID")
        if enabled, !pausedForReply { startListening() }
    }

    private var configurationObserver: AnyCancellable?

    init() {
        configurationObserver = NotificationCenter.default.publisher(for: .AVAudioEngineConfigurationChange, object: engine)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.enabled, !self.pausedForReply, self.tappedEngine != nil,
                      !self.engine.isRunning, self.finalRecognition == nil else { return }
                self.clearAudio()
                self.refreshMicrophones()
                self.microphoneActivity = .starting
                self.scheduleRestart()
            }
    }

    private var finalRecognition: UUID?
    private var previewCandidate: String?
    private var previewTask: Task<SpeechResult?, Never>?
    private var finalDraft: (wave: Data, task: Task<SpeechResult?, Never>)?
    private var previewLaunched = false
    private var heldAudio: PushToTalkAudio?

    @Published private(set) var speechEngine = SpeechEngine.restored(UserDefaults.standard.string(forKey: "wakeLanguageV2"))

    func selectSpeechEngine(_ option: SpeechEngine) {
        guard speechEngine != option, !starting else { return }
        speechEngine = option
        UserDefaults.standard.set(option.rawValue, forKey: "wakeLanguageV2")
        if enabled {
            stop()
            beginListening(requestPermission: false)
        }
    }

    private let engine = AVAudioEngine()
    private let speech = EnglishSpeech(workspace: KidrahWorkspace.root)
    private var restart: Task<Void, Never>?
    private var listeningID: UUID?
    private weak var tappedEngine: AVAudioEngine?
    private var starting = false
    private var pausedForReply = false
    private var consecutiveFailures = 0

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
        beginListening(requestPermission: microphone == .notDetermined)
    }

    func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    private func beginListening(requestPermission: Bool) {
        guard !enabled, !starting else { return }
        starting = true
        microphoneActivity = .starting
        Task {
            defer { starting = false }
            await enable(requestPermission: requestPermission)
        }
    }

    func listenNow() {
        guard !enabled else { return }
        UserDefaults.standard.set(true, forKey: Self.launchPreference)
        beginListening(requestPermission: true)
    }

    func beginPushToTalk() {
        guard heldAudio == nil, enabled, !pausedForReply else { return }
        restart?.cancel()
        clearAudio()
        let input = engine.inputNode
        guard (try? VoiceInput.select(microphoneID, on: input)) != nil else {
            stop()
            refreshMicrophones()
            microphoneActivity = .unavailable
            status = "Choose an available microphone and click Listen now."
            return
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            stop()
            status = "The microphone isn’t available. Choose a mic and click Listen now."
            microphoneActivity = .unavailable
            return
        }
        let audio = PushToTalkAudio(rate: format.sampleRate)
        let id = UUID()
        heldAudio = audio
        listeningID = id
        turn.begin(id)
        do {
            try startTap(engine, format: format, receive: audio.append)
            status = "Listening until you release the shortcut…"
            microphoneActivity = .held
        } catch {
            stop()
            microphoneActivity = .unavailable
            status = "Couldn’t start the mic. Click Listen now to retry."
        }
    }

    func endPushToTalk() {
        guard let audio = heldAudio, let id = listeningID else { return }
        heldAudio = nil
        stopCapture()
        guard let wave = audio.finish() else {
            clearAudio()
            scheduleRestart()
            return
        }
        Task { await transcribe(wave, id: id, manuallyCaptured: true) }
    }

    func setPausedForReply(_ paused: Bool) {
        guard pausedForReply != paused else { return }
        pausedForReply = paused
        guard enabled else { return }
        restart?.cancel()
        clearAudio()
        if paused {
            turn = WakeTurn()
            if recentReceipt == .armed {
                receiptTimer?.cancel()
                recentReceipt = nil
            }
            microphoneActivity = .paused
            status = "Listening paused while Kidrah speaks"
        } else {
            scheduleRestart()
        }
    }

    private func enable(requestPermission: Bool) async {
        needsMicrophonePermission = false
        guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") is String else {
            microphoneActivity = .unavailable
            status = "Open Kidrah.app to enable voice."
            return
        }
        if requestPermission { status = "Requesting microphone access…" }
        let authorized = requestPermission ? await AVCaptureDevice.requestAccess(for: .audio)
            : AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        guard authorized else {
            needsMicrophonePermission = true
            microphoneActivity = .unavailable
            status = "In System Settings → Privacy & Security → Microphone, turn on Kidrah. Then click the mic button to retry."
            return
        }
        enabled = true
        wakeLog.notice("Microphone permission verified; starting wake listening.")
        let choice = speechEngine
        Task {
            speechEngineLabel = await speech.label(for: choice)
            await speech.prepare(choice)
            guard speechEngine == choice else { return }
            speechEngineLabel = await speech.label(for: choice)
        }
        consecutiveFailures = 0
        if pausedForReply {
            microphoneActivity = .paused
            status = "Listening paused while Kidrah speaks"
        } else {
            startListening()
        }
    }

    private func startListening() {
        restart?.cancel()
        if holdOnly {
            clearAudio()
            microphoneActivity = .standby
            status = "Mic idle between requests"
            return
        }
        do {
            let device = try listen()
            microphoneActivity = .waiting
            if device.bluetooth {
                status = "Bluetooth mic · Playback quality and volume may drop. Choose Automatic to avoid this."
            } else {
                status = !microphoneID.isEmpty && device.id != microphoneID
                    ? "Selected mic unavailable · Using \(device.name)" : "Using \(device.name)"
            }
        } catch {
            wakeLog.error("Wake audio engine could not start: \(error.localizedDescription, privacy: .public)")
            stop()
            microphoneActivity = .unavailable
            status = "No usable mic. Choose a microphone and click Listen now. Bluetooth mics require manual selection."
        }
    }

    private func listen() throws -> VoiceInput.Device {
        clearAudio()
        let input = engine.inputNode
        let device = try VoiceInput.select(microphoneID, on: input)
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw CocoaError(.featureUnsupported)
        }
        let id = UUID()
        listeningID = id
        let endpoint = SpeechEndpoint()
        let preview: (@Sendable (Data, Int, Bool) -> Void)? = speechEngine != .parakeet
            ? { @Sendable [weak self] wave, frame, atPause in
                Task { @MainActor in await self?.previewSpeech(wave, id: id, endpoint: endpoint, frame: frame, atPause: atPause) }
            } : nil
        let audio = UtteranceAudioSink(rate: format.sampleRate, endpoint: endpoint,
                                      previewAfter: speechEngineLabel == "Apple Speech" ? 0.65 : 1.2,
                                      preview: preview, onUtterance: { [weak self] in
            Task { @MainActor in
                guard let self, self.listeningID == id, self.microphoneActivity == .waiting else { return }
                self.turn.begin(id)
                self.microphoneActivity = self.turn.includes(id) ? .heard : .checking
            }
        }) { [weak self] wave in
            Task { @MainActor in await self?.transcribe(wave, id: id) }
        }
        try startTap(engine, format: format, receive: audio.append)
        return device
    }

    private func startTap(_ audioEngine: AVAudioEngine, format: AVAudioFormat,
                          receive: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        audioEngine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in receive(buffer) }
        tappedEngine = audioEngine
        audioEngine.prepare()
        try audioEngine.start()
    }

    private func previewSpeech(_ wave: Data, id: UUID, endpoint: SpeechEndpoint, frame: Int, atPause: Bool) async {
        guard id == listeningID, finalRecognition == nil, !pausedForReply,
              previewTask == nil, atPause || !previewLaunched else { return }
        defer { if listeningID == id { previewTask = nil } }
        let engine = speechEngine
        let task = Task { await speech.preview(wave, engine: engine) }
        previewTask = task
        if atPause { finalDraft = (wave, task) }
        guard let text = await task.value?.text, id == listeningID,
              finalRecognition == nil, !pausedForReply else { return }
        let command: String?
        switch SpokenWake.match(text) {
        case .command(let request): command = request
        case .name: command = nil
        case nil: command = turn.includes(id) ? text : nil
        }
        if let command {
            microphoneActivity = .heard
            if isCompleteShortVoiceCommand(command) { endpoint.confirm(through: frame) }
        }
        let candidate = command.flatMap { previewOpening?($0) }
        if !atPause, !previewLaunched, let candidate, candidate == previewCandidate {
            previewLaunched = true
            onEarlyOpen?(candidate, id)
        }
        previewCandidate = candidate
    }

    private func transcribe(_ wave: Data, id: UUID, manuallyCaptured: Bool = false) async {
        guard enabled, !pausedForReply, id == listeningID, finalRecognition == nil else { return }
        finalRecognition = id
        stopCapture()
        // Short utterances may end before the UI's speech indicator fires.
        turn.begin(id)
        let addressedAtStart = turn.includes(id)
        if microphoneActivity != .heard { microphoneActivity = .checking }
        if manuallyCaptured { status = "Recognizing speech on-device…" }
        let capturedAt = ContinuousClock.now
        let result: SpeechResult?
        var failed = false
        do {
            let draft = finalDraft.flatMap { $0.wave == wave ? $0.task : nil }
            result = try await speech.transcribe(wave, engine: speechEngine, filterSpeech: !manuallyCaptured && !addressedAtStart,
                                                 expectWakeName: !addressedAtStart, draft: draft)
        } catch {
            result = nil
            failed = true
        }
        guard enabled, !pausedForReply, id == listeningID else { return }
        let elapsed = capturedAt.duration(to: .now).components
        let milliseconds = elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000
        let decoded = result?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let match = SpokenWake.match(decoded)
        if addressedAtStart { turn = WakeTurn() }
        clearAudio()

        if let result {
            consecutiveFailures = 0
            speechEngineLabel = result.engine
            wakeLog.info("On-device \(result.engine, privacy: .public) decode took \(milliseconds, privacy: .public) ms.")
            switch match {
            case .name where holdOnly:
                showReceipt(.heard, for: .seconds(1))
            case .name:
                turn.arm()
                showReceipt(.armed, for: .seconds(3))
            case .command(let command):
                turn = WakeTurn()
                accept(command, id: id)
            case nil where addressedAtStart && !decoded.isEmpty:
                accept(decoded, id: id)
            case nil where !decoded.isEmpty:
                showReceipt(.missed, for: .milliseconds(1_200))
            default:
                break
            }
        } else if failed {
            consecutiveFailures += 1
            wakeLog.error("On-device English recognition failed.")
            if consecutiveFailures >= 3 {
                stop()
                microphoneActivity = .unavailable
                status = "Speech paused after repeated errors. Use the mic button to retry."
                return
            }
        }
        if !pausedForReply { scheduleRestart() }
    }

    private func accept(_ text: String, id: UUID) {
        let command = correctSpokenMusicVerb(text)
        lastHeard = String(command.prefix(160))
        microphoneActivity = .heard
        showReceipt(.heard, for: .milliseconds(1_400))
        onWake?(command, id)
    }

    private func showReceipt(_ activity: MicrophoneActivity, for duration: Duration) {
        receiptTimer?.cancel()
        recentReceipt = activity
        receiptTimer = Task {
            try? await Task.sleep(for: duration)
            if !Task.isCancelled { recentReceipt = nil }
        }
    }

    private func scheduleRestart() {
        guard heldAudio == nil else { return }
        restart?.cancel()
        if microphoneActivity == .paused { microphoneActivity = .starting }
        restart = Task {
            try? await Task.sleep(for: .milliseconds(35))
            guard !Task.isCancelled, enabled, !pausedForReply, heldAudio == nil else { return }
            startListening()
        }
    }

    private func stop() {
        enabled = false
        receiptTimer?.cancel()
        recentReceipt = nil
        turn = WakeTurn()
        microphoneActivity = .off
        needsMicrophonePermission = false
        restart?.cancel()
        clearAudio()
        lastHeard = nil
        status = nil
    }

    private func clearAudio() {
        listeningID = nil
        heldAudio = nil
        finalRecognition = nil
        previewCandidate = nil
        previewTask?.cancel()
        previewTask = nil
        finalDraft?.task.cancel()
        finalDraft = nil
        previewLaunched = false
        stopCapture()
    }

    private func stopCapture() {
        if let tappedEngine {
            tappedEngine.inputNode.removeTap(onBus: 0)
            tappedEngine.stop()
            self.tappedEngine = nil
        }
    }
}
