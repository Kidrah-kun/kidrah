import Foundation

struct PocketVoiceEngine: Sendable {
    static let previewLine = "Hey, I'm K. Want to talk something through, or should we get started?"
    let workspace: URL

    private var root: URL { workspace.appending(path: ".build/pocket") }
    private var executable: URL {
        #if arch(arm64)
        let architecture = "aarch64"
        #else
        let architecture = "x86_64"
        #endif
        return root.appending(path: "pocket-tts-3.3.0-\(architecture)-apple-darwin/pocket-tts")
    }

    func hasVoice(_ name: String) -> Bool {
        FileManager.default.isExecutableFile(atPath: executable.path) &&
            FileManager.default.fileExists(atPath: sample(name).path)
    }

    func render(_ text: String, voice: String) throws -> Data {
        if text == Self.previewLine { return try Data(contentsOf: sample(voice)) }

        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let wave = folder.appending(path: "reply.wav")
        let child = Process()
        child.executableURL = executable
        child.arguments = ["generate", "--quiet", "--language", "english", "--voice", voice,
                           "--text", String(text.prefix(1200)), "--output-path", wave.path]
        let cache = root.appending(path: "hf")
        child.environment = ProcessInfo.processInfo.environment.merging([
            "HF_HOME": cache.path, "HF_HUB_CACHE": cache.appending(path: "hub").path,
            "HF_HUB_OFFLINE": "1", "HF_HUB_DISABLE_IMPLICIT_TOKEN": "1",
        ]) { _, value in value }
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        child.waitUntilExit()
        guard child.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
        return try Data(contentsOf: wave)
    }

    private func sample(_ voice: String) -> URL {
        root.appending(path: "samples").appending(path: voice + ".wav")
    }
}
