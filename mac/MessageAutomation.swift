import AppKit

@MainActor
enum MessageAutomation {
    static func open(_ service: ChatService, recipient: String) async -> Bool {
        if let number = CommunicationCommand.phone(recipient) {
            var address = URLComponents()
            switch service {
            case .messages:
                address.scheme = "sms"
                address.path = "+" + number
            case .whatsapp:
                address.scheme = "whatsapp"
                address.host = "send"
                address.queryItems = [URLQueryItem(name: "phone", value: number)]
            }
            let bundle = service == .messages ? "com.apple.MobileSMS" : "net.whatsapp.WhatsApp"
            guard let url = address.url, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return false }
            return (try? await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init())) != nil
        }
        return await ChatAccessibility.open(service, recipient: recipient)
    }

    static func send(_ service: ChatService, recipient: String, text: String) async -> String? {
        switch service {
        case .messages:
            return await sendInMessages(to: recipient, text: text)
        case .whatsapp:
            return await ChatAccessibility.sendWhatsApp(to: recipient, text: text) ? recipient : nil
        }
    }

    // Messages resolves an existing conversation or a unique participant inside its own account.
    // Group selection requires an exact name. A participant match never selects a group chat.
    private static func sendInMessages(to recipient: String, text: String) async -> String? {
        let target = CommunicationCommand.phone(recipient).map { "+" + $0 } ?? recipient
        let direct = CommunicationCommand.phone(recipient) != nil ||
            target.range(of: #"^[^\s@]+@[^\s@]+\.[^\s@]+$"#, options: .regularExpression) != nil
        let script = """
        with timeout of 8 seconds
            tell application "/System/Applications/Messages.app"
                set requestedRecipient to \(NativeAutomation.string(target))
                set messageBody to \(NativeAutomation.string(text))
                if \(direct) then
                    set enabledAccounts to (every account whose enabled is true and service type is iMessage)
                    if (count of enabledAccounts) is not 1 then return "unresolved"
                    set destination to participant requestedRecipient of (item 1 of enabledAccounts)
                else
                    set matches to (every chat whose name is requestedRecipient)
                    if (count of matches) > 1 then return "ambiguous"
                    if (count of matches) is 1 then
                        set destination to item 1 of matches
                    else
                        set matches to (every participant whose full name is requestedRecipient)
                        if (count of matches) is not 1 then return "unresolved"
                        set destination to item 1 of matches
                    end if
                end if
                send messageBody to destination
                return "accepted"
            end tell
        end timeout
        """
        return await NativeAutomation.run(script) == "accepted" ? recipient : nil
    }
}
