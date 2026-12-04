import AppKit
import ApplicationServices
import Carbon

@MainActor
struct AppAccessibility {
    let application: NSRunningApplication
    private let root: AXUIElement
    var isFrontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier
    }

    static func activate(_ bundle: String) async -> AppAccessibility? {
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) ?? messagesURL(bundle),
              let app = try? await NSWorkspace.shared.openApplication(at: url, configuration: .init()) else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.25)
        _ = AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let automation = AppAccessibility(application: app, root: root)
        guard await automation.wait({ automation.isFrontmost && automation.window != nil }) else { return nil }
        return automation
    }

    private static func messagesURL(_ bundle: String) -> URL? {
        guard bundle == "com.apple.MobileSMS" else { return nil }
        return URL(fileURLWithPath: "/System/Applications/Messages.app")
    }

    var window: AXUIElement? {
        guard let value = Self.value(root, kAXFocusedWindowAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    func identified(_ identifier: String) -> AXUIElement? {
        guard let window else { return nil }
        return Self.nodes(in: window).first { Self.value($0, kAXIdentifierAttribute) as? String == identifier }
    }

    func press(_ node: AXUIElement) -> Bool {
        isFrontmost && AXUIElementPerformAction(node, kAXPressAction as CFString) == .success
    }

    func wait(_ predicate: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(1_600))
        repeat {
            guard isFrontmost, !Task.isCancelled else { /* Wait for activation to catch up. */
                if Task.isCancelled { return false }
                try? await Task.sleep(for: .milliseconds(50))
                continue
            }
            if predicate() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        return false
    }

    static func value(_ node: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(node, attribute as CFString, &result) == .success ? result : nil
    }

    static func children(_ node: AXUIElement) -> [AXUIElement] {
        value(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    static func nodes(in root: AXUIElement) -> [AXUIElement] {
        var nodes = [root]
        var index = 0
        while index < nodes.count && nodes.count < 1_400 {
            nodes.append(contentsOf: children(nodes[index]).prefix(1_400 - nodes.count))
            index += 1
        }
        return nodes
    }

    static func labels(_ node: AXUIElement) -> [String] {
        [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXValueAttribute].compactMap {
            (value(node, $0) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
    }

    static func exact(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: .caseInsensitive) == .orderedSame
    }

    static func supportsPress(_ node: AXUIElement) -> Bool {
        var actions: CFArray?
        guard AXUIElementCopyActionNames(node, &actions) == .success else { return false }
        return (actions as? [String])?.contains(kAXPressAction) == true
    }
}

@MainActor
enum ChatAccessibility {
    private struct Layout {
        let bundle: String
        let list: String
        let title: String
        let composer: String

        init(_ service: ChatService) {
            switch service {
            case .messages:
                (bundle, list, title, composer) = ("com.apple.MobileSMS", "ConversationList", "ConversationTitle", "messageBodyField")
            case .whatsapp:
                (bundle, list, title, composer) = ("net.whatsapp.WhatsApp", "ChatListView_TableView", "NavigationBar_HeaderViewButton", "ChatBar_ComposerTextView")
            }
        }
    }

    static func open(_ service: ChatService, recipient: String) async -> Bool {
        await select(Layout(service), recipient: recipient) != nil
    }

    static func sendWhatsApp(to recipient: String, text: String) async -> Bool {
        let layout = Layout(.whatsapp)
        guard let chat = await select(layout, recipient: recipient), let field = chat.identified(layout.composer),
              let old = composerText(field), old.isEmpty,
              AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success,
              let target = try? TypingTarget.capture(),
              CFEqual(target.field, field), target.app.processIdentifier == chat.application.processIdentifier else { return false }
        do { try await target.insert(text) } catch { return false }
        return await submit(chat, layout: layout, recipient: recipient, expected: text, field: field)
    }

    static func sendDraft(_ service: ChatService, to recipient: String) async -> Bool {
        let layout = Layout(service)
        guard let chat = await select(layout, recipient: recipient), let field = chat.identified(layout.composer),
              let draft = composerText(field), !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else { return false }
        return await submit(chat, layout: layout, recipient: recipient, expected: draft, field: field)
    }

    private static func submit(_ chat: AppAccessibility, layout: Layout, recipient: String, expected: String,
                               field: AXUIElement) async -> Bool {
        guard chat.isFrontmost, titleMatches(chat, layout, recipient: recipient),
              let current = try? TypingTarget.capture(), CFEqual(current.field, field),
              composerText(field) == expected, CGPreflightPostEventAccess(),
              let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Return), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Return), keyDown: false) else { return false }
        down.postToPid(chat.application.processIdentifier)
        up.postToPid(chat.application.processIdentifier)
        return await chat.wait {
            titleMatches(chat, layout, recipient: recipient) && composerText(field) == ""
        }
    }

    private static func select(_ layout: Layout, recipient: String) async -> AppAccessibility? {
        guard let chat = await AppAccessibility.activate(layout.bundle),
              let list = chat.identified(layout.list) else { return nil }
        let matchingRows = AppAccessibility.children(list).filter { row in
            guard let label = AppAccessibility.labels(row).first else { return false }
            let head = label.components(separatedBy: ", ").first ?? label
            return AppAccessibility.exact(head, recipient)
        }
        guard matchingRows.count == 1, let row = matchingRows.first else { return nil }
        if titleMatches(chat, layout, recipient: recipient) { return chat }
        guard chat.press(row), await chat.wait({ titleMatches(chat, layout, recipient: recipient) }) else { return nil }
        return chat
    }

    private static func titleMatches(_ chat: AppAccessibility, _ layout: Layout, recipient: String) -> Bool {
        guard let title = chat.identified(layout.title) else { return false }
        return AppAccessibility.labels(title).contains { AppAccessibility.exact($0, recipient) }
    }

    private static func composerText(_ field: AXUIElement) -> String? {
        guard let value = AppAccessibility.value(field, kAXValueAttribute) as? String else { return nil }
        return value == AppAccessibility.value(field, kAXPlaceholderValueAttribute) as? String ? "" : value
    }
}

@MainActor
enum DiscordAutomation {
    static func run(_ action: CommunicationCommand.DiscordAction) async -> String? {
        guard let app = await AppAccessibility.activate("com.hnc.Discord") else { return nil }
        switch action {
        case .mute(let value): return await toggle(app, desired: value, off: ["Mute", "Mute microphone"],
                                                  on: ["Unmute", "Unmute microphone"], state: "Mute")
        case .deafen(let value): return await toggle(app, desired: value, off: ["Deafen"], on: ["Undeafen"], state: "Deafen")
        case .leave:
            let descriptions = ["Disconnect", "Disconnect from voice", "Disconnect from Voice Call", "Leave Call"]
            guard let button = control(app, labels: descriptions), app.press(button),
                  await app.wait({ control(app, labels: descriptions) == nil }) else { return nil }
            return "Disconnected from Discord voice."
        case .join(let name):
            guard let window = app.window else { return nil }
            let channel = AppAccessibility.nodes(in: window).filter { node in
                guard AppAccessibility.supportsPress(node) else { return false }
                // Require an accessible voice marker. A text channel can have the same name.
                return AppAccessibility.labels(node).contains { label in
                    ["\(name) (voice channel)", "Voice Channel: \(name)", "\(name), Voice Channel"].contains(where: {
                        AppAccessibility.exact(label, $0)
                    })
                }
            }
            guard channel.count == 1, let target = channel.first, app.press(target),
                  await app.wait({ voiceConnection(app, channel: name) }) else { return nil }
            return "Connected to \(name) on Discord."
        }
    }

    private static func voiceConnection(_ app: AppAccessibility, channel: String) -> Bool {
        guard let window = app.window,
              control(app, labels: ["Disconnect", "Disconnect from voice", "Disconnect from Voice Call"]) != nil else { return false }
        return AppAccessibility.nodes(in: window).contains { node in
            AppAccessibility.labels(node).contains {
                AppAccessibility.exact($0, "Connected to \(channel)") ||
                    AppAccessibility.exact($0, "Voice connected: \(channel)")
            }
        }
    }

    private static func toggle(_ app: AppAccessibility, desired: Bool, off: [String], on: [String], state: String) async -> String? {
        let before = desired ? off : on
        let after = desired ? on : off
        if control(app, labels: after) != nil { return "\(state) is already \(desired ? "on" : "off") in Discord." }
        guard let button = control(app, labels: before), app.press(button),
              await app.wait({ control(app, labels: after) != nil }) else { return nil }
        return "\(state) updated in Discord."
    }

    private static func control(_ app: AppAccessibility, labels: [String]) -> AXUIElement? {
        guard let window = app.window else { return nil }
        let matches = AppAccessibility.nodes(in: window).filter { node in
            AppAccessibility.value(node, kAXRoleAttribute) as? String == kAXButtonRole &&
                AppAccessibility.labels(node).contains { label in
                    labels.contains { AppAccessibility.exact(label, $0) }
                }
        }
        return matches.count == 1 ? matches.first : nil
    }
}
