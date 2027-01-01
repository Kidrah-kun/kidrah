import AVFoundation
import Metal
import Accelerate

struct OfflineSpeech: Sendable {
    private let binary = ["/opt/homebrew/bin/whisper-cli", "/usr/local/bin/whisper-cli"]
        .first(where: FileManager.default.isExecutableFile(atPath:))
    private static let useGPU: Bool = {
        guard ProcessInfo.processInfo.environment["KIDRAH_SPEECH_CPU"] != "1",
              let device = MTLCreateSystemDefaultDevice() else { return false }
        return device.makeBuffer(length: 8 * 1024 * 1024, options: .storageModePrivate) != nil
    }()
    private let model: URL
    #if KIDRAH_WHISPER
    private let session = WhisperSession()
    #endif

    init(workspace: URL) {
        let folder = workspace.appending(path: ".build/speech", directoryHint: .isDirectory)
        let models = ["ggml-small.en-q5_1.bin", "ggml-small-q5_1.bin", "ggml-large-v3-turbo-q5_0.bin"]
            .map { folder.appending(path: $0) }
        model = models.first { FileManager.default.isReadableFile(atPath: $0.path) } ?? models[0]
    }

    var ready: Bool {
        guard FileManager.default.isReadableFile(atPath: model.path) else { return false }
        #if KIDRAH_WHISPER
        return true
        #else
        return binary != nil
        #endif
    }

    func prepare() {
        #if KIDRAH_WHISPER
        if ready { session.prepare(model: model, useGPU: Self.useGPU) }
        #endif
    }

    func preview(_ wave: Data) -> String? {
        #if KIDRAH_WHISPER
        if case .text(let text) = session.preview(wave) { return Self.clean(text) }
        #endif
        return nil
    }

    func transcribe(_ audio: Data) throws -> String {
        guard ready, audio.count > 44, audio.count.isMultiple(of: 2) else { throw CocoaError(.fileNoSuchFile) }
        #if KIDRAH_WHISPER
        switch session.transcribe(audio, model: model, useGPU: Self.useGPU) {
        case .text(let result): return Self.clean(result)
        case .decodeFailed: throw CocoaError(.fileReadUnknown)
        case .unavailable: break
        }
        #endif
        guard let binary else { throw CocoaError(.fileNoSuchFile) }
        let directory = FileManager.default.temporaryDirectory.appending(path: "kidrah-speech-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        return try run(audio, executable: binary, result: directory.appending(path: "transcript"))
    }

    private func run(_ audio: Data, executable: String, result: URL) throws -> String {
        let process = Process()
        let input = Pipe()
        let samples = (audio.count - 44) / 2
        let context = max(samples >= 40_000 ? 384 : 256, min(1500, (((samples + 319) / 320 + 24 + 31) / 32) * 32))
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-m", model.path, "-f", "-", "-l", "en", "-np", "-ac", String(context),
                             "--prompt", "Kidrah, Kay, Chrome, Finder, Notes, TextEdit, Spotify, YouTube, Apple Music. Play the song by the artist.",
                             "-nt", "-oj", "-of", result.path, "-bs", "1", "-bo", "1", "-nf"]
            + (Self.useGPU ? [] : ["-ng"])
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 9, execute: timeout)
        defer { timeout.cancel() }
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do {
            try input.fileHandleForWriting.write(contentsOf: audio)
            try input.fileHandleForWriting.close()
        } catch {
            if process.isRunning { process.terminate() }
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
            throw error
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
        let data = try Data(contentsOf: result.appendingPathExtension("json"))
        let response = try JSONDecoder().decode(WhisperOutput.self, from: data)
        return Self.clean(response.transcription.map(\.text).joined(separator: " "))
    }

    private static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: #"\[[^\]]*\]|\([^)]*\)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct WhisperOutput: Decodable {
        struct Segment: Decodable { let text: String }
        let transcription: [Segment]
    }
}

