import AppKit
import ApplicationServices
import Carbon

enum ScreenCommand: Equatable {
    case inspect
    case draft
    case type(String)

    static func parse(_ command: String) -> ScreenCommand? {
        if let prefix = command.range(of: #"(?i)^(?:please\s+)?(?:type\s+this(?:\s+for\s+me)?|यह\s+टाइप\s+करो|टाइप\s+करो|(?:yeh\s+)?type\s+karo|type)(?:\s*[:,.：।–—-]\s*|\s+)"#, options: .regularExpression) {
            let literal = String(command[prefix.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            return literal.isEmpty ? nil : .type(literal)
        }
        if command.range(of: #"(?i)\b(?:continue (?:the |this )?chat(?:ting)?|draft (?:a |my |the |this )?reply|reply to (?:this|them|the person)|chat continue|reply (?:likh|karo))\b|जवाब लिख|चैट जारी"#,
                         options: .regularExpression) != nil {
            return .draft
        }
        if command.range(of: #"(?i)\b(?:my screen|on screen|on the screen|this window|what (?:do|can) you see|who am i (?:messaging|texting|chatting|talking)|screen (?:pe|par)|kisse (?:baat|chat))\b|स्क्रीन|किससे बात"#,
                         options: .regularExpression) != nil {
            return .inspect
        }
        return nil
    }
}

enum TypingFailure: String, LocalizedError {
    case permission = "Open Keyboard typing in Kidrah Settings to restore macOS permission."
    case noEditor = "Click a text field in the app you want me to type into, then ask again."
    case focusChanged = "The original text field lost focus. Click it and ask again."
    case unsupported = "This field didn’t accept keyboard input from Kidrah."
    case invalidText = "I can type up to 1,200 characters at a time."
    case secureInput = "Typing is unavailable while a secure input field is active."
    case wrongPracticeField = "Click inside the Kidrah Typing Test document in TextEdit, then choose Type pending text again."

    var errorDescription: String? { rawValue }
}

@MainActor
struct TypingTarget {
    let app: NSRunningApplication
    let field: AXUIElement
    let window: AXUIElement
    let windowTitle: String?

    static func focused() -> TypingTarget? {
        try? capture()
    }

    static func capture() throws(TypingFailure) -> TypingTarget {
        guard AXIsProcessTrusted() else { throw .permission }
        guard !IsSecureEventInputEnabled() else { throw .secureInput }
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty"].contains(app.bundleIdentifier ?? "") else { throw .noEditor }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        let global = element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute)
        let textRoles = [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole]
        if let global, owner(of: global) == ProcessInfo.processInfo.processIdentifier,
           let role = value(global, kAXRoleAttribute) as? String, textRoles.contains(role) { throw .noEditor }
        let focusedField = global.flatMap { owner(of: $0) == app.processIdentifier ? $0 : nil }
            ?? element(root, kAXFocusedUIElementAttribute)
        guard let field = focusedField,
              let window = element(field, kAXWindowAttribute) ?? element(root, kAXFocusedWindowAttribute)
            else { throw .noEditor }
        guard (value(field, kAXSubroleAttribute) as? String) != kAXSecureTextFieldSubrole,
              (value(field, "AXProtectedContent") as? Bool) != true else { throw .secureInput }
        guard (value(field, kAXEnabledAttribute) as? Bool) != false,
              (value(field, "AXEditable") as? Bool) != false,
              let role = value(field, kAXRoleAttribute) as? String else { throw .noEditor }
        guard textRoles.contains(role) || (value(field, "AXEditable") as? Bool) == true
            else { throw .noEditor }
        return TypingTarget(app: app, field: field, window: window,
                            windowTitle: value(window, kAXTitleAttribute) as? String)
    }

    static func requestAccess() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"),
           NSWorkspace.shared.open(url) { return }
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    static var permissionPaneName: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return version.majorVersion == 27 && version.minorVersion < 3 ? "Device Control and Data Access" : "Accessibility"
    }

    func insert(_ text: String) async throws(TypingFailure) {
        let current = try Self.capture()
        guard current.app.processIdentifier == app.processIdentifier,
              CFEqual(current.window, window), CFEqual(current.field, field) else { throw .focusChanged }
        let literal = text.components(separatedBy: .newlines).joined(separator: " ")
        guard !literal.isEmpty, literal.count <= 1200,
              !literal.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw .invalidText }
        let previousValue = Self.value(field, kAXValueAttribute) as? String
        let previousSelection = Self.selectedRange(field)
        guard let source = CGEventSource(stateID: .privateState), CGPreflightPostEventAccess(),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
            guard AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString,
                                               literal as CFString) == .success else { throw .unsupported }
            return
        }
        for chunk in literal {
            let utf16 = Array(String(chunk).utf16)
            down.flags = []
            up.flags = []
            down.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
            up.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
            down.postToPid(app.processIdentifier)
            up.postToPid(app.processIdentifier)
        }
        if let previousValue {
            try? await Task.sleep(for: .milliseconds(300))
            if let value = Self.value(field, kAXValueAttribute) as? String,
               value == previousValue, Self.selectedRange(field) == previousSelection {
                let current = try Self.capture()
                guard current.app.processIdentifier == app.processIdentifier,
                      CFEqual(current.window, window), CFEqual(current.field, field) else { throw .focusChanged }
                guard AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString,
                                                   literal as CFString) == .success else { throw .unsupported }
            }
        }
    }

    private static func owner(of element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }

    private static func selectedRange(_ field: AXUIElement) -> NSRange? {
        guard let result = value(field, kAXSelectedTextRangeAttribute), CFGetTypeID(result) == AXValueGetTypeID()
            else { return nil }
        var range = CFRange()
        let selection = unsafeDowncast(result, to: AXValue.self)
        guard AXValueGetValue(selection, .cfRange, &range) else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    private static func value(_ object: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(object, attribute as CFString, &result) == .success ? result : nil
    }

    private static func element(_ object: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let result = value(object, attribute), CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(result, to: AXUIElement.self)
    }
}

struct PendingTyping {
    let text: String
    let recipient: String?
    let target: TypingTarget?
    var practiceDocument: URL? = nil
}
