import AVFoundation

@main
enum WakeEvaluation {
    static func main() throws {
        let cases: [(String, String?)] = [
            ("K", ""),
            ("हे के, नमस्ते", "नमस्ते"),
            ("के।", ""),
            ("किडराह, कैसे हो?", "कैसे हो?"),
            ("Kay, how are you?", "how are you?"),
            ("Hey K, what are you?", "what are you?"),
            ("Uh, hi Kay!", ""),
            ("okay then", nil),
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
        let rate = 16_000.0
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 320)!
        buffer.frameLength = 320
        let interruption = InterruptionRecord()
        let sink = UtteranceAudioSink(rate: rate, onSpeech: { interruption.onsets += 1 }) { interruption.wave = $0 }
        func feed(_ amplitude: Float, buffers: Int) {
            buffer.floatChannelData![0].update(repeating: amplitude, count: 320)
            for _ in 0..<buffers { sink.append(buffer) }
        }
        feed(0.003, buffers: 20)
        feed(0.04, buffers: 6)
        feed(0.001, buffers: 40)
        precondition(interruption.onsets == 0 && interruption.wave == nil)
        feed(0.035, buffers: 12)
        precondition(interruption.onsets == 1 && interruption.wave == nil)
        feed(0.001, buffers: 40)
        precondition(interruption.onsets == 1 && (interruption.wave?.count ?? 0) > 44)
        print("PASS interruption ignores short noise, stops on sustained input, and buffers the follow-up.")
        let quick = CapturedAudio()
        let wakeSink = UtteranceAudioSink(rate: rate) { quick.data = $0 }
        for (amplitude, frames) in [(Float(0.001), 10), (0.02, 5), (0.001, 24)] {
            buffer.floatChannelData![0].update(repeating: amplitude, count: 320)
            for _ in 0..<frames { wakeSink.append(buffer) }
        }
        precondition((quick.data?.count ?? 0) > 44)
        print("PASS a 100 ms wake syllable is captured after less than half a second of silence.")
        if CommandLine.arguments.dropFirst().first == "--speech" {
            try testRecordedSpeech(Array(CommandLine.arguments.dropFirst(2)))
        }
    }

    private static func testRecordedSpeech(_ paths: [String]) throws {
        let workspace = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let recognizer = OfflineSpeech(workspace: workspace)
        let expectations = ["doing today", "दिन कैसा", "क्या है", nil, "", ""]
        precondition(recognizer.ready && paths.count == expectations.count)
        for (path, expected) in zip(paths, expectations) {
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
            let result = try transcribeWake(captured.data!, with: recognizer, needsWakeName: true)
            let command = wakeCommand(in: result.text)
            if expected == "" {
                precondition(command == "", "Wake-only phrase was missed: \(result.text)")
            } else if let expected {
                precondition(command?.localizedCaseInsensitiveContains(expected) == true, "Unexpected transcript: \(result.text)")
            } else {
                precondition(command == nil, "False activation: \(result.text)")
            }
            print("PASS offline clip \(result.language ?? "unknown"): \(result.text)")
        }
    }
}

private final class CapturedAudio: @unchecked Sendable { var data: Data? }
private final class InterruptionRecord: @unchecked Sendable {
    var onsets = 0
    var wave: Data?
}
