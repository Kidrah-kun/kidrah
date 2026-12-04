import AppKit

struct ClaudeHandoff: Equatable {
    let workspace: String
    let prompt: String

    static func parse(_ text: String) -> Self? {
        let pattern = #"(?i)^(?:tell|ask)\s+(?:my\s+)?claude code\s+(?:(?:session|instance)\s+)?(?:in|for)\s+(.+?)\s+to\s+(.+)$"#
        let regex = try! NSRegularExpression(pattern: pattern)
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let name = Range(match.range(at: 1), in: text), let body = Range(match.range(at: 2), in: text) else { return nil }
        let workspace = text[name].trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = text[body].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !workspace.isEmpty, workspace.count <= 140, !prompt.isEmpty, prompt.count <= 1_200,
              !workspace.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !prompt.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return Self(workspace: workspace, prompt: prompt)
    }

    @MainActor
    func stage() async -> Bool {
        let bundle = "com.mitchellh.ghostty"
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty else { return false }
        let script = """
        with timeout of 5 seconds
            tell application id "\(bundle)"
                set requestedWorkspace to \(NativeAutomation.string(workspace))
                set candidates to {}
                repeat with w in windows
                    repeat with t in tabs of w
                        if (name of t as text) begins with "Claude Code" then
                            set pane to focused terminal of t
                            set cwd to working directory of pane as text
                            if cwd is requestedWorkspace or cwd ends with ("/" & requestedWorkspace) then
                                set end of candidates to pane
                            end if
                        end if
                    end repeat
                end repeat
                if (count of candidates) is not 1 then return "unresolved"
                input text \(NativeAutomation.string(prompt)) to item 1 of candidates
                return "staged"
            end tell
        end timeout
        """
        return await NativeAutomation.run(script) == "staged"
    }
}
