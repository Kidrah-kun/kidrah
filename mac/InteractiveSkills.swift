import Foundation
import Combine

enum SkillCommand: Equatable {
    case startFocus(Int)
    case pauseFocus, resumeFocus, stopFocus, focusStatus
    case addTask(String), completeTask(String), listTasks
    case choose([String])

    static func parse(_ raw: String) -> Self? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let command = text.lowercased().trimmingCharacters(in: .punctuationCharacters)
        switch command {
        case "start focus", "start a focus session", "focus shuru karo", "ध्यान सत्र शुरू करो": return .startFocus(25)
        case "pause focus", "pause focus session": return .pauseFocus
        case "resume focus", "resume focus session": return .resumeFocus
        case "stop focus", "end focus", "stop focus session", "end focus session": return .stopFocus
        case "focus status", "how much focus time is left": return .focusStatus
        case "list tasks", "show my tasks", "what's on my list", "mere tasks dikhao": return .listTasks
        case "flip a coin", "toss a coin", "coin flip karo": return .choose(["Heads", "Tails"])
        default: break
        }
        if let value = payload(in: text, after: #"^(?:start (?:a )?focus(?: session)? for|focus for)\s+"#),
           case .timer(let seconds)? = QuickCommand.parse("Timer for " + value),
           seconds % 60 == 0, (1...120).contains(seconds / 60) {
            return .startFocus(seconds / 60)
        }
        if let title = payload(in: text, after: #"^(?:add (?:a )?task|add to my list|task add karo|काम जोड़ो)(?:\s*[:：-]\s*|\s+)"#) {
            return .addTask(title)
        }
        if let title = payload(in: text, after: #"^(?:complete task|finish task|check off)(?:\s*[:：-]\s*|\s+)"#) {
            return .completeTask(title)
        }
        if let value = payload(in: text, after: #"^(?:pick between|choose between|pick for me)(?:\s*[:：-]\s*|\s+)"#) {
            return .choose(options(in: value))
        }
        return nil
    }

