import AVFoundation
import Darwin

@main
enum WakeEvaluation {
    static func main() async throws {
        let cases: [(String, String?)] = [
            ("K", ""),
            ("Kay, how are you?", "how are you?"),
            ("Hey K, what are you?", "what are you?"),
            ("Uh, hi Kay!", ""),
            ("okay then", nil),
            ("Okay.", nil),
            ("Hey Kidrah, break time.", "break time."),
            ("Kidrah", ""),
            ("Hey, Kidrah! Fill this form", "Fill this form"),
            ("kid ra, what should I enter?", "what should I enter?"),
            ("KIDRAH, suggest answers", "suggest answers"),
            ("Someone called Kidrah", nil),
            ("kidrahson", nil),
            ("fill this form", nil),
        ]
        for (input, expected) in cases {
            precondition(wakeCommand(in: input) == expected, "Unexpected wake match for \(input)")
        }
        print("PASS wake-name parser (\(cases.count) cases)")
        let spokenCases: [(String, String?)] = [
            ("K, play music.", "play music."), ("Kay, pause.", "pause."),
            ("K open Finder", "open Finder"), ("  k. break time", "break time"),
            ("Play music.", nil), ("K", nil), ("Kay!", nil), ("Hey K, pause.", nil),
            ("Okay, pause.", nil), ("Hi Kay, open Finder.", nil), ("Kidrah, pause.", nil),
            ("Someone said K, pause.", nil), ("Kevin, play music.", nil)
        ]
        for (transcript, expected) in spokenCases {
            precondition(spokenWakeCommand(in: transcript) == expected, "Unexpected spoken wake match for \(transcript)")
        }
        print("PASS commands require a leading K, including after earlier accepted commands.")
        precondition(SpokenWake.match("K.") == .name)
        precondition(SpokenWake.match("“Kay, break time”") == .command("break time"))
        precondition(SpokenWake.match("Okay.") == nil)
        var turn = WakeTurn()
        let now = ContinuousClock.now
        let first = UUID()
        let second = UUID()
        turn.begin(first, at: now)
        precondition(!turn.includes(first))
        turn.arm(at: now)
        turn.begin(first, at: now.advanced(by: .seconds(1)))
        turn.begin(second, at: now.advanced(by: .seconds(2)))
        precondition(turn.includes(first) && !turn.includes(second))
        turn.arm(at: now)
        turn.begin(second, at: now.advanced(by: .seconds(4)))
        precondition(!turn.includes(second))
        print("PASS a standalone K can authorize one request within three seconds.")
        let rate = 16_000.0
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 320)!
        buffer.frameLength = 320
        let quick = CapturedAudio()
        let wakeSink = UtteranceAudioSink(rate: rate) { quick.data = $0 }
        for (amplitude, frames) in [(Float(0.001), 10), (0.02, 5), (0.001, 24)] {
            buffer.floatChannelData![0].update(repeating: amplitude, count: 320)
            for _ in 0..<frames { wakeSink.append(buffer) }
        }
        precondition((quick.data?.count ?? 0) > 44)
        print("PASS a 100 ms wake syllable is captured after less than half a second of silence.")
        precondition(correctSpokenMusicVerb("Flay Nights by Frank Ocean on YouTube.") == "play Nights by Frank Ocean on YouTube.")
        precondition(correctSpokenMusicVerb("Flay the fish.") == "Flay the fish.")
        precondition(isCompleteShortVoiceCommand("Pause."))
        precondition(isCompleteShortVoiceCommand("Open Finder."))
        precondition(!isCompleteShortVoiceCommand("Open Finder and"))
        precondition(!isCompleteShortVoiceCommand("Open Finder first, then type something"))
        let utterance = CapturedAudio()
        let check = UtteranceAudioSink(rate: rate, onUtterance: { utterance.data = Data() }) { _ in }
        buffer.floatChannelData![0].update(repeating: 0.02, count: 320)
        for _ in 0..<5 { check.append(buffer) }
        precondition(utterance.data == nil)
        check.append(buffer)
        precondition(utterance.data != nil)
        precondition(MicrophoneActivity.waiting.label == "Listening for K")
        precondition(MicrophoneActivity.heard.label == "Heard K")
        precondition(!MicrophoneActivity.paused.capturesAudio && !MicrophoneActivity.unavailable.capturesAudio)
        print("PASS microphone status distinguishes waiting, incoming audio, confirmed wake and paused input.")
        let early = CapturedAudio()
        let endpoint = SpeechEndpoint()
        let fastSink = UtteranceAudioSink(rate: rate, endpoint: endpoint, previewAfter: 0.2, preview: { _, frame, _ in
            endpoint.confirm(through: frame)
        }) { early.data = $0 }
        buffer.floatChannelData![0].update(repeating: 0.02, count: 320)
        for _ in 0..<24 { fastSink.append(buffer) }
        buffer.floatChannelData![0].update(repeating: 0, count: 320)
        for _ in 0..<12 { fastSink.append(buffer) }
        precondition(early.data == nil)
        fastSink.append(buffer)
        precondition(early.data != nil)
        precondition(!endpoint.covers(lastVoicedFrame: 10_000, tolerance: 960))
        print("PASS complete short commands end at 250 ms, and later speech invalidates a partial.")
        let finalWave = CapturedAudio()
        let draftWave = CapturedAudio()
        let pauseSink = UtteranceAudioSink(rate: rate, previewAfter: 3, preview: { wave, _, atPause in
            if atPause { draftWave.data = wave }
        }) { finalWave.data = $0 }
        buffer.floatChannelData![0].update(repeating: 0.02, count: 320)
        for _ in 0..<24 { pauseSink.append(buffer) }
        buffer.floatChannelData![0].update(repeating: 0, count: 320)
        for _ in 0..<8 { pauseSink.append(buffer) }
        precondition(draftWave.data != nil && finalWave.data == nil)
        for _ in 0..<9 { pauseSink.append(buffer) }
        precondition(finalWave.data == draftWave.data)
        print("PASS transcription can start during the final pause and reuse the identical audio.")
        let briefHold = PushToTalkAudio(rate: rate)
        for _ in 0..<5 { briefHold.append(buffer) }
        precondition(briefHold.finish() == nil)
        let held = PushToTalkAudio(rate: rate)
        for _ in 0..<10 { held.append(buffer) }
        precondition(held.finish()?.count == 44 + 10 * 320 * 2)
        precondition(held.finish() == nil)
        print("PASS hold-to-talk captures until release and discards accidental short presses.")
        try verifyParakeetPipe(quick.data!)
        if CommandLine.arguments.dropFirst().first == "--speech" {
            try await testRecordedSpeech(CommandLine.arguments.dropFirst(2).filter { $0 != "--require-gate" })
        }
    }

    private static func verifyParakeetPipe(_ audio: Data) throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: "kidrah-parakeet-test-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: root) }
        let speech = root.appending(path: ".build/speech/parakeet")
        let binary = speech.appending(path: "venv/bin")
        let model = speech.appending(path: "model")
        let scripts = root.appending(path: "scripts")
        for folder in [binary, model, scripts] {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let recognizer = ParakeetSpeech(workspace: root)
        precondition(!recognizer.ready && recognizer.transcribe(audio) == nil)
        try manager.createSymbolicLink(at: binary.appending(path: "python"), withDestinationURL: URL(fileURLWithPath: "/bin/sh"))
        for name in ["config.json", "model.safetensors"] {
            try Data("fixture".utf8).write(to: model.appending(path: name))
        }
        let worker = """
        turn=0
        while IFS= read -r payload; do
          test -n "$payload" || exit 2
          turn=$((turn + 1))
          printf '{"text":"synthetic-%s"}\\n' "$turn"
        done
        """
        try Data(worker.utf8).write(to: scripts.appending(path: "transcribe-parakeet.py"))
        precondition(recognizer.ready)
        precondition(recognizer.transcribe(audio) == "synthetic-1")
        precondition(recognizer.transcribe(audio) == "synthetic-2")
        print("PASS optional speech worker handles local audio over a warm process pipe.")
    }

    private static func testRecordedSpeech(_ paths: [String]) async throws {
        let workspace = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let recognizer = OfflineSpeech(workspace: workspace)
        let gate = OfflineSpeechGate(workspace: workspace)
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let tone = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 320)!
        tone.frameLength = 320
        let raw = PushToTalkAudio(rate: 16_000)
        for block in 0..<75 {
            for index in 0..<320 {
                let time = Double(block * 320 + index) / 16_000
                tone.floatChannelData![0][index] = 0.2 * Float(sin(time * 440 * 2 * .pi))
            }
            raw.append(tone)
        }
        let toneDecision = gate.containsSpeech(raw.finish()!)
        if CommandLine.arguments.contains("--require-gate") {
            precondition(toneDecision == false, "Silero must reject a 440 Hz tone.")
        }
        if toneDecision == false { print("PASS local Silero rejects an audible non-speech tone.") }
        let expectations: [String?] = [nil, nil, nil, nil, "open finder", "break time"]
        precondition(recognizer.ready && !paths.isEmpty && paths.count <= expectations.count)
        for (index, (path, expected)) in zip(paths, expectations).enumerated() {
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
            let format = file.processingFormat
            let audio = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
            let captured = CapturedAudio()
            let sink = UtteranceAudioSink(rate: format.sampleRate) { captured.data = $0 }
            while file.framePosition < file.length {
                try file.read(into: audio)
                sink.append(audio)
            }
            audio.frameLength = 1024
            audio.floatChannelData![0].update(repeating: 0, count: 1024)
            for _ in 0..<16 { sink.append(audio) }
            guard let wave = captured.data else { preconditionFailure("No speech captured from \(path)") }
            if toneDecision == false {
                precondition(gate.containsSpeech(wave) == true, "Silero rejected speech from \(path)")
            }
            let start = ContinuousClock.now
            let transcript = try recognizer.transcribe(wave)
            let elapsed = start.duration(to: .now).components
            let milliseconds = elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000
            if index == 1 {
                precondition(SpokenWake.match(transcript) == .name, "Standalone K was missed: \(transcript)")
            }
            let command = spokenWakeCommand(in: transcript).map(correctSpokenMusicVerb)
            if let expected {
                precondition(command?.trimmingCharacters(in: .punctuationCharacters).lowercased().hasSuffix(expected) == true &&
                             transcript.lowercased().components(separatedBy: expected).count == 2, "Unexpected transcript: \(transcript)")
            } else {
                precondition(command == nil, "False activation: \(transcript)")
            }
            print("PASS offline clip (\(milliseconds) ms): \(transcript)")
            if index == 4 {
                let speech = EnglishSpeech(workspace: workspace)
                let missedWake = Task<SpeechResult?, Never> {
                    SpeechResult(text: "Open Finder.", engine: "Apple Speech")
                }
                let recovered = try await speech.transcribe(wave, engine: .whisper, filterSpeech: true,
                                                             expectWakeName: true, draft: missedWake)
                precondition(recovered?.engine == "Whisper" &&
                    recovered.flatMap { spokenWakeCommand(in: $0.text) }?.localizedCaseInsensitiveContains("open finder") == true)
                print("PASS final local decode recovers K when an earlier transcript omits it.")
            }

        }
    }
}

private final class CapturedAudio: @unchecked Sendable { var data: Data? }