#if KIDRAH_WHISPER
// Both models initialize the same ggml backend registry.
private let whisperModelLoadLock = NSLock()

// Serialize access to the warm model across microphone requests.
private final class WhisperSession: @unchecked Sendable {
    enum Decode { case text(String), decodeFailed, unavailable }
    private let lock = NSLock()
    private var context: OpaquePointer?
    private var attempted = false

    deinit {
        if let context { kidrah_whisper_close(context) }
    }

    func prepare(model: URL, useGPU: Bool) {
        lock.withLock { load(model, useGPU: useGPU) }
    }

    func transcribe(_ wave: Data, model: URL, useGPU: Bool) -> Decode {
        lock.withLock {
            load(model, useGPU: useGPU)
            return decode(wave)
        }
    }

    func preview(_ wave: Data) -> Decode {
        guard lock.try() else { return .unavailable }
        defer { lock.unlock() }
        return decode(wave)
    }

    private func decode(_ wave: Data) -> Decode {
        guard let context else { return .unavailable }
        // The microphone sink produces fixed-format 16 kHz mono PCM.
        var text = [CChar](repeating: 0, count: 4096)
        let status = wave.withUnsafeBytes { bytes in
            guard let start = bytes.bindMemory(to: UInt8.self).baseAddress else { return -1 as Int32 }
            return kidrah_whisper_decode(context, start.advanced(by: 44), Int32((wave.count - 44) / 2),
                                         &text, text.count)
        }
        guard status == 0 else { return .decodeFailed }
        return .text(String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))
    }

    private func load(_ model: URL, useGPU: Bool) {
        guard !attempted else { return }
        attempted = true
        context = whisperModelLoadLock.withLock { kidrah_whisper_open(model.path, useGPU ? 1 : 0) }
    }
}
#endif

final class OfflineSpeechGate: @unchecked Sendable {
    private let model: URL
    #if KIDRAH_WHISPER
    private let lock = NSLock()
    private var context: OpaquePointer?
    private var attempted = false
    #endif

    init(workspace: URL) {
        model = workspace.appending(path: ".build/speech/ggml-silero-v6.2.0.bin")
    }

    #if KIDRAH_WHISPER
    deinit {
        if let context { kidrah_voice_gate_close(context) }
    }
    #endif

    func prepare() {
        #if KIDRAH_WHISPER
        lock.withLock { load() }
        #endif
    }

    func containsSpeech(_ wave: Data) -> Bool? {
        guard wave.count > 44, wave.count.isMultiple(of: 2) else { return nil }
        #if KIDRAH_WHISPER
        return lock.withLock {
            load()
            guard let context else { return nil }
            let result = wave.withUnsafeBytes { bytes in
                guard let start = bytes.bindMemory(to: UInt8.self).baseAddress else { return -1 as Int32 }
                return kidrah_voice_gate_accepts(context, start.advanced(by: 44), Int32((wave.count - 44) / 2))
            }
            return result < 0 ? nil : result == 1
        }
        #else
        return nil
        #endif
    }

    #if KIDRAH_WHISPER
    private func load() {
        guard !attempted else { return }
        attempted = true
        if FileManager.default.isReadableFile(atPath: model.path) {
            context = whisperModelLoadLock.withLock { kidrah_voice_gate_open(model.path) }
        }
    }
    #endif
}

private enum MicrophoneSamples {
    static func channel(in buffer: AVAudioPCMBuffer) -> (UnsafeBufferPointer<Float>, Float)? {
        guard buffer.stride == 1, let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return nil }
        let count = Int(buffer.frameLength)
        var best = UnsafeBufferPointer(start: channels[0], count: count)
        var energy: Float = 0
        for index in 0..<min(Int(buffer.format.channelCount), 4) {
            let channel = UnsafeBufferPointer(start: channels[index], count: count)
            var sum: Float = 0
            vDSP_svesq(channels[index], 1, &sum, vDSP_Length(count))
            if sum > energy {
                best = channel
                energy = sum
            }
        }
        return (best, sqrt(energy / Float(count)))
    }
}

