import AVFoundation

struct OfflineSpeech: Sendable {
    struct Transcript: Sendable {
        let text: String
        let language: String?
    }

    private let binary = ["/opt/homebrew/bin/whisper-cli", "/usr/local/bin/whisper-cli"]
        .first(where: FileManager.default.isExecutableFile(atPath:))
    private let model: URL
    #if KIDRAH_WHISPER
    private let session = WhisperSession()
    #endif

    init(workspace: URL) {
        model = workspace.appending(path: ".build/speech/ggml-large-v3-turbo-q5_0.bin")
    }

    var ready: Bool { binary != nil && FileManager.default.isReadableFile(atPath: model.path) }

    func prepare() {
        #if KIDRAH_WHISPER
        if ready { session.prepare(model: model) }
        #endif
    }

    func transcribe(_ audio: Data, fullContext: Bool = false) throws -> Transcript {
        guard let binary, ready else { throw CocoaError(.fileNoSuchFile) }
        #if KIDRAH_WHISPER
        if let result = session.transcribe(audio, model: model, fullContext: fullContext) {
            return Transcript(text: Self.clean(result.text), language: result.language)
        }
        #endif
        let directory = FileManager.default.temporaryDirectory.appending(path: "kidrah-speech-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let result = directory.appending(path: "transcript")
        do {
            return try run(audio, executable: binary, result: result, cpuOnly: false)
        } catch {
            return try run(audio, executable: binary, result: result, cpuOnly: true)
        }
    }

    private func run(_ audio: Data, executable: String, result: URL, cpuOnly: Bool) throws -> Transcript {
        let process = Process()
        let input = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-m", model.path, "-f", "-", "-l", "auto", "-np",
                             "--prompt", "K, Hey K, Kidrah, हे के, किडराह।",
                             "-nt", "-oj", "-of", result.path, "-bs", "1", "-bo", "1", "-nf"]
            + (cpuOnly ? ["-ng"] : [])
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 18, execute: timeout)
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
        return Transcript(text: Self.clean(response.transcription.map(\.text).joined(separator: " ")), language: response.result.language)
    }

    private static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: #"\[[^\]]*\]|\([^)]*\)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct WhisperOutput: Decodable {
        struct Result: Decodable { let language: String? }
        struct Segment: Decodable { let text: String }
        let result: Result
        let transcription: [Segment]
    }
}

#if KIDRAH_WHISPER
// Whisper's context is shared across utterances and can only be used by one decoder at a time.
private final class WhisperSession: @unchecked Sendable {
    private let lock = NSLock()
    private var context: OpaquePointer?
    private var attempted = false

    deinit {
        if let context { kidrah_whisper_close(context) }
    }

    func prepare(model: URL) {
        lock.withLock { load(model) }
    }

    func transcribe(_ wave: Data, model: URL, fullContext: Bool) -> (text: String, language: String?)? {
        lock.withLock {
            load(model)
            // The microphone sink writes 16 kHz mono PCM with a fixed 44-byte WAV header.
            guard let context, wave.count > 44, wave.count.isMultiple(of: 2) else { return nil }
            var text = [CChar](repeating: 0, count: 4096)
            var detected = [CChar](repeating: 0, count: 8)
            let status = wave.withUnsafeBytes { bytes in
                guard let start = bytes.bindMemory(to: UInt8.self).baseAddress else { return -1 as Int32 }
                return kidrah_whisper_decode(context, start.advanced(by: 44), Int32((wave.count - 44) / 2),
                                             fullContext ? 1 : 0, &text, text.count, &detected)
            }
            guard status == 0 else { return nil }
            let code = String(decoding: detected.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            return (String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self),
                    code.isEmpty ? nil : code)
        }
    }

    private func load(_ model: URL) {
        guard !attempted else { return }
        attempted = true
        context = kidrah_whisper_open(model.path)
    }
}
#endif

// AVAudioEngine serializes the tap callbacks. One sink emits at most one utterance.
final class UtteranceAudioSink: @unchecked Sendable {
    private let rate: Double
    private let emit: @Sendable (Data) -> Void
    private let onSpeech: (@Sendable () -> Void)?
    private var preRoll: [Float] = []
    private var samples: [Float] = []
    private var voiced = 0
    private var silence = 0
    private var sent = false
    private var floor: Float = 0.002
    private var hasReportedOnset = false
    private var recentVoice = 0
    private var settlingFrames: Int

    init(rate: Double, onSpeech: (@Sendable () -> Void)? = nil, emit: @escaping @Sendable (Data) -> Void) {
        self.rate = rate
        self.emit = emit
        self.onSpeech = onSpeech
        settlingFrames = onSpeech == nil ? 0 : Int(rate * 0.16)
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard !sent, let channel = buffer.floatChannelData?.pointee, buffer.frameLength > 0 else { return }
        let chunk = UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
        let rms = sqrt(chunk.reduce(Float(0)) { $0 + $1 * $1 } / Float(chunk.count))
        if settlingFrames > 0 {
            settlingFrames -= chunk.count
            return
        }
        let lookingForInterruption = onSpeech != nil && !hasReportedOnset
        let isVoiced = rms > (lookingForInterruption ? max(0.016, floor * 3) : max(0.003, min(0.012, floor * 2.3)))
        if samples.isEmpty && !isVoiced {
            floor = min(0.018, floor * 0.97 + rms * 0.03)
            preRoll.append(contentsOf: chunk)
            let excess = preRoll.count - Int(rate * 0.24)
            if excess > 0 { preRoll.removeFirst(excess) }
            return
        }
        if samples.isEmpty {
            samples = preRoll
            preRoll.removeAll(keepingCapacity: true)
        }
        samples.append(contentsOf: chunk)
        if isVoiced {
            voiced += chunk.count
            recentVoice += chunk.count
            silence = 0
        } else {
            silence += chunk.count
            if silence > Int(rate * 0.075) { recentVoice = 0 }
        }
        if lookingForInterruption, recentVoice >= Int(rate * 0.19) {
            hasReportedOnset = true
            onSpeech?()
        }
        let pause = onSpeech == nil ? 0.46 : 0.7
        guard silence >= Int(rate * pause) || samples.count >= Int(rate * 15) else { return }
        guard voiced >= Int(rate * 0.075), onSpeech == nil || hasReportedOnset else {
            samples.removeAll(keepingCapacity: true)
            voiced = 0
            silence = 0
            recentVoice = 0
            return
        }
        sent = true
        emit(Self.wave(samples, rate: rate))
    }

    private static func wave(_ samples: [Float], rate: Double) -> Data {
        let outputRate = 16_000
        let count = Int(Double(samples.count) * Double(outputRate) / rate)
        var wave = Data("RIFF".utf8)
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
        for index in 0..<count {
            let start = min(samples.count - 1, Int(Double(index) * step))
            let end = min(samples.count, max(start + 1, Int(Double(index + 1) * step)))
            let value = samples[start..<end].reduce(0, +) / Float(end - start)
            write(Int16(max(-1, min(1, value)) * 32767))
        }
        return wave
    }
}