    static func options(in text: String) -> [String] {
        text.replacingOccurrences(of: #"(?i)\s+or\s+"#, with: ",", options: .regularExpression)
            .components(separatedBy: CharacterSet(charactersIn: ",\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }
    }

    private static func payload(in text: String, after prefix: String) -> String? {
        guard let range = text.range(of: prefix, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let value = text[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

@MainActor
final class InteractiveSkills: ObservableObject {
    struct ChecklistItem: Identifiable, Codable, Equatable {
        let id: UUID
        let title: String
        var done: Bool
    }

    struct FocusSession: Equatable {
        let length: TimeInterval
        var end: Date?
        var pausedTime: TimeInterval

        func remaining(at now: Date = .now) -> TimeInterval {
            max(0, end?.timeIntervalSince(now) ?? pausedTime)
        }
    }

    @Published private(set) var checklist: [ChecklistItem] = []
    @Published private(set) var focus: FocusSession?
    @Published private(set) var focusNotice: String?
    @Published private(set) var lastChoice: String?
    var onAlert: ((String) -> Void)?
    var onChoice: (() -> Void)?
    private let file: URL
    private var alarm: Task<Void, Never>?

    init(file: URL) {
        self.file = file
        if let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([ChecklistItem].self, from: data) {
            checklist = saved
        }
    }

    func run(_ command: SkillCommand) -> String {
        switch command {
        case .startFocus(let minutes):
            guard (1...120).contains(minutes) else { return "Choose a focus session from 1 to 120 minutes." }
            guard focus == nil else { return "A focus session is already open. Resume it or end it before starting another." }
            let seconds = TimeInterval(minutes * 60)
            focusNotice = nil
            focus = FocusSession(length: seconds, end: .now.addingTimeInterval(seconds), pausedTime: seconds)
            scheduleAlarm(in: seconds)
            return "Focus started for \(minutes) minute\(minutes == 1 ? "" : "s")."
        case .pauseFocus:
            guard var session = focus, session.end != nil else { return "There’s no running focus session to pause." }
            session.pausedTime = session.remaining()
            guard session.pausedTime > 0 else {
                finishFocus()
                return "Your focus session just finished."
            }
            session.end = nil
            alarm?.cancel()
            focus = session
            return "Focus paused."
        case .resumeFocus:
            guard var session = focus, session.end == nil else { return "There’s no paused focus session to resume." }
            session.end = .now.addingTimeInterval(session.pausedTime)
            focus = session
            scheduleAlarm(in: session.pausedTime)
            return "Focus resumed."
        case .stopFocus:
            guard focus != nil else { return "There’s no active focus session." }
            focus = nil
            alarm?.cancel()
            return "Focus ended."
        case .focusStatus:
            guard let focus else { return "There’s no active focus session." }
            let seconds = max(1, Int(ceil(focus.remaining())))
            let status = focus.end == nil ? "Focus is paused" : "Focus time left"
            return "\(status). \(QuickTools.describe(seconds))."
        case .addTask(let title):
            let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value.count <= 180 else { return "Give the task a name of up to 180 characters." }
            guard checklist.count < 200 else { return "Your checklist is full." }
            guard !checklist.contains(where: { !$0.done && $0.title.caseInsensitiveCompare(value) == .orderedSame }) else {
                return "That task is already on your list."
            }
            guard save([ChecklistItem(id: UUID(), title: value, done: false)] + checklist) else {
                return "I couldn’t save that task."
            }
            return "Added to your list: \(value)."
        case .completeTask(let title):
            let open = checklist.filter { !$0.done }
            let exact = open.first { $0.title.caseInsensitiveCompare(title) == .orderedSame }
            let trimmed = open.filter {
                $0.title.trimmingCharacters(in: .punctuationCharacters)
                    .caseInsensitiveCompare(title.trimmingCharacters(in: .punctuationCharacters)) == .orderedSame
            }
            guard let item = exact ?? (trimmed.count == 1 ? trimmed.first : nil) else {
                return "I couldn’t find an open task with that name."
            }
            return toggle(item.id)
        case .listTasks:
            let titles = checklist.filter { !$0.done }.map(\.title)
            return titles.isEmpty ? "Your checklist is clear." : "Still to do: " + titles.prefix(6).joined(separator: ", ") + "."
        case .choose(let options):
            var seen = Set<String>()
            let distinct = options.filter { seen.insert($0.lowercased()).inserted }
            guard (2...12).contains(distinct.count), distinct.allSatisfy({ !$0.isEmpty && $0.count <= 90 }),
                  let choice = distinct.randomElement() else {
                return "Give me two to twelve different options."
            }
            lastChoice = choice
            onChoice?()
            return "My pick: \(choice)."
        }
    }

    func toggle(_ id: UUID) -> String {
        guard let index = checklist.firstIndex(where: { $0.id == id }) else { return "That task is unavailable." }
        var next = checklist
        next[index].done.toggle()
        guard save(next) else { return "I couldn’t update that task." }
        return next[index].done ? "Checked off: \(next[index].title)." : "Reopened: \(next[index].title)."
    }

    func clearCompleted() -> String {
        guard save(checklist.filter { !$0.done }) else { return "I couldn’t clear completed tasks." }
        return "Completed tasks cleared."
    }

    private func save(_ next: [ChecklistItem]) -> Bool {
        do {
            try JSONEncoder().encode(next).write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            checklist = next
            return true
        } catch {
            return false
        }
    }

    private func scheduleAlarm(in seconds: TimeInterval) {
        alarm?.cancel()
        alarm = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.finishFocus()
        }
    }

    private func finishFocus() {
        alarm?.cancel()
        focus = nil
        alarm = nil
        let message = "Focus complete. Take a moment to stretch."
        focusNotice = message
        onAlert?(message)
    }
}
