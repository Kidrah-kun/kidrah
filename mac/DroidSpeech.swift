import Foundation

enum DroidVoice: String, CaseIterable, Sendable {
    case chirp, pebble, pip

    var label: String {
        switch self {
        case .chirp: "K’s Droid"
        case .pebble: "Pebble"
        case .pip: "Pip"
        }
    }

    var style: String {
        switch self {
        case .chirp: "Playful whistles · Captions"
        case .pebble: "Soft, lower chirps"
        case .pip: "Bright, bouncy chirps"
        }
    }

    var pitch: Double {
        switch self {
        case .chirp: 820
        case .pebble: 580
        case .pip: 1050
        }
    }
}

struct DroidSpeech: Sendable {
    struct Caption: Sendable {
        let text: String
        let start: TimeInterval
    }

    let wave: Data
    let captions: [Caption]

    static func render(_ text: String, voice: DroidVoice) -> Self {
        let rate = 22_050
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        var samples = [Int16]()
        var captions = [Caption]()
        for (index, word) in words.enumerated() {
            if index.isMultiple(of: 4) {
                captions.append(Caption(text: words[index..<min(index + 4, words.count)].joined(separator: " "),
                                        start: Double(samples.count) / Double(rate)))
            }
            let glyphs = word.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
            let count = glyphs.count > 6 ? 3 : glyphs.count > 3 ? 2 : 1
            let question = word.hasSuffix("?")
            let phraseEnd = word.last.map { "!?।.".contains($0) } ?? false
            let seed = glyphs.reduce(UInt32(0)) { ($0 &* 31) &+ $1.value }
            for note in 0..<count {
                let variation = Double((seed >> (note * 4)) & 7)
                let pitch = voice.pitch * (0.76 + variation * 0.078)
                let glide = question ? 0.62 : note.isMultiple(of: 2) ? 0.29 + variation * 0.05 : -0.27
                let duration = 0.095 + variation * 0.006 + (phraseEnd && note == count - 1 ? 0.045 : 0)
                let frames = Int(duration * Double(rate))
                var phase = 0.0
                for frame in 0..<frames {
                    let progress = Double(frame) / Double(frames)
                    let elapsed = Double(frame) / Double(rate)
                    let slide = sin(progress * .pi / 2)
                    let tone = pitch * (1 + glide * slide + 0.021 * sin(elapsed * 64))
                    phase += 2 * .pi * tone / Double(rate)
                    let attack = min(1, elapsed / 0.012)
                    let decay = min(1, (duration - elapsed) / 0.033)
                    let overtones = sin(phase) + 0.13 * sin(phase * 2.01 + 0.31 * sin(progress * 15))
                        + 0.07 * sin(phase * 3)
                    samples.append(Int16(overtones * 5700 * attack * decay))
                }
                samples.append(contentsOf: repeatElement(0, count: Int(Double(rate) * 0.021)))
            }
            let gap = index % 4 == 3 ? 0.37 : phraseEnd ? 0.18 : 0.042
            samples.append(contentsOf: repeatElement(0, count: Int(Double(rate) * gap)))
        }
        samples.append(contentsOf: repeatElement(0, count: rate / 4))
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        append(UInt32(36 + samples.count * 2))
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(rate))
        append(UInt32(rate * 2))
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(UInt32(samples.count * 2))
        for sample in samples { append(sample) }
        return Self(wave: data, captions: captions)
    }
}
