import AppKit

@main
enum EditShortcutEvaluation {
    @MainActor
    static func main() {
        _ = NSApplication.shared
        let editor = ShortcutEditor()
        editor.string = "private draft"
        let length = (editor.string as NSString).length

        precondition(send("a", to: editor))
        precondition(editor.selectedRange() == NSRange(location: 0, length: length))
        precondition(send("c", to: editor) && editor.clipboard == "private draft")
        precondition(send("x", to: editor) && editor.string.isEmpty)
        precondition(send("v", to: editor) && editor.string == "private draft")
        precondition(send("v", flags: [.command, .shift, .option], to: editor))
        precondition(editor.string == "private draftprivate draft")
        precondition(!send("v", flags: [.command, .option], to: editor))
        precondition(!send("c", flags: [], to: editor))
        precondition(!send("v", to: NSResponder()))

        editor.history.groupsByEvent = false
        editor.history.beginUndoGrouping()
        editor.history.registerUndo(withTarget: editor) { $0.setTestValue("undone") }
        editor.history.endUndoGrouping()
        precondition(send("z", to: editor) && editor.testValue == "undone")
        precondition(send("z", flags: [.command, .shift], to: editor) && editor.testValue == "original")
        print("PASS native text selection and routing for Copy, Cut, Paste, Paste and Match Style, Undo and Redo.")
    }

    @MainActor
    private static func send(_ key: String, flags: NSEvent.ModifierFlags = [.command], to responder: NSResponder) -> Bool {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                     windowNumber: 0, context: nil, characters: key, charactersIgnoringModifiers: key,
                                     isARepeat: false, keyCode: 0)!
        return BuddyPanel.performEditShortcut(event, responder: responder)
    }
}

private final class ShortcutEditor: NSTextView {
    var clipboard = ""
    var testValue = "original"
    let history = UndoManager()
    override var undoManager: UndoManager? { history }

    override func copy(_ sender: Any?) { clipboard = (string as NSString).substring(with: selectedRange()) }
    override func cut(_ sender: Any?) {
        copy(sender)
        insertText("", replacementRange: selectedRange())
    }
    override func paste(_ sender: Any?) { insertText(clipboard, replacementRange: selectedRange()) }
    override func pasteAsPlainText(_ sender: Any?) { paste(sender) }

    nonisolated func setTestValue(_ value: String) {
        MainActor.assumeIsolated {
            let previous = testValue
            history.registerUndo(withTarget: self) { $0.setTestValue(previous) }
            testValue = value
        }
    }
}
