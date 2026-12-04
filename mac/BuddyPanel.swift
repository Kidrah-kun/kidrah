import AppKit

final class BuddyPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard isKeyWindow, let responder = firstResponder else { return false }
        return Self.performEditShortcut(event, responder: responder)
    }

    static func performEditShortcut(_ event: NSEvent, responder: NSResponder) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        let action: Selector
        switch (modifiers, key) {
        case (.command, "x"): action = #selector(NSText.cut(_:))
        case (.command, "c"): action = #selector(NSText.copy(_:))
        case (.command, "v"): action = #selector(NSText.paste(_:))
        case ([.command, .shift, .option], "v"): action = #selector(NSTextView.pasteAsPlainText(_:))
        case (.command, "a"): action = #selector(NSText.selectAll(_:))
        case (.command, "z"):
            guard let undo = responder.undoManager, undo.canUndo else { return false }
            undo.undo()
            return true
        case ([.command, .shift], "z"):
            guard let undo = responder.undoManager, undo.canRedo else { return false }
            undo.redo()
            return true
        default:
            return false
        }
        // An accessory panel may be key while another app owns the menu bar.
        return responder.tryToPerform(action, with: nil)
    }
}
