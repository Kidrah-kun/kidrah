import AVFoundation
import Combine

@MainActor
final class KidrahVoice: NSObject, ObservableObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    @Published private(set) var enabled = UserDefaults.standard.object(forKey: "spokenReplies") as? Bool ?? true
    @Published private(set) var speaking = false
    @Published private(set) var selectedID = UserDefaults.standard.string(forKey: "kidrahSpokenVoice") ?? "droid:chirp"
    @Published private(set) var caption: String?
    @Published private(set) var availablePresets: [KidrahVoiceOption] = []
    private var previousVoices: [KidrahVoiceOption] = []
    var onPlaybackChange: ((Bool) -> Void)?

    private let pocket = PocketVoiceEngine(workspace: KidrahWorkspace.root)
    private let engine = KokoroVoiceEngine(workspace: KidrahWorkspace.root)
    private var renderTask: Task<Void, Never>?
    private var requestID: UUID?
    private var replyPlayer: AVAudioPlayer?
    private var captionTask: Task<Void, Never>?

    private let output = AVSpeechSynthesizer()
    private var wakePlayer: AVAudioPlayer?
    private var current: ObjectIdentifier?
    private var completionLimit: Task<Void, Never>?

    override init() {
        super.init()
        output.delegate = self
        refreshVoices()
    }

    func refreshVoices() {
        let natural = KidrahVoiceOption.pocket.filter { option in
            option.pocketVoice.map(pocket.hasVoice) ?? false
        }
        previousVoices = (engine.ready ? KidrahVoiceOption.neural : []) + KidrahVoiceOption.installedSystemVoices()
        availablePresets = KidrahVoiceOption.droids + (natural.isEmpty ? previousVoices : natural)
        if !(availablePresets + previousVoices).contains(where: { $0.id == selectedID }) {
            selectedID = "droid:chirp"
        }
    }

    func toggle() {
        enabled.toggle()
        UserDefaults.standard.set(enabled, forKey: "spokenReplies")
        if enabled {
            say("Spoken replies are on.")
        } else {
            stop()
        }
    }

    func say(_ text: String, captionText: String? = nil) {
        guard enabled else { return }
        if let preset = availablePresets.first(where: { $0.id == selectedID && $0.droidVoice != nil }) {
            speak(captionText ?? romanizedHindi(text), using: preset)
            return
        }
        if Self.hasHindiText(text) {
            if engine.ready {
                speak(text, using: KidrahVoiceOption(id: "kokoro:33", label: "Omega", style: "Hindi", speaker: 33))
            } else if let utterance = Self.hindiUtterance(for: text) {
                speak(utterance)
            }
            return
        }
        guard let preset = (availablePresets + previousVoices).first(where: { $0.id == selectedID }) else { return }
        speak(text, using: preset)
    }

    func select(_ preset: KidrahVoiceOption) {
        selectedID = preset.id
        UserDefaults.standard.set(preset.id, forKey: "kidrahSpokenVoice")
    }

    func preview(_ preset: KidrahVoiceOption) {
        speak(PocketVoiceEngine.previewLine, using: preset)
    }

    private func speak(_ text: String, using preset: KidrahVoiceOption) {
        renderTask?.cancel()
        let id = UUID()
        requestID = id
        if let droid = preset.droidVoice {
            renderTask = Task {
                let speech = await Task.detached(priority: .userInitiated) { DroidSpeech.render(text, voice: droid) }.value
                guard !Task.isCancelled, requestID == id, !speech.captions.isEmpty,
                      let player = try? AVAudioPlayer(data: speech.wave) else { return }
                playReply(player, captions: droid == .chirp ? speech.captions : [])
            }
        } else if preset.speaker != nil || preset.pocketVoice != nil {
            renderTask = Task {
                let result = await Task.detached(priority: .userInitiated) { [engine, pocket] in
                    if let name = preset.pocketVoice { return try? pocket.render(text, voice: name) }
                    if let speaker = preset.speaker { return try? engine.render(text, speaker: speaker) }
                    return nil
                }.value
                guard !Task.isCancelled, requestID == id else { return }
                if let result, let player = try? AVAudioPlayer(data: result) {
                    playReply(player)
                } else if Self.hasHindiText(text) {
                    if let utterance = Self.hindiUtterance(for: text) { speak(utterance) }
                } else if preset.pocketVoice == nil,
                          let fallback = previousVoices.first(where: { $0.speaker == nil }),
                          let utterance = Self.utterance(for: text, voice: fallback) {
                    speak(utterance)
                }
            }
        } else if let utterance = Self.utterance(for: text, voice: preset) {
            speak(utterance)
        }
    }

    private func playReply(_ player: AVAudioPlayer, captions: [DroidSpeech.Caption] = []) {
        clearCaption()
        current = nil
        completionLimit?.cancel()
        output.stopSpeaking(at: .immediate)
        replyPlayer?.stop()
        player.delegate = self
        replyPlayer = player
        setSpeaking(true)
        if !player.play() {
            finishReply(ObjectIdentifier(player))
        } else if !captions.isEmpty {
            trackCaptions(captions, player: player)
        }
    }

    private func trackCaptions(_ captions: [DroidSpeech.Caption], player: AVAudioPlayer) {
        caption = captions.first?.text
        captionTask = Task { [weak self, weak player] in
            for cue in captions.dropFirst() {
                while let player, player.isPlaying, player.currentTime < cue.start {
                    try? await Task.sleep(for: .milliseconds(33))
                    if Task.isCancelled { return }
                }
                guard !Task.isCancelled, let self, let player, replyPlayer === player, player.isPlaying else { return }
                caption = cue.text
            }
        }
    }

    private func clearCaption() {
        captionTask?.cancel()
        captionTask = nil
        caption = nil
    }

    private func speak(_ utterance: AVSpeechUtterance) {
        clearCaption()
        if let player = wakePlayer, player.isPlaying {
            utterance.preUtteranceDelay = max(0, player.duration - player.currentTime) + 0.035
        }
        replyPlayer?.stop()
        replyPlayer = nil
        let id = ObjectIdentifier(utterance)
        current = id
        output.stopSpeaking(at: .immediate)
        setSpeaking(true)
        completionLimit?.cancel()
        completionLimit = Task {
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, current == id else { return }
            stop()
        }
        output.speak(utterance)
    }

    static func utterance(for text: String, voice: KidrahVoiceOption) -> AVSpeechUtterance? {
        guard let synthesisVoice = AVSpeechSynthesisVoice(identifier: voice.id),
              synthesisVoice.gender == .male else { return nil }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = synthesisVoice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.97
        utterance.pitchMultiplier = 1.10
        utterance.preUtteranceDelay = 0.08
        return utterance
    }

    private static func hasHindiText(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x0904...0x0963).contains($0.value) }
    }

    private static func hindiUtterance(for text: String) -> AVSpeechUtterance? {
        guard let voice = AVSpeechSynthesisVoice.speechVoices().filter({
            $0.language.hasPrefix("hi-") && $0.gender == .male
        }).max(by: { $0.quality.rawValue < $1.quality.rawValue }) else { return nil }
        return utterance(for: text, voice: KidrahVoiceOption(id: voice.identifier, label: voice.name, style: "Hindi", speaker: nil))
    }

    func signalWake(standalone: Bool = false) {
        guard enabled, standalone || (!selectedID.hasPrefix("pocket:") && !selectedID.hasPrefix("droid:")),
              !speaking, wakePlayer == nil,
              let player = try? AVAudioPlayer(data: Self.wakeCue) else { return }
        player.delegate = self
        wakePlayer = player
        onPlaybackChange?(true)
        if !player.play() { finishCue(ObjectIdentifier(player)) }
    }

    static let wakeCue: Data = {
        let sampleRate = 24_000
        let frameCount = 5_280
        var wave = Data("RIFF".utf8)
        func write<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { wave.append(contentsOf: $0) }
        }
        write(UInt32(36 + frameCount * 2))
        wave.append(contentsOf: "WAVEfmt ".utf8)
        write(UInt32(16))
        write(UInt16(1))
        write(UInt16(1))
        write(UInt32(sampleRate))
        write(UInt32(sampleRate * 2))
        write(UInt16(2))
        write(UInt16(16))
        wave.append(contentsOf: "data".utf8)
        write(UInt32(frameCount * 2))

        let notes = [(0.0, 587.33), (0.075, 880.0)]
        for frame in 0..<frameCount {
            let time = Double(frame) / Double(sampleRate)
            let sample = notes.reduce(0.0) { value, note in
                let elapsed = time - note.0
                guard (0..<0.13).contains(elapsed) else { return value }
                let envelope = min(elapsed / 0.006, 1) * pow(1 - elapsed / 0.13, 2)
                let phase = elapsed * note.1 * 2 * .pi
                return value + 0.16 * envelope * (sin(phase) + 0.20 * sin(phase * 2) + 0.07 * sin(phase * 3))
            }
            write(Int16(sample * Double(Int16.max)))
        }
        return wave
    }()

    func stop() {
        clearCaption()
        renderTask?.cancel()
        requestID = nil
        replyPlayer?.stop()
        replyPlayer = nil
        current = nil
        completionLimit?.cancel()
        output.stopSpeaking(at: .immediate)
        let wasPlayingCue = wakePlayer != nil
        wakePlayer?.stop()
        wakePlayer = nil
        if wasPlayingCue && !speaking { onPlaybackChange?(false) }
        setSpeaking(false)
    }

    private func setSpeaking(_ value: Bool) {
        guard speaking != value else { return }
        speaking = value
        if wakePlayer == nil { onPlaybackChange?(value) }
    }

    private func receiveCompletion(_ id: ObjectIdentifier) {
        guard current == id else { return }
        current = nil
        completionLimit?.cancel()
        setSpeaking(false)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in self?.receiveCompletion(id) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in self?.receiveCompletion(id) }
    }

    private func finishCue(_ id: ObjectIdentifier) {
        guard let player = wakePlayer, ObjectIdentifier(player) == id else { return }
        wakePlayer = nil
        if !speaking { onPlaybackChange?(false) }
    }

    private func finishReply(_ id: ObjectIdentifier) {
        guard let player = replyPlayer, ObjectIdentifier(player) == id else { return }
        clearCaption()
        replyPlayer = nil
        setSpeaking(false)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            self?.finishCue(id)
            self?.finishReply(id)
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let id = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            self?.finishCue(id)
            self?.finishReply(id)
        }
    }
}
