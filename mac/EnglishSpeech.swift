@preconcurrency import AVFoundation
import Speech

enum SpeechEngine: String, CaseIterable, Identifiable {
    case automatic = "Auto"
    case whisper = "Whisper"
    case parakeet = "Parakeet (EN)"

    var id: String { rawValue }

    static func restored(_ preference: String?) -> Self {
        preference.flatMap(Self.init(rawValue:)) ?? .automatic
    }
}

struct SpeechResult: Sendable {
    let text: String
    let engine: String
}

actor EnglishSpeech {
    private let whisper: OfflineSpeech
    private let parakeet: ParakeetSpeech
    private let gate: OfflineSpeechGate
    private var appleLocale: Locale?
    private var preparingApple = false
    private var lastAppleFailure: ContinuousClock.Instant?

    init(workspace: URL) {
        whisper = OfflineSpeech(workspace: workspace)
        parakeet = ParakeetSpeech(workspace: workspace)
        gate = OfflineSpeechGate(workspace: workspace)
    }

    func prepare(_ engine: SpeechEngine) async {
        let whisper = self.whisper
        let gate = self.gate
        Task.detached(priority: .utility) { gate.prepare() }
        if engine == .parakeet, parakeet.ready {
            let parakeet = self.parakeet
            Task.detached(priority: .utility) { parakeet.prepare() }
        } else if whisper.ready {
            Task.detached(priority: .utility) { whisper.prepare() }
        }
        if engine == .automatic, #available(macOS 26.0, *) {
            await prepareApple()
        }
    }

    func label(for engine: SpeechEngine) -> String {
        if engine == .automatic, appleLocale != nil,
           lastAppleFailure.map({ $0.duration(to: .now) > .seconds(30) }) ?? true { return "Apple Speech" }
        if engine == .parakeet && parakeet.ready { return "Parakeet" }
        return whisper.ready ? "Whisper" : "Speech model unavailable"
    }

    func transcribe(_ wave: Data, engine: SpeechEngine, filterSpeech: Bool, expectWakeName: Bool,
                    draft: Task<SpeechResult?, Never>? = nil) async throws -> SpeechResult? {
        let filtered = filterSpeech ? await isNonSpeech(wave) : false
        var best: SpeechResult?
        var tried: Set<String> = []
        let isShort = wave.count <= 44 + 36_800
        func isComplete(_ result: SpeechResult) -> Bool {
            guard !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            if !expectWakeName { return true }
            switch SpokenWake.match(result.text) {
            case .command: return true
            case .name: return isShort
            case nil: return false
            }
        }

        func remember(_ result: SpeechResult) {
            guard !result.text.isEmpty else { return }
            if let best, SpokenWake.match(best.text) != nil && SpokenWake.match(result.text) == nil { return }
            best = result
        }

        if let draft, let result = await draft.value {
            best = result
            tried.insert(result.engine)
            if !filtered && isComplete(result) { return result }
        }

        // A quiet wake can be rejected by the speech filter. Only recover it if both
        // on-device decoders independently agree that the same clip starts with K.
        if filtered {
            guard let best, let wake = SpokenWake.match(best.text) else { return nil }
            let other: SpeechResult?
            if best.engine == "Whisper" {
                other = await appleResult(wave, using: engine)
            } else {
                other = try? await whisperResult(wave)
            }
            guard let other, Self.sameWake(wake, SpokenWake.match(other.text)) else { return nil }
            return best
        }

        if engine == .parakeet, parakeet.ready {
            let parakeet = self.parakeet
            if let text = await Task.detached(priority: .userInitiated, operation: { parakeet.transcribe(wave) }).value {
                let result = SpeechResult(text: text, engine: "Parakeet")
                if isComplete(result) { return result }
                remember(result)
            }
        }
        if !tried.contains("Apple Speech"), let result = await appleResult(wave, using: engine) {
            if isComplete(result) { return result }
            remember(result)
        }
        if !tried.contains("Whisper") {
            do {
                let result = try await whisperResult(wave)
                if isComplete(result) || best == nil { return result }
                remember(result)
            } catch {
                if best == nil { throw error }
            }
        }
        return best
    }

    private static func sameWake(_ first: SpokenWake, _ second: SpokenWake?) -> Bool {
        switch (first, second) {
        case (.name, .name): true
        case (.command, .command): true
        default: false
        }
    }

    private func whisperResult(_ wave: Data) async throws -> SpeechResult {
        let whisper = self.whisper
        let text = try await Task.detached(priority: .userInitiated) { try whisper.transcribe(wave) }.value
        return SpeechResult(text: text, engine: "Whisper")
    }

    private func appleResult(_ wave: Data, using engine: SpeechEngine) async -> SpeechResult? {
        guard engine == .automatic, #available(macOS 26, *), let locale = appleLocale,
              lastAppleFailure.map({ $0.duration(to: .now) > .seconds(30) }) ?? true else { return nil }
        do {
            let text = try await Self.analyze(wave, locale: locale)
            return SpeechResult(text: text, engine: "Apple Speech")
        } catch is CancellationError {
            return nil
        } catch {
            lastAppleFailure = .now
            return nil
        }
    }

    private func isNonSpeech(_ wave: Data) async -> Bool {
        let gate = self.gate
        return await Task.detached(priority: .userInitiated) { gate.containsSpeech(wave) == false }.value
    }

    func preview(_ wave: Data, engine: SpeechEngine) async -> SpeechResult? {
        guard !Task.isCancelled else { return nil }
        if engine == .automatic, #available(macOS 26.0, *), let locale = appleLocale,
           lastAppleFailure.map({ $0.duration(to: .now) > .seconds(30) }) ?? true {
            guard let text = try? await Self.analyze(wave, locale: locale) else { return nil }
            return SpeechResult(text: text, engine: "Apple Speech")
        }
        if engine == .parakeet { return nil }
        let whisper = self.whisper
        guard let text = await Task.detached(priority: .userInitiated, operation: { whisper.preview(wave) }).value else { return nil }
        return SpeechResult(text: text, engine: "Whisper")
    }

    @available(macOS 26.0, *)
    private func prepareApple() async {
        guard appleLocale == nil, !preparingApple, SpeechTranscriber.isAvailable else { return }
        preparingApple = true
        defer { preparingApple = false }

        let preferredLocale = Locale.preferredLanguages.map(Locale.init(identifier:))
            .first { $0.language.languageCode?.identifier == "en" } ?? Locale(identifier: "en-US")
        let preferred = await SpeechTranscriber.supportedLocale(equivalentTo: preferredLocale)
        let englishUS = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US"))
        let installed = await SpeechTranscriber.installedLocales
        if let installedEnglish = installed.first(where: { $0 == preferred }) ??
            installed.first(where: { $0.language.languageCode?.identifier == "en" }) {
            appleLocale = installedEnglish
            return
        }
        guard let locale = preferred ?? englishUS else { return }
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        guard let request = try? await AssetInventory.assetInstallationRequest(supporting: [transcriber]) else { return }
        do {
            // This prepares an Apple language asset separately from captured audio.
            try await request.downloadAndInstall()
            appleLocale = locale
        } catch {
            // Whisper remains available while the system model is unavailable.
        }
    }

    @available(macOS 26.0, *)
    private static func analyze(_ wave: Data, locale: Locale) async throws -> String {
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .lingering))
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
              let buffer = Self.audioBuffer(wave, in: format) else { throw CocoaError(.fileReadCorruptFile) }
        let context = AnalysisContext()
        context.contextualStrings[.general] = ["K", "Kay", "Open Chrome", "Finder", "Spotify", "YouTube", "Apple Music", "play on Spotify", "play on YouTube"]
        let audio = AnalyzerInput(buffer: buffer)
        return try await withThrowingTaskGroup(of: String?.self) { group in
            group.addTask {
                let (input, continuation) = AsyncStream<AnalyzerInput>.makeStream()
                continuation.yield(audio)
                continuation.finish()

                try await analyzer.setContext(context)
                async let results: String = Self.finalText(from: transcriber)
                do {
                    if let end = try await analyzer.analyzeSequence(input) {
                        try await analyzer.finalizeAndFinish(through: end)
                        return try await results
                    }
                    await analyzer.cancelAndFinishNow()
                    return ""
                } catch {
                    await analyzer.cancelAndFinishNow()
                    throw error
                }
            }
            group.addTask {
                try await Task.sleep(for: .milliseconds(2_500))
                return nil
            }
            do {
                guard let first = try await group.next(), let text = first else {
                    throw CocoaError(.fileReadUnknown)
                }
                group.cancelAll()
                return text
            } catch {
                await analyzer.cancelAndFinishNow()
                group.cancelAll()
                throw error
            }
        }
    }

    @available(macOS 26.0, *)
    private static func finalText(from transcriber: SpeechTranscriber) async throws -> String {
        var segments: [String] = []
        for try await result in transcriber.results where result.isFinal {
            segments.append(String(result.text.characters))
        }
        return segments.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func audioBuffer(_ wave: Data, in format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard wave.count > 44, wave.count.isMultiple(of: 2) else { return nil }
        let frames = AVAudioFrameCount((wave.count - 44) / 2)
        guard let source = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: frames),
              let samples = input.int16ChannelData?[0] else { return nil }
        input.frameLength = frames
        wave.copyBytes(to: UnsafeMutableRawBufferPointer(start: samples, count: wave.count - 44), from: 44..<wave.count)
        if format == source { return input }
        guard let converter = AVAudioConverter(from: source, to: format),
              let target = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: AVAudioFrameCount(ceil(Double(frames) * format.sampleRate / 16_000)) + 32) else { return nil }
        let feeder = WholeAudioBuffer(input)
        var error: NSError?
        let status = converter.convert(to: target, error: &error) { _, inputStatus in
            feeder.next(status: inputStatus)
        }
        return error == nil && status != .error && target.frameLength > 0 ? target : nil
    }
}

private final class WholeAudioBuffer: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?
    init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }

    func next(status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        guard let buffer else {
            status.pointee = .endOfStream
            return nil
        }
        self.buffer = nil
        status.pointee = .haveData
        return buffer
    }
}
