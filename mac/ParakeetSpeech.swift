import Darwin
import Foundation

final class ParakeetSpeech: @unchecked Sendable {
    private struct Response: Decodable { let text: String? }
    private let python: URL
    private let model: URL
    private let script: URL
    private let lock = NSLock()
    private var worker: (process: Process, input: FileHandle, output: FileHandle)?
    private var lastFailure: ContinuousClock.Instant?

    init(workspace: URL) {
        let folder = workspace.appending(path: ".build/speech/parakeet")
        python = folder.appending(path: "venv/bin/python")
        model = folder.appending(path: "model")
        script = workspace.appending(path: "scripts/transcribe-parakeet.py")
    }

    var ready: Bool {
        FileManager.default.isExecutableFile(atPath: python.path) &&
            FileManager.default.isReadableFile(atPath: model.appending(path: "config.json").path) &&
            FileManager.default.isReadableFile(atPath: model.appending(path: "model.safetensors").path) &&
            FileManager.default.isReadableFile(atPath: script.path)
    }

    deinit { disconnect() }

    func prepare() {
        lock.withLock { _ = start() }
    }

    func transcribe(_ wave: Data) -> String? {
        guard (44 + 512...44 + 480_000).contains(wave.count), wave.count.isMultiple(of: 2) else { return nil }
        return lock.withLock {
            guard start(), let worker else { return nil }
            let timer = DispatchWorkItem {
                if worker.process.isRunning { worker.process.terminate() }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 8, execute: timer)
            defer { timer.cancel() }
            do {
                let line = Data(wave.dropFirst(44)).base64EncodedString() + "\n"
                try worker.input.write(contentsOf: Data(line.utf8))
                var response = Data()
                var chunk = [UInt8](repeating: 0, count: 1_024)
                while response.count < 20_000 {
                    let count = chunk.withUnsafeMutableBytes { bytes in
                        Darwin.read(worker.output.fileDescriptor, bytes.baseAddress, bytes.count)
                    }
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { break }
                    response.append(contentsOf: chunk.prefix(count))
                    if response.last == 10 {
                        return try JSONDecoder().decode(Response.self, from: response).text
                    }
                }
            } catch { }
            disconnect()
            lastFailure = .now
            return nil
        }
    }

    private func start() -> Bool {
        if let worker, worker.process.isRunning { return true }
        guard ready, lastFailure.map({ $0.duration(to: .now) > .seconds(30) }) ?? true else { return false }
        disconnect()
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = python
        process.arguments = ["-u", script.path, model.path]
        process.environment = ["PATH": "/usr/bin:/bin", "HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1",
                               "HF_HUB_DISABLE_TELEMETRY": "1", "PYTHONNOUSERSITE": "1"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            lastFailure = .now
            return false
        }
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        worker = (process, input.fileHandleForWriting, output.fileHandleForReading)
        return true
    }

    private func disconnect() {
        guard let worker else { return }
        self.worker = nil
        try? worker.input.close()
        try? worker.output.close()
        if worker.process.isRunning { worker.process.terminate() }
    }
}