final class PushToTalkAudio: @unchecked Sendable {
    private let rate: Double
    private let lock = NSLock()
    private var samples: [Float] = []

    init(rate: Double) { self.rate = rate }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let (channel, _) = MicrophoneSamples.channel(in: buffer) else { return }
        lock.withLock {
            let available = max(0, Int(rate * 15) - samples.count)
            samples.append(contentsOf: channel.prefix(available))
        }
    }

    func finish() -> Data? {
        let captured = lock.withLock {
            defer { samples.removeAll() }
            return samples
        }
        guard captured.count >= Int(rate * 0.12) else { return nil }
        return UtteranceAudioSink.wave(captured, rate: rate)
    }
}

final class SpeechEndpoint: @unchecked Sendable {
    private let lock = NSLock()
    private var confirmedFrame = 0

    func confirm(through frame: Int) {
        lock.withLock { confirmedFrame = max(confirmedFrame, frame) }
    }

    func covers(lastVoicedFrame: Int, tolerance: Int) -> Bool {
        lock.withLock { confirmedFrame > 0 && lastVoicedFrame <= confirmedFrame + tolerance }
    }
}

// AVAudioEngine serializes the tap callbacks. One sink emits at most one utterance.
final class UtteranceAudioSink: @unchecked Sendable {
    private let rate: Double
    private let emit: @Sendable (Data) -> Void
    private let onUtterance: (@Sendable () -> Void)?
    private var reportedUtterance = false
    private let endpoint: SpeechEndpoint?
    private let preview: (@Sendable (Data, Int, Bool) -> Void)?
    private let firstPreviewFrames: Int
    private var lastPreview = 0
    private var previews = 0
    private var pauseDraft: (frame: Int, wave: Data)?
    private var preRoll: [Float] = []
    private var leadingPadding = 0
    private var samples: [Float] = []
    private var voiced = 0
    private var silence = 0
    private var sent = false
    private var floor: Float = 0.002

    init(rate: Double, endpoint: SpeechEndpoint? = nil, previewAfter: TimeInterval = 0.8,
         preview: (@Sendable (Data, Int, Bool) -> Void)? = nil,
         onUtterance: (@Sendable () -> Void)? = nil, emit: @escaping @Sendable (Data) -> Void) {
        self.rate = rate
        self.emit = emit
        self.onUtterance = onUtterance
        self.endpoint = endpoint
        self.preview = preview
        firstPreviewFrames = Int(rate * previewAfter)
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard !sent, let (channel, level) = MicrophoneSamples.channel(in: buffer) else { return }
        // Tap buffer sizes vary by device. Keep a single click from counting as a whole syllable.
        let block = max(1, Int(rate * 0.02))
        if channel.count <= block {
            append(channel, rms: level)
            return
        }
        for start in stride(from: 0, to: channel.count, by: block) {
            let chunk = UnsafeBufferPointer(rebasing: channel[start..<min(start + block, channel.count)])
            var rms: Float = 0
            vDSP_rmsqv(chunk.baseAddress!, 1, &rms, vDSP_Length(chunk.count))
            append(chunk, rms: rms)
            if sent { return }
        }
    }

