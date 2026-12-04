import Foundation

enum KidrahIdentity {
    static func reply(to question: String) -> String? {
        let text = question.lowercased().replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let pattern = #"^(?:(?:please|(?:can|could|would) you tell me|tell me) )*(?:who (?:is|was) your (?:parent|father|dad|daddy|creator)|who's your (?:parent|father|dad|daddy|creator)|who (?:your (?:parent|father|dad|daddy|creator) is|made you|created you)|what(?: is|'s) your (?:parent|father|dad|daddy|creator)'s name)$"#
        guard text.range(of: pattern, options: .regularExpression) != nil else { return nil }
        return "My parent is Hardik Hathwal."
    }
}

struct ToolEvent: Decodable {
    let tool: String
    let detail: String
}

struct Suggestion: Decodable {
    let label: String
    let status: String
    let value: String?

    var detail: String {
        switch status {
        case "ready": return value ?? ""
        case "missing": return "Needs your input"
        default: return "Review manually"
        }
    }
}

struct FailedField: Decodable {
    let label: String
    let detail: String
}

struct RunResult: Decodable {
    let filled: [String]
    let failed: [FailedField]
    let suggestions: [Suggestion]
    let trace: [ToolEvent]
    let limitReached: Bool

    var needsReview: Bool {
        limitReached || !failed.isEmpty || suggestions.contains { $0.status != "ready" }
    }

    var spokenSuggestions: String? {
        let ready = suggestions.filter { $0.status == "ready" && $0.value != nil }
        guard !ready.isEmpty else { return nil }
        let lines = ready.prefix(3).compactMap { suggestion -> String? in
            guard let value = suggestion.value else { return nil }
            let label = suggestion.label.isEmpty ? "This field" : String(suggestion.label.prefix(48))
            return "\(label): \(String(value.prefix(75)))."
        }
        let rest = ready.count > lines.count ? " The rest are in the panel." : ""
        return lines.joined(separator: " ") + rest
    }

    var spokenSummary: String {
        let suggestionsReady = suggestions.filter { $0.status == "ready" }.count
        let review = failed.count + suggestions.count - suggestionsReady
        var sentences: [String] = []
        if !filled.isEmpty {
            sentences.append(filled.count == 1 ? "I filled and checked one field." : "I filled and checked \(filled.count) fields.")
        }
        if suggestionsReady > 0 {
            sentences.append(suggestionsReady == 1 ? "I have one suggestion for you." : "I have \(suggestionsReady) suggestions for you.")
        }
        if review > 0 {
            sentences.append(review == 1 ? "One field needs your input." : "\(review) fields need your review.")
        }
        if limitReached { sentences.append("Click Kidrah again to check the remaining fields.") }
        return sentences.isEmpty ? "There were no empty fields I could help with." : sentences.joined(separator: " ")
    }
}

enum KidrahMood: String, CaseIterable {
    case calm = "Ready"
    case listening = "Listening"
    case thinking = "Thinking"
    case waiting = "Waiting for Chrome"
    case happy = "Finished"
    case concerned = "Needs your attention"
    case speaking = "Speaking"
}

struct RunState: Decodable {
    struct BrowserMotion: Decodable {
        let id: Int
        let direction: Int
    }
    let stage: String
    let message: String
    var result: RunResult? = nil
    var desktopCommand: String? = nil
    var source: String? = nil
    var recipient: String? = nil
    var draft: String? = nil
    var browserHost: String? = nil
    var browserMotion: BrowserMotion? = nil

    func mood(working: Bool, listening: Bool, speaking: Bool, hasError: Bool) -> KidrahMood {
        if speaking { return .speaking }
        if working || stage == "running" { return .thinking }
        if hasError || stage == "error" || stage == "offline" { return .concerned }
        if stage == "queued" { return .waiting }
        if stage == "done" { return result?.needsReview == true ? .concerned : .happy }
        return listening ? .listening : .calm
    }

    func reply(after previous: RunState, acknowledged: Bool = false) -> String? {
        guard acknowledged || stage != previous.stage || message != previous.message else { return nil }
        switch stage {
        case "queued":
            if message.hasPrefix("Open a form") { return "That is a different site. Open the approved form in Chrome and click Kidrah." }
            if message.contains("Waiting for the connected Chrome tab") { return nil }
            return "I’m ready. Click Kidrah once in Chrome to connect the form tab."
        case "done":
            return result?.spokenSummary
        case "error":
            return "I couldn’t finish that. Open Kidrah to see what happened."
        case "idle" where source != nil:
            return "Try asking me what to enter, or asking me to fill the form."
        default:
            return nil
        }
    }
}
