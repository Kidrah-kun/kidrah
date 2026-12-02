import AVFoundation

struct KidrahVoiceOption: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let style: String
    let speaker: Int?

    var pocketVoice: String? { id.hasPrefix("pocket:") ? String(id.dropFirst(7)) : nil }
    var droidVoice: DroidVoice? { id.hasPrefix("droid:") ? DroidVoice(rawValue: String(id.dropFirst(6))) : nil }

    static let droids = DroidVoice.allCases.map {
        KidrahVoiceOption(id: "droid:" + $0.rawValue, label: $0.label, style: $0.style, speaker: nil)
    }

    static let pocket: [KidrahVoiceOption] = [
        ("Marius", "marius"), ("Jean", "jean"), ("Javert", "javert"),
        ("Charles", "charles"), ("George", "george"), ("Michael", "michael"),
        ("Paul", "paul"), ("Stuart", "stuart_bell"), ("Peter", "peter_yearsley"),
        ("Bill", "bill_boerst"),
    ].map { KidrahVoiceOption(id: "pocket:" + $0.1, label: $0.0, style: "Pocket TTS", speaker: nil) }

    static let neural: [KidrahVoiceOption] = [
        ("Michael", 16, "American English"),
        ("Liam", 15, "American English"),
        ("Eric", 13, "American English"),
        ("Adam", 11, "American English"),
        ("Echo", 12, "American English"),
        ("Fenrir", 14, "American English"),
        ("Onyx", 17, "American English"),
        ("Puck", 18, "American English"),
        ("Santa", 19, "American English"),
        ("Daniel", 24, "British English"),
        ("Fable", 25, "British English"),
        ("George", 26, "British English"),
        ("Lewis", 27, "British English"),
    ].map { KidrahVoiceOption(id: "kokoro:\($0.1)", label: $0.0, style: $0.2 + " · Kokoro", speaker: $0.1) }

    static func installedSystemVoices() -> [KidrahVoiceOption] {
        let voices = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.hasPrefix("en-") && $0.gender == .male &&
            !$0.identifier.hasPrefix("com.apple.eloquence.") &&
            !$0.identifier.hasPrefix("com.apple.speech.synthesis.voice.")
        }.sorted {
            if $0.quality.rawValue != $1.quality.rawValue { return $0.quality.rawValue > $1.quality.rawValue }
            return $0.name < $1.name
        }
        return voices.map { voice in
            let region = Locale(identifier: "en").localizedString(forIdentifier: voice.language) ?? voice.language
            let quality = voice.quality == .premium ? " · Premium" : voice.quality == .enhanced ? " · Enhanced" : ""
            return KidrahVoiceOption(id: voice.identifier, label: voice.name, style: region + quality, speaker: nil)
        }
    }
}

struct KokoroVoiceEngine: Sendable {
    let workspace: URL

    private var python: URL { workspace.appending(path: ".build/voices/runtime/bin/python") }
    private var script: URL { workspace.appending(path: "scripts/speak-kokoro.py") }

    var ready: Bool {
        guard FileManager.default.isExecutableFile(atPath: python.path) else { return false }
        let variants = [("kokoro-int8-multi-lang-v1_0", "model.int8.onnx"),
                        ("kokoro-multi-lang-v1_0", "model.onnx")]
        return variants.contains { folder, weights in
            let model = workspace.appending(path: ".build/voices").appending(path: folder)
            return [weights, "voices.bin", "tokens.txt", "lexicon-us-en.txt", "espeak-ng-data/phondata"].allSatisfy {
                FileManager.default.fileExists(atPath: model.appending(path: $0).path)
            }
        }
    }

    func render(_ text: String, speaker: Int) throws -> Data {
        let child = Process()
        child.executableURL = python
        child.arguments = [script.path, String(speaker)]
        let input = Pipe()
        let output = Pipe()
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        try child.run()
        try input.fileHandleForWriting.write(contentsOf: Data(text.prefix(2400).utf8))
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        guard child.terminationStatus == 0, data.count > 44 else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }
}
