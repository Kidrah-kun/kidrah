import AVFoundation
import Foundation
import SoundAnalysis
import os

@main
enum MusicEvaluation {
    static func main() throws {
        var activity = MusicPulse()
        activity.ingest(rms: 0.1, at: 1)
        precondition(!activity.isPlaying(at: 1), "Unclassified sound should not trigger headphones.")
        activity.classify(confidence: 0.1, at: 1)
        precondition(!activity.isPlaying(at: 1), "A weak match should not trigger headphones.")
        activity.classify(confidence: 0.9, at: 1.05)
        precondition(activity.isPlaying(at: 1.05))
        precondition(activity.bounce(at: 1.08) > activity.bounce(at: 1.20))
        activity.ingest(rms: 0.0, at: 1.5)
        precondition(!activity.isPlaying(at: 2.3), "Headphones should come off after playback stops.")
        activity.ingest(rms: 0.12, at: 5)
        precondition(!activity.isPlaying(at: 5), "A stale classification should not trigger on a new sound.")
        print("PASS headphones follow music classification, beats decay, and silence removes headphones.")

        guard CommandLine.arguments.contains("--classifier") else { return }
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        precondition(request.knownClassifications.contains("music"))
        let frames = 48_000 * 9
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        let sample = buffer.floatChannelData![0]

        // An original synthesized rhythm and chord pattern, generated in memory.
        let progression = [[48, 55, 60, 64], [45, 52, 57, 60], [41, 48, 53, 57], [43, 50, 55, 59]]
        let notes = progression.map { $0.map { 440 * pow(2, (Double($0) - 69) / 12) } }
        for index in 0..<frames {
            let t = Double(index) / 48_000
            let beat = Int(t / 0.48)
            let fraction = t.truncatingRemainder(dividingBy: 0.48)
            let chord = notes[(beat / 4) % notes.count]
            let bass = sin(2 * .pi * (chord[0] / 2) * t) * exp(-fraction * 4)
            let arp = sin(2 * .pi * chord[(beat + Int(fraction / 0.12)) % chord.count] * 2 * t) *
                exp(-fraction.truncatingRemainder(dividingBy: 0.12) * 17)
            let bed = chord.reduce(0.0) { $0 + sin(2 * .pi * $1 * t) + 0.15 * sin(4 * .pi * $1 * t) }
            let kick = sin(2 * .pi * (43 * fraction + 1.7 * (1 - exp(-fraction * 42)))) * exp(-fraction * 33)
            sample[index] = Float(0.11 * bass + 0.055 * arp + 0.035 * bed + 0.25 * kick)
        }
        let observer = TestSoundObserver()
        let analyzer = SNAudioStreamAnalyzer(format: format)
        try analyzer.add(request, withObserver: observer)
        analyzer.analyze(buffer, atAudioFramePosition: 0)
        analyzer.completeAnalysis()
        guard observer.finished.wait(timeout: .now() + 15) == .success,
              observer.best.withLock({ $0 }) >= 0.48 else {
            throw NSError(domain: "Kidrah", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "The generated music did not reach the classification threshold (best: \(observer.best.withLock { $0 }))."])
        }
        print("PASS the installed classifier recognized the generated song (confidence \(observer.best.withLock { $0 })).")
    }
}


private final class TestSoundObserver: NSObject, SNResultsObserving {
    let best = OSAllocatedUnfairLock(initialState: 0.0)
    let finished = DispatchSemaphore(value: 0)

    func request(_ request: any SNRequest, didProduce result: any SNResult) {
        guard let classifications = (result as? SNClassificationResult)?.classifications else { return }
        let confidence = classifications.first(where: { $0.identifier == "music" })?.confidence ?? 0
        best.withLock { $0 = max($0, confidence) }
    }

    func requestDidComplete(_ request: any SNRequest) { finished.signal() }
}
