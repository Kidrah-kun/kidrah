import Foundation

enum ChatService: String, Equatable {
    case messages, whatsapp
}

enum CommunicationCommand: Equatable {
    case open(ChatService, recipient: String)
    case send(ChatService, recipient: String, text: String)
    case sendDraft(ChatService, recipient: String)
    case discord(DiscordAction, explicit: Bool)

    enum DiscordAction: Equatable {
        case mute(Bool), deafen(Bool), leave, join(String)
    }

    static func parse(_ input: String) -> Self? {
        let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = input.lowercased().trimmingCharacters(in: .punctuationCharacters)
        let discordNamed = key.contains("discord")
        switch key {
        case "mute me", "mute me on discord", "mute discord": return .discord(.mute(true), explicit: discordNamed)
        case "unmute me", "unmute me on discord", "unmute discord": return .discord(.mute(false), explicit: discordNamed)
        case "deafen", "deafen me on discord": return .discord(.deafen(true), explicit: discordNamed)
        case "undeafen", "undeafen me on discord": return .discord(.deafen(false), explicit: discordNamed)
        case "leave discord voice", "leave the discord call", "leave the call", "hang up": return .discord(.leave, explicit: discordNamed)
        default: break
        }
        if let parts = capture(#"(?i)^join\s+(?:the\s+)?(.+?)\s+(?:discord\s+)?voice(?:\s+channel)?(?:\s+on discord)?[.!?]?$"#, input),
           let target = cleanName(parts[0]) {
            return .discord(.join(target), explicit: discordNamed)
        }
        if let parts = capture(#"(?i)^send\s+(?:the\s+|my\s+)?draft\s+to\s+(.+?)\s+(?:in|on|via)\s+(messages|imessage|whatsapp)[.!?]?$"#, input),
           let service = service(parts[1]), let target = cleanName(parts[0]) {
            return .sendDraft(service, recipient: target)
        }
        // Quoted messages disambiguate the destination from text containing "to" or "on".
        if let parts = capture(#"(?i)^send\s+(?:a\s+message\s+)?to\s+(.+?)\s+(?:in|on|via)\s+(messages|imessage|whatsapp)\s+saying\s+(.+)$"#, input),
           let service = service(parts[1]), let target = cleanName(parts[0]), let text = cleanMessage(parts[2]) {
            return .send(service, recipient: target, text: text)
        }
        if let parts = capture(#"(?i)^send\s+[“"]([^”"]+)[”"]\s+to\s+(.+?)\s+(?:in|on|via)\s+(messages|imessage|whatsapp)[.!?]?$"#, input),
           let service = service(parts[2]), let target = cleanName(parts[1]), let text = cleanMessage(parts[0]) {
            return .send(service, recipient: target, text: text)
        }
        if let parts = capture(#"(?i)^open\s+(?:my\s+)?(?:chat|conversation|dm)\s+with\s+(.+?)\s+(?:in|on)\s+(messages|imessage|whatsapp)(?:\s+and\s+send\s+[“"]([^”"]+)[”"])?[.!?]?$"#, input),
           let service = service(parts[1]), let target = cleanName(parts[0]) {
            if parts[2].isEmpty { return .open(service, recipient: target) }
            if let text = cleanMessage(parts[2]) { return .send(service, recipient: target, text: text) }
        }
        return nil
    }

    private static func service(_ raw: String) -> ChatService? {
        raw.lowercased() == "imessage" ? .messages : ChatService(rawValue: raw.lowercased())
    }

    static func phone(_ raw: String) -> String? {
        let digits = raw.filter { $0.isASCII && $0.isNumber }
        guard raw.hasPrefix("+"), (8...15).contains(digits.count),
              raw.dropFirst().allSatisfy({ ($0.isASCII && $0.isNumber) || " -()".contains($0) }) else { return nil }
        return digits
    }

    private static func cleanName(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"“”")))
        guard !value.isEmpty, value.count <= 140,
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return value
    }

    private static func cleanMessage(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 1_200,
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return value
    }

    private static func capture(_ pattern: String, _ text: String) -> [String]? {
        let re = try! NSRegularExpression(pattern: pattern)
        guard let match = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }
}
