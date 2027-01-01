import Foundation
import Combine

enum QuickCommand: Equatable {
    case timer(Int)
    case timerStatus
    case cancelTimers
    case note(String)
    case readNotes

    static func parse(_ raw: String) -> QuickCommand? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = text.lowercased().trimmingCharacters(in: .punctuationCharacters)
        if ["read my notes", "show my notes", "list my notes", "read notes", "list notes"].contains(normalized) {
            return .readNotes
        }
        if ["how much time is left", "show timers", "how much time is left on my timer", "timer status"].contains(normalized) {
            return .timerStatus
        }
        if ["cancel timer", "cancel my timer", "cancel all timers", "cancel timers", "stop the timer"].contains(normalized) {
            return .cancelTimers
        }
        let notePrefix = #"(?i)^(?:please\s+)?(?:take a note|make a note|save a note|note down|write down|note to self|note)\s*[:,-]?\s+"#
        if let prefix = text.range(of: notePrefix, options: .regularExpression) {
            let note = text[prefix.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !note.isEmpty { return .note(note) }
        }
        let timerPrefix = #"^(?:please\s+)?(?:(?:set|start)\s+(?:a\s+|the\s+|my\s+)?timer(?:\s+for)?\s+|timer\s+(?:for\s+)?)"#
        guard let prefix = normalized.range(of: timerPrefix, options: .regularExpression),
              let seconds = duration(String(normalized[prefix.upperBound...])) else { return nil }
        return .timer(seconds)
    }

    private static func duration(_ text: String) -> Int? {
        let cleaned = text.replacingOccurrences(of: #"[,-]|\band\b"#, with: " ", options: .regularExpression)
        let pattern = #"\b([0-9]+|[a-z]+(?:\s+[a-z]+)?)\s+(hours?|hrs?|minutes?|mins?|seconds?|secs?)\b"#
        guard let matcher = try? NSRegularExpression(pattern: pattern) else { return nil }
        var seconds = 0
        var end = cleaned.startIndex
        for match in matcher.matches(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)) {
            guard let range = Range(match.range, in: cleaned),
                  cleaned[end..<range.lowerBound].trimmingCharacters(in: .whitespaces).isEmpty,
                  let quantity = Range(match.range(at: 1), in: cleaned),
                  let unit = Range(match.range(at: 2), in: cleaned),
                  let value = number(String(cleaned[quantity])), (1...1440).contains(value) else { return nil }
            let factor = cleaned[unit].hasPrefix("h") ? 3600 : cleaned[unit].hasPrefix("m") ? 60 : 1
            seconds += value * factor
            end = range.upperBound
        }
        guard cleaned[end...].trimmingCharacters(in: .whitespaces).isEmpty, (1...86400).contains(seconds) else { return nil }
        return seconds
    }

    private static func number(_ text: String) -> Int? {
        if let numeric = Int(text) { return numeric }
        if text == "a" || text == "an" { return 1 }
        let values = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                      "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
        if let value = values.firstIndex(of: text) { return value }
        let tens = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60,
                    "seventy": 70, "eighty": 80, "ninety": 90]
        let words = text.split(separator: " ")
        guard let first = words.first, let base = tens[String(first)] else { return nil }
        if words.count == 1 { return base }
        guard words.count == 2, let value = values.firstIndex(of: String(words[1])), (1...9).contains(value) else {
            return nil
        }
        return base + value
    }
}

@MainActor
final class QuickTools: ObservableObject {
    struct Note: Codable, Identifiable {
        let id = UUID()
        let text: String
        let createdAt: Date

        private enum CodingKeys: String, CodingKey { case text, createdAt }
    }

    struct Countdown: Identifiable {
        let id = UUID()
        let end: Date
    }

    @Published private(set) var notes: [Note] = []
    @Published private(set) var timers: [Countdown] = []
    @Published private(set) var lastAlert: String?
    var onAlert: ((String) -> Void)?
    private let file: URL
    private var tasks: [UUID: Task<Void, Never>] = [:]

    init(file: URL) {
        self.file = file
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([Note].self, from: data) {
            notes = saved
        }
    }

    func run(_ command: QuickCommand) -> String {
        switch command {
        case .timer(let seconds):
            guard timers.count < 16 else { return "You already have sixteen timers running." }
            let timer = Countdown(end: .now.addingTimeInterval(Double(seconds)))
            timers.append(timer)
            lastAlert = nil
            let description = Self.describe(seconds)
            tasks[timer.id] = Task {
                do {
                    try await Task.sleep(for: .seconds(seconds))
                } catch {
                    return
                }
                timers.removeAll { $0.id == timer.id }
                tasks.removeValue(forKey: timer.id)
                let message = "Your \(description) timer is done."
                lastAlert = message
                onAlert?(message)
            }
            return "I started a timer for \(description)."
        case .timerStatus:
            guard !timers.isEmpty else { return "There are no active timers." }
            let remaining = timers.map { max(1, Int(ceil($0.end.timeIntervalSinceNow))) }.sorted().map(Self.describe)
            return "Time left on your timers. " + remaining.joined(separator: ". ") + "."
        case .cancelTimers:
            guard !timers.isEmpty else { return "There are no active timers to cancel." }
            tasks.values.forEach { $0.cancel() }
            tasks.removeAll()
            timers.removeAll()
            return "I cancelled your active timers."
        case .note(let text):
            guard notes.count < 500 else { return "Your notes are full. Open notes.local.json to make room." }
            let next = [Note(text: String(text.prefix(500)), createdAt: .now)] + notes
            do {
                let encoded = try JSONEncoder().encode(next)
                try encoded.write(to: file, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                notes = next
                return "I saved that note."
            } catch {
                return "I couldn’t save the note. Try again."
            }
        case .readNotes:
            guard !notes.isEmpty else { return "You haven’t saved any notes yet." }
            let recent = notes.prefix(3).enumerated().map { index, note in
                "Note \(index + 1): \(note.text.prefix(180))"
            }
            return recent.joined(separator: "\n") + (notes.count > 3 ? "\nOlder notes are in the panel." : "")
        }
    }

    static func describe(_ seconds: Int) -> String {
        let parts = [(seconds / 3600, "hour"), ((seconds / 60) % 60, "minute"), (seconds % 60, "second")]
        return parts.filter { $0.0 != 0 }.map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
            .joined(separator: " and ")
    }
}

// Pure, local responses only. Keep actions that require approval in their own routers.
enum LocalResponseSkills {
    static let handlers: [@Sendable (String, Date) -> String?] = [
        { request, now in
            guard ["what time is it", "current time", "tell me the time"].contains(request) else { return nil }
            return now.formatted(date: .omitted, time: .shortened)
        },
        { request, now in
            guard ["what day is it", "today's date", "what is today's date"].contains(request) else { return nil }
            return now.formatted(date: .complete, time: .omitted)
        }
    ]

    static func reply(_ input: String, now: Date = .now) -> String? {
        let text = input.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        for handler in handlers {
            if let result = handler(text, now) { return result }
        }
        return nil
    }
}