    private func append(_ chunk: UnsafeBufferPointer<Float>, rms: Float) {
        let threshold = max(0.0017, min(0.009, floor * (samples.isEmpty ? 2.0 : 1.45)))
        let isVoiced = rms > threshold
        if samples.isEmpty && !isVoiced {
            floor = min(0.018, floor * 0.97 + rms * 0.03)
            preRoll.append(contentsOf: chunk)
            let excess = preRoll.count - Int(rate * 0.24)
            if excess > 0 { preRoll.removeFirst(excess) }
            return
        }
        if samples.isEmpty {
            // If speech begins as capture starts, give the decoder the same lead-in
            // as an already running microphone without waiting for more input.
            leadingPadding = max(0, Int(rate * 0.24) - preRoll.count)
            samples = Array(repeating: 0, count: leadingPadding)
            samples.append(contentsOf: preRoll)
            preRoll.removeAll(keepingCapacity: true)
        }
        samples.append(contentsOf: chunk)
        if isVoiced {
            voiced += chunk.count
            silence = 0
            if !reportedUtterance && voiced >= Int(rate * 0.12) {
                reportedUtterance = true
                onUtterance?()
            }
        } else {
            silence += chunk.count
        }
        let capturedFrames = samples.count - leadingPadding
        let lastVoicedFrame = capturedFrames - silence
        let midSpeech = isVoiced && voiced >= firstPreviewFrames
            && lastVoicedFrame - lastPreview >= Int(rate * 0.46)
        // A short request may end before the first mid-sentence preview.
        let tailFrames = Int(rate * 0.15)
        let firstPause = pauseDraft == nil && !isVoiced && voiced >= Int(rate * 0.20)
            && silence >= tailFrames
        if let preview, previews < 6, midSpeech || firstPause {
            lastPreview = lastVoicedFrame
            previews += 1
            // An end-of-sentence preview uses the same padding as the final capture.
            let window = firstPause ? samples.prefix(leadingPadding + lastVoicedFrame + tailFrames) : samples[...]
            let wave = Self.wave(window, rate: rate)
            if firstPause { pauseDraft = (lastVoicedFrame, wave) }
            preview(wave, lastVoicedFrame, firstPause)
        }
        let complete = silence >= Int(rate * 0.25)
            && endpoint?.covers(lastVoicedFrame: lastVoicedFrame, tolerance: Int(rate * 0.06)) == true
        let pause = complete ? 0.25 :
            capturedFrames < Int(rate * 3.2) ? 0.46 : 0.55
        guard silence >= Int(rate * pause) || capturedFrames >= Int(rate * 15) else { return }
        guard voiced >= Int(rate * 0.075) else {
            samples.removeAll(keepingCapacity: true)
            voiced = 0
            silence = 0
            return
        }
        sent = true
        if let pauseDraft, pauseDraft.frame == lastVoicedFrame {
            emit(pauseDraft.wave)
        } else {
            emit(Self.wave(samples.prefix(leadingPadding + lastVoicedFrame + tailFrames), rate: rate))
        }
    }

    fileprivate static func wave<C: RandomAccessCollection>(_ samples: C, rate: Double) -> Data where C.Index == Int, C.Element == Float {
        let outputRate = 16_000
        let count = Int(Double(samples.count) * Double(outputRate) / rate)
        var wave = Data(capacity: 44 + count * 2)
        wave.append(contentsOf: "RIFF".utf8)
        func write<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { wave.append(contentsOf: $0) }
        }
        write(UInt32(36 + count * 2))
        wave.append(contentsOf: "WAVEfmt ".utf8)
        write(UInt32(16))
        write(UInt16(1))
        write(UInt16(1))
        write(UInt32(outputRate))
        write(UInt32(outputRate * 2))
        write(UInt16(2))
        write(UInt16(16))
        wave.append(contentsOf: "data".utf8)
        write(UInt32(count * 2))
        let step = rate / Double(outputRate)
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        let gain: Float = peak > 0 ? min(4, max(1, 0.25 / peak)) : 1
        var pcm = [Int16](repeating: 0, count: count)
        for index in 0..<count {
            let start = min(samples.count - 1, Int(Double(index) * step))
            let end = min(samples.count, max(start + 1, Int(Double(index + 1) * step)))
            let value = samples[start..<end].reduce(0, +) / Float(end - start)
            pcm[index] = Int16(max(-1, min(1, value * gain)) * 32767).littleEndian
        }
        pcm.withUnsafeBytes { wave.append(contentsOf: $0) }
        return wave
    }
}
