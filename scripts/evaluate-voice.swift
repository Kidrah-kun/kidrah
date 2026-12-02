import AVFoundation

@main
enum VoiceEvaluation {
    @MainActor
    static func main() async throws {
        let cue = try AVAudioPlayer(data: KidrahVoice.wakeCue)
        precondition(abs(cue.duration - 0.22) < 0.01)
        let droidSample = "Hello, I am your little desktop companion today."
        for voice in DroidVoice.allCases {
            let speech = DroidSpeech.render(droidSample, voice: voice)
            let player = try AVAudioPlayer(data: speech.wave)
            precondition(speech.captions.map(\.text) == ["Hello, I am your", "little desktop companion today."])
            precondition(speech.captions[0].start == 0 && speech.captions[1].start > 0.7)
            precondition(player.duration > speech.captions[1].start)
            if voice == .chirp {
                try speech.wave.write(to: URL(fileURLWithPath: ".build/droid-voice-preview.wav"))
            }
            print("PASS \(voice.label) generated audio and four-word timing.")
        }
        let mixed = DroidSpeech.render("नमस्ते मैं आपका दोस्त हूँ", voice: .chirp)
        precondition(mixed.captions.map(\.text) == ["नमस्ते मैं आपका दोस्त", "हूँ"])
        if CommandLine.arguments.contains("--droid") {
            let voice = KidrahVoice()
            guard let preset = KidrahVoiceOption.droids.first(where: { $0.droidVoice == .chirp }) else {
                preconditionFailure("Default droid preset is unavailable.")
            }
            let expected = DroidSpeech.render(PocketVoiceEngine.previewLine, voice: .chirp).captions.map(\.text)
            voice.preview(preset)
            var seen = [String]()
            for _ in 0..<180 {
                if let caption = voice.caption, seen.last != caption { seen.append(caption) }
                if !seen.isEmpty && !voice.speaking { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            precondition(seen == expected && voice.caption == nil, "Unexpected playback captions: \(seen)")
            print("PASS captions advanced with playback and cleared when the droid finished.")
            return
        }
        let sample = "Hey, I’m K. What are we working on today?"
        for option in KidrahVoiceOption.installedSystemVoices() {
            guard let utterance = KidrahVoice.utterance(for: sample, voice: option) else {
                preconditionFailure("The system voice must be male.")
            }
            precondition(utterance.voice?.gender == .male)
            let count = await generateFrames(for: utterance)
            precondition(count > 8000, "\(option.label) did not generate a usable preview.")
            print("PASS \(option.label) rendered its macOS voice preview.")
        }

        let workspace = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let pocket = PocketVoiceEngine(workspace: workspace)
        let installed = KidrahVoiceOption.pocket.compactMap(\.pocketVoice).filter(pocket.hasVoice)
        for voice in installed {
            let preview = try AVAudioPlayer(data: pocket.render(PocketVoiceEngine.previewLine, voice: voice))
            precondition(preview.duration > 1)
            print("PASS Pocket TTS preview for " + voice)
        }
        if let voice = installed.first {
            let reply = try AVAudioPlayer(data: pocket.render("Your timer is done. Ready for a break?", voice: voice))
            precondition(reply.duration > 1)
            print("PASS Pocket TTS synthesized a fresh offline reply.")
        }

        let engine = KokoroVoiceEngine(workspace: workspace)
        if engine.ready {
            for option in KidrahVoiceOption.neural {
                guard let speaker = option.speaker else { preconditionFailure("Missing speaker ID.") }
                let data = try engine.render(sample, speaker: speaker)
                let preview = try AVAudioPlayer(data: data)
                precondition(preview.duration > 0.7)
                print("PASS \(option.label) rendered its Kokoro voice preview.")
            }
        }
    }

    @MainActor
    static func generateFrames(for utterance: AVSpeechUtterance) async -> Int {
        let output = AVSpeechSynthesizer()
        let (frames, continuation) = AsyncStream<Int>.makeStream()
        output.write(utterance) { @Sendable buffer in
            guard let audio = buffer as? AVAudioPCMBuffer else { return }
            if audio.frameLength == 0 {
                continuation.finish()
            } else {
                continuation.yield(Int(audio.frameLength))
            }
        }
        let deadline = Task {
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { continuation.finish() }
        }
        let count = await frames.reduce(0, +)
        deadline.cancel()
        withExtendedLifetime(output) {}
        return count
    }
}
